// PAW trading entry: the DSH host owner handoff is one navigation, and every
// failure falls back to the existing PAW Owner sign-in with an explicit retry.
import 'dart:async';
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

const _noHost = PawTradingEntryException(PawTradingEntryCode.noHost);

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

    Future<void> pumpPage(WidgetTester tester, PawTradingHandoffResolver resolver, {bool requireLogin = true}) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: PawAppPage(
              handoffResolver: resolver,
              // The page always navigates PawAppPage.entry in production; the
              // resolver decides whether a handoff replaces it.
            ),
          ),
        ),
      );
      await tester.pump();
      if (requireLogin) {
        await platform.controller.delegate!.onNavigationRequest!.call(
          NavigationRequest(
            url: PawAppPage.entry.resolve('/v2/agent-ui/login?next=%2Fpaw%2Fmobile').toString(),
            isMainFrame: true,
          ),
        );
        await tester.pump();
      }
    }

    testWidgets('valid PAW session opens without waiting for the DSH host', (tester) async {
      var calls = 0;
      final stalled = Completer<Uri?>();
      await pumpPage(tester, (_) {
        calls++;
        return stalled.future;
      }, requireLogin: false);
      expect(platform.controller.loads, [PawAppPage.entry]);
      expect(calls, 0, reason: 'an existing PAW session must not wait behind a six-second host timeout');
      platform.controller.start();
      platform.controller.finish();
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsNothing);
      stalled.complete(null);
    });

    testWidgets('a rejected handoff never retries itself on the next login redirect', (tester) async {
      var calls = 0;
      await pumpPage(tester, (_) async {
        calls++;
        throw _noHost;
      });
      final decision = await platform.controller.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.resolve('/v2/agent-ui/login').toString(), isMainFrame: true),
      );
      expect(decision, NavigationDecision.navigate);
      expect(calls, 1);
      expect(platform.controller.loads, [PawAppPage.entry]);
    });

    testWidgets('a late host handoff cannot replace a newer PAW navigation', (tester) async {
      final pending = Completer<Uri?>();
      await pumpPage(tester, (_) => pending.future, requireLogin: false);
      final web = platform.controller;
      final decision = web.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.resolve('/v2/agent-ui/login').toString(), isMainFrame: true),
      );
      await tester.pump();
      await web.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.resolve('/paw/trading').toString(), isMainFrame: true),
      );
      pending.complete(PawAppPage.entry.resolve('/paw/sso/enter?ticket=t'));
      expect(await decision, NavigationDecision.prevent);
      expect(web.loads, [PawAppPage.entry]);
    });

    testWidgets('disposing PAW during a handoff never navigates the released view', (tester) async {
      final pending = Completer<Uri?>();
      await pumpPage(tester, (_) => pending.future, requireLogin: false);
      final web = platform.controller;
      final decision = web.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.resolve('/v2/agent-ui/login').toString(), isMainFrame: true),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      pending.complete(PawAppPage.entry.resolve('/paw/sso/enter?ticket=t'));
      expect(await decision, NavigationDecision.prevent);
      expect(web.loads, [PawAppPage.entry]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a late failed handoff cannot mark a newer page as unauthenticated', (tester) async {
      final pending = Completer<Uri?>();
      await pumpPage(tester, (_) => pending.future, requireLogin: false);
      final web = platform.controller;
      final decision = web.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.resolve('/v2/agent-ui/login').toString(), isMainFrame: true),
      );
      await tester.pump();
      await web.delegate!.onNavigationRequest!.call(
        NavigationRequest(url: PawAppPage.entry.toString(), isMainFrame: true),
      );
      web.start();
      web.finish();
      pending.completeError(_noHost);
      expect(await decision, NavigationDecision.prevent);
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsNothing);
      expect(web.loads, [PawAppPage.entry]);
    });
    testWidgets('loads the one-time handoff exactly once', (tester) async {
      var calls = 0;
      await pumpPage(tester, (connection) async {
        calls++;
        return Uri.parse('https://paw-43-106-15-201.sslip.io/paw/sso/enter?ticket=t');
      });
      expect(calls, 1);
      expect(platform.controller.loads, [
        PawAppPage.entry,
        Uri.parse('https://paw-43-106-15-201.sslip.io/paw/sso/enter?ticket=t'),
      ]);
      platform.controller.start();
      platform.controller.finish();
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsNothing);
    });

    testWidgets('handoff failure keeps the direct PAW entry and offers retry', (tester) async {
      var calls = 0;
      await pumpPage(tester, (connection) async {
        calls++;
        if (calls == 1) throw _noHost;
        return Uri.parse('https://paw-43-106-15-201.sslip.io/paw/sso/enter?ticket=t');
      });
      expect(platform.controller.loads, [PawAppPage.entry]);
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await tester.pump();
      expect(calls, 2);
      expect(platform.controller.loads.last.path, '/paw/sso/enter');
    });

    for (final width in [320.0, 390.0, 430.0]) {
      testWidgets('handoff notice reserves space above the retained page at $width', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await pumpPage(tester, (_) async => throw _noHost);
        platform.controller.start();
        platform.controller.finish();
        await tester.pumpAndSettle();
        final notice = find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。');
        final page = find.byKey(fakeWebViewKey);
        final element = tester.element(page);
        expect(
          tester.getRect(notice).bottom,
          lessThanOrEqualTo(tester.getRect(page).top),
          reason: 'login guidance must not cover the page tabs or intercept their taps',
        );
        expect(tester.getSize(page).height, greaterThan(500));
        platform.controller.post('PawOwnerSession', '{"generation":2,"authenticated":true}');
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
        expect(
          identical(tester.element(page), element),
          isTrue,
          reason: 'clearing the notice must retain the same platform view',
        );
        expect(platform.controllers, hasLength(1));
        expect(platform.controller.loads, [PawAppPage.entry]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('existing Owner session clears a failed handoff banner', (tester) async {
      await pumpPage(tester, (_) async => throw _noHost);
      platform.controller.start();
      platform.controller.finish();
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsOneWidget);
      expect(platform.controller.scripts.last, contains('/api/agent-ui/file/v1/session'));
      platform.controller.post('PawOwnerSession', '{"generation":2,"authenticated":true}');
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsNothing);
      expect(platform.controller.loads, [PawAppPage.entry]);
    });

    testWidgets('expired, malformed and previous-navigation replies retain login guidance', (tester) async {
      await pumpPage(tester, (_) async => throw _noHost);
      platform.controller.start();
      platform.controller.finish();
      await tester.pumpAndSettle();
      platform.controller.post('PawOwnerSession', '{"generation":2,"authenticated":false}');
      platform.controller.post('PawOwnerSession', 'invalid');
      platform.controller.start();
      platform.controller.post('PawOwnerSession', '{"generation":2,"authenticated":true}');
      platform.controller.finish();
      platform.controller.post('PawOwnerSession', '{"generation":2,"authenticated":true}');
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsOneWidget);
      platform.controller.post('PawOwnerSession', '{"generation":4,"authenticated":true}');
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsNothing);
    });

    testWidgets('main-document 401 offers PAW owner sign-in without looping', (tester) async {
      await pumpPage(
        tester,
        (connection) async => Uri.parse('https://paw-43-106-15-201.sslip.io/paw/sso/enter?ticket=t'),
      );
      platform.controller.start();
      platform.controller.delegate!.onHttpError!.call(
        platform_api.HttpResponseError(response: const platform_api.WebResourceResponse(uri: null, statusCode: 401)),
      );
      await tester.pumpAndSettle();
      expect(find.text('自动登录未完成；仍可使用原 PAW Owner 账号登录。'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '使用 PAW 账号登录'));
      await tester.pump();
      expect(platform.controller.loads.last, PawAppPage.entry);
      expect(platform.controller.loads.length, 3);
    });
  });
}
