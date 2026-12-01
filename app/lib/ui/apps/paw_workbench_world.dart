import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/paw_workbench_store.dart';
import '../../state/read_list_epoch.dart';
import '../../state/read_list_identity.dart';
import 'paw_app_page.dart';
import 'paw_native_read_page.dart';

/// The existing third world, not a new world or an additional PAW page graph.
/// With a verified HTTP host connection it shows the canonical page from that
/// host (the original read/write workbench); otherwise it keeps the original
/// owner-private website. The native page is never attached to the website.
class PawWorkbenchWorld extends ConsumerStatefulWidget {
  const PawWorkbenchWorld({
    super.key,
    required this.active,
    required this.onExit,
    required this.onDiscuss,
    this.routeRequested,
  });
  final bool active;
  final VoidCallback onExit;
  final Future<void> Function(String text, String? pin) onDiscuss;
  final ValueNotifier<String?>? routeRequested;

  @override
  ConsumerState<PawWorkbenchWorld> createState() => _PawWorkbenchWorldState();
}

class _PawWorkbenchWorldState extends ConsumerState<PawWorkbenchWorld> {
  bool _native = false;
  HostConnection? _selected;
  int? _credentialEpoch;
  int _generation = 0;
  StreamSubscription<Object?>? _credentialEvents;

  @override
  void initState() {
    super.initState();
    // Default to the complete host workbench when the selected host already
    // has a live HTTP connection; the original site stays one tap away.
    _adopt(ref.read(readListLiveConnectionProvider), initial: true);
  }

  @override
  void dispose() {
    unawaited(_credentialEvents?.cancel());
    super.dispose();
  }

  bool _same(HostConnection? value) =>
      value != null &&
      _selected != null &&
      identical(value.client, _selected!.client) &&
      value.kind == _selected!.kind &&
      value.hostId == _selected!.hostId;

  String get _hostKey {
    final host = ref.read(activeHostProvider);
    return pawWorkbenchHostKey(host.kind.name, host.id);
  }

  void _adopt(HostConnection? live, {bool initial = false}) {
    final carrier = live?.client.carrier;
    if (carrier is! DshHttpCarrier) {
      if (initial) return;
      // Ask explicitly and show the real reason instead of silently staying
      // on the website; the website remains one tap away.
      if (!_native || _selected != null) {
        setState(() {
          _native = true;
          _selected = null;
        });
      }
      return;
    }
    if (!initial && _same(live)) return;
    unawaited(_credentialEvents?.cancel());
    _credentialEvents = null;
    setState(() {
      _native = true;
      _selected = live;
      _credentialEpoch = ref.read(readListCredentialEpochProvider);
      _generation += 1;
    });
    _credentialEvents = live!.client.hostEvents.listen((event) {
      if (event is CredentialUpdatedEvent ||
          event is UnknownHostEvent && event.event == 'credentials/record-updated') {
        _reload();
      }
    });
  }

  /// Re-run discovery after a credential change: the old scope binding is no
  /// longer valid. Local drafts stay in the host-scoped storage.
  void _reload() {
    if (!mounted) return;
    setState(() => _generation += 1);
  }

  void _showSite() {
    unawaited(_credentialEvents?.cancel());
    _credentialEvents = null;
    setState(() => _native = false);
  }

  bool _authorized() {
    if (!mounted || !_native) return false;
    final live = ref.read(readListLiveConnectionProvider);
    final selected = _selected;
    if (selected == null) return false;
    if (live != null && !_same(live)) return false;
    if (_credentialEpoch != ref.read(readListCredentialEpochProvider)) return false;
    return true;
  }

  bool _connectionLost(HostConnection? live) {
    final selected = _selected;
    if (selected == null || live != null) return false;
    final active = ref.read(activeConnectionProvider).value;
    return active != null &&
        identical(active.client, selected.client) &&
        active.kind == selected.kind &&
        active.hostId == selected.hostId;
  }

  Widget _hostUnavailable(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.worldWorkbenchHostUnavailable, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => _adopt(ref.read(readListLiveConnectionProvider)),
              child: Text(l10n.commonRetry),
            ),
            TextButton(onPressed: _showSite, child: Text(l10n.worldWorkbenchOriginalSite)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.listen(readListLiveConnectionProvider, (_, next) {
      if (!_native || next == null) return;
      if (!_same(next)) _adopt(next);
    });
    ref.listen(readListCredentialEpochProvider, (_, next) {
      if (!_native || _credentialEpoch == next) return;
      _credentialEpoch = next;
      _reload();
    });
    ref.listen(activeHostProvider, (_, __) {
      if (!_native) return;
      final next = ref.read(readListLiveConnectionProvider);
      if (next != null && !_same(next)) _adopt(next);
    });

    final live = ref.watch(readListLiveConnectionProvider);
    final carrier = _selected?.client.carrier;
    final lost = _native && _connectionLost(live);
    final hostKey = _hostKey;

    Widget native = const SizedBox.shrink();
    if (_native) {
      if (_selected == null || carrier is! DshHttpCarrier) {
        native = _hostUnavailable(context);
      } else if (live != null && !_same(live)) {
        native = _hostUnavailable(context);
      } else {
        final storage = ref.watch(pawWorkbenchStorageProvider(hostKey));
        native = storage.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => PawNativeReadPage(
            key: ValueKey('paw-host-$hostKey-$_generation'),
            connection: carrier.connection,
            onExit: _showSite,
            isAuthorized: _authorized,
            storage: const {'local': <String, String>{}, 'session': <String, String>{}},
            onStorageChanged: (kind, op, key, value) =>
                ref.read(pawWorkbenchStoreProvider).apply(hostKey, kind, op, key, value),
            onDiscuss: widget.onDiscuss,
            routeRequested: widget.routeRequested,
            active: widget.active,
          ),
          data: (value) => PawNativeReadPage(
            key: ValueKey('paw-host-$hostKey-$_generation'),
            connection: carrier.connection,
            onExit: _showSite,
            isAuthorized: _authorized,
            storage: value,
            onStorageChanged: (kind, op, key, value) =>
                ref.read(pawWorkbenchStoreProvider).apply(hostKey, kind, op, key, value),
            onDiscuss: widget.onDiscuss,
            routeRequested: widget.routeRequested,
            active: widget.active,
          ),
        );
      }
    }

    return Column(
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            key: const ValueKey('paw-workbench-host-switch'),
            onPressed: _native ? _showSite : () => _adopt(ref.read(readListLiveConnectionProvider)),
            child: Text(
              _native
                  ? l10n.worldWorkbenchOriginalSite
                  : (_selected == null ? l10n.worldWorkbenchHostOpen : l10n.worldWorkbenchHostOpenFull),
            ),
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              IndexedStack(
                index: _native ? 1 : 0,
                sizing: StackFit.expand,
                children: [
                  PawAppPage(workbench: true, active: widget.active && !_native, onExit: widget.onExit),
                  native,
                ],
              ),
              if (lost)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(
                      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.72),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(l10n.worldWorkbenchReconnecting, textAlign: TextAlign.center),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
