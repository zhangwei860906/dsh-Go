// The one place a unified upgrade is offered. It reads the release desk's
// notice through the authenticated DSH connection, shows exactly what will
// change, and turns the user's single tap into the owner-signed approval.
// It performs no install: the controlled executor does that after the desk
// records the approval.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' hide SettingsSection;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/read_list_identity.dart';
import '../../update/release_desk.dart';
import 'channel_acceptance_page.dart';
import '../settings/release_owner_key_dialog.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';

/// The active host's authenticated HTTP connection, or null when the phone is
/// not connected to a Studio that can answer for the desk.
final releaseDeskConnectionProvider = Provider<DshConnection?>((ref) {
  final live = ref.watch(readListLiveConnectionProvider);
  final carrier = live?.client.carrier;
  return carrier is DshHttpCarrier ? carrier.connection : null;
});

class ReleaseUpgradePage extends ConsumerStatefulWidget {
  const ReleaseUpgradePage({super.key});

  @override
  ConsumerState<ReleaseUpgradePage> createState() => _ReleaseUpgradePageState();
}

class _ReleaseUpgradePageState extends ConsumerState<ReleaseUpgradePage> {
  late Future<ReleaseDeskState> _state;
  bool _busy = false;
  String? _failure;

  @override
  void initState() {
    super.initState();
    _state = _load();
  }

  Future<ReleaseDeskState> _load() {
    final connection = ref.read(releaseDeskConnectionProvider);
    if (connection == null) {
      return Future.error(const ReleaseDeskException('PAW_RELEASE_HOST_REQUIRED'));
    }
    return ReleaseDeskTransport(connection).read();
  }

  void _refresh() {
    if (_busy) return;
    setState(() {
      _failure = null;
      _state = _load();
    });
  }

  Future<void> _approve(ReleaseNotice notice) async {
    final connection = ref.read(releaseDeskConnectionProvider);
    if (connection == null || _busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await ReleaseDeskTransport(connection).approve(notice, key: ref.read(ownerApprovalKeyProvider));
      final installUrl = installUrlFromNotes(notice.notes);
      if (installUrl != null) {
        // The signed notice is the authority for this exact page. iOS Safari
        // then asks for the system install confirmation; no Mac executor.
        await launchUrl(Uri.parse(installUrl), mode: LaunchMode.externalApplication);
      }
      if (!mounted) return;
      setState(() {
        _state = _load();
      });
    } on ReleaseDeskException catch (error) {
      if (mounted) setState(() => _failure = error.code);
    } finally {
      if (mounted) setState(() => _busy = false);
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
      return _Message(
        text: identity.isEmpty ? l10n.releaseUpgradeApproved : '${l10n.releaseUpgradeApproved} · $identity',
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
