import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/read_list_epoch.dart';
import '../../state/read_list_identity.dart';
import 'paw_app_page.dart';
import 'paw_native_read_page.dart';

/// The existing third world, not a new world or an additional PAW page graph.
/// An explicit switch chooses the original authenticated host. The original
/// website is retained and never receives the native read channel.
class PawWorkbenchWorld extends ConsumerStatefulWidget {
  const PawWorkbenchWorld({super.key, required this.active, required this.onExit});
  final bool active;
  final VoidCallback onExit;

  @override
  ConsumerState<PawWorkbenchWorld> createState() => _PawWorkbenchWorldState();
}

class _PawWorkbenchWorldState extends ConsumerState<PawWorkbenchWorld> {
  bool _native = false;
  bool _revoked = false;
  HostConnection? _selected;
  int? _credentialEpoch;
  StreamSubscription<Object?>? _credentialEvents;

  bool _same(HostConnection? value) =>
      value != null &&
      _selected != null &&
      identical(value.client, _selected!.client) &&
      value.kind == _selected!.kind &&
      value.hostId == _selected!.hostId;

  void _openNative() {
    // This provider rejects stale or fallback connections. Never start a
    // separate DSH engine, invent a principal, or select another account.
    unawaited(_credentialEvents?.cancel());
    _credentialEvents = null;
    final live = ref.read(readListLiveConnectionProvider);
    final carrier = live?.client.carrier;
    setState(() {
      _native = true;
      _revoked = false;
      _selected = carrier is DshHttpCarrier ? live : null;
      _credentialEpoch = ref.read(readListCredentialEpochProvider);
    });
    if (_selected case final selected?) {
      _credentialEvents = selected.client.hostEvents.listen((event) {
        if (event is CredentialUpdatedEvent ||
            event is UnknownHostEvent && event.event == 'credentials/record-updated') {
          _revoke();
        }
      });
    }
  }

  void _showSite() {
    unawaited(_credentialEvents?.cancel());
    _credentialEvents = null;
    setState(() {
      _native = false;
      _revoked = true;
      _selected = null;
    });
  }

  bool _authorized() =>
      mounted &&
      _native &&
      !_revoked &&
      _same(ref.read(readListLiveConnectionProvider)) &&
      _credentialEpoch == ref.read(readListCredentialEpochProvider);

  @override
  void dispose() {
    unawaited(_credentialEvents?.cancel());
    super.dispose();
  }

  void _revoke() {
    if (mounted && _native && !_revoked) setState(() => _revoked = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget native = const SizedBox.shrink();
    if (_native) {
      ref.listen(readListLiveConnectionProvider, (_, next) {
        if (!_same(next)) _revoke();
      });
      ref.listen(readListCredentialEpochProvider, (_, next) {
        if (next != _credentialEpoch) _revoke();
      });
      final live = ref.watch(readListLiveConnectionProvider);
      final epoch = ref.watch(readListCredentialEpochProvider);
      final carrier = _selected?.client.carrier;
      if (!_revoked && _same(live) && epoch == _credentialEpoch && carrier is DshHttpCarrier) {
        native = PawNativeReadPage(
          key: ObjectKey(_selected!.client),
          connection: carrier.connection,
          onExit: _showSite,
          isAuthorized: _authorized,
          active: widget.active,
        );
      } else {
        native = Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.worldWorkbenchHostUnavailable, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(onPressed: _openNative, child: Text(l10n.commonRetry)),
              ],
            ),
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
            onPressed: _native ? _showSite : _openNative,
            child: Text(_native ? l10n.worldWorkbenchOriginalSite : l10n.worldWorkbenchHostRead),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _native ? 1 : 0,
            sizing: StackFit.expand,
            children: [
              PawAppPage(workbench: true, active: widget.active && !_native, onExit: widget.onExit),
              native,
            ],
          ),
        ),
      ],
    );
  }
}
