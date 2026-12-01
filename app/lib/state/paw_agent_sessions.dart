import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';
import 'models_state.dart';
import 'read_list_identity.dart';
import 'sessions_state.dart';

/// The original PAW professional role identity. A DSH host must explicitly
/// register this preset; never substitute its general/default agent.
const pawTradingAgentPreset = 'trading-agent';

class PawAgentAdmissionException implements Exception {
  const PawAgentAdmissionException(this.code);
  final String code;
  @override
  String toString() => code;
}

/// Reuses the authenticated DSH client/transport. No alternative LLM, local
/// conversation database, account selection, or business execution route.
class PawAgentAuthority {
  const PawAgentAuthority(this.client, this.isCurrent);
  final DshClient client;
  final bool Function() isCurrent;

  /// The DSH home this connection serves. Two entry points (relay, SSH) that
  /// reach the same home own the same conversations and must share one
  /// selection; different homes must never inherit each other's pointer.
  String get home => client.mux.generation?.home ?? '';

  void checkCurrent() {
    if (!isCurrent()) throw const PawAgentAdmissionException('DSH_CONNECTION_CHANGED');
  }

  /// A role probe is a read, so it must never own an unbounded spinner. A
  /// stalled relay/SSH host used to leave the PAW entry on its loading text
  /// forever; after this deadline the entry falls through to the read-only
  /// market surface instead of waiting for a role that may never answer.
  static const roleProbeTimeout = Duration(seconds: 8);

  Future<T> _roleProbe<T>(Future<T> Function() call) async {
    try {
      return await call().timeout(roleProbeTimeout);
    } on TimeoutException {
      throw const PawAgentAdmissionException('PAW_TRADING_ROLE_TIMEOUT');
    }
  }

  Future<void> verifyRole() async {
    checkCurrent();
    final presets = await _roleProbe(client.listAgentPresets);
    checkCurrent();
    final role = presets.where((p) => p.id == pawTradingAgentPreset).toList();
    if (role.length != 1 || role.single.broken != null) {
      throw const PawAgentAdmissionException('PAW_TRADING_ROLE_UNAVAILABLE');
    }
    final document = await _roleProbe(
        () => client.readAgentPreset(pawTradingAgentPreset));
    checkCurrent();
    if (document.id != pawTradingAgentPreset || document.content.trim().isEmpty) {
      throw const PawAgentAdmissionException('PAW_TRADING_ROLE_UNVERIFIED');
    }
  }

  Future<List<SessionSummary>> history() async {
    await verifyRole();
    final rows = await client.listSessions();
    checkCurrent();
    // Never infer role from a conversation title, old mobile page, Tab, or
    // user text. The identity is the original host's projection.
    //
    // A cold session has no projection in `session/list` at all (the host only
    // inlines it for sessions whose agent is live). Reading the projection
    // cache per cold, non-subagent row keeps an old role conversation in the
    // history instead of silently dropping it; it is a read, never a wake.
    final result = <SessionSummary>[];
    for (final row in rows) {
      if (row.sessionId.isEmpty || row.isSubagent) continue;
      final hint = row.projections.agentPreset;
      if (hint == pawTradingAgentPreset) {
        result.add(row);
        continue;
      }
      if (hint != null) continue;
      try {
        final projection = await client.projections(row.sessionId);
        checkCurrent();
        if (projection?.agentPreset == pawTradingAgentPreset) result.add(row);
      } catch (_) {
        // One unreadable cache is not proof the session belongs elsewhere;
        // keep the rest of the history rather than failing the whole list.
        if (!isCurrent()) rethrow;
      }
    }
    return result..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  static bool isTradingSession(SessionSummary row) =>
      row.sessionId.isNotEmpty && !row.isSubagent && row.projections.agentPreset == pawTradingAgentPreset;

  Future<String> verifySession(String id) async {
    checkCurrent();
    if (id.isEmpty) throw const PawAgentAdmissionException('PAW_SESSION_REQUIRED');
    final projection = await client.projections(id);
    checkCurrent();
    if (projection?.agentPreset != pawTradingAgentPreset) {
      throw const PawAgentAdmissionException('PAW_SESSION_ROLE_MISMATCH');
    }
    return id;
  }

  /// Only called by the existing composer after an explicit first send, never
  /// by waking the island, listing history, or closing the page.
  Future<String> create(bool Function() ownsDraft) async {
    void current() {
      checkCurrent();
      if (!ownsDraft()) throw const PawAgentAdmissionException('PAW_DRAFT_CHANGED');
    }

    current();
    await verifyRole();
    current();
    final created = await client.createSession(agentPreset: pawTradingAgentPreset);
    current();
    if (created.sessionId.isEmpty || created.agentPreset != pawTradingAgentPreset) {
      throw const PawAgentAdmissionException('PAW_SESSION_CREATE_ROLE_MISMATCH');
    }
    final id = await verifySession(created.sessionId);
    current();
    return id;
  }
}

/// A new authority is issued when the authenticated host or mux generation
/// changes, including A -> B -> A. No cached history authorizes sending.
final pawAgentAuthorityProvider = Provider.autoDispose<PawAgentAuthority?>((ref) {
  final conn = ref.watch(readListLiveConnectionProvider);
  final epoch = ref.watch(modelSelectionScopeProvider);
  if (conn == null) return null;
  final generation = conn.client.mux.generation;
  return PawAgentAuthority(
    conn.client,
    () =>
        ref.mounted &&
        identical(ref.read(modelSelectionScopeProvider), epoch) &&
        identical(ref.read(readListLiveConnectionProvider)?.client, conn.client) &&
        identical(conn.client.mux.generation, generation),
  );
});

String pawAgentHostKey(HostRef host, {String? home}) => ReadListIdentity.of(
  home == null || home.isEmpty ? ['paw-trading-agent', host.kind.name, host.id] : ['paw-trading-agent', 'home', home],
).digest;

/// Selection belongs to the role and host, not the ordinary DSH drawer.
/// The stored pointer is a hint only; it needs a new authoritative readback.
class PawAgentSelection extends CurrentSessionController {
  final Set<String> _admitted = {};
  int _revision = 0;
  String? _home;

  /// Called with the verified connection's home before restoring or saving.
  void bindHome(String? home) => _home = home;
  @override
  int get selectionRevision => _revision;

  @override
  String? build() {
    ref.watch(modelSelectionScopeProvider);
    _admitted.clear();
    _home = null;
    _revision++;
    return null;
  }

  static String preferenceKey(HostRef host, {String? home}) =>
      'paw_agent_selection_v1.${pawAgentHostKey(host, home: home)}';

  void admit(String id) => _admitted.add(id);

  /// Shows a conversation without writing the pointer. Restoring is a read of
  /// the host's inventory, not a user choice: a failed or stale read must not
  /// turn into a persisted "new chat" that hides the history for good.
  void restore(String? id) {
    _revision++;
    state = id;
  }

  @override
  void select(String? sessionId) {
    if (sessionId != null && !_admitted.contains(sessionId)) {
      throw const PawAgentAdmissionException('PAW_SESSION_NOT_ADMITTED');
    }
    _revision++;
    state = sessionId;
    final key = preferenceKey(ref.read(activeHostProvider), home: _home);
    unawaited(_persistRole(key, sessionId));
  }

  Future<void> _persistRole(String key, String? id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, id ?? '');
    } catch (_) {
      // The actual DSH conversation is still durable; this is only a pointer.
    }
  }
}

final pawAgentSelectionProvider = NotifierProvider<PawAgentSelection, String?>(PawAgentSelection.new);

final pawAgentPendingModelProvider = NotifierProvider<PendingModelController, ModelSelection?>(
  PendingModelController.new,
);
