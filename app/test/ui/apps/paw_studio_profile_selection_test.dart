import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/paw_workbench_store.dart';
import 'package:dsh_app/ui/apps/paw_native_release.g.dart';
import 'package:dsh_app/ui/apps/paw_workbench_world.dart';
import 'package:dsh_app/ui/update/release_upgrade_page.dart';
import 'package:dsh_app/update/release_desk.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../chat/support/composer_fakes.dart';
import '../../chat/support/session_sync_host.dart';
import '../../shell/golden_harness.dart';
import '../../web/support/fake_webview.dart';

const _status = '/dsh-go/v1/paw-workbench/status';
const _artifact = '/dsh-go/v1/paw-workbench/artifact';
const _notice = '/dsh-go/v1/paw-release/notice';
const _remoteNotice = 'settings/pawReleaseNotice';
const _emptyDesk = {'channel': 'dsh-go-paw-release', 'notice': null, 'offer': null};

class _FixedHost extends ActiveHostController {
  _FixedHost(this.host);
  final HostRef host;
  @override
  HostRef build() => host;
}

class _LoopbackProfile {
  _LoopbackProfile(this.server, this.client, this.calls);
  final HttpServer server;
  final DshClient client;
  final List<String> calls;

  static Future<_LoopbackProfile> start(Uint8List artifactBytes, {required bool workbenchMounted}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final calls = <String>[];
    final scope = 'a' * 64;
    server.listen((request) async {
      final path = request.uri.path;
      calls.add(path);
      final response = request.response;
      if (path == '/api/$_remoteNotice') {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        response.headers.contentType = ContentType.json;
        if (workbenchMounted) {
          response.write(jsonEncode({
            'type': 'server-response', 'rpcId': body['rpcId'],
            'result': {'ok': true, 'value': _emptyDesk},
          }));
        } else {
          response.statusCode = 404;
          response.write('{}');
        }
      } else if (request.method != 'GET') {
        response.statusCode = 405;
      } else if (path == _artifact && workbenchMounted && request.headers.value('x-paw-scope') == scope) {
        response.headers.contentType = ContentType.binary;
        response.add(artifactBytes);
      } else {
        response.headers.contentType = ContentType.json;
        if (path == _notice) {
          response.write(jsonEncode(_emptyDesk));
        } else if (path == _status && workbenchMounted) {
          response.write(
            jsonEncode({
              'read_only': false,
              'write_enabled': true,
              'transport': 'dsh-existing-http-v2',
              'version': pawExpectedVersion,
              'shared_html_sha256': pawExpectedSiteSha256,
              'scope_binding': scope,
              'available_read_actions': ['projects'],
              'available_write_actions': [],
            }),
          );
        } else {
          response.statusCode = 404;
          response.write(jsonEncode({'code': 'PAW_ROUTE_NOT_MOUNTED'}));
        }
      }
      await response.close();
    });
    final connection = DshConnection(Uri(scheme: 'http', host: '127.0.0.1', port: server.port));
    return _LoopbackProfile(server, DshClient(connection), calls);
  }

  Future<void> close() async {
    await client.close();
    await server.close(force: true);
  }
}

class _ReleaseOnlyRelay extends FakeRpcCarrier {
  _ReleaseOnlyRelay() : super({_remoteNotice: (_) => _emptyDesk});

  @override
  bool allowsEndpoint(String endpoint) => endpoint == _remoteNotice;
}

Future<void> _until(WidgetTester tester, bool Function() passed) async {
  for (var i = 0; i < 160 && !passed(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(passed(), isTrue);
}

Future<ProviderContainer> _show(WidgetTester tester, HostRef selected, HostConnection actual) async {
  await tester.pumpWidget(
    goldenApp(
      brightness: Brightness.light,
      home: Scaffold(
        body: PawWorkbenchWorld(active: true, onExit: () {}, onDiscuss: (_, _) async {}),
      ),
      overrides: [
        activeHostProvider.overrideWith(() => _FixedHost(selected)),
        activeConnectionProvider.overrideWithValue(AsyncData(actual)),
        pawWorkbenchStorageProvider.overrideWith((ref, hostKey) async => const {'local': {}, 'session': {}}),
      ],
    ),
  );
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byType(PawWorkbenchWorld)));
}

void main() {
  final artifactFile = Platform.environment['PAW_FRONTEND_SITE_HTML'];
  for (final choice in ['web', 'desktop', 'mismatch']) {
    testWidgets('app uses selected Studio profile for independent workbench and release reads: $choice', (
      tester,
    ) async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final webview = FakeWebViewPlatform();
        final original = WebViewPlatform.instance;
        WebViewPlatform.instance = webview;
        late _LoopbackProfile web;
        late _LoopbackProfile desktop;
        await tester.runAsync(() async {
          final artifact = File(artifactFile!).readAsBytesSync();
          web = await _LoopbackProfile.start(artifact, workbenchMounted: true);
          desktop = await _LoopbackProfile.start(artifact, workbenchMounted: false);
        });
        try {
          final selected = choice == 'desktop' ? 'desktop' : 'web';
          final actual = choice == 'web' ? 'web' : 'desktop';
          final endpoint = actual == 'web' ? web : desktop;
          final other = actual == 'web' ? desktop : web;
          final container = await _show(
            tester,
            HostRef.ssh(selected),
            HostConnection(client: endpoint.client, isLocal: false, kind: HostKind.ssh, hostId: actual),
          );
          final wire = container.read(releaseDeskWireProvider);
          if (choice == 'mismatch') {
            expect(wire, isNull);
            await tester.pumpAndSettle();
            expect(endpoint.calls, isEmpty);
            expect(other.calls, isEmpty);
            expect(webview.controllers, isEmpty);
            return;
          }
          expect(wire, isA<ReleaseDeskRemoteWire>());
          await tester.runAsync(() async {
            final state = await ReleaseDeskTransport(wire!).read();
            expect(state.offer, isNull);
            expect(state.notice, isNull);
          });
          if (choice == 'web') {
            await _until(
              tester,
              () => webview.controllers.isNotEmpty && webview.controller.calls.contains('loadHtmlString'),
            );
            expect(webview.controller.loads, isEmpty);
            expect(endpoint.calls, unorderedEquals([_status, _artifact, '/api/$_remoteNotice']));
          } else {
            await _until(tester, () => find.textContaining('PAW_ROUTE_NOT_MOUNTED').evaluate().isNotEmpty);
            expect(webview.controllers, isEmpty);
            expect(endpoint.calls, unorderedEquals([_status, '/api/$_remoteNotice', _notice]));
          }
          expect(other.calls, isEmpty);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          if (original != null) WebViewPlatform.instance = original;
          await tester.runAsync(() async {
            await web.close();
            await desktop.close();
          });
        }
      }, RealSyncHttp());
    }, skip: artifactFile == null);
  }

  testWidgets('relay release-only capability never acquires the workbench browser channel', (tester) async {
    final webview = FakeWebViewPlatform();
    final original = WebViewPlatform.instance;
    WebViewPlatform.instance = webview;
    final carrier = _ReleaseOnlyRelay();
    final client = DshClient.withCarrier(carrier);
    try {
      final container = await _show(
        tester,
        const HostRef.relay('web'),
        HostConnection(client: client, isLocal: false, kind: HostKind.relay, hostId: 'web'),
      );
      final wire = container.read(releaseDeskWireProvider);
      expect(wire, isA<ReleaseDeskRemoteWire>());
      final state = await ReleaseDeskTransport(wire!).read();
      expect(state.notice, isNull);
      await tester.pumpAndSettle();
      expect(carrier.calls.map((call) => call.$1), [_remoteNotice]);
      expect(webview.controllers, isEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (original != null) WebViewPlatform.instance = original;
      await client.close();
    }
  });
}
