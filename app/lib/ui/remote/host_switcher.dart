import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../runtime/local_footprint.dart';
import '../../runtime/runtime_state.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../common/status_chip.dart';
import '../companion/companion_page.dart';
import '../onboarding/local_install.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'host_key_dialog.dart';
import 'host_status.dart';
import 'remote_screen.dart';

/// Drawer-header chip: `● 本机 · 运行中 ⌄` / `● 电脑 · 已连接 ⌄`. Opens the
/// host sheet.
class HostChip extends ConsumerWidget {
  const HostChip({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final host = ref.watch(activeHostProvider);
    final name = ref.watch(hostNameProvider(host)) ?? (host.isLocal ? l10n.commonThisPhone : l10n.commonRemoteHost);
    final view = watchHostStatus(ref, host);
    return Semantics(
      button: true,
      onTap: onTap,
      label: l10n.remoteHostSwitcherSemantics(name, view.label),
      child: ExcludeSemantics(
        child: GlassSurface(
          tier: GlassTier.pill,
          stadium: true,
          onTap: onTap,
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedStatusDot(tone: view.tone, size: 7),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  '$name · ${view.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: scheme.onSurfaceVariant)),
                ),
              ),
              const SizedBox(width: 2),
              Icon(AppIcons.dropdown, size: 16, color: DshColors.of(context).textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// "切换主机": 本机, saved SSH hosts and the DSH Remote account's hosts, each
/// with its state; picking one makes it active. [onManage] opens the remote
/// page.
Future<void> showHostSheet(BuildContext context, {required VoidCallback onManage}) {
  return showAppSheet<void>(context, isScrollControlled: true, builder: (sheet) => HostSheet(onManage: onManage));
}

class HostSheet extends ConsumerWidget {
  const HostSheet({super.key, required this.onManage});

  final VoidCallback onManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final active = ref.watch(activeHostProvider);
    final ssh = ref.watch(hostsProvider.select((s) => s.ssh));
    final relayAsync = ref.watch(relayAccountProvider);
    final account = relayAsync.value;
    final relayHosts = account?.signedIn == true ? account!.hosts : const <RelayHost>[];
    final networkHint = relayAsync.isLoading && account == null
        ? l10n.remoteLoading
        : relayAsync.hasError
        ? l10n.remoteAccountReadFailed
        : account?.available == false
        ? l10n.remoteUnavailable
        : account?.hostsFailed == true
        ? l10n.remoteErrHostsRetry
        : account?.signedIn == true
        ? l10n.remoteNoHosts
        : l10n.remoteRelaySignInTitle;

    void manageHosts() {
      Navigator.of(context).pop();
      onManage();
    }

    Future<void> pick(HostRef host) async {
      if (host == active) {
        Navigator.of(context).pop();
        return;
      }
      final navigator = Navigator.of(context);
      final ok = await activateHost(context, ref, host);
      if (ok && navigator.mounted) navigator.pop();
    }

    // 本机 is always a row: without its runtime it says why and offers the
    // one action that can fix it (install it, or use a remote host on a build
    // that has no runtime at all).
    final localRuntime = ref.watch(localRuntimeProvider);
    final localAvailable = localRuntime.available;
    final localMissing = localRuntime.status.runtimeMissing;
    final localCopy = localAvailable && !localMissing ? null : localMissingCopy(l10n, available: localAvailable);
    final hostsLoaded = ref.watch(hostsProvider.select((s) => s.loaded));
    final activeHostGone = hostsLoaded && active.kind == HostKind.ssh && ssh.every((h) => h.id != active.id);
    void installLocal() {
      final navigator = Navigator.of(context);
      navigator.pop();
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => localAvailable ? const LocalInstallPage(useWhenDone: true) : const RemoteScreen(),
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(l10n.remoteSwitchHost),
              SheetGroup(
                margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
                children: [
                  _HostRow(
                    host: HostRef.local,
                    title: l10n.commonThisPhone,
                    subtitle: localCopy?.title ?? l10n.remoteThisPhoneDsh,
                    actionLabel: localCopy?.action,
                    active: active.isLocal,
                    onTap: localCopy == null ? () => pick(HostRef.local) : installLocal,
                  ),
                  // The active host was deleted here or only partly restored:
                  // name it, say why, and point at the host list (本机 is
                  // right above; local history is never shown under it).
                  if (activeHostGone)
                    _HostRow(
                      host: active,
                      title: ref.watch(hostNameProvider(active)) ?? l10n.commonRemoteHost,
                      subtitle: l10n.remoteErrHostNotFound,
                      actionLabel: l10n.remoteManageHosts,
                      active: true,
                      onTap: manageHosts,
                    ),
                  for (final h in ssh)
                    _HostRow(
                      host: HostRef.ssh(h.id),
                      title: h.name,
                      subtitle: 'SSH · ${h.address}',
                      active: active == HostRef.ssh(h.id),
                      onTap: () => pick(HostRef.ssh(h.id)),
                    ),
                  // A channel of its own even before the first SSH host
                  // exists, so 本机 / SSH / network are each findable on
                  // first run instead of one merged "connect something" row.
                  if (ssh.isEmpty)
                    SettingsTile(
                      key: const ValueKey('ssh-connection-entry'),
                      icon: hostKindIcon(HostKind.ssh),
                      tinted: false,
                      title: l10n.remoteAddSshHost,
                      subtitle: l10n.remoteSshRequirements,
                      onTap: manageHosts,
                    ),
                  // Network access remains reachable even before a directory
                  // exists: loading, signed out and failures are states, not
                  // reasons to remove a connection method.
                  if (relayHosts.isEmpty)
                    SettingsTile(
                      key: const ValueKey('network-connection-entry'),
                      icon: hostKindIcon(HostKind.relay),
                      tinted: false,
                      title: l10n.remoteNetworkConnection,
                      subtitle: networkHint,
                      onTap: manageHosts,
                    ),
                  for (final h in relayHosts)
                    _HostRow(
                      host: HostRef.relay(h.id, name: h.name),
                      title: h.name,
                      subtitle: h.platform == null
                          ? l10n.remoteRemoteLabel
                          : l10n.remoteRemotePlatform(RelayHost.platformLabel(h.platform!)),
                      active: active == HostRef.relay(h.id),
                      relay: h,
                      onTap: () => pick(HostRef.relay(h.id, name: h.name)),
                    ),
                ],
              ),
              if (relayHosts.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 8, 0, SheetTitleBar.inset + 8, 12),
                  child: Text(
                    l10n.remoteRelaySwitchWarning,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                  ),
                ),
              SheetGroup(
                margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
                children: [
                  SettingsTile(
                    icon: AppIcons.pet,
                    tinted: false,
                    title: l10n.companionTitle,
                    subtitle: l10n.companionEntrySubtitle,
                    onTap: () {
                      final navigator = Navigator.of(context);
                      navigator.pop();
                      unawaited(
                        navigator.push(MaterialPageRoute<void>(builder: (_) => const CompanionPage(sections: true))),
                      );
                    },
                  ),
                  // Nothing saved to manage yet: the SSH and network rows
                  // above are the two ways in.
                  if (ssh.isNotEmpty || relayHosts.isNotEmpty)
                    SettingsTile(
                      icon: AppIcons.configure,
                      tinted: false,
                      title: l10n.remoteManageHosts,
                      onTap: manageHosts,
                    ),
                ],
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _HostRow extends ConsumerWidget {
  const _HostRow({
    required this.host,
    required this.title,
    required this.subtitle,
    required this.active,
    required this.onTap,
    this.actionLabel,
    this.relay,
  });

  final HostRef host;
  final String title;
  final String subtitle;
  final bool active;
  final VoidCallback onTap;

  /// A visible action (install 本机, manage the removed host) instead of a
  /// live status dot; the row's subtitle carries the reason.
  final String? actionLabel;
  final RelayHost? relay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    // Last tunnel path recorded for this relay host (survives restarts).
    final lastPath = host.kind == HostKind.relay ? ref.watch(relayPathProvider.select((p) => p[host.id])) : null;
    // Live state for 本机 and the active remote host; presence for relay
    // hosts; nothing for idle SSH hosts (connecting just to show a dot
    // would cost a login).
    final HostStatusView? view = actionLabel != null
        ? null
        : host.isLocal || active
        ? watchHostStatus(ref, host, lastPath: lastPath)
        : relay != null
        ? HostStatusView.ofRelayHost(relay!, lastPath: lastPath)
        : null;
    return Semantics(
      key: ValueKey('host-row-${host.kind.name}-${host.id}'),
      selected: active,
      inMutuallyExclusiveGroup: true,
      child: SettingsTile(
        icon: hostKindIcon(host.kind),
        tinted: false,
        title: title,
        subtitle: subtitle,
        onTap: onTap,
        value: actionLabel != null
            ? Text(actionLabel!)
            : view == null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedStatusDot(tone: view.tone, size: 7),
                  const SizedBox(width: 6),
                  Text(view.label),
                ],
              ),
        trailing: active ? Icon(AppIcons.selected, size: 20, color: scheme.primary) : const SizedBox(width: 20),
      ),
    );
  }
}
