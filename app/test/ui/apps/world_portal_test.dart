import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/world_portal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../shell/golden_harness.dart';
import '../../web/support/fake_webview.dart';

void main() {
  testWidgets('three worlds and retained DSH and PAW surfaces', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final dshKey = GlobalKey();
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: WorldPortal(dsh: TextField(key: dshKey)),
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pump();
    for (final name in ['dsh', 'trading', 'workbench']) {
      expect(find.byKey(ValueKey('world-card-$name')).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('world-card-dsh')));
    await tester.pump();
    await tester.enterText(find.byKey(dshKey), 'keep this draft');
    await tester.tap(find.byKey(const ValueKey('world-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PAW 交易').last);
    await tester.pump();
    expect(web.controllers, hasLength(1));
    expect(web.controllers.first.loads, [PawAppPage.entry]);
    web.controllers.first.finish();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('world-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PAW 插件工作台').last);
    await tester.pump();
    expect(web.controllers, hasLength(2));
    expect(web.controllers.last.loads, [PawAppPage.workbenchEntry]);
    web.controllers.last.finish();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('world-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DSH Go').last);
    await tester.pumpAndSettle();
    expect(find.text('keep this draft'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('world-home')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-card-trading')));
    await tester.pump();
    expect(web.controllers, hasLength(2));
    expect(web.controllers.first.loads, [PawAppPage.entry]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('island opens an independent original mobile orb and never navigates the trading world', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final request = ValueNotifier<bool>(false);
    addTearDown(request.dispose);
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: WorldPortal(dsh: const SizedBox(), pawAgentRequested: request),
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-card-trading')));
    await tester.pump();
    final trading = web.controller;
    trading.finish();
    await tester.pumpAndSettle();
    expect(trading.loads, [PawAppPage.entry]);
    request.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(web.controllers, hasLength(2));
    final island = web.controllers.last;
    expect(island.loads, [PawAppPage.entry]);
    final scripts = <String>[];
    island.results = (script) {
      scripts.add(script);
      return 'opened';
    };
    island.finish();
    await tester.pumpAndSettle();
    expect(scripts.single, contains("getElementById('paw-orb-trigger')"));
    expect(scripts.single, isNot(contains('openFormalAgent')));
    expect(trading.loads, [PawAppPage.entry]);
    expect(trading.scripts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('close-paw-island-agent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('world-home')), findsOneWidget);
    expect(web.controllers, hasLength(2));
    expect(trading.loads, [PawAppPage.entry]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('workbench iOS HTTP error and WebKit termination recover only on user retry', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await tester.pumpWidget(goldenApp(home: const PawAppPage(workbench: true), brightness: Brightness.light));
    await tester.pump();
    final controller = web.controller;
    expect(controller.loads, [PawAppPage.workbenchEntry]);
    controller.start();
    controller.delegate!.onHttpError!(
      const HttpResponseError(response: WebResourceResponse(uri: null, statusCode: 403)),
    );
    await tester.pumpAndSettle();
    expect(find.text('工作台未能加载。请确认原账号访问权限或在浏览器打开。'), findsOneWidget);
    expect(controller.loads, [PawAppPage.workbenchEntry]);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(controller.loads, [PawAppPage.workbenchEntry, PawAppPage.workbenchEntry]);
    controller.start();
    controller.finish();
    await tester.pumpAndSettle();
    controller.delegate!.onWebResourceError!(
      const WebResourceError(
        errorCode: 2,
        description: 'WebKit content process terminated',
        isForMainFrame: true,
        errorType: WebResourceErrorType.webContentProcessTerminated,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('工作台未能加载。请确认原账号访问权限或在浏览器打开。'), findsOneWidget);
    expect(controller.loads, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('workbench origin stays isolated from other sites', () {
    final entry = PawAppPage.workbenchEntry;
    NavigationDecision check(Uri uri) =>
        PawAppPage.workbenchNavigationPolicy(NavigationRequest(url: uri.toString(), isMainFrame: true));
    expect(check(entry), NavigationDecision.navigate);
    expect(check(entry.replace(scheme: 'http')), NavigationDecision.prevent);
    expect(check(entry.replace(host: '${entry.host}.example.com')), NavigationDecision.prevent);
    expect(check(PawAppPage.entry), NavigationDecision.prevent);
  });
}
