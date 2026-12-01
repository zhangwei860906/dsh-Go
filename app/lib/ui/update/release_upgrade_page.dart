// The one place a unified upgrade is offered. It reads the release desk's
// notice through the authenticated DSH connection, shows exactly what will
// change, and turns the user's single tap into the owner-signed approval.
// An authorized iOS handoff presents the system installation confirmation.

import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart' hide SettingsSection;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/read_list_identity.dart';
import '../../update/paw_ios_release.dart' show pawIosInstallerUri;
import '../../update/release_desk.dart';
import 'channel_acceptance_page.dart';
import '../settings/release_owner_key_dialog.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';

/// The active host's authenticated HTTP connection, or null when the phone is
/// not connected to a Studio that can answer for the desk.
final releaseDeskWireProvider = Provider<ReleaseDeskWire?>((ref) {
  final live = ref.watch(readListLiveConnectionProvider);
  final carrier = live?.client.carrier;
  // Prefer the host's settings/ remote projection. Over SSH/relay it carries
  // the desk notice without requiring a compiled-in installation origin; the
  // HTTP branch remains only for a carrier that explicitly lacks that endpoint.
  if (live != null && carrier != null && carrier.allowsEndpoint('settings/pawReleaseNotice')) {
    return ReleaseDeskRemoteWire(live.client);
  }
  if (carrier is DshHttpCarrier) return ReleaseDeskHttpWire(carrier.connection);
  return null;
});

final releaseInstallOriginProvider = Provider<String>((_) => approvedInstallOrigin);

final releaseIosHandoffProvider = Provider<Future<bool> Function(ReleaseInstallationHandoff)>((_) {
  return (handoff) {
    if (!Platform.isIOS || handoff.isExpiredAt(DateTime.now())) return Future.value(false);
    return launchUrl(
      pawIosInstallerUri(handoff.manifest),
      mode: LaunchMode.externalApplication,
    ).catchError((Object _) => false);
  };
});

class ReleaseUpgradePage extends ConsumerStatefulWidget {
  const ReleaseUpgradePage({super.key});

  @override
  ConsumerState<ReleaseUpgradePage> createState() => _ReleaseUpgradePageState();
}

class _ReleaseUpgradePageState extends ConsumerState<ReleaseUpgradePage> {
  late Future<ReleaseDeskState> _state;
  ReleaseDeskWire? _loadedConnection;
  bool _busy = false;
  String? _failure;
  String? _handedOffTicket;
  String? _handoffFailure;

  @override
  void initState() {
    super.initState();
    _state = _load();
  }

  Future<ReleaseDeskState> _load() {
    final connection = _loadedConnection = ref.read(releaseDeskWireProvider);
    if (connection == null) {
      return Future.error(const ReleaseDeskException('PAW_RELEASE_HOST_REQUIRED'));
    }
    return ReleaseDeskTransport(connection).read();
  }

  void _refresh() {
    if (_busy) return;
    setState(() {
      _failure = null;
      _handoffFailure = null;
      _state = _load();
    });
  }

  Future<void> _approve(ReleaseNotice notice) async {
    final connection = ref.read(releaseDeskWireProvider);
    if (_busy) return;
    if (connection == null || !identical(connection, _loadedConnection)) {
      _refresh();
      return;
    }
    var sameConnection = true;
    final ownership = ref.listenManual(releaseDeskWireProvider, (_, next) {
      if (!identical(next, connection)) sameConnection = false;
    });
    bool ownsOffer() => mounted && sameConnection;

    setState(() {
      _busy = true;
      _failure = null;
      _handoffFailure = null;
    });
    try {
      final installOrigin = ref.read(releaseInstallOriginProvider);
      final record = await ReleaseDeskTransport(
        connection,
        installOrigin: installOrigin,
        allowBootstrapInstall: connection is ReleaseDeskRemoteWire && installOrigin.isEmpty,
      ).approve(notice, key: ref.read(ownerApprovalKeyProvider), canSubmit: ownsOffer);
      if (!ownsOffer()) return;
      if (record.installationHandoff case final handoff?) {
        if (await ref.read(releaseIosHandoffProvider)(handoff)) {
          if (ownsOffer()) _handedOffTicket = record.ticket;
        } else {
          if (ownsOffer()) _handoffFailure = 'PAW_RELEASE_HANDOFF_UNAVAILABLE';
        }
      } else {
        final installUrl = releaseInstallUrl(notice.notes);
        if (installUrl != null) {
          final opened = await launchUrl(Uri.parse(installUrl), mode: LaunchMode.externalApplication)
              .catchError((Object _) => false);
          if (opened && ownsOffer()) _handedOffTicket = record.ticket;
          if (!opened && ownsOffer()) _handoffFailure = 'PAW_RELEASE_INSTALL_PAGE_UNAVAILABLE';
        }
      }
      if (ownsOffer()) setState(() => _state = _load());
    } on ReleaseDeskException catch (error) {
      if (!ownsOffer()) return;
      setState(() {
        if (error.code.startsWith('PAW_RELEASE_HANDOFF_')) {
          _handoffFailure = error.code;
          _state = _load();
        } else {
          _failure = error.code;
        }
      });
    } on Object {
      if (ownsOffer()) setState(() => _failure = 'PAW_RELEASE_REQUEST_FAILED');
    } finally {
      ownership.close();
      if (mounted) {
        setState(() {
          _busy = false;
          if (!sameConnection) _state = _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppPage.list(
      title: l10n.releaseUpgradeTitle,
      children: [
        FutureBuilder<ReleaseDeskState>(
          future: _state,
          builder: (context, snapshot) =>
              Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _content(snapshot)),
        ),
        SettingsSection(
          children: [
            SettingsTile(
              key: const ValueKey('release-owner-key-entry'),
              title: l10n.releaseOwnerKeyTitle,
              subtitle: l10n.releaseOwnerKeySubtitle,
              onTap: () => unawaited(showReleaseOwnerKeyDialog(context)),
            ),
            SettingsTile(
              key: const ValueKey('release-acceptance-entry'),
              title: l10n.releaseAcceptanceEntry,
              onTap: () => unawaited(
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelAcceptancePage())),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _content(AsyncSnapshot<ReleaseDeskState> snapshot) {
    final l10n = context.l10n;
    if (snapshot.connectionState != ConnectionState.done) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (snapshot.hasError) {
      final error = snapshot.error;
      if (error is ReleaseDeskException && error.code == 'PAW_RELEASE_HOST_REQUIRED') {
        return _Message(text: l10n.releaseUpgradeNeedHost, onRefresh: _refresh, label: l10n.releaseUpgradeRefresh);
      }
      final code = error is ReleaseDeskException ? error.code : error.runtimeType.toString();
      return _Message(
        text: '${l10n.releaseUpgradeFailed} · $code',
        onRefresh: _refresh,
        label: l10n.releaseUpgradeRefresh,
      );
    }
    final state = snapshot.data;
    if (state?.notice case final notice?) {
      return _NoticeCard(
        notice: notice,
        busy: _busy,
        failure: _failure,
        approveLabel: l10n.releaseUpgradeApprove,
        failureLabel: l10n.releaseUpgradeFailed,
        onApprove: () => _approve(notice),
      );
    }
    if (state?.offer?.state == 'approved') {
      final offer = state!.offer!;
      final identity = [
        if (offer.releaseId != null) offer.releaseId,
        if (offer.version != null) offer.version,
      ].whereType<String>().join(' · ');
      final status = switch (_handoffFailure) {
        final code? => [l10n.releaseUpgradeHandoffFailed, code].join(' · '),
        null when _handedOffTicket == offer.ticket => l10n.releaseUpgradeHandedOff,
        null => l10n.releaseUpgradeApproved,
      };
      return _Message(
        text: [status, if (identity.isNotEmpty) identity].join(' · '),
        onRefresh: _refresh,
        label: l10n.releaseUpgradeRefresh,
      );
    }
    return _Message(text: l10n.releaseUpgradeNoOffer, onRefresh: _refresh, label: l10n.releaseUpgradeRefresh);
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.text, required this.onRefresh, required this.label});

  final String text;
  final VoidCallback onRefresh;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: theme.textTheme.bodyLarge),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: onRefresh, child: Text(label)),
      ],
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.notice,
    required this.busy,
    required this.failure,
    required this.approveLabel,
    required this.failureLabel,
    required this.onApprove,
  });

  final ReleaseNotice notice;
  final bool busy;
  final String? failure;
  final String approveLabel;
  final String failureLabel;
  final VoidCallback onApprove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = DshColors.of(context).textTertiary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${notice.releaseId} · ${notice.version}',
          key: const ValueKey('release-offer-version'),
          style: AppType.tabular(theme.textTheme.titleMedium!),
        ),
        const SizedBox(height: 4),
        Text(
          '${context.l10n.releaseUpgradeTicket}: ${notice.ticket}',
          key: const ValueKey('release-offer-ticket'),
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
        const SizedBox(height: 8),
        Text(notice.notes, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Text(notice.expectedInterruption, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
        const SizedBox(height: 4),
        Text(
          notice.operations.map((operation) => operation.operation).toSet().join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
        if (failure case final code?) ...[
          const SizedBox(height: 8),
          Text('$failureLabel · $code', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('release-offer-approve'),
          onPressed: busy ? null : onApprove,
          child: busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(approveLabel),
        ),
      ],
    );
  }
}
