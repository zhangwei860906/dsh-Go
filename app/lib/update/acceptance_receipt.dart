// The phone-side half of the unified release loop: a manual, per-channel
// acceptance record and the `paw.mobile.release.device-receipt.v1` document
// the Mac executor verifies after an install.
//
// This is evidence, not proof of intent. A check exists only because the user
// tapped "检测当前通道" while that channel was live; the recorder never infers a
// PASS from a cached or loading state.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'owner_approval.dart';

const acceptanceReceiptSchema = 'paw.mobile.release.device-receipt.v1';

/// The channel checks a receipt can carry, in display order.
///
/// A receipt names only the channels this release actually touched: the old
/// contract demanded all four on every version, which measured the installed
/// build rather than the candidate.
const acceptanceCheckKinds = ['local', 'ssh', 'relay', 'history'];

const _hex64Pattern = r'^[0-9a-f]{64}$';
final _hex64 = RegExp(_hex64Pattern);
final _version = RegExp(r'^\d+\.\d+\.\d+\+\d+$');
final _device = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$');

class AcceptanceReceiptError implements Exception {
  const AcceptanceReceiptError(this.message);

  final String message;

  @override
  String toString() => 'acceptance receipt: $message';
}

/// Sorted keys, compact separators: the same bytes the executor hashes.
String canonicalJsonEncode(Object? value) {
  Object? convert(Object? node) {
    if (node is Map) {
      final keys = node.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: convert(node[key])};
    }
    if (node is List) return [for (final item in node) convert(item)];
    return node;
  }

  return jsonEncode(convert(value));
}

String sha256HexOfText(String text) => sha256.convert(utf8.encode(text)).toString();

String canonicalTimestamp(DateTime at) => at.toUtc().toIso8601String();

bool isHex64(String value) => _hex64.hasMatch(value);

bool isIso8601(String value) {
  if (!value.contains('T') || value.length > 64) return false;
  return DateTime.tryParse(value) != null;
}

/// One manually observed channel check.
///
/// [evidenceSha256] is the SHA-256 of the canonical evidence document written
/// by [capture]; the executor never sees that document, only this hash, so a
/// check without a 64-hex hash is not a check.
class AcceptanceCheck {
  const AcceptanceCheck({
    required this.kind,
    required this.observedAt,
    required this.hostKind,
    required this.hostId,
    required this.evidenceSha256,
    this.path,
    this.sessionCount,
  });

  /// `local`, `ssh`, `relay` or `history`.
  final String kind;

  /// Canonical ISO-8601 (UTC) instant the observation was made.
  final String observedAt;

  /// The host kind the observation was made against: `local`, `ssh`, `relay`.
  final String hostKind;
  final String hostId;

  /// Relay route (`lan`, `p2p`, `direct`, `turn`, `relay`) when one is known.
  final String? path;

  /// `sessionsProvider` list length for a history check.
  final int? sessionCount;

  final String evidenceSha256;

  /// Builds a check and its evidence hash from a live observation.
  ///
  /// [ticket] is part of the evidence, so a check cannot be replayed onto a
  /// different release. The evidence is canonical JSON of the host identity,
  /// the observed instant, the ticket, and — when present — the relay path or
  /// session count.
  factory AcceptanceCheck.capture({
    required String ticket,
    required String kind,
    required String hostKind,
    required String hostId,
    required DateTime observedAt,
    String? path,
    int? sessionCount,
  }) {
    if (!isHex64(ticket)) throw const AcceptanceReceiptError('ticket is not 64 lowercase hex');
    if (!acceptanceCheckKinds.contains(kind)) {
      throw AcceptanceReceiptError('unknown check kind: $kind');
    }
    if (!const {'local', 'ssh', 'relay'}.contains(hostKind)) {
      throw AcceptanceReceiptError('unknown host kind: $hostKind');
    }
    if (hostId.isEmpty) throw const AcceptanceReceiptError('host id is empty');
    if (path != null && path.isEmpty) throw const AcceptanceReceiptError('path is empty');
    if (sessionCount != null && sessionCount < 0) {
      throw const AcceptanceReceiptError('session count is negative');
    }
    final at = canonicalTimestamp(observedAt);
    final evidence = canonicalJsonEncode({
      'ticket': ticket,
      'host_kind': hostKind,
      'host_id': hostId,
      'observed_at': at,
      'path': ?path,
      'session_count': ?sessionCount,
    });
    return AcceptanceCheck(
      kind: kind,
      observedAt: at,
      hostKind: hostKind,
      hostId: hostId,
      path: path,
      sessionCount: sessionCount,
      evidenceSha256: sha256HexOfText(evidence),
    );
  }

  Map<String, Object?> toJson() => {
    'kind': kind,
    'observed_at': observedAt,
    'host_kind': hostKind,
    'host_id': hostId,
    'evidence_sha256': evidenceSha256,
    'path': ?path,
    'session_count': ?sessionCount,
  };

  factory AcceptanceCheck.fromJson(Map<String, Object?> value) {
    final kind = value['kind'];
    final observedAt = value['observed_at'];
    final hostKind = value['host_kind'];
    final hostId = value['host_id'];
    final evidence = value['evidence_sha256'];
    final path = value['path'];
    final sessionCount = value['session_count'];
    if (kind is! String ||
        !acceptanceCheckKinds.contains(kind) ||
        observedAt is! String ||
        !isIso8601(observedAt) ||
        hostKind is! String ||
        !const {'local', 'ssh', 'relay'}.contains(hostKind) ||
        hostId is! String ||
        hostId.isEmpty ||
        evidence is! String ||
        !isHex64(evidence) ||
        (path != null && (path is! String || path.isEmpty)) ||
        (sessionCount != null && (sessionCount is! int || sessionCount < 0))) {
      throw const FormatException('acceptance check is invalid');
    }
    return AcceptanceCheck(
      kind: kind,
      observedAt: observedAt,
      hostKind: hostKind,
      hostId: hostId,
      path: path as String?,
      sessionCount: sessionCount as int?,
      evidenceSha256: evidence,
    );
  }
}

/// The `paw.mobile.release.device-receipt.v1` document.
///
/// The executor accepts the receipt bound to the enrolled owner device id and
/// the signed manifest digest, so the App binds [device] to the notice's
/// `owner_device_id` and [manifestSha256] to its signed manifest — the App
/// never learns the IPA digest and must not invent one.
class AcceptanceReceipt {
  AcceptanceReceipt._({
    required this.ticket,
    required this.releaseId,
    required this.version,
    required this.device,
    required this.observedAt,
    required this.manifestSha256,
    required Map<String, AcceptanceCheck> checks,
  }) : checks = Map.unmodifiable(checks);

  final String ticket;
  final String releaseId;
  final String version;
  final String device;
  final String observedAt;
  final String manifestSha256;
  final Map<String, AcceptanceCheck> checks;

  /// Validates every binding and the four PASS checks, then snapshots them.
  ///
  /// Throws [AcceptanceReceiptError] instead of writing a document the
  /// executor would reject.
  factory AcceptanceReceipt.build({
    required String ticket,
    required String releaseId,
    required String version,
    required String ownerDeviceId,
    required String manifestSha256,
    required String observedAt,
    required Map<String, AcceptanceCheck> checks,
  }) {
    if (!isHex64(ticket)) throw const AcceptanceReceiptError('ticket is not 64 lowercase hex');
    if (!isHex64(manifestSha256)) {
      throw const AcceptanceReceiptError('manifest_sha256 is not 64 lowercase hex');
    }
    if (releaseId.isEmpty || releaseId.length > 128) {
      throw const AcceptanceReceiptError('release id is empty or too long');
    }
    if (!_version.hasMatch(version)) {
      throw const AcceptanceReceiptError('version is not x.y.z+build');
    }
    if (!_device.hasMatch(ownerDeviceId)) {
      throw const AcceptanceReceiptError('owner device id is empty or invalid');
    }
    if (!isIso8601(observedAt)) {
      throw const AcceptanceReceiptError('observed_at is not ISO-8601');
    }
    final expected = acceptanceCheckKinds.toSet();
    if (checks.isEmpty) {
      throw const AcceptanceReceiptError('checks must record at least one channel');
    }
    if (!checks.keys.every(expected.contains)) {
      throw const AcceptanceReceiptError('checks must name local, ssh, relay or history');
    }
    for (final entry in checks.entries) {
      final check = entry.value;
      if (check.kind != entry.key) {
        throw AcceptanceReceiptError('${entry.key} check carries kind ${check.kind}');
      }
      if (!isHex64(check.evidenceSha256)) {
        throw AcceptanceReceiptError('${entry.key} check has no 64-hex evidence hash');
      }
      if (!isIso8601(check.observedAt)) {
        throw AcceptanceReceiptError('${entry.key} check observed_at is not ISO-8601');
      }
    }
    return AcceptanceReceipt._(
      ticket: ticket,
      releaseId: releaseId,
      version: version,
      device: ownerDeviceId,
      observedAt: observedAt,
      manifestSha256: manifestSha256,
      checks: checks,
    );
  }

  Map<String, Object?> toJson() => {
    'schema': acceptanceReceiptSchema,
    'ticket': ticket,
    'release_id': releaseId,
    'version': version,
    'device': device,
    'observed_at': observedAt,
    'manifest_sha256': manifestSha256,
    'checks': {
      // Only recorded channels appear; display order keeps the bytes stable.
      for (final kind in acceptanceCheckKinds)
        if (checks[kind] case final check?)
          kind: {'result': 'PASS', 'evidence_sha256': check.evidenceSha256, 'observed_at': check.observedAt},
    },
  };

  /// The exact bytes exported; deterministic for the same receipt.
  String get canonicalJson => canonicalJsonEncode(toJson());

  /// Export evidence: SHA-256 over [canonicalJson].
  String get digestSha256 => sha256HexOfText(canonicalJson);

  /// `device-receipt-<ticket>.json` in [directory], written atomically
  /// (temporary file + rename in the same directory).
  Future<File> writeToDirectory(Directory directory) => _write(directory, canonicalJson);

  Future<File> writeSignedToDirectory(Directory directory, String runningVersion, OwnerApprovalKey key) async {
    if (runningVersion != version) throw const AcceptanceReceiptError('running version differs from offer');
    final end = DateTime.parse(observedAt);
    for (final check in checks.values) {
      final age = end.difference(DateTime.parse(check.observedAt));
      if (age.isNegative || age > const Duration(minutes: 2)) {
        throw const AcceptanceReceiptError('collect a fresh observation for each channel');
      }
    }
    final payload = {...toJson(), 'running_version': runningVersion};
    final digest = sha256HexOfText(canonicalJsonEncode(payload));
    final signature = await key.signDeviceEvidenceDigest(digest);
    return _write(
      directory,
      canonicalJsonEncode({
        ...payload,
        'device_attestation': {'schema': deviceEvidenceSignatureSchema, 'signature': signature},
      }),
    );
  }

  Future<File> _write(Directory directory, String bytes) async {
    await directory.create(recursive: true);
    final target = File('${directory.path}/device-receipt-$ticket.json');
    final temporary = File('${directory.path}/.device-receipt-$ticket.json.tmp');
    try {
      await temporary.writeAsString(bytes, flush: true);
      return await temporary.rename(target.path);
    } catch (_) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {
        // A failed cleanup leaves only the temporary file behind.
      }
      rethrow;
    }
  }
}

/// Per-ticket checks in SharedPreferences: recording one kind replaces it, and
/// another ticket reads an empty map.
class AcceptanceCheckStore {
  AcceptanceCheckStore({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static const keyPrefix = 'release_acceptance_checks:';

  final Future<SharedPreferences> Function() _preferences;

  static String keyFor(String ticket) => '$keyPrefix$ticket';

  Future<Map<String, AcceptanceCheck>> read(String ticket) async {
    if (!isHex64(ticket)) return {};
    try {
      final raw = (await _preferences()).getString(keyFor(ticket));
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final checks = <String, AcceptanceCheck>{};
      for (final entry in decoded.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || !acceptanceCheckKinds.contains(key) || value is! Map) continue;
        try {
          final check = AcceptanceCheck.fromJson(value.cast<String, Object?>());
          if (check.kind == key) checks[key] = check;
        } catch (_) {
          // One corrupt row does not discard the other three.
        }
      }
      return checks;
    } catch (_) {
      return {};
    }
  }

  /// Adds [check] for [ticket], replacing a previous check of the same kind.
  Future<void> record(String ticket, AcceptanceCheck check) async {
    if (!isHex64(ticket)) throw const AcceptanceReceiptError('ticket is not 64 lowercase hex');
    final preferences = await _preferences();
    final checks = await read(ticket);
    checks[check.kind] = check;
    final written = await preferences.setString(
      keyFor(ticket),
      canonicalJsonEncode({for (final entry in checks.entries) entry.key: entry.value.toJson()}),
    );
    if (!written) throw StateError('acceptance check was not saved');
  }
}
