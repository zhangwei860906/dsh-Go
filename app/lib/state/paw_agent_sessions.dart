import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';
import 'models_state.dart';
import 'read_list_identity.dart';
import 'sessions_state.dart';
import 'trading_context_envelope.dart';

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
        // G2-14 诚实降级：加载失败≠没有历史。One unreadable cache is not proof
        // the session belongs elsewhere; keep the rest of the history rather
        // than failing the whole list.
        if (!isCurrent()) rethrow;
      }
    }
    return result..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  /// G2-08/G2-09：历史搜索。先走主机正式历史搜索（标题/正文关键词，含摘要
  /// 片段）；主机不可用、未开通或命中为空时退回本地缓存（标题/关键词/标的），
  /// 并以 [PawHistorySearchResult.scope] == localCacheOnly 明说搜索范围。
  ///
  /// [localSymbols] 来自信封账本的本机缓存（PawTradingEnvelopeLedgerState.localSymbols），
  /// 是“仅本地缓存”口径，绝不冒充主机全量。
  Future<PawHistorySearchResult> searchHistory({
    required String query,
    required List<SessionSummary> localRows,
    required Map<String, String> localSymbols,
  }) async {
    final q = query.trim();
    final needle = q.toLowerCase();
    final admitted = {for (final row in localRows) row.sessionId};
    var hostFailed = false;
    final hostHits = <PawHistorySearchHit>[];
    if (q.isNotEmpty) {
      try {
        checkCurrent();
        final rows = await client.searchSessions(q);
        checkCurrent();
        for (final row in rows) {
          if (!admitted.contains(row.sessionId)) continue;
          hostHits.add(PawHistorySearchHit(
            sessionId: row.sessionId,
            snippet: row.snippet,
            symbol: localSymbols[row.sessionId],
          ));
        }
      } on PawAgentAdmissionException {
        rethrow;
      } catch (_) {
        // G2-14 诚实降级：主机搜索失败≠没有历史，退回本地缓存并标注范围。
        if (!isCurrent()) rethrow;
        hostFailed = true;
      }
    }
    if (!hostFailed && (q.isEmpty || hostHits.isNotEmpty)) {
      if (q.isEmpty) {
        // 空查询 = 全部（最近使用排序由 localRows 已有顺序保证，G2-07）。
        return PawHistorySearchResult(
          scope: PawHistorySearchScope.host,
          hits: [
            for (final row in localRows)
              PawHistorySearchHit(sessionId: row.sessionId, snippet: null, symbol: localSymbols[row.sessionId]),
          ],
        );
      }
      return PawHistorySearchResult(scope: PawHistorySearchScope.host, hits: hostHits);
    }
    final local = <PawHistorySearchHit>[
      for (final row in localRows)
        if (needle.isEmpty ||
            (row.title ?? '').toLowerCase().contains(needle) ||
            (localSymbols[row.sessionId] ?? '').toLowerCase().contains(needle))
          PawHistorySearchHit(
            sessionId: row.sessionId,
            snippet: null,
            symbol: localSymbols[row.sessionId],
          ),
    ];
    return PawHistorySearchResult(scope: PawHistorySearchScope.localCacheOnly, hits: local);
  }

  /// G2-12：发送结果不确定时按消息标识（requestId）查回，绝不盲目重发。
  ///
  /// 只读主机转写（session/page 分页回读），最多回翻 5 页；读到同 requestId
  /// 的用户消息即视为已送达（sentOnHost）。查回是读，任何分支都不重发。
  Future<TradingMessageResolution> resolveMessageStateById(String sessionId, String requestId) async {
    checkCurrent();
    if (sessionId.isEmpty || requestId.isEmpty) return TradingMessageResolution.notFound;
    try {
      final projection = await client.projections(sessionId);
      checkCurrent();
      final asOf = projection?.asOfSeq ?? -1;
      if (asOf < 0) return TradingMessageResolution.unavailable;
      var before = asOf;
      for (var page = 0; page < 5; page++) {
        final chunk = await client.history(
          sessionId,
          throughSeq: asOf,
          beforeSeq: page == 0 ? null : before,
          maxMessages: 200,
        );
        checkCurrent();
        for (final event in chunk.events) {
          if (event.seq < before) before = event.seq;
          if (event is UserMessageEvent && event.requestId == requestId) {
            return TradingMessageResolution.sentOnHost;
          }
        }
        if (!chunk.hasMore || chunk.events.isEmpty) break;
      }
      return TradingMessageResolution.notFound;
    } on PawAgentAdmissionException {
      rethrow;
    } catch (_) {
      // 主机读不到 ≠ 没送达（G2-14）：不得据此重发。
      return TradingMessageResolution.unavailable;
    }
  }

  /// G2-13 删除双语义：
  /// - [PawDeleteScope.hostHistory]：归档主机正式历史（session/archive）；
  /// - [PawDeleteScope.localCache]：仅清理本机缓存（信封账本/草稿），
  ///   主机正式历史完全不动；由调用方提供 [clearLocalCache]。
  Future<void> deleteSession(String id, PawDeleteScope scope,
      {Future<void> Function()? clearLocalCache}) async {
    checkCurrent();
    if (id.isEmpty) throw const PawAgentAdmissionException('PAW_SESSION_REQUIRED');
    switch (scope) {
      case PawDeleteScope.hostHistory:
        await client.archiveSession(id, stopActivity: true);
        checkCurrent();
      case PawDeleteScope.localCache:
        await clearLocalCache?.call();
    }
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
  /// G2-14：断线≠自动新建对话 —— 会话只在用户明确发送第一条消息时创建。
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

/// G2-13 删除双语义：删本地缓存 vs 删主机正式历史，两个动作必须分开确认。
enum PawDeleteScope { localCache, hostHistory }

/// G2-08/G2-09 历史搜索范围：host = 主机正式历史；localCacheOnly = 仅本地缓存，
/// UI 必须显式标注（如“仅本地缓存”角标），不得把缓存冒充全量。
enum PawHistorySearchScope { host, localCacheOnly }

class PawHistorySearchHit {
  const PawHistorySearchHit({required this.sessionId, this.snippet, this.symbol});

  final String sessionId;

  /// 主机搜索返回的正文摘要片段；本地缓存命中时为 null（无摘要可示，G2-07）。
  final String? snippet;

  /// 本地信封账本中该会话最近的标的（G2-07 标的列；缓存口径）。
  final String? symbol;
}

class PawHistorySearchResult {
  const PawHistorySearchResult({required this.scope, required this.hits});

  final PawHistorySearchScope scope;
  final List<PawHistorySearchHit> hits;
}
