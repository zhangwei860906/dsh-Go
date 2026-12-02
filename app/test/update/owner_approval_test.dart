import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_app/update/acceptance_receipt.dart';
import 'package:dsh_app/update/owner_approval.dart';

class _MemoryStorage implements OwnerKeyStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

Map<String, Object?> _payload({
  String device = 'iphone-16-pro-max',
  String nonce = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  int issuedAt = 1764569700,
  int expiresAt = 1764570000,
}) => ownerApprovalPayload(
  manifestSha256: 'a' * 64,
  ownerDeviceId: device,
  nonce: nonce,
  issuedAt: issuedAt,
  expiresAt: expiresAt,
);

void main() {
  test('signed evidence verifies with OpenSSL but cannot authorize a release', () async {
    final temp = await Directory.systemTemp.createTemp('paw-device-evidence-');
    addTearDown(() => temp.delete(recursive: true));
    final storage = _MemoryStorage();
    final key = OwnerApprovalKey(storage);
    await expectLater(key.signDeviceEvidenceDigest('a' * 64), throwsA(isA<OwnerApprovalError>()));
    expect(storage.values, isEmpty);
    final pub = await File('${temp.path}/pub.pem').writeAsString(await key.publicKeyPem());
    final now = DateTime.now().toUtc();
    final ticket = 'a' * 64;
    AcceptanceReceipt build(DateTime observed) => AcceptanceReceipt.build(
      ticket: ticket,
      releaseId: 'r',
      version: '1.3.1+29',
      ownerDeviceId: 'd',
      manifestSha256: 'b' * 64,
      observedAt: canonicalTimestamp(now),
      checks: {
        'ssh': AcceptanceCheck.capture(
          ticket: ticket,
          kind: 'ssh',
          hostKind: 'ssh',
          hostId: 'studio',
          observedAt: observed,
        ),
      },
    );
    final receipt = build(now.subtract(const Duration(seconds: 1)));
    await expectLater(receipt.writeSignedToDirectory(temp, '1.3.1+28', key), throwsA(isA<AcceptanceReceiptError>()));
    await expectLater(
      build(now.subtract(const Duration(minutes: 3))).writeSignedToDirectory(temp, '1.3.1+29', key),
      throwsA(isA<AcceptanceReceiptError>()),
    );
    final file = await receipt.writeSignedToDirectory(temp, '1.3.1+29', key);
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final attestation = data.remove('device_attestation') as Map<String, dynamic>;
    expect(data['running_version'], '1.3.1+29');
    expect(data['checks']['ssh']['observed_at'], receipt.checks['ssh']!.observedAt);
    final sig = await File('${temp.path}/signature').writeAsBytes(base64Decode(attestation['signature'] as String));
    final msg = File('${temp.path}/msg');
    Future<int> verify(String text) async {
      await msg.writeAsString(text);
      return (await Process.run('/usr/bin/openssl', [
        'dgst',
        '-sha256',
        '-verify',
        pub.path,
        '-signature',
        sig.path,
        msg.path,
      ])).exitCode;
    }

    String signed() => '$deviceEvidenceSignatureSchema\n${sha256HexOfText(canonicalJsonEncode(data))}';
    expect(await verify(signed()), 0);
    expect(await verify(utf8.decode(canonicalOwnerApproval(_payload()))), isNot(0));
    data['running_version'] = '1.3.1+28';
    expect(await verify(signed()), isNot(0));
  });

  test('keeps one key across instances and reports the same public key', () async {
    final storage = _MemoryStorage();
    final first = OwnerApprovalKey(storage);
    final second = OwnerApprovalKey(storage);
    expect(await first.publicKeyPem(), await second.publicKeyPem());
    expect(storage.values, contains(ownerApprovalStorageKey));
    expect(await first.keyId(), hasLength(64));
  });

  test('exports a 91-byte SubjectPublicKeyInfo with the P-256 OID', () async {
    final key = OwnerApprovalKey(_MemoryStorage());
    final pem = await key.publicKeyPem();
    expect(pem, startsWith('-----BEGIN PUBLIC KEY-----\n'));
    expect(pem, endsWith('-----END PUBLIC KEY-----\n'));
    final der = base64Decode(
      pem.replaceAll('-----BEGIN PUBLIC KEY-----', '').replaceAll('-----END PUBLIC KEY-----', '').replaceAll('\n', ''),
    );
    expect(der, hasLength(91));
    expect(der.sublist(0, 26), [
      0x30,
      0x59,
      0x30,
      0x13,
      0x06,
      0x07,
      0x2a,
      0x86,
      0x48,
      0xce,
      0x3d,
      0x02,
      0x01,
      0x06,
      0x08,
      0x2a,
      0x86,
      0x48,
      0xce,
      0x3d,
      0x03,
      0x01,
      0x07,
      0x03,
      0x42,
      0x00,
    ]);
    expect(der[26], 0x04, reason: 'uncompressed point prefix');
  });

  test('signs the fixed payload and verifies it with the same key', () async {
    final key = OwnerApprovalKey(_MemoryStorage());
    final payload = _payload();
    final signature = await key.signCanonical(payload);
    expect(base64Decode(signature), isNotEmpty);
    expect(await key.verifyCanonical(payload, signature), isTrue);
    expect(await key.verifyCanonical(_payload(nonce: 'c' * 64), signature), isFalse);
  });

  test('canonical bytes match Python json.dumps(sort_keys, separators, ensure_ascii=False)', () {
    final canonical = utf8.decode(canonicalOwnerApproval(_payload()));
    expect(
      canonical,
      '{"expires_at":1764570000,"issued_at":1764569700,'
      '"manifest_sha256":"${'a' * 64}",'
      '"nonce":"${'b' * 64}",'
      '"owner_device_id":"iphone-16-pro-max",'
      '"schema":"paw.mobile.release.owner-approval.v1"}',
    );
    expect(canonical.contains(' '), isFalse);
    expect(canonical.contains('\n'), isFalse);
  });

  test('refuses payloads the authority would refuse', () {
    expect(() => _payload(nonce: 'abc'), throwsA(isA<OwnerApprovalError>()));
    expect(() => _payload(device: '含中文'), throwsA(isA<OwnerApprovalError>()));
    expect(() => _payload(issuedAt: 1764570000, expiresAt: 1764570001 + 901), throwsA(isA<OwnerApprovalError>()));
    expect(
      () => ownerApprovalPayload(
        manifestSha256: 'not-hex',
        ownerDeviceId: 'iphone',
        nonce: 'b' * 64,
        issuedAt: 1,
        expiresAt: 2,
      ),
      throwsA(isA<OwnerApprovalError>()),
    );
    expect(() => canonicalOwnerApproval({..._payload(), 'extra': 1}), throwsA(isA<OwnerApprovalError>()));
  });

  test('DER signature round-trips', () {
    final der = encodeDerSignature(BigInt.parse('80', radix: 16), BigInt.one);
    final (r, s) = decodeDerSignature(der);
    expect(r, BigInt.parse('80', radix: 16));
    expect(s, BigInt.one);
    // 0x80 has its high bit set, so it needs a leading zero byte.
    expect(der, [0x30, 0x07, 0x02, 0x02, 0x00, 0x80, 0x02, 0x01, 0x01]);
  });

  // Writes the material for the Mac-side cross-check: the release authority
  // recomputes the manifest digest, compares canonical bytes, and runs openssl
  // with the enrolled public key. Keys are in sorted order at every level so
  // `jsonEncode` here is byte-identical to Python's
  // `json.dumps(sort_keys=True, separators=(',', ':'))`.
  test('writes an authority-verifiable fixture for one real manifest', () async {
    final manifest = <String, Object?>{
      'acceptance': {
        'channels': ['local', 'ssh', 'relay'],
        'history': 'PASS',
        'regression': 'PASS',
      },
      'operations': [
        {
          'artifact_sha256': '27ef033c1c24aea9b5501d3e7fbbed6c44659eaafda3555c7089be5efd455556',
          'operation': 'ios.install',
          'subject': 'ios:8870437850d4b030114f2df6fc4867bc244564b1',
          'target': 'com.zhangwei.dshgo.pawtest',
        },
      ],
      'release_id': 'dsh-go-paw-1.3.1-15',
      'schema': 'paw.mobile.release.manifest.v1',
      'sources': {
        'native': '8870437850d4b030114f2df6fc4867bc244564b1',
        'trading': 'a736b9a0ba5a5c198378f2158c52dbd7acdc64d7',
        'workbench': '740de93561efdcabb383dcbbd56808e29e0bc619',
      },
    };
    final manifestBytes = utf8.encode(jsonEncode(manifest));
    final digest = crypto.sha256.convert(manifestBytes).toString();
    final payload = ownerApprovalPayload(
      manifestSha256: digest,
      ownerDeviceId: 'iphone-16-pro-max',
      nonce: 'b' * 64,
      issuedAt: 1764569700,
      expiresAt: 1764570000,
    );
    final key = OwnerApprovalKey(_MemoryStorage());
    final directory = Directory('/tmp/paw-owner-approval-fixture');
    directory.createSync(recursive: true);
    File('${directory.path}/manifest.json').writeAsStringSync(jsonEncode(manifest));
    File('${directory.path}/payload.json').writeAsStringSync(jsonEncode(payload));
    File('${directory.path}/pub.pem').writeAsStringSync(await key.publicKeyPem());
    File('${directory.path}/message.bin').writeAsBytesSync(canonicalOwnerApproval(payload));
    File('${directory.path}/signature.bin').writeAsBytesSync(base64Decode(await key.signCanonical(payload)));
    File('${directory.path}/key-id.txt').writeAsStringSync(await key.keyId());
  });
}
