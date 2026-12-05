import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../runtime/runtime_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/status_dot.dart';
import '../engine/engine_status.dart';
import '../theme/app_icons.dart';

/// Dot + words for a host's state. Colour is never the only signal.
class HostStatusView {
  const HostStatusView(this.tone, this.label);

  final StatusTone tone;
  final String label;

  static HostStatusView ofLink(HostLinkStatus status, {RelayPath? lastPath}) => switch (status.phase) {
    HostLinkPhase.idle => HostStatusView(StatusTone.idle, appL10n.commonNotConnected),
    HostLinkPhase.connecting => HostStatusView(
      StatusTone.busy,
      status.step == null ? appL10n.remoteConnecting : '${status.step!.label}…',
    ),
    HostLinkPhase.connected => HostStatusView(StatusTone.ok, _connectedLabel(status, lastPath)),
    HostLinkPhase.reconnecting => HostStatusView(StatusTone.warn, appL10n.remoteReconnecting),
    HostLinkPhase.failed => HostStatusView(StatusTone.error, appL10n.commonConnectionFailed),
  };

  /// The live tunnel path when connected, else the one recorded last time
  /// (host_status's row survives a restart without a live measurement).
  static HostStatusView ofRelayHost(RelayHost host, {RelayPath? lastPath}) {
    if (host.online) {
      return lastPath == null
          ? HostStatusView(StatusTone.ok, appL10n.remoteOnline)
          : HostStatusView(StatusTone.ok, appL10n.remoteOnlinePath(lastPath.label));
    }
    return lastPath == null
        ? HostStatusView(StatusTone.idle, appL10n.remoteOffline)
        : HostStatusView(StatusTone.idle, appL10n.remoteOfflinePath(lastPath.label));
  }

  static String _connectedLabel(HostLinkStatus status, RelayPath? lastPath) {
    final path = status.path ?? status.network?.path ?? lastPath;
    return path == null ? appL10n.remoteConnected : appL10n.remoteConnectedPath(path.label);
  }
}

/// Live status of [host]: the engine for 本机, the link for remote hosts.
/// [lastPath] is the relay path recorded for the host; live measurements win.
HostStatusView watchHostStatus(WidgetRef ref, HostRef host, {RelayPath? lastPath}) {
  if (host.isLocal) {
    final view = EngineStatusView.of(ref.watch(localRuntimeProvider));
    return HostStatusView(view.tone, view.label);
  }
  if (host.kind == HostKind.ssh) {
    final loaded = ref.watch(hostsProvider.select((s) => s.loaded));
    if (loaded && ref.watch(hostsProvider.select((s) => s.sshById(host.id) == null))) {
      // Deleted here or only partly restored: say so instead of "未连接".
      return HostStatusView(StatusTone.error, appL10n.remoteErrHostNotFound);
    }
  }
  final status = ref.watch(hostLinkStatusProvider(host)).value ?? HostLinkStatus.idle;
  return HostStatusView.ofLink(status, lastPath: lastPath);
}

IconData hostKindIcon(HostKind kind) => switch (kind) {
  HostKind.local => AppIcons.thisPhone,
  HostKind.ssh => AppIcons.sshHost,
  HostKind.relay => AppIcons.computer,
};

/// Identity tint per kind (one of the 8 fixed pairs), so rows read as a set.
int hostKindTint(HostKind kind) => switch (kind) {
  HostKind.local => 0,
  HostKind.ssh => 6,
  HostKind.relay => 1,
};
