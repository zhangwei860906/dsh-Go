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
import 'paw_native_document.dart';
import 'paw_native_read_page.dart';

/// Loads the verified PAW workbench through the selected DSH host.
/// A missing host connection is recoverable inside the app.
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
  HostConnection? _selected;
  int? _credentialEpoch;
  int _generation = 0;
  final _routesByHost = <String, String>{};
  String? _routeWithoutHost;
  StreamSubscription<Object?>? _credentialEvents;

  @override
  void initState() {
    super.initState();
    _adopt(ref.read(readListLiveConnectionProvider));
    widget.routeRequested?.addListener(_captureRequestedRoute);
    _captureRequestedRoute();
  }

  @override
  void dispose() {
    widget.routeRequested?.removeListener(_captureRequestedRoute);
    unawaited(_credentialEvents?.cancel());
    super.dispose();
  }

  void _captureRequestedRoute() {
    final route = widget.routeRequested?.value;
    if (!isPawWorkbenchRoute(route)) return;
    final host = _hostKey;
    if (host == null) {
      _routeWithoutHost = route;
    } else {
      _routesByHost[host] = route!;
    }
  }

  bool _same(HostConnection? value) =>
      value != null &&
      _selected != null &&
      identical(value.client, _selected!.client) &&
      value.kind == _selected!.kind &&
      value.hostId == _selected!.hostId;

  /// The draft bucket belongs to the connection that owns this page, so a
  /// transient or stale host selection can never show another host's drafts.
  String? get _hostKey {
    final selected = _selected;
    if (selected == null) return null;
    return pawWorkbenchHostKey(selected.kind.name, selected.hostId ?? '');
  }

  void _adopt(HostConnection? live) {
    final supported = live != null && live.client.carrier is DshHttpCarrier ? live : null;
    if (supported == null ? _selected == null : _same(supported)) return;
    unawaited(_credentialEvents?.cancel());
    _credentialEvents = null;
    setState(() {
      _selected = supported;
      _credentialEpoch = ref.read(readListCredentialEpochProvider);
      _generation += 1;
    });
    final host = _hostKey;
    final pending = _routeWithoutHost;
    if (host != null && pending != null) {
      _routesByHost[host] = pending;
      _routeWithoutHost = null;
    }
    _credentialEvents = supported?.client.hostEvents.listen((event) {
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

  bool _authorized() =>
      mounted &&
      _same(ref.read(readListLiveConnectionProvider)) &&
      _credentialEpoch == ref.read(readListCredentialEpochProvider);

  bool _connectionLost(HostConnection? live) {
    final selected = _selected;
    if (selected == null || live != null) return false;
    final host = ref.read(activeHostProvider);
    if (host.kind != selected.kind || (!host.isLocal && host.id != selected.hostId)) return false;
    final active = ref.read(activeConnectionProvider).value;
    return active != null &&
        identical(active.client, selected.client) &&
        active.kind == selected.kind &&
        active.hostId == selected.hostId;
  }

  void _openSite() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const PawAppPage(workbench: true)),
    );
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
            TextButton(onPressed: _openSite, child: Text(l10n.worldWorkbenchOriginalSite)),
            TextButton(onPressed: widget.onExit, child: Text(l10n.worldHome)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.listen(readListLiveConnectionProvider, (previous, next) {
      if (next == null) return;
      if (previous == null && _same(next)) {
        // An interrupted load may have stopped before it could display the
        // document. Re-establish its scope on the recovered connection.
        _reload();
        return;
      }
      _adopt(next);
    });
    ref.listen(readListCredentialEpochProvider, (_, next) {
      if (_selected == null || _credentialEpoch == next) return;
      _credentialEpoch = next;
      _reload();
    });

    final live = ref.watch(readListLiveConnectionProvider);
    final carrier = _selected?.client.carrier;
    final lost = _connectionLost(live);
    if (carrier is! DshHttpCarrier || (live == null ? !lost : !_same(live))) {
      return _hostUnavailable(context);
    }

    // The carrier above comes from `_selected`, so its host key exists.
    final hostKey = _hostKey!;
    final storage = ref.watch(pawWorkbenchStorageProvider(hostKey));

    Widget workbench(Map<String, Map<String, String>> value) => PawNativeReadPage(
      key: ValueKey('paw-host-$hostKey-$_generation'),
      connection: carrier.connection,
      onExit: widget.onExit,
      onOriginalSite: _openSite,
      isAuthorized: _authorized,
      storage: value,
      onStorageChanged: (kind, op, key, value) =>
          ref.read(pawWorkbenchStoreProvider).apply(hostKey, kind, op, key, value),
      onDiscuss: widget.onDiscuss,
      routeRequested: widget.routeRequested,
      initialRoute: _routesByHost[hostKey],
      onRouteChanged: (hash) => _routesByHost[hostKey] = hash,
      active: widget.active,
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        storage.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => workbench(const {'local': {}, 'session': {}}),
          data: workbench,
        ),
        if (lost)
          Positioned.fill(
            child: AbsorbPointer(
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
    );
  }
}
