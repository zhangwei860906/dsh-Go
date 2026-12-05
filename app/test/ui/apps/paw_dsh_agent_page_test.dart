import 'dart:async';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/draft_store.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/paw_agent_sessions.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/apps/paw_dsh_agent_page.dart';
import 'package:dsh_app/ui/apps/paw_agent_mobile_shell.dart';
import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_market_read_view.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../chat/support/composer_fakes.dart';
import '../../chat/support/harness.dart';
import '../../web/support/fake_webview.dart';

class RoleHost {
  RoleHost({this.stallInventory = false});

  final bool stallInventory;
  bool registered = true;
  bool current = true;
  String receiptRole = pawTradingAgentPreset;
  String newRole = pawTradingAgentPreset;
  final roles = <String, String>{
    'trade-old': pawTradingAgentPreset,
    'trade-latest': pawTradingAgentPreset,
    'ordinary': 'standard',
  };

  Map<String, Object?> summary(String id, String role, int seconds) => {
    'sessionId': id,
    'updatedAt': DateTime(2026, 11, 30, 12, 0, seconds).millisecondsSinceEpoch,
    'running': false,
    'blank': false,
    'agentAvailable': true,
    'projections': {
      'asOfSeq': 1,
      'values': {'agentPreset': role, 'title': id},
    },
  };

  /// The host inlines no projection for a cold session; its role is only in
  /// the projection cache.
  Map<String, Object?> coldSummary(String id, int seconds) => {
    'sessionId': id,
    'updatedAt': DateTime(2026, 11, 30, 12, 0, seconds).millisecondsSinceEpoch,
    'running': false,
    'blank': false,
    'agentAvailable': false,
  };

  late final carrier = _RoleCarrier({
    'agentPresets/list': (_) => {
      'presets': [
        {'id': 'standard', 'isDefault': true},
        if (registered) {'id': pawTradingAgentPreset},
      ],
    },
    'agentPresets/read': (_) => {'agentPreset': pawTradingAgentPreset, 'content': 'registered-role-test-fixture'},
    'session/list': (_) => {
      'items': [
        summary('ordinary', 'standard', 30),
        summary('trade-old', pawTradingAgentPreset, 1),
        summary('trade-latest', pawTradingAgentPreset, 20),
        if (roles.containsKey('trade-cold')) coldSummary('trade-cold', 5),
        if (roles.containsKey('ordinary-cold')) coldSummary('ordinary-cold', 6),
        if (roles.containsKey('new-trading')) summary('new-trading', newRole, 40),
      ],
    },
    'session/projections': (args) {
      final id = (args['request'] as Map)['sessionId'];
      return roles.containsKey(id)
          ? {
              'asOfSeq': 1,
              'values': {'agentPreset': roles[id]},
            }
          : null;
    },
    'session/create': (_) {
      roles['new-trading'] = newRole;
      return {'sessionId': 'new-trading', 'agentPreset': receiptRole};
    },
  }, stallInventory: stallInventory);
  late final client = DshClient.withCarrier(carrier);
  late final authority = PawAgentAuthority(client, () => current);
}

/// A RoleHost carrier whose inventory read never answers, while the role
/// probes do: a slow history must not be reported as a missing role.
class _RoleCarrier extends FakeRpcCarrier {
  _RoleCarrier(super.handlers, {this.stallInventory = false});

  final bool stallInventory;
  final _inventory = Completer<RpcResult>();

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) {
    if (stallInventory && endpoint == 'session/list') {
      calls.add((endpoint, args));
      return _inventory.future;
    }
    return super.call(endpoint, args, timeout: timeout);
  }
}

Matcher admission(String code) => isA<PawAgentAdmissionException>().having((e) => e.code, 'code', code);

ProviderContainer providers(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PawDshAgentPage)), listen: false);

class _PhoneHost extends ActiveHostController {
  @override
  HostRef build() => const HostRef.ssh('phone-studio');
}

class _RetryConnection extends RemoteConnectionController {
  _RetryConnection() : super(const HostRef.ssh('phone-studio'));
  int retries = 0;
  @override
  Future<HostConnection?> build() async => null;
  @override
  void retry() => retries++;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('offline role entry shows the real failure and retries the saved host transport', (tester) async {
    usePhoneView(tester);
    final retry = _RetryConnection();
    final harness = ChatHarness(session: 'ordinary');
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          for (final override in harness.overrides)
            if (override.origin != activeConnectionProvider) override,
          pawAgentAuthorityProvider.overrideWithValue(null),
          activeHostProvider.overrideWith(_PhoneHost.new),
          activeConnectionProvider.overrideWithValue(AsyncError(StateError('offline'), StackTrace.current)),
          hostNameProvider.overrideWith((ref, host) => 'Studio'),
          hostLinkStatusProvider.overrideWith(
            (ref, host) => Stream.value(
              const HostLinkStatus(
                HostLinkPhase.failed,
                error: HostLinkError(HostLinkErrorKind.unreachable, '网络不可用', retryable: true),
              ),
            ),
          ),
          remoteConnectionProvider(const HostRef.ssh('phone-studio')).overrideWith(() => retry),
        ],
      ),
    );
    await pumpFrames(tester, 8);
    expect(find.text('连不上「Studio」'), findsOneWidget);
    expect(find.text('网络不可用'), findsOneWidget);
    expect(find.byKey(const ValueKey('paw-agent-hosts')), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    await tester.tap(find.byKey(const ValueKey('paw-agent-reconnect')));
    expect(retry.retries, 1);
    expect(providers(tester).read(currentSessionProvider), 'ordinary');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('nonretryable host failure offers connection settings without retrying credentials', (tester) async {
    usePhoneView(tester);
    final harness = ChatHarness(session: 'ordinary');
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          ...harness.overrides,
          pawAgentAuthorityProvider.overrideWithValue(null),
          activeHostProvider.overrideWith(_PhoneHost.new),
          hostNameProvider.overrideWith((ref, host) => 'Studio'),
          hostLinkStatusProvider.overrideWith(
            (ref, host) => Stream.value(
              const HostLinkStatus(
                HostLinkPhase.failed,
                error: HostLinkError(HostLinkErrorKind.authFailed, '登录被拒绝', retryable: false),
              ),
            ),
          ),
        ],
      ),
    );
    await pumpFrames(tester, 8);
    expect(find.text('登录被拒绝'), findsOneWidget);
    expect(find.byKey(const ValueKey('paw-agent-reconnect')), findsNothing);
    expect(find.byKey(const ValueKey('paw-agent-hosts')), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('role history is global, newest first, and never takes generic conversations', () async {
    final host = RoleHost();
    addTearDown(host.client.close);
    expect((await host.authority.history()).map((x) => x.sessionId), ['trade-latest', 'trade-old']);
    expect(host.carrier.argsOf('session/create'), isEmpty);
    await expectLater(host.authority.verifySession('ordinary'), throwsA(admission('PAW_SESSION_ROLE_MISMATCH')));
  });

  test('missing registration fails closed before any session write', () async {
    final host = RoleHost()..registered = false;
    addTearDown(host.client.close);
    await expectLater(host.authority.history(), throwsA(admission('PAW_TRADING_ROLE_UNAVAILABLE')));
    await expectLater(host.authority.create(() => true), throwsA(admission('PAW_TRADING_ROLE_UNAVAILABLE')));
    expect(host.carrier.argsOf('session/create'), isEmpty);
  });

  test('new session is created only with the registered role and authoritative readback', () async {
    final host = RoleHost();
    addTearDown(host.client.close);
    expect(await host.authority.create(() => true), 'new-trading');
    expect(host.carrier.argsOf('session/create'), [
      {
        'request': {'agentPreset': pawTradingAgentPreset},
      },
    ]);
    expect(host.carrier.argsOf('session/projections').single['request'], {'sessionId': 'new-trading'});
  });

  test('wrong creation receipt and wrong readback do not admit a generic role', () async {
    final a = RoleHost()..receiptRole = 'standard';
    addTearDown(a.client.close);
    await expectLater(a.authority.create(() => true), throwsA(admission('PAW_SESSION_CREATE_ROLE_MISMATCH')));
    expect(a.carrier.argsOf('session/projections'), isEmpty);
    final b = RoleHost()..newRole = 'standard';
    addTearDown(b.client.close);
    await expectLater(b.authority.create(() => true), throwsA(admission('PAW_SESSION_ROLE_MISMATCH')));
  });

  test('connection or draft retirement never creates a session', () async {
    final host = RoleHost();
    addTearDown(host.client.close);
    host.current = false;
    await expectLater(host.authority.create(() => true), throwsA(admission('DSH_CONNECTION_CHANGED')));
    host.current = true;
    await expectLater(host.authority.create(() => false), throwsA(admission('PAW_DRAFT_CHANGED')));
    expect(host.carrier.argsOf('session/create'), isEmpty);
  });

  test('separate host selection and draft keys do not collide', () {
    expect(
      PawAgentSelection.preferenceKey(HostRef.local),
      isNot(PawAgentSelection.preferenceKey(const HostRef.ssh('other'))),
    );
    expect(pawAgentHostKey(const HostRef.ssh('other')), isNot(pawAgentHostKey(const HostRef.relay('other'))));
  });

  testWidgets('registered role opens native shell and restores only its history; normal DSH stays selected', (
    tester,
  ) async {
    usePhoneView(tester);
    final host = RoleHost();
    final harness = ChatHarness(session: 'ordinary');
    SharedPreferences.setMockInitialValues({PawAgentSelection.preferenceKey(HostRef.local): 'trade-old'});
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          ...harness.overrides,
          pawAgentAuthorityProvider.overrideWithValue(host.authority),
          modelSelectionScopeProvider.overrideWithValue(Object()),
        ],
      ),
    );
    await pumpFrames(tester, 12);
    expect(tester.takeException(), isNull);
    expect(find.byType(PawAgentMobileShell), findsOneWidget);
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(providers(tester).read(pawAgentSelectionProvider), 'trade-old');
    expect(providers(tester).read(currentSessionProvider), 'ordinary');
    expect(harness.controllers.containsKey('ordinary'), isFalse);
    expect(host.carrier.argsOf('session/create'), isEmpty);
    await tester.tap(find.byKey(const ValueKey('paw-agent-history')));
    await pumpFrames(tester, 5);
    expect(find.byKey(const ValueKey('paw-agent-session-ordinary')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('paw-agent-session-trade-latest')));
    await pumpFrames(tester, 8);
    expect(providers(tester).read(pawAgentSelectionProvider), 'trade-latest');
    expect(providers(tester).read(currentSessionProvider), 'ordinary');
    expect(host.carrier.argsOf('session/create'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await host.client.close();
  });

  test('cold role sessions are kept in history without a list projection', () async {
    final host = RoleHost();
    host.roles['trade-cold'] = pawTradingAgentPreset;
    host.roles['ordinary-cold'] = 'standard';
    final rows = await host.authority.history();
    expect(rows.map((row) => row.sessionId), contains('trade-cold'));
    expect(rows.map((row) => row.sessionId), isNot(contains('ordinary-cold')));
    await host.client.close();
  });

  testWidgets('no role keeps the gate explicit and opens only the read-only market route', (tester) async {
    usePhoneView(tester);
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final host = RoleHost()..registered = false;
    final harness = ChatHarness(session: 'ordinary');
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          ...harness.overrides,
          pawAgentAuthorityProvider.overrideWithValue(host.authority),
          modelSelectionScopeProvider.overrideWithValue(Object()),
        ],
      ),
    );
    await pumpFrames(tester, 10);
    expect(find.textContaining('尚未登记交易智能体角色'), findsOneWidget);
    expect(find.byType(PawMarketReadView), findsOneWidget);
    // The unified PAW mobile entry on its market route: same host, same
    // document, no second market page and no market-specific URL.
    expect(web.controllers, hasLength(1));
    expect(web.controller.loads, [PawMarketReadView.entry]);
    expect(PawMarketReadView.entry.host, PawAppPage.entry.host);
    expect(PawMarketReadView.entry.queryParameters, {'show': 'market-list'});
    expect(find.byType(ChatScreen), findsNothing);
    expect(providers(tester).read(currentSessionProvider), 'ordinary');
    expect(host.carrier.argsOf('session/create'), isEmpty);
    // A host that later registers the role returns to the unchanged native
    // trading-agent shell; the gate is never faked into passing.
    host.registered = true;
    await tester.tap(find.byKey(const ValueKey('paw-market-recheck-role')));
    await pumpFrames(tester, 14);
    expect(find.byType(PawAgentMobileShell), findsOneWidget);
    expect(find.byType(PawMarketReadView), findsNothing);
    expect(host.carrier.argsOf('session/create'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await host.client.close();
  });

  testWidgets('a slow inventory read after a verified role retries instead of claiming no role', (tester) async {
    usePhoneView(tester);
    WebViewPlatform.instance = FakeWebViewPlatform();
    final host = RoleHost(stallInventory: true);
    final harness = ChatHarness(session: 'ordinary');
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          ...harness.overrides,
          pawAgentAuthorityProvider.overrideWithValue(host.authority),
          modelSelectionScopeProvider.overrideWithValue(Object()),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    // The role probes answered; only the inventory read is late. The entry
    // deadline is 15s: that is a history failure, not a missing role, so the
    // page must keep the retry gate instead of showing the read-only market.
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(host.carrier.argsOf('agentPresets/read'), isNotEmpty);
    expect(find.byType(PawMarketReadView), findsNothing);
    expect(find.byType(PawAgentMobileShell), findsNothing);
    expect(find.byType(FilledButton), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await host.client.close();
  });

  testWidgets('first explicit send creates only a trading session and leaves ordinary draft intact', (tester) async {
    usePhoneView(tester);
    final host = RoleHost();
    final harness = ChatHarness(session: 'ordinary');
    SharedPreferences.setMockInitialValues({
      PawAgentSelection.preferenceKey(HostRef.local): '',
      'chat_drafts_v1': '{"new":{"text":"普通 DSH 草稿","attachments":[]}}',
    });
    await tester.pumpWidget(
      testApp(
        const PawDshAgentPage(),
        overrides: [
          ...harness.overrides,
          pawAgentAuthorityProvider.overrideWithValue(host.authority),
          modelSelectionScopeProvider.overrideWithValue(Object()),
        ],
      ),
    );
    await pumpFrames(tester, 12);
    final container = providers(tester);
    expect(container.read(pawAgentSelectionProvider), isNull);
    container.read(draftStoreProvider.notifier).save('new', '普通 DSH 草稿', []);
    expect(host.carrier.argsOf('session/create'), isEmpty);
    final editor = find.descendant(of: find.byType(Composer), matching: find.byType(TextField));
    expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
    await tester.enterText(editor, '只读分析风险');
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.send));
    await pumpFrames(tester, 12);
    expect(tester.takeException(), isNull);
    expect(container.read(pawAgentSelectionProvider), 'new-trading');
    expect(container.read(currentSessionProvider), 'ordinary');
    expect(container.read(draftStoreProvider).drafts['new']?.text, '普通 DSH 草稿');
    expect(host.carrier.argsOf('session/create'), hasLength(1));
    expect(harness.controllers['new-trading']!.sent, ['只读分析风险']);
    expect(harness.controllers.containsKey('ordinary'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await host.client.close();
  });
}
