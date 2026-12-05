import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../packages/dsh_client/test/support/fake_dsh.dart';
import 'support/harness.dart';
import 'support/session_sync_host.dart';

const _originalSession = 'original-studio-chat';
const _replyText = '已接着执行原会话的下一步';

class _StudioHost extends ActiveHostController {
  @override
  HostRef build() => const HostRef.ssh('resume-qa-studio');
}

Map<String, Object?> _record(String kind, int seq, Map<String, Object?> data) => {
  'type': 'event',
  'event': {'type': kind, 'seq': seq, 'time': 1792700000000 + seq, 'data': data},
};

Map<String, Object?> _interruptedSnapshot() => {
  ...syncSnapshot(1),
  'header': {...(syncSnapshot(1)['header']! as Map), 'id': _originalSession},
  'cursor': 2,
  'records': [
    syncEvent('turn/start', 0, 1),
    _record('user/message', 1, syncItem('original-task')),
    _record('turn/end', 2, {
      'turn': 1,
      'reason': {'kind': 'interrupted'},
    }),
  ],
  'projections': {
    'asOfSeq': 2,
    'values': {
      'inbox': {'next-turn': <Object?>[], 'next-step': <Object?>[]},
    },
  },
};

Future<void> _pumpUntil(WidgetTester tester, bool Function() ready, String label) async {
  for (var attempt = 0; attempt < 160; attempt++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(ready(), isTrue, reason: label);
}

void main() {
  for (final transportDrops in [false, true]) {
    testWidgets('Continue recovers the original conversation over the real transport: socket closes=$transportDrops', (
      tester,
    ) async {
      await HttpOverrides.runWithHttpOverrides(() async {
        usePhoneView(tester);
        late FakeDsh host;
        late DshClient client;
        await tester.runAsync(() async {
          host = await FakeDsh.start();
          final connection = DshConnection(host.baseUri);
          await connection.login(FakeDsh.token);
          client = DshClient.withCarrier(
            DshHttpCarrier(connection),
            muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
          );
          await client.mux.ready();
        });
        final follows = <({FakeMuxSocket socket, String id})>[];
        final writes = <Map<String, Object?>>[];
        var holdSnapshot = false;
        var rejectFollow = false;
        host.onOpen = (socket, id, endpoint, payload) {
          if (endpoint != 'session/follow') return;
          follows.add((socket: socket, id: id));
          if (rejectFollow) {
            socket.send({
              'type': 'error',
              'streamId': id,
              'error': {
                'code': 'gateway/internal',
                'message': 'controlled follow failure',
                'details': {'retryable': true},
              },
            });
          } else if (!holdSnapshot) {
            socket.item(id, _interruptedSnapshot());
          }
        };
        host.handlers['session/prompt'] = (args) {
          final request = (args['request'] as Map).cast<String, Object?>();
          writes.add(request);
          final follow = follows.last;
          follow.socket.item(follow.id, syncEvent('turn/start', 3, 2));
          follow.socket.item(
            follow.id,
            _record('user/message', 4, {
              'id': 'continued-user',
              'role': 'user',
              'content': request['content'],
              'source': {'kind': 'user', 'rpcId': request['requestId']},
            }),
          );
          follow.socket.item(
            follow.id,
            _record('assistant/message', 5, {
              'turn': 2,
              'step': 1,
              'message': {
                'id': 'continued-assistant',
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': _replyText},
                ],
                'source': {'kind': 'model'},
              },
            }),
          );
          follow.socket.item(
            follow.id,
            _record('turn/end', 6, {
              'turn': 2,
              'reason': {'kind': 'completed'},
            }),
          );
          return {'ok': true};
        };

        try {
          final harness = ChatHarness(
            session: _originalSession,
            connectionOverride: activeConnectionProvider.overrideWithValue(
              AsyncData(HostConnection(client: client, isLocal: false, kind: HostKind.ssh, name: 'Studio QA')),
            ),
            extra: [activeHostProvider.overrideWith(_StudioHost.new)],
          );
          await tester.pumpWidget(
            testApp(
              const ChatScreen(),
              overrides: [
                for (final override in harness.overrides)
                  if (override.origin != chatProvider) override,
              ],
            ),
          );
          final container = ProviderScope.containerOf(tester.element(find.byType(ChatScreen)));
          ChatState state() => container.read(chatProvider(_originalSession));
          final button = find.widgetWithText(TextButton, '继续');
          await _pumpUntil(
            tester,
            () => state().controlReady && button.evaluate().isNotEmpty,
            'interrupted chat ready',
          );
          final before = client.mux.generation!.number;
          final old = follows.last;
          holdSnapshot = true;
          if (transportDrops) {
            await tester.runAsync(() async {
              // The close handshake needs client IO and fake-time progress.
              // Let _pumpUntil drive both before asserting reconnection.
              unawaited(old.socket.ws.close(1001, 'controlled socket loss'));
            });
            await _pumpUntil(
              tester,
              () => (client.mux.generation?.number ?? 0) > before && !state().controlReady,
              'new connection without the original chat snapshot',
            );
          } else {
            rejectFollow = true;
            old.socket.send({
              'type': 'error',
              'streamId': old.id,
              'error': {
                'code': 'gateway/internal',
                'message': 'controlled follow failure',
                'details': {'retryable': true},
              },
            });
            await _pumpUntil(tester, () => state().streamLost, 'follow retries exhausted');
            rejectFollow = false;
          }
          final followsBeforeTap = follows.length;
          expect(button, findsOneWidget);
          await tester.tap(button);
          await _pumpUntil(tester, () => follows.length > followsBeforeTap, 'the tap opens a fresh follow');
          expect(writes, isEmpty, reason: 'no continuation before the original snapshot');
          final fresh = follows.last;
          fresh.socket.item(fresh.id, _interruptedSnapshot());
          await _pumpUntil(
            tester,
            () => find.text(_replyText).evaluate().isNotEmpty,
            'reply appears in the original chat',
          );
          expect(writes, hasLength(1));
          expect(writes.single['sessionId'], _originalSession);
          expect(writes.single['content'], [
            {'type': 'text', 'text': '继续'},
          ]);
          expect(container.read(currentSessionProvider), _originalSession);
          expect(state().turns.last.endReason?.isCompleted, isTrue);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async {
            await client.close();
            await host.close();
          });
        }
      }, RealSyncHttp());
    });
  }
}
