import 'dart:convert';

import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/compose_inbox.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:dsh_app/ui/shell/root_gate.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';
import 'support/fake_ssh.dart';

const autoConnectKey = 'remote_auto_connect_on_startup';

/// A host whose link can never open (Studio unreachable).
class _FailingLink implements HostLink {
  @override
  HostLinkStatus get status =>
      const HostLinkStatus(HostLinkPhase.failed, error: HostLinkError(HostLinkErrorKind.unreachable, 'offline'));

  @override
  Stream<HostLinkStatus> get statuses => const Stream<HostLinkStatus>.empty();

  @override
  DshClient? get currentClient => null;

  @override
  Stream<DshClient> get clients => const Stream<DshClient>.empty();

  @override
  Future<DshClient> open() async => throw const HostLinkError(HostLinkErrorKind.unreachable, 'offline');

  @override
  void kick() {}

  @override
  void retry() {}

  @override
  Future<void> close() async {}
}

void main() {
  void seed(HostRef host) => SharedPreferences.setMockInitialValues({
    HostsController.prefsKey: jsonEncode([sampleSsh.toJson()]),
    ActiveHostController.prefsKey: host.encode(),
  });
  final relay = FakeRelayBackend(user: sampleRelayUser);

  testWidgets('startup preference is editable and does not disconnect the active host', (tester) async {
    seed(HostRef.ssh(sampleSsh.id));
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        home: const RemoteScreen(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(relay),
          hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(HostLinkStatus.idle)),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final tile = find.byKey(const ValueKey('remote-auto-connect'));
    await tester.scrollUntilVisible(tile, 300);
    await tester.pump();
    final toggle = find.descendant(of: tile, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pump();
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect((await SharedPreferences.getInstance()).getBool(autoConnectKey), isFalse);
    expect(c.read(activeHostProvider), HostRef.ssh(sampleSsh.id));
    expect(find.text('连接上次使用的主机'), findsOneWidget);
  });

  testWidgets('问 AI in the bar asks how to connect a computer', (tester) async {
    seed(HostRef.local);
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        home: const RemoteScreen(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(relay),
          hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(HostLinkStatus.idle)),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('问 AI'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    expect(c.read(composeInboxProvider).single.text, '/dsh-go-guide 怎么连接自己的电脑或服务器？和用本机有什么不同？');
  });

  testWidgets('the startup preference stays out of the way until a remote host exists', (tester) async {
    SharedPreferences.setMockInitialValues({});
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        home: const RemoteScreen(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(FakeRelayBackend()),
          hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(HostLinkStatus.idle)),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('remote-auto-connect')), findsNothing);
  });

  testWidgets('cold start on an unreachable host falls back to 本机 with a visible notice', (tester) async {
    seed(HostRef.ssh(sampleSsh.id));
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        home: const RootGate(home: Scaffold(body: Text('home'))),
        brightness: Brightness.light,
        overrides: [
          operatingSystemProvider.overrideWithValue('android'),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
          settingsProvider.overrideWith(
            () => FakeSettings(const AppSettings(loaded: true, apiKey: 'key', autoStartLocal: false)),
          ),
          hostLinkProvider.overrideWith((ref, host) => host.isLocal ? null : _FailingLink()),
          startupHostGraceProvider.overrideWithValue(const Duration(milliseconds: 50)),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('home'), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(RootGate)));
    for (var i = 0; i < 40 && find.text('没能连上「电脑」，已回到本机').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(container.read(activeHostProvider), HostRef.local);
    expect(find.text('没能连上「电脑」，已回到本机'), findsOneWidget);
    expect(find.text('管理远程主机'), findsOneWidget);
    // The saved host is still the one the next launch tries.
    final prefs = await SharedPreferences.getInstance();
    expect(HostRef.decode(prefs.getString(ActiveHostController.prefsKey)), HostRef.ssh(sampleSsh.id));
  });
}
