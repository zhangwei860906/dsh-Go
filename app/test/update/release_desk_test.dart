import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/update/owner_approval.dart';
import 'package:dsh_app/update/release_desk.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryStorage implements OwnerKeyStorage {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _FakeConnection extends DshConnection {
  _FakeConnection() : super(Uri.parse('http://127.0.0.1:1'));

  Map<String, Object?> body = const {};
  Map<String, Object?>? posted;
  DshHttpResponse? postResponse;

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async {
    expect(path, '/dsh-go/v1/paw-release/notice');
    expect(followRedirects, false);
    expect(maxResponseBytes, isNotNull);
    return _json(200, body);
  }

  @override
  Future<DshHttpResponse> postJson(String path, Object? body, {Duration? timeout}) async {
    expect(path, '/dsh-go/v1/paw-release/approve');
    posted = (body as Map).cast<String, Object?>();
    return postResponse ??
        _json(200, {
          'ticket': this.body['notice'] is Map ? (this.body['notice'] as Map)['ticket'] : 'a' * 64,
          'state': 'approved',
          'manifest_sha256': 'b' * 64,
        });
  }
}

DshHttpResponse _json(int status, Map<String, Object?> value) =>
    DshHttpResponse(status, 'application/json', Uint8List.fromList(utf8.encode(jsonEncode(value))));

Map<String, Object?> _notice({String sha = 'fixed', String device = 'iphone-16-pro-max', String? ticket}) {
  final ticketId = ticket ?? 'a' * 64;
  final ones = '1' * 40;
  return {
    'ticket': ticketId,
    'manifest_sha256': sha == 'fixed' ? 'b' * 64 : sha,
    'owner_device_id': device,
    'release_id': 'dsh-go-paw-1.3.1-15',
    'version': '1.3.1+15',
    'notes': 'PAW workbench recovery',
    'installation': true,
    'expected_interruption': 'one in-place upgrade, no data wipe',
    'sources': {'native': '1' * 40, 'trading': '2' * 40, 'workbench': '3' * 40},
    'operations': [
      {'operation': 'ios.install', 'subject': 'ios:$ones'},
    ],
  };
}

void main() {
  test('install_url is read only from the signed HTTPS note', () {
    expect(installUrlFromNotes('x install_url: https://example.test/a?b=1 end'),
        'https://example.test/a?b=1');
    expect(installUrlFromNotes('install_url: http://example.test/a'), isNull);
    expect(installUrlFromNotes('no url here'), isNull);
  });
  test('reads the one offer and its notice', () async {
    final connection = _FakeConnection()
      ..body = {
        'channel': 'dsh-go-paw-release',
        'notice': _notice(),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      };
    final state = await ReleaseDeskTransport(connection).read();
    expect(state.offer!.state, 'ready');
    final notice = state.notice!;
    expect(notice.ticket, 'a' * 64);
    expect(notice.ownerDeviceId, 'iphone-16-pro-max');
    expect(notice.version, '1.3.1+15');
    expect(notice.installation, isTrue);
    expect(notice.operations.single.operation, 'ios.install');
  });

  test('an approved offer has no notice to approve again', () async {
    final connection = _FakeConnection()
      ..body = {
        'channel': 'dsh-go-paw-release',
        'notice': null,
        'offer': {
          'ticket': 'a' * 64, 'state': 'approved',
          'release_id': 'dsh-go-paw-1.3.1-16', 'version': '1.3.1+16',
          'manifest_sha256': 'b' * 64, 'owner_device_id': 'iphone-16-pro-max',
        },
      };
    final state = await ReleaseDeskTransport(connection).read();
    expect(state.notice, isNull);
    expect(state.offer!.state, 'approved');
    expect(state.offer!.releaseId, 'dsh-go-paw-1.3.1-16');
    expect(state.offer!.version, '1.3.1+16');
    expect(state.offer!.manifestSha256, 'b' * 64);
    expect(state.offer!.ownerDeviceId, 'iphone-16-pro-max');
  });

  test('approve signs exactly the notice the desk published', () async {
    final connection = _FakeConnection()
      ..body = {
        'notice': _notice(),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      };
    final approvalKey = OwnerApprovalKey(_MemoryStorage());
    final state = await ReleaseDeskTransport(connection).read();
    final record = await ReleaseDeskTransport(connection)
        .approve(state.notice!, key: approvalKey, now: DateTime.fromMillisecondsSinceEpoch(1764569700000));
    expect(record.state, 'approved');
    final posted = connection.posted!;
    expect(posted['ticket'], 'a' * 64);
    final approval = (posted['approval'] as Map).cast<String, Object?>();
    final payload = (approval['payload'] as Map).cast<String, Object?>();
    expect(payload['manifest_sha256'], 'b' * 64);
    expect(payload['owner_device_id'], 'iphone-16-pro-max');
    expect(payload['issued_at'], 1764569700);
    expect(payload['expires_at'], 1764569700 + 600);
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(payload['nonce'] as String), isTrue);
    expect(await approvalKey.verifyCanonical(payload, approval['signature'] as String), isTrue);
  });

  test('a desk refusal keeps its code and is not retried', () async {
    final connection = _FakeConnection()
      ..body = {
        'notice': _notice(),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      }
      ..postResponse = _json(409, {'code': 'PAW_DESK_APPROVAL_ALREADY_BOUND'});
    final state = await ReleaseDeskTransport(connection).read();
    final transport = ReleaseDeskTransport(connection);
    await expectLater(
      transport.approve(state.notice!, key: OwnerApprovalKey(_MemoryStorage())),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_DESK_APPROVAL_ALREADY_BOUND')),
    );
    expect(connection.posted, isNotNull);
  });

  test('a notice with the wrong digest is refused before signing', () async {
    final connection = _FakeConnection()
      ..body = {
        'notice': _notice(sha: 'not-a-digest'),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      };
    await expectLater(
      ReleaseDeskTransport(connection).read(),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_NOTICE_INVALID')),
    );
    expect(connection.posted, isNull);
  });
}
