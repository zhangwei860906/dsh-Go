// Manual per-channel acceptance: the owner records what is real on this phone
// (the active channel was live and its session list loaded) and exports the
// `paw.mobile.release.device-receipt.v1` document for the Mac executor.
//
// It proves connection + history evidence only. It does not prove that anyone
// typed a request, and it never turns a loading or cached state into a PASS.
//
// A receipt carries only the channels this release touched. Every candidate
// still needs the install-time channel smoke when its change reaches the
// channel layer; a release that does not touch it exports nothing at all.
// The receipt is needed after the install as well: the desk then returns only
// an `approved` offer (notice: null), whose five identity fields are enough to
// bind the same receipt. The full notice is used when it is still offered.

import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../update/acceptance_receipt.dart';
import '../../update/release_desk.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'release_upgrade_page.dart' show releaseDeskConnectionProvider;

final acceptanceCheckStoreProvider = Provider<AcceptanceCheckStore>((ref) => AcceptanceCheckStore());

/// The five fields a receipt binds, from a ready notice or an approved offer.
class _ReceiptIdentity {
  const _ReceiptIdentity({
    required this.ticket,
    required this.releaseId,
    required this.version,
    required this.ownerDeviceId,
    required this.manifestSha256,
  });

  final String ticket;
  final String releaseId;
  final String version;
  final String ownerDeviceId;
  final String manifestSha256;

  static _ReceiptIdentity fromNotice(ReleaseNotice notice) => _ReceiptIdentity(
    ticket: notice.ticket,
    releaseId: notice.releaseId,
    version: notice.version,
    ownerDeviceId: notice.ownerDeviceId,
    manifestSha256: notice.manifestSha256,
  );

  /// Null unless the offer is `approved` and carries all five fields.
  static _ReceiptIdentity? fromOffer(ReleaseOffer offer) {
    final releaseId = offer.releaseId;
    final version = offer.version;
    final ownerDeviceId = offer.ownerDeviceId;
    final manifestSha256 = offer.manifestSha256;
    if (offer.state != 'approved' ||
        releaseId == null ||
        version == null ||
        ownerDeviceId == null ||
        manifestSha256 == null) {
      return null;
    }
    return _ReceiptIdentity(
      ticket: offer.ticket,
      releaseId: releaseId,
      version: version,
      ownerDeviceId: ownerDeviceId,
      manifestSha256: manifestSha256,
    );
  }
}

class ChannelAcceptancePage extends ConsumerStatefulWidget {
  const ChannelAcceptancePage({super.key, this.documentsDirectory, this.clock});

  /// Where `device-receipt-<ticket>.json` goes; defaults to the app documents
  /// directory. Tests pass a temporary directory.
  final Future<Directory> Function()? documentsDirectory;

  /// Test seam for the receipt's `observed_at`.
  final DateTime Function()? clock;

  @override
  ConsumerState<ChannelAcceptancePage> createState() => _ChannelAcceptancePageState();
}

class _ChannelAcceptancePageState extends ConsumerState<ChannelAcceptancePage> {
  _ReceiptIdentity? _identity;
  Map<String, AcceptanceCheck> _checks = const {};
  bool _approvedOnly = false;
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  String? _reason;
  String? _exportedPath;
  String? _exportError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final l10n = appL10n;
    try {
      final connection = ref.read(releaseDeskConnectionProvider);
      if (connection == null) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _loadError = l10n.releaseUpgradeNeedHost;
        });
        return;
      }
      final desk = await ReleaseDeskTransport(connection).read();
      if (!mounted) return;
      final notice = desk.notice;
      final offer = desk.offer;
      _ReceiptIdentity? identity;
      var approvedOnly = false;
      String? error;
      if (notice != null) {
        identity = _ReceiptIdentity.fromNotice(notice);
      } else if (offer?.state == 'approved') {
        approvedOnly = true;
        identity = _ReceiptIdentity.fromOffer(offer!);
        if (identity == null) error = l10n.releaseAcceptanceIdentityIncomplete;
      }
      final checks = identity == null
          ? const <String, AcceptanceCheck>{}
          : await ref.read(acceptanceCheckStoreProvider).read(identity.ticket);
      if (!mounted) return;
      setState(() {
        _identity = identity;
        _approvedOnly = approvedOnly;
        _checks = checks;
        _loading = false;
        _loadError = error;
      });
    } on ReleaseDeskException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = error.code == 'PAW_RELEASE_HOST_REQUIRED'
            ? l10n.releaseUpgradeNeedHost
            : '${l10n.releaseAcceptanceLoadFailed} · ${error.code}';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '${l10n.releaseAcceptanceLoadFailed} · ${error.runtimeType}';
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _loadError = null;
      _reason = null;
      _exportError = null;
      _exportedPath = null;
    });
    unawaited(_load());
  }

  /// Resolves the active channel exactly once. A null/failed connection, or an
  /// empty/unavailable session list, records nothing. Awaiting the provider
  /// future is what keeps a loading state from becoming a PASS.
  Future<void> _detect() async {
    final identity = _identity;
    if (identity == null || _busy) return;
    final l10n = context.l10n;
    final host = ref.read(activeHostProvider);
    setState(() {
      _busy = true;
      _reason = null;
      _exportError = null;
    });
    try {
      HostConnection? connection;
      try {
        connection = await (host.isLocal
            ? ref.read(localConnectionProvider.future)
            : ref.read(remoteConnectionProvider(host).future));
      } catch (_) {
        connection = null;
      }
      if (!mounted) return;
      if (connection == null) {
        setState(() => _reason = l10n.releaseAcceptanceNoConnection);
        return;
      }
      List<SessionSummary>? sessions;
      try {
        sessions = await ref.read(sessionsProvider.future);
      } catch (_) {
        sessions = null;
      }
      if (!mounted) return;
      if (sessions == null || sessions.isEmpty) {
        setState(() => _reason = l10n.releaseAcceptanceNoHistory);
        return;
      }
      final observedAt = (widget.clock ?? DateTime.now)();
      final sessionCount = sessions.length;
      final path = host.kind == HostKind.relay ? ref.read(relayPathProvider)[host.id]?.name : null;
      final channel = AcceptanceCheck.capture(
        ticket: identity.ticket,
        kind: host.kind.name,
        hostKind: host.kind.name,
        hostId: host.id,
        observedAt: observedAt,
        path: path,
      );
      final history = AcceptanceCheck.capture(
        ticket: identity.ticket,
        kind: 'history',
        hostKind: host.kind.name,
        hostId: host.id,
        observedAt: observedAt,
        sessionCount: sessionCount,
      );
      final store = ref.read(acceptanceCheckStoreProvider);
      await store.record(identity.ticket, channel);
      await store.record(identity.ticket, history);
      if (!mounted) return;
      setState(() {
        _checks = {..._checks, channel.kind: channel, 'history': history};
        _reason = l10n.releaseAcceptanceRecorded(hostLabel(host.kind, host.name));
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _reason = l10n.releaseAcceptanceRecordFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// One recorded channel is enough to export; the release gate decides how
  /// many the change actually needs, and an unrelated release needs none.
  bool get _hasChecks => _checks.isNotEmpty;

  Future<void> _export() async {
    final identity = _identity;
    if (identity == null || !_hasChecks || _busy) return;
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _exportError = null;
      _exportedPath = null;
    });
    try {
      final receipt = AcceptanceReceipt.build(
        ticket: identity.ticket,
        releaseId: identity.releaseId,
        version: identity.version,
        ownerDeviceId: identity.ownerDeviceId,
        manifestSha256: identity.manifestSha256,
        observedAt: canonicalTimestamp((widget.clock ?? DateTime.now)()),
        checks: _checks,
      );
      final directory = await (widget.documentsDirectory ?? getApplicationDocumentsDirectory)();
      final file = await receipt.writeToDirectory(directory);
      if (!mounted) return;
      setState(() => _exportedPath = file.path);
    } catch (_) {
      if (!mounted) return;
      setState(() => _exportError = l10n.releaseAcceptanceExportFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppPage.list(
      title: l10n.releaseAcceptanceTitle,
      children: [
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_loadError case final error?)
          _Message(text: error, onRefresh: _retry, label: l10n.releaseUpgradeRefresh)
        else if (_identity == null)
          _Message(text: l10n.releaseAcceptanceNoNotice, onRefresh: _retry, label: l10n.releaseUpgradeRefresh)
        else
          ..._content(l10n, _identity!),
      ],
    );
  }

  List<Widget> _content(L10n l10n, _ReceiptIdentity identity) {
    final theme = Theme.of(context);
    final muted = DshColors.of(context).textTertiary;
    return [
      if (_approvedOnly)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
          child: Text(
            l10n.releaseUpgradeApproved,
            key: const ValueKey('acceptance-approved'),
            style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${l10n.releaseAcceptanceTicket} · ${identity.ticket}',
              key: const ValueKey('acceptance-ticket'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 4),
            Text(
              '${l10n.releaseAcceptanceRelease} · ${identity.releaseId} · ${identity.version}',
              key: const ValueKey('acceptance-release'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 4),
            Text(
              '${l10n.releaseAcceptanceDevice} · ${identity.ownerDeviceId}',
              key: const ValueKey('acceptance-device'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 4),
            Text(
              '${l10n.releaseAcceptanceManifest} · ${identity.manifestSha256}',
              key: const ValueKey('acceptance-manifest'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ),
      ),
      SettingsSection(
        children: [
          for (final kind in acceptanceCheckKinds)
            SettingsTile(
              key: ValueKey('acceptance-$kind'),
              title: switch (kind) {
                'local' => l10n.releaseAcceptanceLocal,
                'ssh' => l10n.releaseAcceptanceSsh,
                'relay' => l10n.releaseAcceptanceRelay,
                _ => l10n.releaseAcceptanceHistory,
              },
              value: Text(
                _checks.containsKey(kind) ? l10n.releaseAcceptancePass : l10n.releaseAcceptancePending,
                style: _checks.containsKey(kind)
                    ? theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary)
                    : theme.textTheme.bodyMedium?.copyWith(color: muted),
              ),
            ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('acceptance-detect'),
              onPressed: _busy ? null : _detect,
              child: Text(l10n.releaseAcceptanceDetect),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('acceptance-export'),
              onPressed: _hasChecks && !_busy ? _export : null,
              child: Text(l10n.releaseAcceptanceExport),
            ),
            if (_reason case final reason?) ...[
              const SizedBox(height: 12),
              Text(
                reason,
                key: const ValueKey('acceptance-reason'),
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ],
            if (_exportedPath case final path?) ...[
              const SizedBox(height: 12),
              Text(
                l10n.releaseAcceptanceExported(path),
                key: const ValueKey('acceptance-exported'),
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_exportError case final error?) ...[
              const SizedBox(height: 12),
              Text(
                error,
                key: const ValueKey('acceptance-export-error'),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    ];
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: onRefresh, child: Text(label)),
        ],
      ),
    );
  }
}
