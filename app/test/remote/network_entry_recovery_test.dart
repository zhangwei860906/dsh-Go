import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/remote/host_switcher.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:dsh_app/ui/theme/theme.dart';
// Match the Flutter Material widget types used by goldenApp and the app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';
import 'support/fake_ssh.dart';

class _AccountReadBackend extends FakeRelayBackend {
  _AccountReadBackend() : super(user: sampleRelayUser);

  Object? readError;
  Completer<RelayUser?>? pendingRead;
  int logoutCalls = 0;

  @override
  Future<RelayUser?> currentUser() async {
    if (readError case final error?) throw error;
    return pendingRead == null ? user : pendingRead!.future;
  }

  @override
  Future<void> logout() async {
    logoutCalls++;
    await super.logout();
  }
}

class _Launcher extends StatelessWidget {
  const _Launcher();

  @override
  Widget build(BuildContext context) => AppBackdrop(
    child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: TextButton(
          onPressed: () => showHostSheet(
            context,
            onManage: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemoteScreen())),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );
}

void main() {
  late MemorySecretStore secrets;

  setUp(() {
    secrets = MemorySecretStore();
    SharedPreferences.setMockInitialValues({
      HostsController.prefsKey: jsonEncode([sampleSsh.toJson()]),
    });
  });

  Future<ProviderContainer> pump(WidgetTester tester, RelayBackend backend, {double width = 390}) async {
    usePhoneSurface(tester);
    tester.view.physicalSize = Size(width * 2, 844 * 2);
    await tester.pumpWidget(
      goldenApp(
        home: const _Launcher(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(backend),
          hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(HostLinkStatus.idle)),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    return container;
  }

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  const networkEntry = ValueKey('network-connection-entry');

  testWidgets('signed-out users retain local, SSH and a usable network entry', (tester) async {
    final backend = FakeRelayBackend();
    final container = await pump(tester, backend);
    expect(find.byKey(const ValueKey('host-row-local-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('host-row-ssh-ssh-test')), findsOneWidget);
    expect(find.byKey(networkEntry), findsOneWidget);
    await tester.tap(find.byKey(networkEntry));
    await frames(tester);
    expect(find.byType(RemoteScreen), findsOneWidget);
    expect(find.text('登录 DSH Remote'), findsOneWidget);
    expect(container.read(activeHostProvider), HostRef.local);
    expect(backend.loginProviderIds, isEmpty);
  });

  testWidgets('network entry stays visible while the account is loading', (tester) async {
    final backend = _AccountReadBackend()..pendingRead = Completer<RelayUser?>();
    await pump(tester, backend);
    expect(find.byKey(networkEntry), findsOneWidget);
    expect(find.text('正在加载'), findsOneWidget);
    backend.pendingRead!.complete(sampleRelayUser);
    await frames(tester);
    expect(find.byKey(const ValueKey('host-row-relay-mac')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('initial host-directory failure retains the network entry and can recover', (tester) async {
    final backend = _AccountReadBackend()..listError = StateError('private server failure');
    await pump(tester, backend);
    expect(find.byKey(networkEntry), findsOneWidget);
    expect(find.text('没能获取主机列表 · 轻点重试'), findsOneWidget);
    expect(find.textContaining('private server'), findsNothing);
    await tester.tap(find.byKey(networkEntry));
    await frames(tester);
    backend.listError = null;
    await tester.tap(find.text('没能获取主机列表 · 轻点重试'));
    await frames(tester);
    expect(find.byKey(const ValueKey('remote-row-mac')), findsOneWidget);
    expect(backend.loginProviderIds, isEmpty);
    expect(backend.logoutCalls, 0);
  });

  testWidgets('unreadable credentials offer retry without login, logout or changing the active host', (tester) async {
    final active = HostRef.ssh(sampleSsh.id);
    SharedPreferences.setMockInitialValues({
      HostsController.prefsKey: jsonEncode([sampleSsh.toJson()]),
      ActiveHostController.prefsKey: active.encode(),
    });
    secrets.values['synthetic-existing-credential'] = 'keep-this';
    final backend = _AccountReadBackend()..readError = StateError('private keychain detail');
    final container = await pump(tester, backend);
    expect(find.byKey(networkEntry), findsOneWidget);
    await tester.tap(find.byKey(networkEntry));
    await frames(tester);
    expect(find.byKey(const ValueKey('remote-account-retry')), findsOneWidget);
    expect(find.text('登录 DSH Remote'), findsNothing);
    expect(find.textContaining('private keychain'), findsNothing);

    backend.readError = null;
    await tester.tap(find.byKey(const ValueKey('remote-account-retry')));
    await frames(tester);
    expect(find.byKey(const ValueKey('remote-account')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-row-mac')), findsOneWidget);
    expect(container.read(activeHostProvider), active);
    expect(secrets.values, {'synthetic-existing-credential': 'keep-this'});
    expect(backend.loginProviderIds, isEmpty);
    expect(backend.logoutCalls, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ActiveHostController.prefsKey), active.encode());
  });

  testWidgets('a signed-in account with no registered hosts retains the network entry', (tester) async {
    await pump(tester, FakeRelayBackend(user: sampleRelayUser, hosts: const []));
    expect(find.byKey(networkEntry), findsOneWidget);
    expect(find.text('还没有主机'), findsOneWidget);
  });

  testWidgets('an unavailable backend retains an explanatory network entry', (tester) async {
    await pump(tester, const UnavailableRelayBackend());
    expect(find.byKey(networkEntry), findsOneWidget);
    expect(find.text('暂不可用'), findsOneWidget);
  });

  for (final width in [320.0, 430.0]) {
    testWidgets('network entry remains usable at width $width', (tester) async {
      await pump(tester, FakeRelayBackend(), width: width);
      expect(find.byKey(networkEntry), findsOneWidget);
      await tester.ensureVisible(find.byKey(networkEntry));
      await tester.tap(find.byKey(networkEntry));
      await frames(tester);
      expect(find.byType(RemoteScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
