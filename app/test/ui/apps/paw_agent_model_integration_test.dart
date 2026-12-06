import 'dart:io';

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/paw_agent_sessions.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/apps/paw_dsh_agent_page.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../packages/dsh_client/test/support/fake_dsh.dart';
import '../../chat/support/harness.dart';
import '../../chat/support/session_sync_host.dart';

const _trading = 'trading-model-fixture';
const _ordinary = 'ordinary-model-fixture';
const _atlas = {'provider': 'fixture-provider', 'model': 'atlas'};
const _delta = {'provider': 'fixture-provider', 'model': 'delta'};

Future<void> _until(WidgetTester tester, bool Function() ready, String reason) async {
  for (var frame = 0; frame < 160 && !ready(); frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(ready(), isTrue, reason: reason);
}

void main() {
  testWidgets('trading agent model picks reach the selected role conversation and survive a fresh entry', (
    tester,
  ) async {
    await HttpOverrides.runWithHttpOverrides(() async {
      usePhoneView(tester);
      SharedPreferences.setMockInitialValues({});
      late FakeDsh host;
      late DshClient client;
      final models = {_trading: _atlas, _ordinary: _atlas};
      final modelWrites = <Map<String, Object?>>[];
      Map<String, Object?> projection(String id) => {
        'asOfSeq': 1,
        'values': {
          'agentPreset': id == _trading ? pawTradingAgentPreset : 'standard',
          'modelSelection': {'next': models[id]},
        },
      };
      Map<String, Object?> reply(Object? value) => {'ok': true, 'value': value};
      await tester.runAsync(() async {
        host = await FakeDsh.start();
        host.handlers.addAll({
          'agentPresets/list': (_) => reply({
            'presets': [
              {'id': 'standard', 'isDefault': true},
              {'id': pawTradingAgentPreset},
            ],
          }),
          'agentPresets/read': (_) => reply({'agentPreset': pawTradingAgentPreset, 'content': 'fixture role'}),
          'session/list': (_) => reply({
            'items': [
              for (final id in models.keys)
                {'sessionId': id, 'updatedAt': 1796140800000, 'blank': false, 'projections': projection(id)},
            ],
          }),
          'session/projections': (args) => reply(projection((args['request'] as Map)['sessionId'] as String)),
          'session/modelCatalog': (_) => reply({
            'default': _atlas,
            'routableProviders': ['fixture-provider'],
            'groups': [
              {
                'id': 'fixture-provider',
                'name': 'Fixture Channel',
                'models': [
                  {'id': 'atlas', 'name': 'Fixture Atlas'},
                  {'id': 'delta', 'name': 'Fixture Delta'},
                ],
              },
            ],
            'failures': [],
          }),
          'session/selectModel': (args) {
            final request = (args['request'] as Map).cast<String, Object?>();
            modelWrites.add(request);
            final selected = models[_trading] = request['model'] == 'delta' ? _delta : _atlas;
            return reply({'selected': selected});
          },
        });
        host.onOpen = (socket, stream, endpoint, payload) {
          if (endpoint != 'session/follow') return;
          final request = (payload['args'] as Map)['request'] as Map;
          final id = (request['address'] as Map)['sessionId'] as String;
          final base = syncSnapshot(1);
          socket.item(stream, {
            ...base,
            'header': {...(base['header'] as Map), 'id': id, 'agentPreset': pawTradingAgentPreset},
            'cursor': 1,
            'records': [syncEvent('turn/start', 0, 1), syncEvent('turn/end', 1, 1)],
            'projections': projection(id),
          });
        };
        final connection = DshConnection(host.baseUri);
        await connection.login(FakeDsh.token);
        client = DshClient.withCarrier(DshHttpCarrier(connection));
        await client.mux.ready();
      });
      final home = client.mux.generation?.home;
      final preference = PawAgentSelection.preferenceKey(HostRef.local, home: home);
      final prefs = await SharedPreferences.getInstance();
      expect(home, isNotEmpty);
      await prefs.setString(preference, _trading);

      Future<void> open() async {
        final harness = ChatHarness(
          session: _ordinary,
          connectionOverride: activeConnectionProvider.overrideWithValue(
            AsyncData(HostConnection(client: client, isLocal: true)),
          ),
        );
        await tester.pumpWidget(
          testApp(
            const PawDshAgentPage(),
            overrides: [
              for (final override in harness.overrides)
                if (override.origin != chatProvider && override.origin != modelCatalogProvider) override,
            ],
          ),
        );
        await _until(tester, () => find.byType(Composer).evaluate().isNotEmpty, 'native trading composer has loaded');
        await _until(tester, () => container().read(chatProvider(_trading)).controlReady, 'trading snapshot accepted');
      }

      Future<void> close() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      Future<void> pick(String label, String id) async {
        await tester.tap(find.byType(TextField));
        await pumpFrames(tester, 6);
        await tester.tap(find.byKey(const ValueKey('composer-model')));
        await _until(tester, () => find.text(label).hitTestable().evaluate().isNotEmpty, 'model catalog is available');
        await tester.tap(find.text(label).hitTestable());
        await _until(
          tester,
          () => modelWrites.lastOrNull?['model'] == id && container().read(chatProvider(_trading)).model?.model == id,
          'same trading conversation receives the selected model',
        );
        await tester.pump(const Duration(milliseconds: 400));
        await _until(tester, () {
          final catalog = container().read(modelCatalogProvider);
          return !catalog.isLoading && catalog.hasValue;
        }, 'updated model catalog has answered');
      }

      try {
        await open();
        expect(container().read(chatProvider(_trading)).model?.model, 'atlas');
        await pick('Fixture Delta', 'delta');
        expect(container().read(currentSessionProvider), _ordinary);
        await close();
        await open();
        expect(container().read(pawAgentSelectionProvider), _trading);
        expect(container().read(chatProvider(_trading)).model?.model, 'delta');
        await pick('Fixture Atlas', 'atlas');
        expect(modelWrites.map((request) => request['sessionId']), [_trading, _trading]);
        expect(models[_ordinary], _atlas);
        expect(host.rpcCalls.where((rpc) => rpc['method'] == 'session/create'), isEmpty);
        expect(container().read(currentSessionProvider), _ordinary);
      } finally {
        await close();
        await tester.runAsync(() async {
          await client.close();
          await host.close();
        });
      }
    }, RealSyncHttp());
  });
}

ProviderContainer container() =>
    ProviderScope.containerOf(find.byType(PawDshAgentPage).evaluate().single, listen: false);
