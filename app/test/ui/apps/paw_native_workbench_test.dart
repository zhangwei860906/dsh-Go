import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_native_document.dart';
import 'package:dsh_app/ui/apps/paw_native_read_page.dart';
import 'package:dsh_app/ui/apps/paw_native_release.g.dart';
import 'package:dsh_app/ui/apps/paw_read_transport.dart';
import 'package:dsh_app/ui/apps/paw_workbench_world.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../shell/golden_harness.dart';
import '../../web/support/fake_webview.dart';

class FixtureConnection extends DshConnection {
  FixtureConnection(this.artifact) : super(Uri.parse('http://127.0.0.1:1'));
  final Uint8List artifact;
  final calls = <String>[];

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async {
    calls.add(path);
    expect(followRedirects, false);
    expect(maxResponseBytes, isNotNull);
    if (path.endsWith('/artifact')) return DshHttpResponse(200, 'application/octet-stream', artifact);
    expect(path.endsWith('/status'), true);
    return DshHttpResponse(
      200,
      'application/json',
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'read_only': true,
            'version': pawExpectedVersion,
            'shared_html_sha256': pawExpectedSiteSha256,
            'transport': 'dsh-existing-http-v1',
            'available_read_actions': ['projects', 'ddc_products'],
            'available_write_actions': [],
          }),
        ),
      ),
    );
  }
}

void main() {
  test('reject unverified product bytes and external navigation', () {
    expect(() => PawNativeDocument.verified(Uint8List.fromList([1]), {'projects'}), throwsA(isA<PawHostException>()));
    expect(
      PawNativeReadPage.navigationPolicy(const NavigationRequest(url: 'https://example.com', isMainFrame: true)),
      NavigationDecision.prevent,
    );
    expect(
      PawNativeReadPage.navigationPolicy(const NavigationRequest(url: 'about:srcdoc', isMainFrame: false)),
      NavigationDecision.navigate,
    );
  });
  final fixture = Platform.environment['PAW_FRONTEND_SITE_HTML'];
  test('exact canonical document rejects forged, repeated and unauthorized messages', () {
    final bytes = File(fixture!).readAsBytesSync();
    expect(() => PawNativeDocument.verified(bytes, {'host_paper_confirm'}), throwsA(isA<PawHostException>()));
    final doc = PawNativeDocument.verified(bytes, {'projects'});
    expect(doc.html, contains('sandbox="allow-scripts"'));
    expect(doc.html, contains("connect-src 'none'"));
    String wire(int id, {String? nonce, String action = 'projects'}) => jsonEncode({
      'nonce': nonce ?? doc.nonce,
      'id': id,
      'action': action,
      'args': {'limit': 1},
    });
    expect(doc.accept(wire(1, nonce: 'forged')), isNull);
    expect(doc.accept(wire(1, action: 'host_paper_confirm')), isNull);
    expect(doc.accept(wire(1))?['action'], 'projects');
    expect(doc.accept(wire(1)), isNull);
    final reply = doc.reply(
      1,
      payload: {
        'result': {'content': '</script>'},
      },
    );
    expect(reply, contains(r'\u003c/script\u003e'));
    expect(doc.reply(1, payload: {}), isNull);
    doc.close();
    expect(doc.accept(wire(2)), isNull);
  }, skip: fixture == null);

  testWidgets('native loader uses only dedicated verified document and channel', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = FixtureConnection(File(fixture!).readAsBytesSync());
    addTearDown(conn.close);
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: PawNativeReadPage(connection: conn, onExit: () {}, isAuthorized: () => true),
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(conn.calls, ['/dsh-go/v1/paw-workbench/status', '/dsh-go/v1/paw-workbench/artifact']);
    expect(web.controllers, hasLength(1));
    expect(web.controller.calls, contains('loadHtmlString'));
    expect(web.controller.loads, isEmpty);
    expect(web.controller.channels.keys, ['PawHostNative']);
    web.controller.post('PawHostNative', jsonEncode({'nonce': 'forged', 'id': 1, 'action': 'projects', 'args': {}}));
    await tester.pump();
    expect(conn.calls, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('third world retains original website if authenticated host is absent', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(body: PawWorkbenchWorld(active: true, onExit: () {})),
        brightness: Brightness.light,
        overrides: [readListLiveConnectionProvider.overrideWithValue(null)],
      ),
    );
    await tester.pump();
    expect(web.controller.loads, [PawAppPage.workbenchEntry]);
    web.controller.finish();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('paw-workbench-host-switch')));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前主机没有可核实'), findsOneWidget);
    expect(web.controllers, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('paw-workbench-host-switch')));
    await tester.pumpAndSettle();
    expect(web.controller.loads, [PawAppPage.workbenchEntry]);
    expect(web.controller.channels.keys, isNot(contains('PawHostNative')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
