import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AppLocale.use(AppLocale.zhCN));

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
