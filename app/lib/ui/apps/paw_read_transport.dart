// Native transport candidate for the original DSH authenticated HTTP carrier.
// The existing HostConnection owns login, cookie, SSH and lifecycle. This code
// never logs in, stores credentials, follows redirects or grants PAW rights.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dsh_client/dsh_client.dart';

const _root = '/dsh-go/v1/paw-workbench';
const _maxReply = 4 * 1024 * 1024;
const _maxArgs = 512 * 1024;
const _timeout = Duration(seconds: 30);

class PawHostException implements Exception {
  const PawHostException(this.code, [this.status]);
  final String code;
  final int? status;
  @override
  String toString() => 'PAW host: $code (${status ?? "no response"})';
}

class PawReadTransport {
  PawReadTransport(this.connection, {required this.expectedVersion, required this.expectedSha256}) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha256)) {
      throw const PawHostException('PAW_RELEASE_PIN_INVALID');
    }
  }
  final DshConnection connection;
  final String expectedVersion;
  final String expectedSha256;
  Set<String>? _available;
  String? _scopeBinding;
  bool _closed = false;
  int _epoch = 0;
  Set<String> get available => Set.unmodifiable(_available ?? const <String>{});
  void close() {
    _closed = true;
    _invalidate();
  }

  void _invalidate() {
    _epoch++;
    _available = null;
    _scopeBinding = null;
  }

  void _check(int epoch) {
    if (_closed || epoch != _epoch) throw const PawHostException('PAW_HOST_DISPOSED');
  }

  Map<String, Object?> _decode(DshHttpResponse response) {
    if (response.statusCode != 200 || response.contentType != 'application/json') {
      String code = 'PAW_HOST_HTTP_REFUSED';
      try {
        final x = jsonDecode(utf8.decode(response.body));
        if (x is Map && x['code'] is String && RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(x['code'] as String)) {
          code = x['code'] as String;
        }
      } catch (_) {}
      if ([401, 403, 503].contains(response.statusCode)) _invalidate();
      throw PawHostException(code, response.statusCode);
    }
    final Object? x = jsonDecode(utf8.decode(response.body));
    if (x is! Map<String, Object?>) throw const PawHostException('PAW_HOST_INVALID_RESULT');
    return x;
  }

  Future<Map<String, Object?>> discover() async {
    _check(_epoch);
    _invalidate();
    final epoch = _epoch;
    final r = await connection.get('$_root/status', timeout: _timeout, followRedirects: false, maxResponseBytes: 65536);
    _check(epoch);
    final v = _decode(r);
    if (v['read_only'] != true ||
        v['version'] != expectedVersion ||
        v['shared_html_sha256'] != expectedSha256 ||
        v['transport'] != 'dsh-existing-http-v1' ||
        v['scope_binding'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(v['scope_binding'] as String) ||
        v['available_write_actions'] is! List ||
        (v['available_write_actions'] as List).isNotEmpty ||
        v['available_read_actions'] is! List ||
        !(v['available_read_actions'] as List).every((x) => x is String && RegExp(r'^[a-z_]+$').hasMatch(x))) {
      throw const PawHostException('PAW_HOST_CONTRACT_MISMATCH');
    }
    _available = Set<String>.from(v['available_read_actions'] as List);
    _scopeBinding = v.remove('scope_binding') as String;
    // The continuity marker belongs only to this native connection. It is
    // not an authorization credential and is never sent to the WebView.
    return v;
  }

  Future<Uint8List> loadArtifact() async {
    final epoch = _epoch;
    _check(epoch);
    if (_available == null || _scopeBinding == null) throw const PawHostException('PAW_HOST_DISCOVERY_REQUIRED');
    final r = await connection.get(
      '$_root/artifact',
      headers: {'x-paw-read-scope': _scopeBinding!},
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    _check(epoch);
    if (r.statusCode != 200 || r.contentType != 'application/octet-stream') {
      _decode(r);
      throw const PawHostException('PAW_ARTIFACT_INVALID');
    }
    if (sha256.convert(r.body).toString() != expectedSha256) {
      _invalidate();
      throw const PawHostException('PAW_ARTIFACT_DIGEST_MISMATCH');
    }
    return r.body;
  }

  Future<Map<String, Object?>> read(String action, Map<String, Object?> args) async {
    final epoch = _epoch;
    _check(epoch);
    if (_available == null || _scopeBinding == null || !_available!.contains(action)) {
      throw const PawHostException('DSH_READ_CAPABILITY_UNAVAILABLE');
    }
    final bytes = utf8.encode(jsonEncode({'action': action, 'args': args, 'scope_binding': _scopeBinding}));
    if (bytes.length > _maxArgs) throw const PawHostException('PAW_ARGUMENTS_TOO_LARGE');
    final r = await connection.postBytes(
      '$_root/read',
      bytes,
      contentType: 'application/json',
      timeout: _timeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    _check(epoch);
    final v = _decode(r);
    if (v['result'] is! Map<String, Object?>) throw const PawHostException('PAW_HOST_INVALID_RESULT');
    return v;
  }
}
