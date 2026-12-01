// The transport a DSH Remote host was reached through is recorded per host and
// read back after a restart, before any new connection has a measurement.

import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/remote/host_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_relay.dart';
import 'support/wait.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer container(FakeRelayBackend relay) {
    final c = ProviderContainer(
      overrides: [
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
        relayBackendProvider.overrideWithValue(relay),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('the last relay path is recorded per host and survives a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final relay = FakeRelayBackend(user: sampleRelayUser)..path = RelayPath.turn;
    final c = container(relay);
    final sub = c.listen(activeConnectionProvider, (_, _) {});
    addTearDown(sub.close);
    await c.read(relayAccountProvider.future);
    c.read(activeHostProvider.notifier).select(const HostRef.relay('mac', name: '家里的 Mac'));
    await until(c, activeConnectionProvider, (s) => s.value != null, what: 'relay 已连接');
    await until(c, relayPathProvider, (paths) => paths['mac'] == RelayPath.turn, what: '路径已记录');

    // The write is not awaited by the connection; let it land.
    SharedPreferences? prefs;
    for (var i = 0; i < 50; i++) {
      prefs = await SharedPreferences.getInstance();
      if (prefs.getString(RelayPathStore.prefsKey)?.contains('turn') == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(prefs!.getString(RelayPathStore.prefsKey), contains('turn'));

    // App restart: a fresh container has no live link yet.
    final again = container(FakeRelayBackend(user: sampleRelayUser));
    await again.read(relayPathProvider.notifier).ready;
    expect(again.read(relayPathProvider)['mac'], RelayPath.turn);
    expect(
      HostStatusView.ofRelayHost(sampleRelayHosts.first, lastPath: again.read(relayPathProvider)['mac']).label,
      '在线 · TURN',
    );
  });

  test('an offline host row keeps the last path as history', () {
    expect(HostStatusView.ofRelayHost(sampleRelayHosts.last, lastPath: RelayPath.relay).label, '离线 · 上次 Relay 中继');
    expect(HostStatusView.ofRelayHost(sampleRelayHosts.first).label, '在线');
    expect(HostStatusView.ofRelayHost(sampleRelayHosts.last).label, '离线');
  });
}
