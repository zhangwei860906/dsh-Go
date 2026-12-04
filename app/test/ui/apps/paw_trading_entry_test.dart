// PAW trading entry: the DSH host owner handoff is one navigation, and every
// failure falls back to the existing PAW Owner sign-in with an explicit retry.
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart' as platform_api;

import '../../web/support/fake_webview.dart';

import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_trading_entry.dart';

void main() {
  group('PawTradingEntry', () {
    late HttpServer server;
    late Uri origin;
    late HttpOverrides? savedOverrides;
    void Function(HttpRequest) responder = (request) {};

    setUp(() async {
      // The widget-test binding forces every HttpClient() to 400. These unit
      // cases exercise the REAL local HTTP contract, so lift that override for
      // the duration of the case and restore it afterwards.
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = Uri.parse('http://127.0.0.1:${server.port}');
      responder = (request) => fail('unexpected request ${request.uri}');
      server.listen((request) async {
        responder(request);
      });
    });

    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = savedOverrides;
    });

    PawTradingEntry entry({Duration timeout = const Duration(seconds: 2)}) =>
        PawTradingEntry(entry: origin.resolve('/paw/mobile'), connection: DshConnection(origin), timeout: timeout);

    void reply(HttpRequest request, Map<String, Object?> body, {int status = 200}) {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      request.response.close();
    }

    test('accepts the exact PAW origin with a live expiry', () async {
      final expires = DateTime.now().toUtc().add(const Duration(seconds: 60));
      responder = (request) {
        expect(request.method, 'GET');
        expect(request.uri.path, PawTradingEntry.handoffPath);
        expect(request.uri.queryParameters['base'], origin.toString());
        reply(request, {
          'ok': true,
          'audience': 'paw-trading',
          'url': origin.resolve('/paw/sso/enter?ticket=paw1.aaa.bbb').toString(),
          'expires_at': expires.toIso8601String(),
          'dsh_subject': 'a' * 64,
        });
      };
      final handoff = await entry().resolve();
      expect(handoff.uri.path, '/paw/sso/enter');
      expect(handoff.uri.queryParameters['ticket'], 'paw1.aaa.bbb');
      expect(handoff.dshSubject, 'a' * 64);
    });

    test('maps owner refusal, missing route and unreachable host', () async {
      responder = (request) {
        request.response.statusCode = 401;
        request.response.close();
      };
      await expectLater(
        entry().resolve(),
        throwsA(isA<PawTradingEntryException>().having((e) => e.code, 'code', PawTradingEntryCode.unauthorized)),
      );

      responder = (request) {
        request.response.statusCode = 404;
        request.response.close();
      };
      await expectLater(
        entry().resolve(),
        throwsA(isA<PawTradingEntryException>().having((e) => e.code, 'code', PawTradingEntryCode.routeUnavailable)),
      );

      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dead = closed.port;
      await closed.close();
      final refused = PawTradingEntry(
        entry: origin.resolve('/paw/mobile'),
        connection: DshConnection(Uri.parse('http://127.0.0.1:$dead')),
        timeout: const Duration(seconds: 1),
      );
      await expectLater(
        refused.resolve(),
        throwsA(isA<PawTradingEntryException>().having((e) => e.code, 'code', PawTradingEntryCode.unreachable)),
      );
    });

    test('refuses expired, foreign-origin and wrong-audience handoffs', () async {
      final cases = <Map<String, Object?>>[
        {
          'ok': true,
          'audience': 'paw-trading',
          'url': origin.resolve('/paw/sso/enter?ticket=t').toString(),
          'expires_at': DateTime.now().toUtc().subtract(const Duration(seconds: 1)).toIso8601String(),
        },
        {
          'ok': true,
          'audience': 'paw-trading',
          'url': Uri.parse('https://evil.example/paw/sso/enter?ticket=t').toString(),
          'expires_at': DateTime.now().toUtc().add(const Duration(seconds: 60)).toIso8601String(),
        },
        {
          'ok': true,
          'audience': 'paw-workbench',
          'url': origin.resolve('/paw/sso/enter?ticket=t').toString(),
          'expires_at': DateTime.now().toUtc().add(const Duration(seconds: 60)).toIso8601String(),
        },
        {
          'ok': true,
          'audience': 'paw-trading',
          'url': origin.resolve('/paw/mobile?ticket=t').toString(),
          'expires_at': DateTime.now().toUtc().add(const Duration(seconds: 60)).toIso8601String(),
        },
      ];
      for (final body in cases) {
        responder = (request) => reply(request, body);
        await expectLater(
          entry().resolve(),
          throwsA(
            isA<PawTradingEntryException>().having(
              (e) => e.code,
              'code',
              anyOf(PawTradingEntryCode.invalid, PawTradingEntryCode.expired),
            ),
          ),
        );
      }
    });

    test('no live host is a recoverable noHost outcome, not a crash', () async {
      await expectLater(
        PawTradingEntry(entry: origin.resolve('/paw/mobile')).resolve(),
        throwsA(isA<PawTradingEntryException>().having((e) => e.code, 'code', PawTradingEntryCode.noHost)),
      );
    });
  });

  group('PawAppPage trading entry', () {
    late FakeWebViewPlatform platform;
    setUp(() => WebViewPlatform.instance = platform = FakeWebViewPlatform());

    Future<void> pumpPage(WidgetTester tester) async {
      await tester.pumpWidget(const ProviderScope(child: MaterialApp(home: PawAppPage())));
      await tester.pump();
    }

    testWidgets('direct entry and repeated Owner redirects keep the native header empty', (tester) async {
      await pumpPage(tester);
      final login = PawAppPage.entry.resolve('/v2/agent-ui/login?next=%2Fpaw%2Fmobile');
      for (var attempt = 0; attempt < 2; attempt++) {
        final result = await platform.controller.delegate!.onNavigationRequest!(
          NavigationRequest(url: login.toString(), isMainFrame: true),
        );
        expect(result, NavigationDecision.navigate);
      }
      platform.controller.start();
      platform.controller.finish();
      await tester.pumpAndSettle();
      expect(platform.controller.loads, [PawAppPage.entry]);
      expect(find.byType(TextButton), findsNothing);
      expect(tester.getTopLeft(find.byType(WebViewWidget)).dy, 0);
    });

    testWidgets('authentication failure offers manual Owner login', (tester) async {
      await pumpPage(tester);
      platform.controller.start();
      platform.controller.delegate!.onHttpError!.call(
        platform_api.HttpResponseError(response: const platform_api.WebResourceResponse(uri: null, statusCode: 401)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '使用 PAW 账号登录'));
      await tester.pump();
      expect(platform.controller.loads, [
        PawAppPage.entry,
        PawAppPage.entry.resolve('/v2/agent-ui/login?next=%2Fpaw%2Fmobile'),
      ]);
    });
  });
}
