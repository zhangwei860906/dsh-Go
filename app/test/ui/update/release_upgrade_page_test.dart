import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/settings/release_owner_key_dialog.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/update/release_upgrade_page.dart';
import 'package:dsh_app/update/owner_approval.dart';
import 'package:dsh_app/update/release_desk.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_fonts.dart';

class _MemoryStorage implements OwnerKeyStorage {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _FakeConnection extends DshConnection {
  _FakeConnection() : super(Uri.parse('http://127.0.0.1:1'));

  bool approved = false;
  bool hasHandoff = false;
  String notes = 'PAW 工作台恢复';
  int reads = 0;
  int posts = 0;

  Map<String, Object?> get _notice => {
    'ticket': 'a' * 64,
    'manifest_sha256': 'b' * 64,
    'owner_device_id': 'iphone-16-pro-max',
    'release_id': 'dsh-go-paw-1.3.1-15',
    'version': '1.3.1+15',
    'notes': notes,
    'installation': hasHandoff,
    'expected_interruption': '原地覆盖升级，不清数据',
    'sources': {'native': '1' * 40, 'trading': '2' * 40, 'workbench': '3' * 40},
    'operations': [
      if (hasHandoff)
        {'operation': 'ios.install', 'subject': 'ios:${'1' * 40}', 'target': _target, 'artifact_sha256': 'c' * 64}
      else
        {'operation': 'site.deploy', 'subject': 'workbench'},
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
  }) async {
    reads += 1;
    return _json(200, {
      'channel': 'dsh-go-paw-release',
      'notice': approved ? null : _notice,
      'offer': {'ticket': 'a' * 64, 'state': approved ? 'approved' : 'ready'},
    });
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
    posts += 1;
    expect(followRedirects, isFalse);
    final value = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
    expect(value['ticket'], 'a' * 64);
    final approval = (value['approval'] as Map).cast<String, Object?>();
    expect((approval['payload'] as Map)['manifest_sha256'], 'b' * 64);
    expect((approval['payload'] as Map)['owner_device_id'], 'iphone-16-pro-max');
    approved = true;
    final issuedAt = (approval['payload'] as Map)['issued_at'] as int;
    return _json(200, {
      'ticket': 'a' * 64,
      'state': 'approved',
      'manifest_sha256': 'b' * 64,
      if (hasHandoff)
        'installation_handoff': {
          'schema': 'paw.mobile.release.phone-handoff.v1',
          'type': 'ios_ad_hoc_ota',
          'ticket': 'a' * 64,
          'manifest_sha256': 'b' * 64,
          'artifact_sha256': 'c' * 64,
          'owner_device_id': 'iphone-16-pro-max',
          'target_device_udid': _target,
          'version': '1.3.1+15',
          'expires_at': issuedAt + 120,
          'manifest_url': _manifestUrl,
        },
    });
  }

  DshHttpResponse _json(int status, Map<String, Object?> value) =>
      DshHttpResponse(status, 'application/json', Uint8List.fromList(utf8.encode(jsonEncode(value))));
}

const _origin = 'https://release.example.test';
const _target = '00008030-001C35E90290002E';
final _manifestUrl = [_origin, 'dsh-go/v1/paw-release/install', 'a' * 64, 'A' * 43, 'manifest.plist'].join('/');

void main() {
  tearDown(() => AppLocale.use(AppLocale.zhCN));

  Future<void> pump(
    WidgetTester tester,
    DshConnection? connection, {
    Future<bool> Function(ReleaseInstallationHandoff)? handoff,
    String origin = '',
  }) async {
    AppLocale.use(AppLocale.zhCN);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          releaseDeskWireProvider.overrideWithValue(connection == null ? null : ReleaseDeskHttpWire(connection)),
          ownerApprovalKeyProvider.overrideWithValue(OwnerApprovalKey(_MemoryStorage())),
          releaseInstallOriginProvider.overrideWithValue(origin),
          if (handoff != null) releaseIosHandoffProvider.overrideWithValue(handoff),
        ],
        child: MaterialApp(
          theme: withTestFonts(buildLightTheme()),
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: L10n.localizationsDelegates,
          home: const ReleaseUpgradePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the notice and turns one tap into an approval', (tester) async {
    final connection = _FakeConnection();
    await pump(tester, connection);
    expect(find.text('dsh-go-paw-1.3.1-15 · 1.3.1+15'), findsOneWidget);
    // The app shows the same ticket the fixed release chat renders.
    expect(find.text('工单: ${'a' * 64}'), findsOneWidget);
    expect(find.text('PAW 工作台恢复'), findsOneWidget);
    expect(find.text('site.deploy'), findsOneWidget);
    expect(find.text('当前没有待批准的版本'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('release-offer-approve')));
    await tester.pumpAndSettle();

    expect(connection.posts, 1);
    expect(connection.approved, isTrue);
    expect(find.text('已批准，等待受控安装'), findsOneWidget);
    expect(find.text('dsh-go-paw-1.3.1-15 · 1.3.1+15'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('service-only approval never opens an installation URL from notes', (tester) async {
    final connection = _FakeConnection()..notes = 'PAW 工作台恢复\ninstall_url: https://release.example.test/fixture';
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final launchCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      launchCalls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));

    await pump(tester, connection, origin: _origin);
    await tester.tap(find.byKey(const ValueKey('release-offer-approve')));
    await tester.pumpAndSettle();

    expect(connection.posts, 1);
    expect(connection.approved, isTrue);
    expect(launchCalls, isEmpty);
    expect(find.text('请在 iOS 系统提示中确认安装'), findsNothing);
  });

  testWidgets('without a Studio connection it says so and offers no upgrade', (tester) async {
    await pump(tester, null);
    expect(find.text('需要先连接 Studio 才能读取发布通告'), findsOneWidget);
    expect(find.byKey(const ValueKey('release-offer-approve')), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('one explicit approval hands off only the approved iOS manifest, and refresh never repeats it', (
    tester,
  ) async {
    final connection = _FakeConnection()..hasHandoff = true;
    final opened = <Uri>[];
    await pump(
      tester,
      connection,
      origin: _origin,
      handoff: (value) async {
        opened.add(value.manifest);
        return true;
      },
    );
    expect(opened, isEmpty);
    await tester.tap(find.byKey(const ValueKey('release-offer-approve')));
    await tester.pumpAndSettle();
    expect(opened.single.toString(), _manifestUrl);
    expect(connection.posts, 1);
    expect(find.text('请在 iOS 系统提示中确认安装'), findsOneWidget);
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(connection.posts, 1);
  });

  testWidgets('an unconfigured iOS handoff is refused without posting or opening', (tester) async {
    final connection = _FakeConnection()..hasHandoff = true;
    var calls = 0;
    await pump(
      tester,
      connection,
      handoff: (_) async {
        calls++;
        return true;
      },
    );
    await tester.tap(find.byKey(const ValueKey('release-offer-approve')));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(connection.posts, 0);
    expect(connection.approved, isFalse);
    expect(find.textContaining('PAW_RELEASE_INSTALL_ORIGIN_UNCONFIGURED'), findsOneWidget);
  });
}
