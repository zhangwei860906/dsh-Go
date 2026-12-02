import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/l10n.dart';
import '../../speech/read_aloud.dart';
import '../../state/hosts_state.dart';
import '../../state/connection_state.dart';
import '../../state/paw_agent_sessions.dart';
import '../chat/chat_screen.dart';
import '../theme/theme.dart';
import '../remote/host_status.dart';
import '../remote/remote_screen.dart';
import 'paw_agent_mobile_shell.dart';
import 'paw_market_read_view.dart';

/// Role-gate failures that must not hide the read-only market surface.
///
/// A host that registered no `trading-agent` preset, or that never answered the
/// role probe before its deadline, still gets PAW's unified market entry. Only
/// trading, order entry and agent conversations stay unavailable.
const marketFallbackRoleCodes = {
  'PAW_TRADING_ROLE_UNAVAILABLE',
  'PAW_TRADING_ROLE_TIMEOUT',
};

/// Absolute ceiling for the entry inventory read. The page must show either the
/// agent shell or the read-only market surface before this elapses; it may not
/// stay on the loading text indefinitely.
const entryInventoryDeadline = Duration(seconds: 15);

/// One global, independent trading assistant route. It does not navigate a
/// retained PAW WebView, infer a Tab/object, or select a generic DSH session.
class PawDshAgentPage extends ConsumerStatefulWidget {
  const PawDshAgentPage({super.key, this.newChatRequested, this.onCloseRequested});

  /// Set by the island's 「新建对话」 action. It only clears the selection; no
  /// session is created until the user sends the first message.
  final ValueNotifier<bool>? newChatRequested;

  /// G1-03 / G1-06 / G1-09: when hosted by the singleton sheet host
  /// (`paw_agent_sheet_host.dart`), closing must collapse the sheet (session
  /// and draft stay in their providers) instead of popping the portal route.
  /// Standalone (legacy pushed route) keeps `pop`.
  final VoidCallback? onCloseRequested;

  @override
  ConsumerState<PawDshAgentPage> createState() => _PawDshAgentPageState();
}

class _PawDshAgentPageState extends ConsumerState<PawDshAgentPage> {
  PawAgentAuthority? _authority;
  List<SessionSummary>? _history;
  Object? _error;
  int _attempt = 0;
  int _selectionAttempt = 0;
  StreamSubscription<HostEvent>? _events;
  Timer? _refreshTimer;
  bool _startNew = false;

  @override
  void initState() {
    super.initState();
    final requested = widget.newChatRequested;
    if (requested != null) {
      _startNew = requested.value;
      requested.value = false;
      requested.addListener(_onNewChatRequested);
    }
    ref.listenManual(pawAgentAuthorityProvider, (_, next) {
      unawaited(_load(next));
    }, fireImmediately: true);
  }

  void _onNewChatRequested() {
    final requested = widget.newChatRequested;
    if (requested == null || !requested.value) return;
    requested.value = false;
    if (!mounted) return;
    if (_history == null) {
      _startNew = true;
      return;
    }
    _new();
  }

  bool _current(PawAgentAuthority authority) => mounted && identical(_authority, authority) && authority.isCurrent();

  Future<void> _load(PawAgentAuthority? authority) async {
    if (!mounted) return;
    final attempt = ++_attempt;
    _selectionAttempt++;
    _refreshTimer?.cancel();
    unawaited(_events?.cancel());
    _events = null;
    setState(() {
      _authority = authority;
      _history = null;
      _error = null;
    });
    if (authority == null) return;
    try {
      final selection = ref.read(pawAgentSelectionProvider.notifier);
      selection.bindHome(authority.home);
      // A restore is a read. If the user picks a conversation or sends while
      // this inventory read is in flight, their choice wins.
      final revision = selection.selectionRevision;
      final rows = await authority.history().timeout(entryInventoryDeadline);
      if (!_current(authority) || attempt != _attempt) return;
      final host = ref.read(activeHostProvider);
      final prefs = await SharedPreferences.getInstance();
      if (!_current(authority) || attempt != _attempt) return;
      final stored =
          prefs.getString(PawAgentSelection.preferenceKey(host, home: authority.home)) ??
          prefs.getString(PawAgentSelection.preferenceKey(host));
      final selected = ref.read(pawAgentSelectionProvider);
      final newest = rows.where((row) => !row.blank).firstOrNull ?? rows.firstOrNull;
      // The first global entry restores the last known role conversation, else
      // the host's newest non-blank one. An explicit New chat stays empty, but
      // a stored id the host no longer lists falls back instead of blanking.
      String? id;
      if (_startNew) {
        id = null;
      } else if (selected != null && rows.any((s) => s.sessionId == selected)) {
        id = selected;
      } else if (stored == null) {
        id = newest?.sessionId;
      } else if (stored.isEmpty) {
        id = null;
      } else {
        id = rows.any((s) => s.sessionId == stored) ? stored : newest?.sessionId;
      }
      _startNew = false;
      String? verified;
      if (id != null) {
        try {
          verified = await authority.verifySession(id);
        } on PawAgentAdmissionException {
          // A projection read that fails is not proof the conversation is gone;
          // fall back to the newest listed one rather than persisting empty.
          verified = newest?.sessionId == id ? null : newest?.sessionId;
        }
      }
      if (!_current(authority) || attempt != _attempt) return;
      if (selection.selectionRevision != revision) {
        setState(() => _history = rows);
        return;
      }
      if (verified != null) selection.admit(verified);
      selection.restore(verified);
      setState(() => _history = rows);
      // The original DSH host owns status/time changes. Poll-free when idle;
      // coalesce host activity into a single inventory refresh.
      _events = authority.client.hostEvents.listen((event) {
        if (!_current(authority)) return;
        final rows = _history;
        if (rows == null) return;
        switch (event) {
          case SessionAddedEvent(:final summary):
            if (PawAgentAuthority.isTradingSession(summary)) _queueRefresh(authority);
          case SessionRemovedEvent(:final sessionId):
            if (rows.any((row) => row.sessionId == sessionId)) _queueRefresh(authority);
          case SessionStatusEvent(:final sessionId, :final running):
            if (rows.any((row) => row.sessionId == sessionId)) {
              setState(
                () => _history = [
                  for (final row in rows)
                    if (row.sessionId == sessionId) row.copyWith(running: running) else row,
                ],
              );
            }
          case SessionActivityEvent(:final sessionId, :final updatedAt):
            if (rows.any((row) => row.sessionId == sessionId)) {
              setState(
                () => _history = [
                  for (final row in rows)
                    if (row.sessionId == sessionId) row.copyWith(updatedAt: updatedAt) else row,
                ],
              );
            }
          default:
            break;
        }
      });
    } catch (e) {
      // The role probe already reports its own bounded PAW_TRADING_ROLE_TIMEOUT.
      // A timeout after a verified role is the inventory read; it must show the
      // retry state instead of claiming the role is unavailable and replacing
      // the agent with the read-only market page.
      if (_current(authority) && attempt == _attempt) {
        setState(() => _error = e);
      }
    }
  }

  void _queueRefresh(PawAgentAuthority authority) {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_refresh(authority));
    });
  }

  Future<void> _refresh(PawAgentAuthority authority) async {
    if (!_current(authority)) return;
    final attempt = _attempt;
    try {
      final rows = await authority.history();
      if (_current(authority) && attempt == _attempt) setState(() => _history = rows);
    } catch (e) {
      if (_current(authority) && attempt == _attempt) {
        setState(() {
          _history = null;
          _error = e;
        });
      }
    }
  }

  Future<bool> _verify(PawAgentAuthority authority, String id) async {
    if (!_current(authority)) return false;
    try {
      await authority.verifySession(id);
      return _current(authority);
    } catch (e) {
      if (mounted && _current(authority)) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.pawAgentRoleUnverified)));
      }
      return false;
    }
  }

  Future<bool> _select(PawAgentAuthority authority, String id) async {
    final attempt = ++_selectionAttempt;
    if (!await _verify(authority, id) || !_current(authority) || attempt != _selectionAttempt) return false;
    final selection = ref.read(pawAgentSelectionProvider.notifier);
    selection.admit(id);
    selection.select(id);
    _queueRefresh(authority);
    return true;
  }

  void _new() {
    _selectionAttempt++;
    ref.read(pawAgentSelectionProvider.notifier).select(null);
  }

  void _close() {
    ref.read(readAloudProvider.notifier).stop();
    FocusManager.instance.primaryFocus?.unfocus();
    // G1-03/G1-09: inside the singleton sheet host, close = collapse (keep
    // session and draft); the legacy standalone route keeps its pop.
    final onClose = widget.onCloseRequested;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    widget.newChatRequested?.removeListener(_onNewChatRequested);
    _attempt++;
    _selectionAttempt++;
    _refreshTimer?.cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final authority = _authority;
    final history = _history;
    final selected = ref.watch(pawAgentSelectionProvider);
    final host = ref.watch(activeHostProvider);
    if (authority == null || history == null) {
      final theme = buildDarkTheme(accent: AppAccent.turquoise);
      final error = _error;
      // Read-only market never depends on the trading-agent role. A host that
      // registered no `trading-agent` preset still gets PAW's unified market
      // entry (the document the trading world loads, on its market route); the
      // role gate keeps its own explanation and its own re-check. Trading,
      // order entry and agent conversations stay unavailable and are named as
      // unavailable — never replaced by a general agent.
      if (error is PawAgentAdmissionException && marketFallbackRoleCodes.contains(error.code)) {
        return PawMarketReadView(
          onRecheckRole: () => unawaited(_load(ref.read(pawAgentAuthorityProvider))),
          onClose: _close,
        );
      }
      final message = authority == null
          ? l10n.pawAgentConnectDsh
          : error == null
          ? l10n.pawAgentRoleLoading
          : error is PawAgentAdmissionException && marketFallbackRoleCodes.contains(error.code)
          ? l10n.pawAgentRoleUnavailable
          : l10n.pawAgentRoleUnverified;
      return Theme(
        data: theme,
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              key: const ValueKey('paw-agent-close'),
              tooltip: l10n.pawAgentClose,
              icon: const Icon(Icons.close_rounded),
              onPressed: _close,
            ),
            title: Text(l10n.pawAgentTitle),
          ),
          body: authority == null
              ? const _PawAgentConnectionState()
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (error == null) const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(message, textAlign: TextAlign.center),
                        if (error != null) ...[
                          const SizedBox(height: 18),
                          FilledButton(
                            onPressed: () => unawaited(_load(ref.read(pawAgentAuthorityProvider))),
                            child: Text(l10n.pawAgentRetry),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      );
    }
    final scope = ChatSessionScope(
      selection: pawAgentSelectionProvider,
      pendingModel: pawAgentPendingModelProvider,
      newDraftKey: 'paw-trading-new-${pawAgentHostKey(host, home: authority.home)}',
      create: (ownsDraft) async {
        final id = await authority.create(() => _current(authority) && ownsDraft());
        authority.checkCurrent();
        if (!_current(authority) || !ownsDraft()) {
          throw const PawAgentAdmissionException('PAW_DRAFT_CHANGED');
        }
        ref.read(pawAgentSelectionProvider.notifier).admit(id);
        _queueRefresh(authority);
        return id;
      },
      selectVerified: (id) => _select(authority, id),
      verify: (id) => _verify(authority, id),
      current: () => _current(authority),
    );
    return PawAgentMobileShell(
      key: ObjectKey(authority),
      history: history,
      selectedId: selected,
      onSelect: (id) => unawaited(_select(authority, id)),
      onNew: _new,
      onClose: _close,
      chatBuilder: (header) => ChatScreen(backdrop: false, headerBuilder: header, sessionScope: scope),
    );
  }
}

/// Uses the existing saved-host connection and its retry policy. A missing
/// live client is a connection state, not a failed role/history read.
class _PawAgentConnectionState extends ConsumerWidget {
  const _PawAgentConnectionState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final host = ref.watch(activeHostProvider);
    final connection = ref.watch(activeConnectionProvider);
    final name = ref.watch(hostNameProvider(host)) ?? l10n.commonRemoteHost;
    final status = host.isLocal ? null : ref.watch(hostLinkStatusProvider(host)).value;
    final busy =
        connection.isLoading && !connection.hasError ||
        status?.phase == HostLinkPhase.connecting ||
        status?.phase == HostLinkPhase.reconnecting;
    final message = host.isLocal
        ? l10n.pawAgentConnectDsh
        : status?.phase == HostLinkPhase.failed || connection.hasError
        ? l10n.featuresHostUnreachable(name)
        : busy
        ? l10n.featuresHostConnecting(name)
        : '$name · ${status == null ? l10n.commonNotConnected : HostStatusView.ofLink(status).label}';
    final canRetry = status?.error?.retryable ?? true;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(message, key: const ValueKey('paw-agent-connection-status'), textAlign: TextAlign.center),
            if (status?.error?.message case final reason?) ...[
              const SizedBox(height: 12),
              Text(reason, textAlign: TextAlign.center),
            ],
            const SizedBox(height: 18),
            if (canRetry)
              FilledButton(
                key: const ValueKey('paw-agent-reconnect'),
                onPressed: () {
                  if (host.isLocal) {
                    ref.invalidate(localConnectionProvider);
                  } else {
                    ref.read(remoteConnectionProvider(host).notifier).retry();
                  }
                },
                child: Text(l10n.pawAgentRetry),
              ),
            TextButton.icon(
              key: const ValueKey('paw-agent-hosts'),
              icon: const Icon(Icons.computer_rounded),
              label: Text(l10n.commonRemoteHost),
              onPressed: () =>
                  Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => const RemoteScreen())),
            ),
          ],
        ),
      ),
    );
  }
}
