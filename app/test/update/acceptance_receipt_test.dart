import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/update/acceptance_receipt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _ticket = 'a' * 64;
final _manifest = 'b' * 64;
const _observedAt = '2026-12-01T08:00:00.000Z';

AcceptanceCheck _check(
  String kind, {
  String? evidence,
  String hostKind = 'local',
  String hostId = 'local',
  String observedAt = _observedAt,
}) => AcceptanceCheck(
  kind: kind,
  observedAt: observedAt,
  hostKind: hostKind,
  hostId: hostId,
  evidenceSha256: evidence ?? 'c' * 64,
);

Map<String, AcceptanceCheck> _checks({List<String> kinds = acceptanceCheckKinds}) => {
  for (final kind in kinds) kind: _check(kind),
};

AcceptanceReceipt _receipt({
  String? ticket,
  String releaseId = 'dsh-go-paw-1.3.1-15',
  String version = '1.3.1+15',
  String ownerDeviceId = 'iphone-16-pro-max',
  String? manifestSha256,
  String observedAt = _observedAt,
  Map<String, AcceptanceCheck>? checks,
}) => AcceptanceReceipt.build(
  ticket: ticket ?? _ticket,
  releaseId: releaseId,
  version: version,
  ownerDeviceId: ownerDeviceId,
  manifestSha256: manifestSha256 ?? _manifest,
  observedAt: observedAt,
  checks: checks ?? _checks(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('canonical JSON', () {
    test('sorts keys, stays compact and is stable across insertion order', () {
      final first = {
        'z': 1,
        'a': {'y': 2, 'b': 3},
      };
      final second = {
        'a': {'b': 3, 'y': 2},
        'z': 1,
      };
      expect(canonicalJsonEncode(first), '{"a":{"b":3,"y":2},"z":1}');
      expect(canonicalJsonEncode(first), canonicalJsonEncode(second));
    });
  });

  group('AcceptanceReceipt', () {
    test('accepts a fully populated receipt and emits the fixed schema', () {
      final receipt = _receipt();
      final json = receipt.toJson();

      expect(json['schema'], 'paw.mobile.release.device-receipt.v1');
      expect(json['ticket'], _ticket);
      expect(json['release_id'], 'dsh-go-paw-1.3.1-15');
      expect(json['version'], '1.3.1+15');
      expect(json['device'], 'iphone-16-pro-max');
      expect(json['observed_at'], _observedAt);
      expect(json['manifest_sha256'], _manifest);
      expect((json['checks'] as Map).keys.toSet(), {'local', 'ssh', 'relay', 'history'});
      for (final value in (json['checks'] as Map).values) {
        final check = value as Map;
        expect(check['result'], 'PASS');
        expect(check['evidence_sha256'], 'c' * 64);
      }
    });

    test('is deterministic regardless of check insertion order', () {
      final forward = _receipt(checks: _checks());
      final reverse = _receipt(checks: _checks(kinds: acceptanceCheckKinds.reversed.toList()));
      expect(forward.canonicalJson, reverse.canonicalJson);
      expect(forward.digestSha256, reverse.digestSha256);
      expect(forward.digestSha256, hasLength(64));
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(forward.digestSha256), isTrue);
    });

    test('exports only the checks this release recorded', () {
      final partial = _receipt(checks: _checks(kinds: const ['local', 'history']));
      expect(partial.toJson()['checks'], hasLength(2));
      expect((partial.toJson()['checks']! as Map).keys, ['local', 'history']);
      // The bytes stay stable when the same subset is built in another order.
      final reversed = _receipt(checks: _checks(kinds: const ['history', 'local']));
      expect(partial.canonicalJson, reversed.canonicalJson);
    });

    test('refuses an empty check set', () {
      expect(
        () => _receipt(checks: {}),
        throwsA(isA<AcceptanceReceiptError>()),
      );
    });

    test('refuses a check that is not a channel', () {
      expect(
        () => _receipt(checks: {'bogus': _check('bogus')}),
        throwsA(isA<AcceptanceReceiptError>()),
      );
    });

    test('refuses a check without a 64-hex evidence hash', () {
      for (final evidence in ['', 'not-a-hash', 'c' * 63, 'C' * 64]) {
        final checks = _checks()..['local'] = _check('local', evidence: evidence);
        expect(
          () => _receipt(checks: checks),
          throwsA(isA<AcceptanceReceiptError>()),
          reason: 'evidence "$evidence" must not become a PASS',
        );
      }
    });

    test('refuses a ticket, manifest, version or owner id off contract', () {
      expect(() => _receipt(ticket: 'a' * 63), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(ticket: 'A' * 64), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(manifestSha256: 'b' * 63), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(version: '1.3.1'), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(version: 'v1.3.1+15'), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(ownerDeviceId: ''), throwsA(isA<AcceptanceReceiptError>()));
      expect(() => _receipt(ownerDeviceId: ' has space'), throwsA(isA<AcceptanceReceiptError>()));
    });

    test('refuses an observed_at that is not ISO-8601', () {
      expect(() => _receipt(observedAt: 'today'), throwsA(isA<AcceptanceReceiptError>()));
    });

    test('writes device-receipt-<ticket>.json atomically', () async {
      final directory = await Directory.systemTemp.createTemp('acceptance-receipt-');
      addTearDown(() => directory.delete(recursive: true));
      final receipt = _receipt();

      final file = await receipt.writeToDirectory(directory);
      expect(file.path, endsWith('device-receipt-$_ticket.json'));
      expect(await file.exists(), isTrue);
      final decoded = jsonDecode(await file.readAsString());
      expect(decoded, receipt.toJson());
      expect(directory.listSync().map((entity) => entity.path.split('/').last), ['device-receipt-$_ticket.json']);
    });
  });

  group('AcceptanceCheck.capture', () {
    test('hashes canonical evidence and binds it to the ticket', () {
      final at = DateTime.utc(2026, 12, 1, 8);
      final local = AcceptanceCheck.capture(
        ticket: _ticket,
        kind: 'local',
        hostKind: 'local',
        hostId: 'local',
        observedAt: at,
      );
      final relay = AcceptanceCheck.capture(
        ticket: _ticket,
        kind: 'relay',
        hostKind: 'relay',
        hostId: 'home-mac',
        observedAt: at,
        path: 'p2p',
      );
      final history = AcceptanceCheck.capture(
        ticket: _ticket,
        kind: 'history',
        hostKind: 'relay',
        hostId: 'home-mac',
        observedAt: at,
        sessionCount: 3,
      );
      final otherTicket = AcceptanceCheck.capture(
        ticket: 'd' * 64,
        kind: 'local',
        hostKind: 'local',
        hostId: 'local',
        observedAt: at,
      );

      expect(local.observedAt, '2026-12-01T08:00:00.000Z');
      expect(local.evidenceSha256, isNot(relay.evidenceSha256));
      expect(relay.evidenceSha256, isNot(history.evidenceSha256));
      expect(local.evidenceSha256, isNot(otherTicket.evidenceSha256));
      expect(local.evidenceSha256, hasLength(64));
    });
  });

  group('AcceptanceCheckStore', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('replaces a re-recorded kind and keeps the other checks', () async {
      final store = AcceptanceCheckStore();
      final first = _check('local', evidence: '1' * 64);
      final second = _check('local', evidence: '2' * 64);
      await store.record(_ticket, first);
      await store.record(_ticket, _check('history'));
      await store.record(_ticket, second);

      final checks = await store.read(_ticket);
      expect(checks.keys.toSet(), {'local', 'history'});
      expect(checks['local']!.evidenceSha256, '2' * 64);
    });

    test('a different ticket starts fresh', () async {
      final store = AcceptanceCheckStore();
      await store.record(_ticket, _check('local'));
      expect(await store.read('d' * 64), isEmpty);
      expect((await store.read(_ticket)).keys, ['local']);
    });
  });
}
