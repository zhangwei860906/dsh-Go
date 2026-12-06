import 'package:dsh_app/state/composer_insert.dart';
import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_dsh_agent_page.dart';
import 'package:dsh_app/ui/apps/paw_workbench_world.dart';
import 'package:dsh_app/state/paw_agent_sessions.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/ui/apps/world_portal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
        overrides: [readListLiveConnectionProvider.overrideWithValue(null)],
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
    expect(web.controllers, hasLength(1));
    expect(find.textContaining('当前主机没有可核实'), findsOneWidget);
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
    expect(web.controllers, hasLength(1));
    expect(web.controllers.first.loads, [PawAppPage.entry]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('host home and world switch remain available while PAW is still loading', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await tester.pumpWidget(goldenApp(
      home: const Scaffold(body: WorldPortal(dsh: Text('retained DSH'))),
      brightness: Brightness.light,
      overrides: [readListLiveConnectionProvider.overrideWithValue(null)],
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-card-trading')));
    await tester.pump();
    // Deliberately do not finish the web load or resolve its page history.
    expect(web.controllers, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('world-home')));
    await tester.pump();
    expect(find.byKey(const ValueKey('world-card-trading')).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('world-card-trading')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-switch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('DSH Go').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('retained DSH').hitTestable(), findsOneWidget);
    expect(web.controllers, hasLength(1));
    expect(web.controller.loads, [PawAppPage.entry]);
    expect(web.controller.goBacks, 0);
    expect(web.controller.reloads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('workbench preserves the original project and saved revision in the DSH composer', (tester) async {
    await tester.pumpWidget(
      goldenApp(
        home: const Scaffold(body: WorldPortal(dsh: SizedBox())),
        brightness: Brightness.light,
        overrides: [readListLiveConnectionProvider.overrideWithValue(null)],
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-card-workbench')));
    await tester.pumpAndSettle();
    final world = find.byType(PawWorkbenchWorld);
    final container = ProviderScope.containerOf(tester.element(world));
    await tester.widget<PawWorkbenchWorld>(world).onDiscuss(
      '读取本次保存的项目',
      '{"kind":"project","conversation_id":"conv-demo","project_id":"pawproj-demo","revision":53}',
    );
    await tester.pumpAndSettle();
    final insert = container.read(composerInsertProvider);
    expect(insert, isNotNull);
    expect(insert!.token, contains('project=conv-demo'));
    expect(insert.token, contains('project_id=pawproj-demo'));
    expect(insert.token, contains('revision=53'));
    expect(insert.token, contains('读取本次保存的项目'));
    expect(find.byKey(const ValueKey('world-home')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('island opens the global native role entry without navigating the trading world', (tester) async {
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
        overrides: [pawAgentAuthorityProvider.overrideWithValue(null)],
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-card-trading')));
    await tester.pump();
    final trading = web.controller;
    trading.finish();
    await tester.pumpAndSettle();
    expect(trading.loads, [PawAppPage.entry]);
    // Page completion already performs the read-only Owner-session probe.
    // Opening the island must not inject any additional page script.
    final scriptsBeforeIsland = List<String>.of(trading.scripts);
    request.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(PawDshAgentPage), findsOneWidget);
    expect(find.text('连接 DSH 主机后可使用 Studio 会话。'), findsOneWidget);
    expect(web.controllers, hasLength(1));
    expect(trading.loads, [PawAppPage.entry]);
    expect(trading.scripts, scriptsBeforeIsland);
    // The PAW route is reachable without a Studio host. No synthetic context,
    // DSH bridge, draft, or credentials are passed to the new WebView.
    await tester.tap(find.byKey(const ValueKey('paw-online-agent-entry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final online = web.controllers.last;
    final entry = PawAppPage.onlineAgentEntry;
    expect(online.loads, [entry]);
    expect(entry.queryParameters, {'project': 'trading', 'route': 'agent'});
    expect(online.channels, isNot(contains('PawAgentOpen')));
    expect(online.scripts, isEmpty);
    online.start();
    online.delegate!.onHttpError!(HttpResponseError(
      request: WebResourceRequest(uri: entry),
      response: const WebResourceResponse(uri: null, statusCode: 401),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton).first);
    await tester.pump();
    final login = online.loads.last;
    expect(login.origin, entry.origin);
    expect(login.path, '/v2/agent-ui/login');
    expect(login.queryParameters['next'], '/v2/agent-ui/index.html?project=trading&route=agent');
    online.finish();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('paw-online-agent-entry')).hitTestable(), findsOneWidget);
    expect(trading.loads, [PawAppPage.entry]);
    expect(trading.scripts, scriptsBeforeIsland);
    // A successful same-origin load stays on the agent, skips login and
    // closes without unloading the original trading page or the Studio sheet.
    await tester.tap(find.byKey(const ValueKey('paw-online-agent-entry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final warm = web.controllers.last;
    warm.start();
    warm.finish();
    await tester.pumpAndSettle();
    expect(warm.loads, [entry]);
    expect(warm.channels, isNot(contains('PawAgentOpen')));
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(PawDshAgentPage), findsOneWidget);
    // Repeated island taps do not stack a second route.
    request.value = true;
    await tester.pump();
    expect(find.byType(PawDshAgentPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('paw-agent-close')));
    await tester.pumpAndSettle();
    expect(find.byType(PawDshAgentPage), findsNothing);
    expect(find.byKey(const ValueKey('world-home')), findsOneWidget);
    expect(web.controllers, hasLength(3));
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
    expect(find.text('原站点需要 Owner 身份登录'), findsOneWidget);
    expect(controller.loads, [PawAppPage.workbenchEntry]);
    await tester.tap(find.text('重试'));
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
    // The owner's own sign-in and its callback may load; nothing else may.
    expect(check(Uri.parse('https://auth.openai.com/authorize?client_id=x')), NavigationDecision.navigate);
    expect(check(Uri.parse('https://chatgpt.com/auth/callback')), NavigationDecision.navigate);
    expect(check(Uri.parse('http://auth.openai.com/authorize')), NavigationDecision.prevent);
    expect(check(Uri.parse('https://evil.example.com/')), NavigationDecision.prevent);
    expect(check(Uri.parse('https://auth.openai.com.evil.example/')), NavigationDecision.prevent);
  });
}
