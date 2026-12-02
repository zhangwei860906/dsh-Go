import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/update/automatic_channel_receipt.dart';
import 'package:dsh_app/ui/settings/release_owner_key_dialog.dart';
import 'package:dsh_app/update/owner_approval.dart';
import 'package:dsh_app/diagnostics/diagnostics_channel.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/update/release_desk.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/update/channel_acceptance_page.dart';
import 'package:dsh_app/ui/update/release_upgrade_page.dart';
import 'package:dsh_app/update/acceptance_receipt.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_fonts.dart';

final _ticket = 'a' * 64;

class _FakeDesk extends DshConnection {
  _FakeDesk({this.approvedOnly = false}) : super(Uri.parse('http://127.0.0.1:1'));

  final bool approvedOnly;

  Map<String, Object?> get _notice => {
    'ticket': _ticket,
    'manifest_sha256': 'b' * 64,
    'owner_device_id': 'iphone-16-pro-max',
    'release_id': 'dsh-go-paw-1.3.1-15',
    'version': '1.3.1+15',
    'notes': 'PAW workbench recovery',
    'installation': true,
    'expected_interruption': 'one in-place upgrade, no data wipe',
    'sources': {'native': '1' * 40, 'trading': '2' * 40, 'workbench': '3' * 40},
    'operations': [
      {'operation': 'ios.install', 'subject': 'ios:${'1' * 40}'},
    ],
  };

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async => DshHttpResponse(
    200,
    'application/json',
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'channel': 'dsh-go-paw-release',
          'notice': approvedOnly ? null : _notice,
          'offer': {
            'ticket': _ticket,
            'state': approvedOnly ? 'approved' : 'ready',
            if (approvedOnly) ...{
              'release_id': 'dsh-go-paw-1.3.1-15',
              'version': '1.3.1+15',
              'manifest_sha256': 'b' * 64,
              'owner_device_id': 'iphone-16-pro-max',
            },
          },
        }),
      ),
    ),
  );
}

class _Diagnostics extends DiagnosticsChannel {
  @override
  Future<NativeDiagnostics> info() async => const NativeDiagnostics(app: {'versionName': '1.3.1', 'versionCode': 15});
}

class _Host extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;

  @override
  void select(HostRef host) => state = host;
}

class _Local extends LocalConnectionController {
  _Local(this.connection);

  final HostConnection? connection;

  @override
  Future<HostConnection?> build() async => connection;
}

class _Sessions extends SessionsController {
  _Sessions(this.rows);

  final List<SessionSummary> rows;

  @override
  Future<List<SessionSummary>> build() async => rows;
}

HostConnection _connection() => HostConnection(
  client: DshClient(DshConnection(Uri.parse('http://127.0.0.1:9'))),
  isLocal: true,
  kind: HostKind.local,
  hostId: 'local',
);

SessionSummary _session(String id) => SessionSummary(
  sessionId: id,
  updatedAt: DateTime.utc(2026, 12, 1),
  running: false,
  blank: false,
  agentAvailable: true,
);

AcceptanceCheck _check(String kind) => _capture(kind);

AcceptanceCheck _capture(String kind) => AcceptanceCheck.capture(
  ticket: _ticket,
  kind: kind,
  hostKind: 'local',
  hostId: 'local',
  observedAt: DateTime.utc(2026, 12, 1, 8),
  sessionCount: kind == 'history' ? 1 : null,
);

/// Bounded pumping: page loads are async, but an unexpected indefinite frame
/// loop (a stuck spinner) should fail the assertion instead of the whole run.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder _status(String kind, String text) =>
    find.descendant(of: find.byKey(ValueKey('acceptance-$kind')), matching: find.text(text));

OutlinedButton _exportButton(WidgetTester tester) =>
    tester.widget<OutlinedButton>(find.byKey(const ValueKey('acceptance-export')));

class _KeyStorage implements OwnerKeyStorage {
  String? value;
  @override
  Future<String?> read(String name) async => value;
  @override
  Future<void> write(String name, String value) async => this.value = value;
}

class _StartupWire implements ReleaseDeskWire, ReleaseDeviceReceiptWire {
  _StartupWire(this.approved, this.lostAck, this.version);
  bool approved;
  bool lostAck;
  bool rejectTime = false;
  String version;
  final posted = <Map<String, Object?>>[];
  int reads = 0;
  @override
  Future<Map<String, Object?>> getNotice() async {
    reads++;
    return {
      'offer': {
        'state': approved ? 'approved' : 'ready',
        'ticket': _ticket,
        'release_id': 'release-15',
        'manifest_sha256': 'b' * 64,
        'version': version,
        'owner_device_id': 'iphone-16-pro-max',
      },
    };
  }

  @override
  Future<Map<String, Object?>> postApprove(Map<String, Object?> body) => throw UnsupportedError('never approve');
  @override
  Future<Map<String, Object?>> postDeviceReceipt(Map<String, Object?> body) async {
    final signed = body['receipt']! as Map<String, Object?>;
    posted.add(signed);
    if (rejectTime && posted.length == 1) throw const ReleaseDeskException('PAW_RECEIPT_TIME_INVALID');
    if (lostAck && posted.length == 1) throw StateError('ack dropped');
    return {
      'ok': true,
      'state': 'received',
      'ticket': _ticket,
      'receipt_sha256': sha256HexOfText(canonicalJsonEncode(signed)),
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AppLocale.use(AppLocale.zhCN));

  for (final scenario in [
    'success',
    'ack retry',
    'time retry',
    'ready',
    'wrong build',
    'empty',
    'host switch',
    'preempted',
  ]) {
    test('startup observations without settings: $scenario', () async {
      final wire = _StartupWire(
        scenario != 'ready',
        scenario == 'ack retry',
        scenario == 'wrong build' ? '1.3.1+16' : '1.3.1+15',
      );
      wire.rejectTime = scenario == 'time retry';
      final dir = await Directory.systemTemp.createTemp('startup-evidence-');
      addTearDown(() => dir.delete(recursive: true));
      final key = OwnerApprovalKey(_KeyStorage());
      await key.publicKeyPem();
      var probes = 0;
      final seen = Completer<void>(), resume = Completer<void>();
      final c = ProviderContainer(
        overrides: [
          releaseDeskWireProvider.overrideWithValue(wire),
          readListLiveConnectionProvider.overrideWithValue(_connection()),
          activeHostProvider.overrideWith(_Host.new),
          diagnosticsChannelProvider.overrideWithValue(_Diagnostics()),
          ownerApprovalKeyProvider.overrideWithValue(key),
          receiptRetryDelaysProvider.overrideWithValue([Duration.zero]),
          receiptDocumentsDirectoryProvider.overrideWithValue(() async => dir),
          acceptanceHistoryProbeProvider.overrideWithValue((_) async {
            probes++;
            if (scenario == 'preempted') wire.approved = false;
            if (scenario == 'host switch') {
              seen.complete();
              await resume.future;
            }
            return scenario == 'empty' ? 0 : 2;
          }),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(automaticChannelReceiptProvider, (_, _) {});
      addTearDown(sub.close);
      if (scenario == 'host switch') {
        await seen.future;
        c.read(activeHostProvider.notifier).select(const HostRef.ssh('away'));
        resume.complete();
      }
      await c.read(automaticChannelReceiptProvider.future);
      if (scenario == 'success' || scenario == 'ack retry' || scenario == 'time retry') {
        expect(wire.posted, hasLength(scenario == 'success' ? 1 : 2));
        if (scenario == 'ack retry') expect(wire.posted.last, same(wire.posted.first));
        expect(probes, scenario == 'time retry' ? 2 : 1);
        final digest = sha256HexOfText(canonicalJsonEncode(wire.posted.last));
        final file = File('${dir.path}/release-receipts/$_ticket/$digest/device-receipt-$_ticket.json');
        expect(sha256HexOfText(await file.readAsString()), digest);
        final timing = jsonDecode(await File('${file.path}.timing').readAsString());
        expect(timing['receipt_sha256'], digest);
        expect(timing['file_written_at_device_utc'], (await file.stat()).modified.toUtc().toIso8601String());
        expect(wire.posted.first['running_version'], '1.3.1+15');
        expect((wire.posted.first['checks'] as Map).keys.toSet(), {'local', 'history'});
        expect(wire.posted.first['device_attestation'], isA<Map>());
      } else {
        expect(wire.posted, isEmpty);
        if (scenario == 'wrong build' || scenario == 'ready') expect(probes, 0);
        if (scenario == 'empty') expect(probes, 2);
      }
    });
  }

  test('a selected host without Studio contributes only live observations for the recent approved ticket', () async {
    final key = OwnerApprovalKey(_KeyStorage());
    await key.publicKeyPem();
    final studio = _StartupWire(true, false, '1.3.1+15');
    final local = _connection();
    final remote = HostConnection(client: local.client, isLocal: false, kind: HostKind.ssh, hostId: 'studio');
    final c = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        releaseDeskWireProvider.overrideWith((ref) => ref.watch(activeHostProvider).isLocal ? null : studio),
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(activeHostProvider).isLocal ? local : remote),
        diagnosticsChannelProvider.overrideWithValue(_Diagnostics()),
        ownerApprovalKeyProvider.overrideWithValue(key),
        receiptRetryDelaysProvider.overrideWithValue([]),
        receiptDocumentsDirectoryProvider.overrideWithValue(() async => throw StateError('no directory')),
        acceptanceHistoryProbeProvider.overrideWithValue((_) async => 1),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(automaticChannelReceiptProvider, (_, _) {});
    addTearDown(sub.close);
    await c.read(automaticChannelReceiptProvider.future);
    expect(c.read(processChannelChecksProvider), isEmpty);
    final selection = c.read(activeHostProvider.notifier);
    selection.select(const HostRef.ssh('studio'));
    await c.read(automaticChannelReceiptProvider.future);
    expect((studio.posted.single['checks'] as Map).keys.toSet(), {'ssh', 'history'});
    selection.select(HostRef.local);
    await c.read(automaticChannelReceiptProvider.future);
    expect(studio.posted, hasLength(1));
    selection.select(const HostRef.ssh('studio'));
    await c.read(automaticChannelReceiptProvider.future);
    expect((studio.posted.last['checks'] as Map).keys.toSet(), {'local', 'ssh', 'history'});
  });

  Future<void> pump(
    WidgetTester tester, {
    required HostConnection? local,
    required List<SessionSummary> sessions,
    Directory? documents,
    bool approvedOnly = false,
  }) async {
    AppLocale.use(AppLocale.zhCN);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          releaseDeskWireProvider.overrideWithValue(ReleaseDeskHttpWire(_FakeDesk(approvedOnly: approvedOnly))),
          diagnosticsChannelProvider.overrideWithValue(_Diagnostics()),
          readListLiveConnectionProvider.overrideWithValue(local),
          acceptanceHistoryProbeProvider.overrideWithValue((_) async => sessions.length),
          activeHostProvider.overrideWith(_Host.new),
          localConnectionProvider.overrideWith(() => _Local(local)),
          sessionsProvider.overrideWith(() => _Sessions(sessions)),
        ],
        child: MaterialApp(
          theme: withTestFonts(buildLightTheme()),
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: L10n.localizationsDelegates,
          home: ChannelAcceptancePage(
            documentsDirectory: documents == null ? null : () async => documents,
            clock: () => DateTime.utc(2026, 12, 1, 8),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('a live local channel records local and history, never ssh or relay', (tester) async {
    await pump(tester, local: _connection(), sessions: [_session('s1')]);

    expect(_exportButton(tester).onPressed, isNull);
    expect(_status('local', '待检测'), findsOneWidget);
    expect(_status('ssh', '待检测'), findsOneWidget);
    expect(_status('relay', '待检测'), findsOneWidget);
    expect(_status('history', '待检测'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('acceptance-detect')));
    await _settle(tester);

    expect(_status('local', 'PASS'), findsOneWidget);
    expect(_status('history', 'PASS'), findsOneWidget);
    expect(_status('ssh', '待检测'), findsOneWidget);
    expect(_status('relay', '待检测'), findsOneWidget);
    expect(find.text('已记录 本机 的通道与会话历史'), findsOneWidget);
    // Two recorded channels are enough: the release gate, not this page,
    // decides how many the change needs.
    expect(_exportButton(tester).onPressed, isNull, reason: 'ready is not approved');

    final checks = await AcceptanceCheckStore().read(_ticket);
    expect(checks.keys.toSet(), {'local', 'history'});
    expect(checks['local']!.hostKind, 'local');
    expect(checks['local']!.sessionCount, isNull);
    expect(checks['history']!.sessionCount, 1);
    expect(checks['history']!.evidenceSha256, hasLength(64));
  });

  testWidgets('an old saved PASS is never available to sign in a new process', (tester) async {
    await AcceptanceCheckStore().record(_ticket, _capture('ssh'));
    await pump(tester, local: null, sessions: [], approvedOnly: true);
    expect(_status('ssh', '待检测'), findsOneWidget);
    expect(_exportButton(tester).onPressed, isNull);
  });

  testWidgets('no live connection records nothing', (tester) async {
    await pump(tester, local: null, sessions: [_session('s1')]);

    await tester.tap(find.byKey(const ValueKey('acceptance-detect')));
    await _settle(tester);

    expect(find.text('当前通道未连接，未记录任何检查'), findsOneWidget);
    expect(find.text('PASS'), findsNothing);
    expect(_exportButton(tester).onPressed, isNull);
    expect(await AcceptanceCheckStore().read(_ticket), isEmpty);
  });

  testWidgets('an approved offer after install keeps the same release identity', (tester) async {
    await pump(tester, local: _connection(), sessions: [_session('s1')], approvedOnly: true);
    expect(find.byKey(const ValueKey('acceptance-approved')), findsOneWidget);
    expect(find.text('已批准，等待受控安装'), findsOneWidget);
    expect(find.textContaining('dsh-go-paw-1.3.1-15'), findsOneWidget);
    expect(find.textContaining('1.3.1+15'), findsOneWidget);
    expect(find.textContaining('iphone-16-pro-max'), findsOneWidget);
    // Detection still records only the live channel + history.
    await tester.tap(find.byKey(const ValueKey('acceptance-detect')));
    await _settle(tester);
    expect(_status('local', 'PASS'), findsOneWidget);
    expect(_status('history', 'PASS'), findsOneWidget);
    expect(_status('ssh', '待检测'), findsOneWidget);
    expect(_status('relay', '待检测'), findsOneWidget);
  });
}
