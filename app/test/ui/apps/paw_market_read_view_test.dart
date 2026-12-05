import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_market_read_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../shell/golden_harness.dart';
import '../../web/support/fake_webview.dart';

void main() {
  testWidgets('market route reuses the unified mobile entry and reports gateway discovery', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    var rechecks = 0;
    await tester.pumpWidget(
      goldenApp(
        home: PawMarketReadView(onRecheckRole: () => rechecks++, onClose: () {}),
        brightness: Brightness.dark,
      ),
    );
    await tester.pump();
    // Same document, same host, same cookie store as the PAW trading world.
    expect(web.controllers, hasLength(1));
    expect(web.controller.loads, [PawMarketReadView.entry]);
    expect(PawMarketReadView.entry.host, PawAppPage.entry.host);
    expect(PawMarketReadView.entry.scheme, PawAppPage.entry.scheme);
    expect(PawMarketReadView.entry.path, '/paw/mobile');
    expect(PawMarketReadView.entry.queryParameters, {'show': 'market-list'});
    expect(find.byType(WebViewWidget), findsOneWidget);

    // The gateway answer is reported by name; the test double answers as iOS
    // does, with a JSON-quoted string.
    web.controller.results = (script) => '"PROVIDERS_OK 2 okx,binance"';
    web.controller.finish();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('行情源发现 2 个'), findsOneWidget);
    expect(find.textContaining('okx,binance'), findsOneWidget);
    expect(find.textContaining('尚未登记交易智能体角色'), findsOneWidget);
    expect(find.textContaining('不可用'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('paw-market-recheck-role')));
    expect(rechecks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('unreachable provider registry stays unreachable instead of inventing quotes', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await tester.pumpWidget(
      goldenApp(home: PawMarketReadView(onRecheckRole: () {}, onClose: () {}), brightness: Brightness.dark),
    );
    await tester.pump();
    web.controller.results = (script) => '"PROVIDERS_HTTP_401"';
    web.controller.finish();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('行情源发现未完成'), findsOneWidget);
    expect(find.textContaining('HTTP 401'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('an owner login redirect is reported, never bypassed', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    await tester.pumpWidget(
      goldenApp(home: PawMarketReadView(onRecheckRole: () {}, onClose: () {}), brightness: Brightness.dark),
    );
    await tester.pump();
    // The Owner gate redirects to PAW's own login document.
    web.controller.loads.add(PawAppPage.entry.replace(path: '/v2/agent-ui/login'));
    web.controller.finish();
    await tester.pump();
    expect(find.textContaining('需要 Owner 登录'), findsOneWidget);
    // The Web document is replaced by the explanation, so a sign-in page can
    // never be mistaken for readable quotes.
    expect(find.byType(WebViewWidget), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
