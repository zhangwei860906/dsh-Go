// Native client for the release desk's one offer and the owner's approval,
// over the existing authenticated DSH connection. It never logs in, follows a
// redirect or invents an approval: the desk owns the notice document and
// verifies the signature, this code only carries them.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';

import 'owner_approval.dart';

const releaseDeskRoot = '/dsh-go/v1/paw-release';

/// The owner-signed notice may carry a one-time HTTPS install page in its
/// notes. Opening it is the phone-side install handoff; the desk never
/// constructs the URL, it only relays the signed text.
String? installUrlFromNotes(String notes) {
  final match = RegExp(r'install_url:\s*(https://[^\s]+)').firstMatch(notes);
  return match?.group(1);
}
const _timeout = Duration(seconds: 15);
const _maxReply = 64 * 1024;

class ReleaseDeskException implements Exception {
  const ReleaseDeskException(this.code, [this.status]);

  final String code;
  final int? status;

  @override
  String toString() => 'release desk: $code (${status ?? 'no response'})';
}

/// The single offer the desk is currently showing, whatever its state.
class ReleaseOffer {
  const ReleaseOffer({
    required this.ticket,
    required this.state,
    this.releaseId,
    this.version,
    this.manifestSha256,
    this.ownerDeviceId,
  });

  final String ticket;

  /// `ready` (the app may offer the upgrade) or `approved` (already signed).
  final String state;

  /// The same release identity the notice/chat show, also for `approved`
  /// offers so the App never displays a bare "approved" without a version.
  final String? releaseId;
  final String? version;
  final String? manifestSha256;

  /// The enrolled owner id the desk expects in the approval payload; also
  /// present on an approved offer so a post-install device receipt can bind it.
  final String? ownerDeviceId;

  factory ReleaseOffer.fromJson(Map<String, Object?> value) {
    final ticket = value['ticket'];
    final state = value['state'];
    if (ticket is! String ||
        !_hex64.hasMatch(ticket) ||
        state is! String ||
        !const {'ready', 'approved', 'released'}.contains(state)) {
      throw const ReleaseDeskException('PAW_RELEASE_OFFER_INVALID');
    }
    String? optional(String name, int max) {
      final field = value[name];
      if (field == null) return null;
      if (field is! String || field.isEmpty || field.length > max || (max == 64 && !_hex64.hasMatch(field))) {
        throw const ReleaseDeskException('PAW_RELEASE_OFFER_INVALID');
      }
      return field;
    }

    final version = optional('version', 32);
    if (version != null && !RegExp(r'^\d+\.\d+\.\d+\+\d+$').hasMatch(version)) {
      throw const ReleaseDeskException('PAW_RELEASE_OFFER_INVALID');
    }
    return ReleaseOffer(
      ticket: ticket,
      state: state,
      releaseId: optional('release_id', 128),
      version: version,
      manifestSha256: optional('manifest_sha256', 64),
      ownerDeviceId: optional('owner_device_id', 128),
    );
  }
}

/// One unified upgrade the owner may approve as a whole.
class ReleaseNotice {
  const ReleaseNotice({
    required this.ticket,
    required this.manifestSha256,
    required this.ownerDeviceId,
    required this.releaseId,
    required this.version,
    required this.notes,
    required this.installation,
    required this.expectedInterruption,
    required this.sources,
    required this.operations,
  });

  final String ticket;
  final String manifestSha256;

  /// The enrolled owner device id the desk expects in the approval payload.
  final String ownerDeviceId;
  final String releaseId;
  final String version;
  final String notes;
  final bool installation;
  final String expectedInterruption;
  final Map<String, String> sources;
  final List<ReleaseOperation> operations;

  factory ReleaseNotice.fromJson(Map<String, Object?> value) {
    String text(String name, {int max = 4096}) {
      final field = value[name];
      if (field is! String || field.isEmpty || field.length > max) {
        throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
      }
      return field;
    }

    final ticket = text('ticket');
    final sha = text('manifest_sha256', max: 64);
    final device = text('owner_device_id', max: 128);
    final version = text('version', max: 32);
    final installation = value['installation'];
    final sources = value['sources'];
    final operations = value['operations'];
    if (!_hex64.hasMatch(ticket) ||
        !_hex64.hasMatch(sha) ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$').hasMatch(device) ||
        !RegExp(r'^\d+\.\d+\.\d+\+\d+$').hasMatch(version) ||
        installation is! bool ||
        sources is! Map ||
        operations is! List ||
        operations.isEmpty ||
        operations.length > 32) {
      throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
    }
    final sourceMap = <String, String>{};
    for (final name in const ['native', 'trading', 'workbench']) {
      final commit = sources[name];
      if (commit is! String || !_hex40.hasMatch(commit)) {
        throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
      }
      sourceMap[name] = commit;
    }
    final parsed = <ReleaseOperation>[];
    for (final operation in operations) {
      if (operation is! Map) throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
      parsed.add(ReleaseOperation.fromJson(operation.cast<String, Object?>()));
    }
    return ReleaseNotice(
      ticket: ticket,
      manifestSha256: sha,
      ownerDeviceId: device,
      releaseId: text('release_id', max: 128),
      version: version,
      notes: text('notes'),
      installation: installation,
      expectedInterruption: text('expected_interruption', max: 240),
      sources: Map.unmodifiable(sourceMap),
      operations: List.unmodifiable(parsed),
    );
  }
}

class ReleaseOperation {
  const ReleaseOperation({required this.operation, required this.subject});

  final String operation;
  final String subject;

  factory ReleaseOperation.fromJson(Map<String, Object?> value) {
    final operation = value['operation'];
    final subject = value['subject'];
    if (operation is! String ||
        operation.isEmpty ||
        operation.length > 64 ||
        subject is! String ||
        subject.isEmpty ||
        subject.length > 256) {
      throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
    }
    return ReleaseOperation(operation: operation, subject: subject);
  }
}

class ReleaseDeskState {
  const ReleaseDeskState({this.offer, this.notice});

  final ReleaseOffer? offer;
  final ReleaseNotice? notice;
}

class ReleaseApprovalRecord {
  const ReleaseApprovalRecord({required this.ticket, required this.state, required this.manifestSha256});

  final String ticket;
  final String state;
  final String manifestSha256;

  factory ReleaseApprovalRecord.fromJson(Map<String, Object?> value) {
    final ticket = value['ticket'];
    final state = value['state'];
    final sha = value['manifest_sha256'];
    if (ticket is! String ||
        !_hex64.hasMatch(ticket) ||
        state is! String ||
        state != 'approved' ||
        sha is! String ||
        !_hex64.hasMatch(sha)) {
      throw const ReleaseDeskException('PAW_RELEASE_APPROVAL_RESULT_INVALID');
    }
    return ReleaseApprovalRecord(ticket: ticket, state: state, manifestSha256: sha);
  }
}

class ReleaseDeskTransport {
  ReleaseDeskTransport(this.connection);

  final DshConnection connection;

  Future<ReleaseDeskState> read() async {
    final response = await connection.get(
      '$releaseDeskRoot/notice',
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    final body = _decode(response);
    final offer = body['offer'];
    final notice = body['notice'];
    return ReleaseDeskState(
      offer: offer is Map ? ReleaseOffer.fromJson(offer.cast<String, Object?>()) : null,
      notice: notice is Map ? ReleaseNotice.fromJson(notice.cast<String, Object?>()) : null,
    );
  }

  /// Signs [notice] with this phone's key and submits exactly that document.
  ///
  /// The desk re-verifies the signature and its own state; a refusal here is a
  /// refusal, never retried with a different nonce.
  Future<ReleaseApprovalRecord> approve(ReleaseNotice notice, {required OwnerApprovalKey key, DateTime? now}) async {
    final issuedAt = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    final payload = ownerApprovalPayload(
      manifestSha256: notice.manifestSha256,
      ownerDeviceId: notice.ownerDeviceId,
      nonce: _nonce(),
      issuedAt: issuedAt,
      expiresAt: issuedAt + 600,
    );
    final signature = await key.signCanonical(payload);
    final response = await connection.postJson('$releaseDeskRoot/approve', {
      'ticket': notice.ticket,
      'approval': {'payload': payload, 'signature': signature},
    }, timeout: _timeout);
    return ReleaseApprovalRecord.fromJson(_decode(response));
  }

  Map<String, Object?> _decode(DshHttpResponse response) {
    final content = response.contentType;
    Object? value;
    if (content == 'application/json') {
      try {
        value = jsonDecode(utf8.decode(response.body));
      } catch (_) {
        value = null;
      }
    }
    if (response.statusCode != 200) {
      String code = 'PAW_RELEASE_HTTP_REFUSED';
      if (value is Map) {
        final field = value['code'];
        if (field is String && RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(field)) code = field;
      }
      throw ReleaseDeskException(code, response.statusCode);
    }
    if (value is! Map<String, Object?>) {
      throw const ReleaseDeskException('PAW_RELEASE_INVALID_RESULT');
    }
    return value;
  }
}

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex40 = RegExp(r'^[0-9a-f]{40}$');

String _nonce() {
  final bytes = Uint8List(32);
  final random = Random.secure();
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
