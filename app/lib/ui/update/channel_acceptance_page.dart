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
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../diagnostics/diagnostics_channel.dart';
import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/read_list_identity.dart';
import '../settings/release_owner_key_dialog.dart';
import '../../update/acceptance_receipt.dart';
import '../../update/release_desk.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'release_upgrade_page.dart' show releaseDeskWireProvider;

final acceptanceCheckStoreProvider = Provider<AcceptanceCheckStore>((ref) => AcceptanceCheckStore());

/// New process after an install starts with no channel observations. Never
/// sign the manual display cache in SharedPreferences as fresh evidence.
final _processChecks = Provider((ref) => <String, Map<String, AcceptanceCheck>>{});

Future<int> _fetchHistoryCount(HostConnection connection) async {
  final result = await connection.client.rpc.call('session/list', {
    '_request': <String, Object?>{},
  }, const Duration(seconds: 10));
  if (result is! Map || result['items'] is! List) return 0;
  return (result['items'] as List)
      .whereType<Map>()
      .where((item) => item['sessionId'] is String && (item['sessionId'] as String).isNotEmpty)
      .length;
}

final acceptanceHistoryProbeProvider = Provider((ref) => _fetchHistoryCount);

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
  Map<String, Object?>? _pendingReceipt;
  bool _received = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final l10n = appL10n;
    try {
      final connection = ref.read(releaseDeskWireProvider);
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
      final checks = identity == null || !approvedOnly
          ? <String, AcceptanceCheck>{}
          : Map<String, AcceptanceCheck>.of(ref.read(_processChecks)[identity.ticket] ?? {});
      if (!mounted) return;
      setState(() {
        if (_identity?.ticket != identity?.ticket) {
          _pendingReceipt = null;
          _received = false;
          _exportedPath = null;
        }
        _identity = identity;
        _approvedOnly = approvedOnly;
        _checks = checks;
        _loading = false;
        _loadError = error;
      });
      if (approvedOnly && await _runningVersion() == identity?.version && mounted) {
        await _detect();
      }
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
  /// empty/unavailable session list, records nothing. A direct read
  /// future is what keeps a loading state from becoming a PASS.
  bool _sameConnection(HostRef host, HostConnection connection) {
    final live = ref.read(readListLiveConnectionProvider);
    return host == ref.read(activeHostProvider) &&
        live != null &&
        identical(live.client, connection.client) &&
        host.kind == live.kind &&
        (host.isLocal || host.id == live.hostId);
  }

  Future<String?> _runningVersion() async {
    final app = (await ref.read(diagnosticsChannelProvider).info()).app;
    final name = app['versionName'], code = app['versionCode'];
    if (name is! String || code is! int || code <= 0) return null;
    return '$name+$code';
  }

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
      int sessionCount;
      try {
        sessionCount = await ref.read(acceptanceHistoryProbeProvider)(connection);
      } catch (_) {
        sessionCount = 0;
      }
      if (!mounted) return;
      if (sessionCount == 0 || !_sameConnection(host, connection)) {
        setState(() => _reason = l10n.releaseAcceptanceNoHistory);
        return;
      }
      if (_approvedOnly && await _runningVersion() != identity.version) {
        if (mounted) setState(() => _reason = l10n.releaseAcceptanceExportFailed);
        return;
      }
      if (!mounted || !_sameConnection(host, connection)) return;
      final observedAt = (widget.clock ?? DateTime.now)();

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
      if (!mounted || !_sameConnection(host, connection)) return;
      if (_approvedOnly) {
        final bucket = ref.read(_processChecks).putIfAbsent(identity.ticket, () => {});
        bucket.removeWhere(
          (_, check) => observedAt.difference(DateTime.parse(check.observedAt)) > const Duration(minutes: 2),
        );
        bucket[channel.kind] = channel;
        bucket['history'] = history;
      }
      if (!mounted) return;
      setState(() {
        _checks = {..._checks, channel.kind: channel, 'history': history};
        _pendingReceipt = null;
        _received = false;
        _reason = l10n.releaseAcceptanceRecorded(hostLabel(host.kind, host.name));
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _reason = l10n.releaseAcceptanceRecordFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && _approvedOnly && _hasChecks) await _export();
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
      if (_pendingReceipt == null) _exportedPath = null;
    });
    try {
      final wire = ref.read(releaseDeskWireProvider);
      if (!_approvedOnly || wire == null) throw const AcceptanceReceiptError('approved offer required');
      final offer = (await ReleaseDeskTransport(wire).read()).offer;
      if (!mounted) return;
      final running = await _runningVersion();
      if (!mounted) return;
      if (offer?.state != 'approved' ||
          offer?.ticket != identity.ticket ||
          offer?.manifestSha256 != identity.manifestSha256 ||
          offer?.ownerDeviceId != identity.ownerDeviceId ||
          offer?.releaseId != identity.releaseId ||
          offer?.version != identity.version ||
          running != identity.version) {
        throw const AcceptanceReceiptError('active release or running build changed');
      }
      if (_pendingReceipt == null) {
        final receipt = AcceptanceReceipt.build(
          ticket: identity.ticket,
          releaseId: identity.releaseId,
          version: identity.version,
          ownerDeviceId: identity.ownerDeviceId,
          manifestSha256: identity.manifestSha256,
          observedAt: canonicalTimestamp((widget.clock ?? DateTime.now)()),
          checks: Map.of(ref.read(_processChecks)[identity.ticket] ?? {}),
        );
        final directory = await (widget.documentsDirectory ?? getApplicationDocumentsDirectory)();
        if (!mounted) return;
        final file = await receipt.writeSignedToDirectory(directory, running!, ref.read(ownerApprovalKeyProvider));
        if (!mounted) return;
        final signed = jsonDecode(await file.readAsString()) as Map<String, Object?>;
        if (!mounted) return;
        setState(() {
          _exportedPath = file.path;
          _pendingReceipt = signed;
        });
      }
      if (!mounted || !identical(ref.read(releaseDeskWireProvider), wire))
        throw const ReleaseDeskException('PAW_RELEASE_HOST_CHANGED');
      await ReleaseDeskTransport(wire).submitDeviceReceipt(identity.ticket, _pendingReceipt!);
      if (!mounted) return;
      if (!identical(ref.read(releaseDeskWireProvider), wire) || _identity?.ticket != identity.ticket) {
        throw const ReleaseDeskException('PAW_RELEASE_HOST_CHANGED');
      }
      setState(() {
        _received = true;
        _reason = l10n.chatCommandFeedbackSubmitted;
      });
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
              onPressed: _approvedOnly && _hasChecks && !_busy && !_received ? _export : null,
              child: Text(_received ? l10n.chatCommandFeedbackSubmitted : (_pendingReceipt == null ? l10n.commonSend : l10n.commonRetry)),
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
