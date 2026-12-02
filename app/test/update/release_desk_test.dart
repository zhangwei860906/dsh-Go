import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/update/owner_approval.dart';
import 'package:dsh_app/update/paw_ios_release.dart';
import 'package:dsh_app/update/release_desk.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/composer_fakes.dart';

class _MemoryStorage implements OwnerKeyStorage {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _TrackingKey extends OwnerApprovalKey {
  _TrackingKey() : super(_MemoryStorage());

  int signatures = 0;

  @override
  Future<String> signCanonical(Map<String, Object?> payload) {
    signatures++;
    return super.signCanonical(payload);
  }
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
  Future<DshHttpResponse> postBytes(
    String path,
    List<int> bytes, {
    Map<String, String>? query,
    String contentType = 'application/octet-stream',
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
    DshHttpAbort? abort,
  }) async {
    expect(path, '/dsh-go/v1/paw-release/approve');
    expect(contentType, 'application/json');
    expect(followRedirects, isFalse);
    expect(maxResponseBytes, isNotNull);
    posted = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
    return postResponse ??
        _json(200, {
          'ticket': body['notice'] is Map ? (body['notice'] as Map)['ticket'] : 'a' * 64,
          'state': 'approved',
          'manifest_sha256': 'b' * 64,
        });
  }
}

DshHttpResponse _json(int status, Map<String, Object?> value) =>
    DshHttpResponse(status, 'application/json', Uint8List.fromList(utf8.encode(jsonEncode(value))));

Map<String, Object?> _notice({
  String sha = 'fixed',
  String device = 'iphone-16-pro-max',
  String? ticket,
  bool withHandoff = false,
  bool legacyInstall = false,
}) {
  final ticketId = ticket ?? 'a' * 64;
  final ones = '1' * 40;
  return {
    'ticket': ticketId,
    'manifest_sha256': sha == 'fixed' ? 'b' * 64 : sha,
    'owner_device_id': device,
    'release_id': 'dsh-go-paw-1.3.1-15',
    'version': '1.3.1+15',
    'notes': 'PAW workbench recovery',
    'installation': withHandoff || legacyInstall,
    'expected_interruption': 'one in-place upgrade, no data wipe',
    'sources': {'native': '1' * 40, 'trading': '2' * 40, 'workbench': '3' * 40},
    'operations': [
      {'operation': 'site.deploy', 'subject': 'site:$ones'},
      if (withHandoff || legacyInstall)
        {
          'operation': 'ios.install',
          'subject': 'ios:$ones',
          'target': _udid,
          if (withHandoff) 'artifact_sha256': 'c' * 64,
        },
    ],
  };
}

const _origin = 'https://release.example.test';
const _udid = '00008030-001C35E90290002E';
const _at = 1764569700;
final _manifestUrl = [_origin, 'dsh-go/v1/paw-release/install', 'a' * 64, 'A' * 43, 'manifest.plist'].join('/');

DateTime _now() => DateTime.fromMillisecondsSinceEpoch(_at * 1000);

Map<String, Object?> _handoff() => {
  'schema': 'paw.mobile.release.phone-handoff.v1',
  'type': 'ios_ad_hoc_ota',
  'ticket': 'a' * 64,
  'manifest_sha256': 'b' * 64,
  'artifact_sha256': 'c' * 64,
  'owner_device_id': 'iphone-16-pro-max',
  'target_device_udid': _udid,
  'version': '1.3.1+15',
  'expires_at': _at + 120,
  'manifest_url': _manifestUrl,
};

Map<String, Object?> _approved({Map<String, Object?>? handoff}) => {
  'ticket': 'a' * 64,
  'state': 'approved',
  'manifest_sha256': 'b' * 64,
  'installation_handoff': ?handoff,
};

void main() {
  test('remote wire calls the authenticated notice method and rejects non-object replies', () async {
    final carrier = FakeRpcCarrier({'settings/pawReleaseNotice': (_) => 'not a desk document'});
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);

    await expectLater(
      ReleaseDeskRemoteWire(client).getNotice(),
      throwsA(isA<ReleaseDeskException>().having((error) => error.code, 'code', 'PAW_RELEASE_INVALID_RESULT')),
    );
    final (method, args) = carrier.calls.single;
    expect(method, 'settings/pawReleaseNotice');
    expect(args, {'request': <String, Object?>{}});
  });

  test('a missing remote notice uses the same legacy host for both read and approval', () async {
    final carrier = FakeRpcCarrier({});
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final http = _FakeConnection()
      ..body = {
        'channel': 'dsh-go-paw-release',
        'notice': _notice(),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      };
    final transport = ReleaseDeskTransport(ReleaseDeskRemoteWire(client, legacyHttp: ReleaseDeskHttpWire(http)));
    final state = await transport.read();
    final key = _TrackingKey();
    await transport.approve(state.notice!, key: key, clock: _now);
    expect(key.signatures, 1);
    expect(http.posted!['ticket'], 'a' * 64);
    expect(carrier.calls.map((call) => call.$1), ['settings/pawReleaseNotice']);
  });

  test('an explicit remote authorization refusal does not fall back to HTTP', () async {
    final carrier = FakeRpcCarrier({
      'settings/pawReleaseNotice': (_) =>
          throw const DshRemoteException('DSH_ORIGINAL_CONNECTION_REQUIRED', 'owner required'),
    });
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final http = _FakeConnection()..body = {'channel': 'dsh-go-paw-release'};
    final wire = ReleaseDeskRemoteWire(client, legacyHttp: ReleaseDeskHttpWire(http));
    await expectLater(
      wire.getNotice(),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'DSH_ORIGINAL_CONNECTION_REQUIRED')),
    );
  });

  test('a remote approval error never submits again via legacy HTTP', () async {
    final carrier = FakeRpcCarrier({
      'settings/pawReleaseNotice': (_) => {
        'channel': 'dsh-go-paw-release',
        'notice': _notice(),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      },
      'settings/pawReleaseApprove': (_) => throw const DshHttpException(404, 'not served'),
    });
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final http = _FakeConnection();
    final transport = ReleaseDeskTransport(ReleaseDeskRemoteWire(client, legacyHttp: ReleaseDeskHttpWire(http)));
    final notice = (await transport.read()).notice!;
    final key = _TrackingKey();
    await expectLater(
      transport.approve(notice, key: key, clock: _now),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_REMOTE_METHOD_ABSENT')),
    );
    expect(key.signatures, 1);
    expect(http.posted, isNull);
    expect(carrier.calls.map((call) => call.$1), ['settings/pawReleaseNotice', 'settings/pawReleaseApprove']);
  });

  test('a remote drop after approval submission does not retry or return an installation handoff', () async {
    final carrier = FakeRpcCarrier({
      'settings/pawReleaseApprove': (_) => throw const DshTransportException('connection dropped'),
    });
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final key = _TrackingKey();
    final transport = ReleaseDeskTransport(ReleaseDeskRemoteWire(client), installOrigin: _origin);

    await expectLater(
      transport.approve(ReleaseNotice.fromJson(_notice(withHandoff: true)), key: key, clock: _now),
      throwsA(isA<ReleaseDeskException>().having((error) => error.code, 'code', 'PAW_RELEASE_REMOTE_FAILED')),
    );
    expect(key.signatures, 1);
    expect(carrier.calls.map((call) => call.$1), ['settings/pawReleaseApprove']);
    final request = carrier.calls.single.$2['request'] as Map;
    expect(request['ticket'], 'a' * 64);
    expect((request['approval'] as Map)['payload'], containsPair('manifest_sha256', 'b' * 64));
  });

  test('an unconfigured remote iOS approval signs nothing and never contacts the desk', () async {
    final carrier = FakeRpcCarrier({});
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final key = _TrackingKey();
    final transport = ReleaseDeskTransport(ReleaseDeskRemoteWire(client), installOrigin: '');

    await expectLater(
      transport.approve(ReleaseNotice.fromJson(_notice(withHandoff: true)), key: key, clock: _now),
      throwsA(
        isA<ReleaseDeskException>().having((error) => error.code, 'code', 'PAW_RELEASE_INSTALL_ORIGIN_UNCONFIGURED'),
      ),
    );
    expect(key.signatures, 0);
    expect(carrier.calls, isEmpty);
  });

  test('remote approval with a pinned origin returns only the verified iOS handoff', () async {
    final carrier = FakeRpcCarrier({'settings/pawReleaseApprove': (_) => _approved(handoff: _handoff())});
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final result = await ReleaseDeskTransport(
      ReleaseDeskRemoteWire(client),
      installOrigin: _origin,
    ).approve(ReleaseNotice.fromJson(_notice(withHandoff: true)), key: _TrackingKey(), clock: _now);
    expect(result.installationHandoff?.manifest.toString(), _manifestUrl);
    expect(carrier.calls.map((call) => call.$1), ['settings/pawReleaseApprove']);
  });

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
        'notice': _notice(withHandoff: true),
        'offer': {'ticket': 'a' * 64, 'state': 'ready'},
      };
    final state = await ReleaseDeskTransport(connection).read();
    expect(state.offer!.state, 'ready');
    final notice = state.notice!;
    expect(notice.ticket, 'a' * 64);
    expect(notice.ownerDeviceId, 'iphone-16-pro-max');
    expect(notice.version, '1.3.1+15');
    expect(notice.installation, isTrue);
    expect(notice.operations.map((op) => op.operation), ['site.deploy', 'ios.install']);
  });

  test('an approved offer has no notice to approve again', () async {
    final connection = _FakeConnection()
      ..body = {
        'channel': 'dsh-go-paw-release',
        'notice': null,
        'offer': {
          'ticket': 'a' * 64,
          'state': 'approved',
          'release_id': 'dsh-go-paw-1.3.1-16',
          'version': '1.3.1+16',
          'manifest_sha256': 'b' * 64,
          'owner_device_id': 'iphone-16-pro-max',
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
    final record = await ReleaseDeskTransport(connection).approve(state.notice!, key: approvalKey, clock: _now);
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
  test('a mixed manifest may hand off its one reviewed iOS install', () async {
    final connection = _FakeConnection()..postResponse = _json(200, _approved(handoff: _handoff()));
    final transport = ReleaseDeskTransport(connection, installOrigin: _origin);
    final record = await transport.approve(
      ReleaseNotice.fromJson(_notice(withHandoff: true)),
      key: OwnerApprovalKey(_MemoryStorage()),
      clock: _now,
    );
    final handoff = record.installationHandoff!;
    expect(handoff.manifest.toString(), _manifestUrl);
    expect(handoff.isExpiredAt(_now()), isFalse);
    final installer = pawIosInstallerUri(handoff.manifest);
    expect(installer.toString(), startsWith('itms-services://?'));
    expect(installer.queryParameters, {'action': 'download-manifest', 'url': _manifestUrl});
  });

  test('a service-only notice can be approved with no iOS origin or handoff', () async {
    final connection = _FakeConnection()..postResponse = _json(200, _approved());
    final record = await ReleaseDeskTransport(connection)
        .approve(ReleaseNotice.fromJson(_notice()), key: OwnerApprovalKey(_MemoryStorage()), clock: _now);
    expect(record.installationHandoff, isNull);
  });

  for (final origin in ['', 'http://release.example.test', 'https://release.example.test/untrusted']) {
    test('an invalid install origin is refused before signing or posting: $origin', () async {
      final connection = _FakeConnection();
      final key = _TrackingKey();
      await expectLater(
        ReleaseDeskTransport(
          connection,
          installOrigin: origin,
        ).approve(ReleaseNotice.fromJson(_notice(withHandoff: true)), key: key, clock: _now),
        throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_INSTALL_ORIGIN_UNCONFIGURED')),
      );
      expect(key.signatures, 0);
      expect(connection.posted, isNull);
    });
  }

  test('a legacy iOS install without artifact binding never signs or posts', () async {
    final connection = _FakeConnection();
    final key = _TrackingKey();
    await expectLater(
      ReleaseDeskTransport(
        connection,
        installOrigin: _origin,
      ).approve(ReleaseNotice.fromJson(_notice(legacyInstall: true)), key: key, clock: _now),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_INSTALL_NOT_PHONE_BOUND')),
    );
    expect(key.signatures, 0);
    expect(connection.posted, isNull);
  });

  for (final (description, installation, withHandoff, duplicate) in [
    ('an install operation with installation=false', false, true, false),
    ('installation=true without any install operation', true, false, false),
    ('more than one install operation', true, true, true),
  ]) {
    test('refuses $description before signing or posting', () async {
      final connection = _FakeConnection();
      final key = _TrackingKey();
      final document = _notice(withHandoff: withHandoff)..['installation'] = installation;
      if (duplicate) {
        final operations = document['operations'] as List<Object?>;
        operations.add(operations.last);
      }
      await expectLater(
        ReleaseDeskTransport(
          connection,
          installOrigin: _origin,
        ).approve(ReleaseNotice.fromJson(document), key: key, clock: _now),
        throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_INSTALL_NOTICE_MISMATCH')),
      );
      expect(key.signatures, 0);
      expect(connection.posted, isNull);
    });
  }

  for (final (field, replacement) in [
    ('ticket', '0' * 64),
    ('manifest_sha256', '0' * 64),
    ('artifact_sha256', '0' * 64),
    ('owner_device_id', 'another-phone'),
    ('target_device_udid', '00008030-001C35E90290002F'),
    ('version', '1.3.1+14'),
    ('schema', 'paw.mobile.release.phone-handoff.v2'),
    ('type', 'external_url'),
    ('expires_at', _at),
    ('expires_at', _at + 181),
    ('manifest_url', _manifestUrl.replaceFirst('https:', 'http:')),
    ('manifest_url', _manifestUrl.replaceFirst('release.example.test', 'other.example.test')),
    ('manifest_url', _manifestUrl.replaceFirst('release.example.test', 'release.example.test:444')),
    ('manifest_url', _manifestUrl.replaceFirst('https://', 'https://release.example.test@')),
    ('manifest_url', _manifestUrl.replaceFirst('https://', 'https://@')),
    ('manifest_url', _manifestUrl.replaceFirst('a' * 64, '0' * 64)),
    ('manifest_url', _manifestUrl.replaceFirst('A' * 43, 'A' * 42)),
    ('manifest_url', _manifestUrl.replaceFirst('A' * 43, ['A' * 42, 'B'].join())),
    ('manifest_url', _manifestUrl.replaceFirst('A' * 43, ['%41', 'A' * 42].join())),
    ('manifest_url', '$_manifestUrl?next=other'),
    ('manifest_url', '$_manifestUrl#other'),
  ]) {
    test('refuses substituted handoff field $field=$replacement', () async {
      final document = _handoff()..[field] = replacement;
      final connection = _FakeConnection()..postResponse = _json(200, _approved(handoff: document));
      await expectLater(
        ReleaseDeskTransport(connection, installOrigin: _origin).approve(
          ReleaseNotice.fromJson(_notice(withHandoff: true)),
          key: OwnerApprovalKey(_MemoryStorage()),
          clock: _now,
        ),
        throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_HANDOFF_INVALID')),
      );
    });
  }

  test('rejects a replayed old handoff that expires before this approval response arrives', () async {
    final connection = _FakeConnection()..postResponse = _json(200, _approved(handoff: _handoff()));
    var callCount = 0;
    DateTime clock() => _now().add(Duration(seconds: callCount++ == 0 ? 60 : 120));
    await expectLater(
      ReleaseDeskTransport(connection, installOrigin: _origin).approve(
        ReleaseNotice.fromJson(_notice(withHandoff: true)),
        key: OwnerApprovalKey(_MemoryStorage()),
        clock: clock,
      ),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_HANDOFF_INVALID')),
    );
  });

  test('a configured iOS approval with an absent handoff is refused', () async {
    final connection = _FakeConnection()..postResponse = _json(200, _approved());
    await expectLater(
      ReleaseDeskTransport(connection, installOrigin: _origin).approve(
        ReleaseNotice.fromJson(_notice(withHandoff: true)),
        key: OwnerApprovalKey(_MemoryStorage()),
        clock: _now,
      ),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_HANDOFF_MISSING')),
    );
    expect(connection.posted, isNotNull);
  });

  test('a service-only approval cannot return an iOS handoff', () async {
    final connection = _FakeConnection()..postResponse = _json(200, _approved(handoff: _handoff()));
    await expectLater(
      ReleaseDeskTransport(
        connection,
        installOrigin: _origin,
      ).approve(ReleaseNotice.fromJson(_notice()), key: OwnerApprovalKey(_MemoryStorage()), clock: _now),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_HANDOFF_INVALID')),
    );
  });

  test('approval receipts must still match the reviewed ticket and digest', () async {
    final document = _approved()..['ticket'] = '0' * 64;
    final connection = _FakeConnection()..postResponse = _json(200, document);
    await expectLater(
      ReleaseDeskTransport(connection)
          .approve(ReleaseNotice.fromJson(_notice()), key: OwnerApprovalKey(_MemoryStorage()), clock: _now),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_APPROVAL_RESULT_INVALID')),
    );
  });

  test('a host change while signing cannot send an approval', () async {
    final connection = _FakeConnection();
    var checks = 0;
    await expectLater(
      ReleaseDeskTransport(connection).approve(
        ReleaseNotice.fromJson(_notice()),
        key: OwnerApprovalKey(_MemoryStorage()),
        clock: _now,
        canSubmit: () => checks++ == 0,
      ),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_HOST_CHANGED')),
    );
    expect(connection.posted, isNull);
  });

  test('a ready offer must refer to exactly the notice shown for approval', () async {
    final connection = _FakeConnection()
      ..body = {
        'notice': _notice(),
        'offer': {'ticket': '0' * 64, 'state': 'ready'},
      };
    await expectLater(
      ReleaseDeskTransport(connection).read(),
      throwsA(isA<ReleaseDeskException>().having((e) => e.code, 'code', 'PAW_RELEASE_OFFER_INVALID')),
    );
    expect(connection.posted, isNull);
  });
}
