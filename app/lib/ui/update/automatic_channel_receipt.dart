import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../diagnostics/diagnostics_channel.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/read_list_identity.dart';
import '../../update/acceptance_receipt.dart';
import '../../update/device_receipt_time.dart';
import '../../update/release_desk.dart';
import '../settings/release_owner_key_dialog.dart';
import 'release_desk_wire.dart';

/// New process after an install starts with no channel observations. Never
/// sign the manual display cache in SharedPreferences as fresh evidence.
final processChannelChecksProvider = Provider((ref) => <String, Map<String, AcceptanceCheck>>{});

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

Future<String?> runningReceiptVersion(DiagnosticsChannel diagnostics) async {
  final app = (await diagnostics.info()).app;
  final name = app['versionName'], code = app['versionCode'];
  if (name is! String || code is! int || code <= 0) return null;
  return '$name+$code';
}

(AcceptanceCheck, AcceptanceCheck) captureChannelHistory(
  String ticket,
  HostRef host,
  DateTime observedAt,
  int sessionCount,
  String? path,
) {
  final channel = AcceptanceCheck.capture(
    ticket: ticket,
    kind: host.kind.name,
    hostKind: host.kind.name,
    hostId: host.id,
    observedAt: observedAt,
    path: path,
  );
  final history = AcceptanceCheck.capture(
    ticket: ticket,
    kind: 'history',
    hostKind: host.kind.name,
    hostId: host.id,
    observedAt: observedAt,
    sessionCount: sessionCount,
  );
  return (channel, history);
}

void mergeFreshChecks(Map<String, AcceptanceCheck> bucket, AcceptanceCheck channel, AcceptanceCheck history) {
  final observedAt = DateTime.parse(channel.observedAt);
  bucket.removeWhere((_, check) {
    final age = observedAt.difference(DateTime.parse(check.observedAt));
    return age > const Duration(minutes: 2);
  });
  for (final check in [channel, history]) {
    final old = bucket[check.kind];
    if (old == null || !DateTime.parse(old.observedAt).isAfter(DateTime.parse(check.observedAt))) {
      bucket[check.kind] = check;
    }
  }
}

class _RecentApproval {
  ReleaseOffer? offer;
  DateTime? confirmed;
  void remember(ReleaseOffer value) {
    offer = value;
    confirmed = DateTime.now().toUtc();
  }

  ReleaseOffer? get fresh {
    if (confirmed == null) return null;
    final age = DateTime.now().toUtc().difference(confirmed!);
    return !age.isNegative && age < const Duration(minutes: 2) ? offer : null;
  }
}

final _recentApproval = Provider((_) => _RecentApproval());

/// Keep the original signed bytes and their device write time for matching
/// the executor's receipt digest. File diagnostics do not gate submission.
final receiptDocumentsDirectoryProvider = Provider((_) => getApplicationDocumentsDirectory);

Future<void> persistStartupReceipt(
  Future<Directory> Function() directory,
  String ticket,
  Map<String, Object?> signed,
) async {
  try {
    final bytes = canonicalJsonEncode(signed);
    final root = await directory();
    final folder = Directory('${root.path}/release-receipts/$ticket/${sha256HexOfText(bytes)}');
    await folder.create(recursive: true);
    final target = File('${folder.path}/device-receipt-$ticket.json');
    if (await target.exists()) return;
    final temp = await folder.createTemp('write-');
    try {
      final file = File('${temp.path}/receipt');
      await file.writeAsString(bytes, flush: true);
      await file.rename(target.path);
      await recordDeviceReceiptTime(target, ticket);
    } finally {
      await temp.delete(recursive: true);
    }
  } on Object {
    // A disk/path failure must not lose a live signed observation.
  }
}

/// A new active connection gets its own bounded attempt. No connection is
/// opened here. Re-check the selected host, approval and build before sending
/// even when retrying a previously signed body.
final automaticChannelReceiptProvider = FutureProvider.autoDispose<void>((ref) async {
  final wire = ref.watch(releaseDeskWireProvider);
  final connection = ref.watch(readListLiveConnectionProvider);
  final host = ref.watch(activeHostProvider);
  if (connection == null || host.kind != connection.kind || (!host.isLocal && host.id != connection.hostId)) return;

  bool active() =>
      ref.mounted &&
      identical(ref.read(releaseDeskWireProvider), wire) &&
      identical(ref.read(readListLiveConnectionProvider)?.client, connection.client) &&
      ref.read(activeHostProvider) == host;
  final desk = wire == null ? null : ReleaseDeskTransport(wire);
  final probe = ref.read(acceptanceHistoryProbeProvider);
  final diagnostics = ref.read(diagnosticsChannelProvider);
  final key = ref.read(ownerApprovalKeyProvider);
  final memory = ref.read(processChannelChecksProvider);
  final delays = ref.read(receiptRetryDelaysProvider);
  final lastApproval = ref.read(_recentApproval);
  final directory = ref.read(receiptDocumentsDirectoryProvider);
  Future<bool> observe(ReleaseOffer offer) async {
    final count = await probe(connection);
    if (!active() || count < 1) return false;
    final now = DateTime.now().toUtc();
    final path = host.kind == HostKind.relay ? ref.read(relayPathProvider)[host.id]?.name : null;
    final (channel, history) = captureChannelHistory(offer.ticket, host, now, count, path);
    mergeFreshChecks(memory.putIfAbsent(offer.ticket, () => {}), channel, history);
    return true;
  }

  Timer? timer;
  Completer<void>? waiting;
  ref.onDispose(() {
    timer?.cancel();
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  });
  Map<String, Object?>? signed;
  for (final delay in [Duration.zero, ...delays]) {
    if (!active()) return;
    if (delay > Duration.zero) {
      final step = waiting = Completer<void>();
      timer = Timer(delay, step.complete);
      await step.future;
    }
    if (!active()) return;
    try {
      ReleaseOffer? offer;
      if (desk != null) {
        try {
          offer = (await desk.read()).offer;
        } on Object {
          if (!active() || lastApproval.fresh == null) rethrow;
        }
      }
      if (!active()) return;
      if (offer == null) {
        // A selected local/other host can supply live session evidence but may
        // have no Studio desk. Retain observations only for a recently verified
        // approved identity; later upload re-reads the authenticated offer.
        final remembered = lastApproval.fresh;
        if (remembered == null) return;
        if (await runningReceiptVersion(diagnostics) != remembered.version || !active()) return;
        if (await observe(remembered)) return;
        continue;
      }
      if (desk == null ||
          offer.state != 'approved' ||
          offer.manifestSha256 == null ||
          offer.releaseId == null ||
          offer.ownerDeviceId == null) {
        return;
      }
      final version = await runningReceiptVersion(diagnostics);
      if (!active() || version == null || version != offer.version) return;
      lastApproval.remember(offer);
      if (signed != null &&
          (signed['ticket'] != offer.ticket ||
              signed['manifest_sha256'] != offer.manifestSha256 ||
              signed['release_id'] != offer.releaseId ||
              signed['device'] != offer.ownerDeviceId)) {
        return;
      }
      if (signed == null) {
        if (!await observe(offer) || !active()) continue;
        final now = DateTime.now().toUtc();
        final bucket = memory[offer.ticket]!;
        final receipt = AcceptanceReceipt.build(
          ticket: offer.ticket,
          releaseId: offer.releaseId!,
          version: version,
          ownerDeviceId: offer.ownerDeviceId!,
          manifestSha256: offer.manifestSha256!,
          observedAt: canonicalTimestamp(now),
          checks: Map.of(bucket),
        );
        signed = await receipt.signedDocument(version, key);
        await persistStartupReceipt(directory, offer.ticket, signed);
        if (!active()) return;
        final current = (await desk.read()).offer;
        if (!active() ||
            current?.state != 'approved' ||
            current?.ticket != offer.ticket ||
            current?.version != version ||
            current?.manifestSha256 != offer.manifestSha256 ||
            current?.ownerDeviceId != offer.ownerDeviceId ||
            current?.releaseId != offer.releaseId) {
          return;
        }
      }
      if (!active()) return;
      await desk.submitDeviceReceipt(offer.ticket, signed);
      return;
    } on ReleaseDeskException catch (error) {
      if (error.code == 'PAW_RECEIPT_TIME_INVALID' && signed != null) {
        final ticket = signed['ticket'] as String;
        memory.remove(ticket);
        signed = null;
      } else if (error.code == 'PAW_RECEIPT_CHECKS_MISMATCH' || error.code == 'PAW_RECEIPT_OFFER_UNAVAILABLE') {
        return;
      }
    } on Object {
      // A host may still be coming online after an upgrade. Keep the
      // already-signed body for a lost acknowledgement and yield to startup.
    }
  }
});

final receiptRetryDelaysProvider = Provider<List<Duration>>(
  (_) => const [Duration(seconds: 3), Duration(seconds: 8), Duration(seconds: 18)],
);
