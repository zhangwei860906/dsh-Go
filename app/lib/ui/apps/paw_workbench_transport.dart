// Native transport for the original DSH authenticated HTTP carrier.
// The existing HostConnection owns login, cookie, SSH and lifecycle. This code
// never logs in, stores credentials, follows redirects or grants PAW rights.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dsh_client/dsh_client.dart';

import 'paw_native_release.g.dart';

const _root = '/dsh-go/v1/paw-workbench';
const _maxReply = 4 * 1024 * 1024;
const _maxArgs = 512 * 1024;
const _readTimeout = Duration(seconds: 30);
const _writeTimeout = Duration(seconds: 90);

class PawHostException implements Exception {
  const PawHostException(this.code, [this.status, this.unknown = false]);
  final String code;
  final int? status;
  final bool unknown;
  @override
  String toString() => 'PAW host: $code (${status ?? "no response"})';
}

/// Contract v2: the original workbench host serves the canonical 23.1.2 page
/// and exactly the canonical Site worker's read/write action names.
class PawWorkbenchTransport {
  PawWorkbenchTransport(this.connection, {required this.expectedVersion, required this.expectedSha256}) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha256)) {
      throw const PawHostException('PAW_RELEASE_PIN_INVALID');
    }
  }
  final DshConnection connection;
  final String expectedVersion;
  final String expectedSha256;
  Set<String>? _available;
  Set<String>? _writes;
  String? _scopeBinding;
  bool _closed = false;
  int _epoch = 0;
  Set<String> get available => Set.unmodifiable(_available ?? const <String>{});
  Set<String> get writes => Set.unmodifiable(_writes ?? const <String>{});
  void close() {
    _closed = true;
    _invalidate();
  }

  void _invalidate() {
    _epoch++;
    _available = null;
    _writes = null;
    _scopeBinding = null;
  }

  void _check(int epoch) {
    if (_closed || epoch != _epoch) throw const PawHostException('PAW_HOST_DISPOSED');
  }

  Map<String, Object?> _decode(DshHttpResponse response) {
    if (response.statusCode != 200 || response.contentType != 'application/json') {
      String code = 'PAW_HOST_HTTP_REFUSED';
      var unknown = false;
      try {
        final x = jsonDecode(utf8.decode(response.body));
        if (x is Map) {
          if (x['code'] is String && RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(x['code'] as String)) {
            code = x['code'] as String;
          }
          unknown = x['unknown'] == true;
        }
      } catch (_) {}
      if ([401, 403, 503].contains(response.statusCode)) _invalidate();
      throw PawHostException(code, response.statusCode, unknown);
    }
    final Object? x = jsonDecode(utf8.decode(response.body));
    if (x is! Map<String, Object?>) throw const PawHostException('PAW_HOST_INVALID_RESULT');
    return x;
  }

  Future<Map<String, Object?>> discover() async {
    _check(_epoch);
    _invalidate();
    final epoch = _epoch;
    final r = await connection.get('$_root/status', timeout: _readTimeout, followRedirects: false, maxResponseBytes: 65536);
    _check(epoch);
    final v = _decode(r);
    final read = v['available_read_actions'];
    final write = v['available_write_actions'];
    final readOnly = v['read_only'];
    if (v['transport'] != 'dsh-existing-http-v2' ||
        readOnly is! bool ||
        v['version'] != expectedVersion ||
        v['shared_html_sha256'] != expectedSha256 ||
        v['scope_binding'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(v['scope_binding'] as String) ||
        read is! List ||
        !read.every((x) => x is String && pawReadActionNames.contains(x)) ||
        write is! List ||
        !write.every((x) => x is String && pawWriteActionNames.contains(x)) ||
        (readOnly && (write.isNotEmpty || v['write_enabled'] != false))) {
      throw const PawHostException('PAW_HOST_CONTRACT_MISMATCH');
    }
    _available = Set<String>.from(read);
    _writes = Set<String>.from(write);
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
      headers: {'x-paw-scope': _scopeBinding!},
      timeout: _readTimeout,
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
      timeout: _readTimeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    _check(epoch);
    final v = _decode(r);
    if (v['result'] is! Map<String, Object?>) throw const PawHostException('PAW_HOST_INVALID_RESULT');
    return v;
  }

  /// A write is never retried here or by the host. `{unknown:true}` means the
  /// original may or may not have applied it; the caller must read the original
  /// object back by its own request key.
  Future<Map<String, Object?>> write(String action, Map<String, Object?> args) async {
    final epoch = _epoch;
    _check(epoch);
    if (_writes == null || _scopeBinding == null || !_writes!.contains(action)) {
      throw const PawHostException('DSH_WRITE_CAPABILITY_UNAVAILABLE');
    }
    final bytes = utf8.encode(jsonEncode({'action': action, 'args': args, 'scope_binding': _scopeBinding}));
    if (bytes.length > _maxArgs) throw const PawHostException('PAW_ARGUMENTS_TOO_LARGE');
    final r = await connection.postBytes(
      '$_root/write',
      bytes,
      contentType: 'application/json',
      timeout: _writeTimeout,
      followRedirects: false,
      maxResponseBytes: _maxReply,
    );
    _check(epoch);
    final v = _decode(r);
    if (v['unknown'] == true) return v;
    if (v['result'] is! Map<String, Object?>) throw const PawHostException('PAW_HOST_INVALID_RESULT');
    return v;
  }
}
