// Native client for the release desk's one offer and the owner's approval,
// over the existing authenticated DSH connection. It never logs in, follows a
// redirect or invents an approval: the desk owns the notice document and
// verifies the signature, this code only carries them.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';

import 'owner_approval.dart';
import 'acceptance_receipt.dart' show canonicalJsonEncode, sha256HexOfText;

const releaseDeskRoot = '/dsh-go/v1/paw-release';
const approvedInstallOrigin = String.fromEnvironment('DSH_PAW_IOS_APPROVED_INSTALL_ORIGIN');

/// The owner-signed notice may carry a one-time HTTPS install page in its
/// notes. Opening it is the phone-side install handoff; the desk never
/// constructs the URL, it only relays the signed text.
/// Container 1.3.1+25 increment (commit 55729e32): kept as a signed-note URL
/// relay helper. Its call site in release_upgrade_page.dart was superseded by
/// Build 2's verified `installationHandoff` flow; the function remains for
/// contract reference and is covered by release_desk_test.dart.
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

  ReleaseOperation? _installForApproval() {
    final installs = operations.where((operation) => operation.operation == 'ios.install').toList(growable: false);
    if (!installation && installs.isEmpty) return null;
    if (!installation || installs.length != 1) {
      throw const ReleaseDeskException('PAW_RELEASE_INSTALL_NOTICE_MISMATCH');
    }
    final install = installs.single;
    final target = install.target;
    final artifact = install.artifactSha256;
    if (target == null || !_iosDeviceId.hasMatch(target) || artifact == null || !_hex64.hasMatch(artifact)) {
      throw const ReleaseDeskException('PAW_RELEASE_INSTALL_NOT_PHONE_BOUND');
    }
    return install;
  }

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
  const ReleaseOperation({required this.operation, required this.subject, this.target, this.artifactSha256});

  final String operation;
  final String subject;
  final String? target;
  final String? artifactSha256;

  factory ReleaseOperation.fromJson(Map<String, Object?> value) {
    final operation = value['operation'];
    final subject = value['subject'];
    final target = value['target'];
    final artifact = value['artifact_sha256'];
    if (operation is! String ||
        operation.isEmpty ||
        operation.length > 64 ||
        subject is! String ||
        subject.isEmpty ||
        subject.length > 256 ||
        (target != null && (target is! String || target.isEmpty || target.length > 256)) ||
        (artifact != null && (artifact is! String || !_hex64.hasMatch(artifact)))) {
      throw const ReleaseDeskException('PAW_RELEASE_NOTICE_INVALID');
    }
    return ReleaseOperation(
      operation: operation,
      subject: subject,
      target: target as String?,
      artifactSha256: artifact as String?,
    );
  }
}

class ReleaseDeskState {
  const ReleaseDeskState({this.offer, this.notice});

  final ReleaseOffer? offer;
  final ReleaseNotice? notice;
}

class ReleaseApprovalRecord {
  const ReleaseApprovalRecord._({
    required this.ticket,
    required this.state,
    required this.manifestSha256,
    this.installationHandoff,
  });

  final String ticket;
  final String state;
  final String manifestSha256;
  final ReleaseInstallationHandoff? installationHandoff;

  factory ReleaseApprovalRecord._fromJson(
    Map<String, Object?> value, {
    required ReleaseNotice notice,
    required ReleaseOperation? install,
    required Uri? installOrigin,
    required int issuedAt,
    required int receivedAt,
  }) {
    final ticket = value['ticket'];
    final state = value['state'];
    final sha = value['manifest_sha256'];
    if (ticket != notice.ticket || state != 'approved' || sha != notice.manifestSha256) {
      throw const ReleaseDeskException('PAW_RELEASE_APPROVAL_RESULT_INVALID');
    }
    final handoff = value['installation_handoff'];
    if (install != null && handoff == null) throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_MISSING');
    return ReleaseApprovalRecord._(
      ticket: notice.ticket,
      state: 'approved',
      manifestSha256: notice.manifestSha256,
      installationHandoff: handoff == null
          ? null
          : ReleaseInstallationHandoff._validated(
              handoff,
              notice: notice,
              install: install,
              installOrigin: installOrigin,
              issuedAt: issuedAt,
              receivedAt: receivedAt,
            ),
    );
  }
}

/// A short-lived HTTPS manifest for the one install approved by this phone.
class ReleaseInstallationHandoff {
  const ReleaseInstallationHandoff._({required this.manifest, required this.expiresAt});

  final Uri manifest;
  final int expiresAt;

  bool isExpiredAt(DateTime time) => time.millisecondsSinceEpoch ~/ 1000 >= expiresAt;

  static ReleaseInstallationHandoff _validated(
    Object? value, {
    required ReleaseNotice notice,
    required ReleaseOperation? install,
    required Uri? installOrigin,
    required int issuedAt,
    required int receivedAt,
  }) {
    if (value is! Map<String, Object?>) {
      throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_INVALID');
    }
    final target = install?.target;
    final artifact = install?.artifactSha256;
    final expiry = value['expires_at'];
    if (installOrigin == null ||
        target == null ||
        artifact == null ||
        value['schema'] != 'paw.mobile.release.phone-handoff.v1' ||
        value['type'] != 'ios_ad_hoc_ota' ||
        value['ticket'] != notice.ticket ||
        value['manifest_sha256'] != notice.manifestSha256 ||
        value['artifact_sha256'] != artifact ||
        value['owner_device_id'] != notice.ownerDeviceId ||
        value['target_device_udid'] != target ||
        value['version'] != notice.version ||
        expiry is! int ||
        expiry <= receivedAt ||
        expiry <= issuedAt ||
        expiry > issuedAt + 180) {
      throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_INVALID');
    }
    final raw = value['manifest_url'];
    final manifest = raw is String && raw.length <= 512 ? Uri.tryParse(raw) : null;
    if (manifest == null ||
        !_isHttpsWithoutExtras(manifest) ||
        manifest.origin != installOrigin.origin ||
        manifest.toString() != raw) {
      throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_INVALID');
    }
    final path = manifest.pathSegments;
    if (path.length != 7 || !_installToken.hasMatch(path[5])) {
      throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_INVALID');
    }
    final expected = [releaseDeskRoot, 'install', notice.ticket, path[5], 'manifest.plist'].join('/');
    if (manifest.path != expected) throw const ReleaseDeskException('PAW_RELEASE_HANDOFF_INVALID');
    return ReleaseInstallationHandoff._(manifest: manifest, expiresAt: expiry);
  }

  static Uri? _trustedOrigin(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !_isHttpsWithoutExtras(uri) || (uri.path.isNotEmpty && uri.path != '/')) return null;
    return uri;
  }

  static bool _isHttpsWithoutExtras(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.authority.contains('@') &&
      !uri.hasQuery &&
      !uri.hasFragment;
}

/// One decoded desk document over either the HTTP webserver or the
/// authenticated DSH carrier. Both wires expose the same two desk actions.
abstract class ReleaseDeskWire {
  Future<Map<String, Object?>> getNotice();
  Future<Map<String, Object?>> postApprove(Map<String, Object?> body);
}

abstract interface class ReleaseDeviceReceiptWire {
  Future<Map<String, Object?>> postDeviceReceipt(Map<String, Object?> body);
}

class ReleaseDeskHttpWire implements ReleaseDeskWire, ReleaseDeviceReceiptWire {
  ReleaseDeskHttpWire(this.connection);

  final DshConnection connection;

  @override
  Future<Map<String, Object?>> getNotice() async {
    final response = await connection.get(
      '$releaseDeskRoot/notice',
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    return _decodeHttp(response);
  }

  @override
  Future<Map<String, Object?>> postDeviceReceipt(Map<String, Object?> body) async {
    final response = await connection.postBytes(
      '$releaseDeskRoot/device-receipt',
      utf8.encode(jsonEncode(body)),
      contentType: 'application/json',
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    return _decodeHttp(response);
  }

  @override
  Future<Map<String, Object?>> postApprove(Map<String, Object?> body) async {
    final response = await connection.postBytes(
      '$releaseDeskRoot/approve',
      utf8.encode(jsonEncode(body)),
      contentType: 'application/json',
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    return _decodeHttp(response);
  }
}

/// Calls the same desk through the authenticated DSH Remote carrier. The host
/// service is namespaced under `settings/` so the ds-harness-remote encrypted
/// tunnel carries it without opening an HTTP host or listener — provided the
/// Host build's `HARNESS_REMOTE_ALLOWLIST` includes the same `settings/pawRelease*`
/// endpoints (ds-harness-remote 0.6.9 does not; see tunnel_carrier.dart).
class ReleaseDeskRemoteWire implements ReleaseDeskWire, ReleaseDeviceReceiptWire {
  ReleaseDeskRemoteWire(this.client, {this.legacyHttp});

  final DshClient client;
  final ReleaseDeskHttpWire? legacyHttp;
  ReleaseDeskHttpWire? _noticeHttp;

  Future<Map<String, Object?>> _call(String endpoint, Map<String, Object?> request) async {
    try {
      final value = await client.rpc.call(endpoint, {'request': request}, _timeout);
      if (value is! Map) throw const ReleaseDeskException('PAW_RELEASE_INVALID_RESULT');
      return value.cast<String, Object?>();
    } on DshHttpException catch (error) {
      if (error.statusCode == 404) throw const ReleaseDeskException('PAW_RELEASE_REMOTE_METHOD_ABSENT');
      throw const ReleaseDeskException('PAW_RELEASE_REMOTE_FAILED');
    } on DshRemoteException catch (error) {
      if (error.code == 'METHOD_NOT_FOUND') throw const ReleaseDeskException('PAW_RELEASE_REMOTE_METHOD_ABSENT');
      final code = RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(error.code)
          ? error.code
          : 'PAW_RELEASE_REMOTE_REFUSED';
      throw ReleaseDeskException(code);
    } on DshException {
      throw const ReleaseDeskException('PAW_RELEASE_REMOTE_FAILED');
    }
  }

  @override
  Future<Map<String, Object?>> getNotice() async {
    _noticeHttp = null;
    try {
      return await _call('settings/pawReleaseNotice', const {});
    } on ReleaseDeskException catch (error) {
      final http = legacyHttp;
      if (http == null || error.code != 'PAW_RELEASE_REMOTE_METHOD_ABSENT') rethrow;
      final document = await http.getNotice();
      _noticeHttp = http;
      return document;
    }
  }

  @override
  Future<Map<String, Object?>> postDeviceReceipt(Map<String, Object?> body) =>
      _noticeHttp?.postDeviceReceipt(body) ?? _call('settings/pawReleaseDeviceReceipt', body);

  // Approval uses the transport that read the displayed notice. Never retry an
  // approval via a different endpoint once the request may have reached it.
  @override
  Future<Map<String, Object?>> postApprove(Map<String, Object?> body) =>
      _noticeHttp?.postApprove(body) ?? _call('settings/pawReleaseApprove', body);
}

Map<String, Object?> _decodeHttp(DshHttpResponse response) {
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

class ReleaseDeskTransport {
  /// Accepts either the new wire abstraction or a raw HTTP connection (the
  /// existing widget tests and older callers).
  ReleaseDeskTransport(Object source, {this.installOrigin = approvedInstallOrigin})
    : wire = source is ReleaseDeskWire ? source : ReleaseDeskHttpWire(source as DshConnection);

  final ReleaseDeskWire wire;
  final String installOrigin;

  Future<ReleaseDeskState> read() async {
    final body = await wire.getNotice();
    final offer = body['offer'];
    final notice = body['notice'];
    final parsedOffer = offer is Map ? ReleaseOffer.fromJson(offer.cast<String, Object?>()) : null;
    final parsedNotice = notice is Map ? ReleaseNotice.fromJson(notice.cast<String, Object?>()) : null;
    if (parsedNotice != null &&
        (parsedOffer == null ||
            parsedOffer.state != 'ready' ||
            parsedOffer.ticket != parsedNotice.ticket ||
            (parsedOffer.version != null && parsedOffer.version != parsedNotice.version) ||
            (parsedOffer.releaseId != null && parsedOffer.releaseId != parsedNotice.releaseId) ||
            (parsedOffer.manifestSha256 != null && parsedOffer.manifestSha256 != parsedNotice.manifestSha256) ||
            (parsedOffer.ownerDeviceId != null && parsedOffer.ownerDeviceId != parsedNotice.ownerDeviceId))) {
      throw const ReleaseDeskException('PAW_RELEASE_OFFER_INVALID');
    }
    return ReleaseDeskState(offer: parsedOffer, notice: parsedNotice);
  }

  Future<void> submitDeviceReceipt(String ticket, Map<String, Object?> signed) async {
    final receiptWire = wire;
    if (receiptWire is! ReleaseDeviceReceiptWire || signed['ticket'] != ticket) {
      throw const ReleaseDeskException('PAW_RECEIPT_TRANSPORT_UNAVAILABLE');
    }
    final expected = sha256HexOfText(canonicalJsonEncode(signed));
    final result = await (receiptWire as ReleaseDeviceReceiptWire).postDeviceReceipt({
      'ticket': ticket,
      'receipt': signed,
    });
    if (result['ok'] != true ||
        result['state'] != 'received' ||
        result['ticket'] != ticket ||
        result['receipt_sha256'] != expected) {
      throw const ReleaseDeskException('PAW_RECEIPT_ACK_MISMATCH');
    }
  }

  /// Signs [notice] with this phone's key and submits exactly that document.
  ///
  /// The desk re-verifies the signature and its own state; a refusal here is a
  /// refusal, never retried with a different nonce.
  Future<ReleaseApprovalRecord> approve(
    ReleaseNotice notice, {
    required OwnerApprovalKey key,
    DateTime Function()? clock,
    bool Function()? canSubmit,
  }) async {
    // Require a configured trusted origin before sending any iOS approval.
    final install = notice._installForApproval();
    final origin = install == null ? null : ReleaseInstallationHandoff._trustedOrigin(installOrigin);
    if (install != null && origin == null) {
      throw const ReleaseDeskException('PAW_RELEASE_INSTALL_ORIGIN_UNCONFIGURED');
    }
    final now = clock ?? DateTime.now;
    final issuedAt = now().millisecondsSinceEpoch ~/ 1000;
    final payload = ownerApprovalPayload(
      manifestSha256: notice.manifestSha256,
      ownerDeviceId: notice.ownerDeviceId,
      nonce: _nonce(),
      issuedAt: issuedAt,
      expiresAt: issuedAt + 600,
    );
    if (canSubmit?.call() == false) throw const ReleaseDeskException('PAW_RELEASE_HOST_CHANGED');
    final signature = await key.signCanonical(payload);
    if (canSubmit?.call() == false) throw const ReleaseDeskException('PAW_RELEASE_HOST_CHANGED');
    final response = await wire.postApprove({
      'ticket': notice.ticket,
      'approval': {'payload': payload, 'signature': signature},
    });
    return ReleaseApprovalRecord._fromJson(
      response,
      notice: notice,
      install: install,
      installOrigin: origin,
      issuedAt: issuedAt,
      receivedAt: now().millisecondsSinceEpoch ~/ 1000,
    );
  }
}

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex40 = RegExp(r'^[0-9a-f]{40}$');
final _installToken = RegExp(r'^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$');
final _iosDeviceId = RegExp(r'^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$');

String _nonce() {
  final bytes = Uint8List(32);
  final random = Random.secure();
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
