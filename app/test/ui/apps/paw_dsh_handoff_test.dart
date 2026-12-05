// C-line independent verification of the third-world → DSH hand-off.
//
// The page is pinned bytes. These tests drive the real native document/channel
// (through the fake WebView platform), the real PawWorkbenchWorld/PawNativeReadPage,
// the real WorldPortal composer hand-off and the real ChatScreen composer, and a
// recording host connection. The project identity is the one shared with line B:
//   conversation_id = conv-b-site-save-20261202
//   project_id      = pawproj-b-site-save-20261202
//   revision        = 54 (after line B's 10-field save)
// This is a simulated host test; it does not claim a deployed site or device.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/composer_insert.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/paw_workbench_store.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/apps/paw_native_read_page.dart';
import 'package:dsh_app/ui/apps/paw_native_release.g.dart';
import 'package:dsh_app/ui/apps/paw_workbench_world.dart';
import 'package:dsh_app/ui/apps/world_portal.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../chat/support/harness.dart';
import '../../web/support/fake_webview.dart';

const _conversation = 'conv-b-site-save-20261202';
const _project = 'pawproj-b-site-save-20261202';
const _revision = 54;
const _discussText = '请只读回查同一 PAW 工作台项目，核对项目 ID 和修订号。';

String? _fixturePath() => Platform.environment['PAW_FRONTEND_SITE_HTML'];

Uint8List _fixtureBytes() {
  final path = _fixturePath();
  if (path == null) throw StateError('PAW_FRONTEND_SITE_HTML is not set');
  return File(path).readAsBytesSync();
}

String _nonceOf(String html) => RegExp(r'const nonce="([a-f0-9]+)"').firstMatch(html)!.group(1)!;

Map<String, Object?> _discussWire(int id, {String? nonce, int revision = _revision, String text = _discussText}) => {
  'nonce': nonce!,
  'id': id,
  'op': 'discuss',
  'text': text,
  'pin': jsonEncode({
    'kind': 'project',
    'conversation_id': _conversation,
    'project_id': _project,
    'revision': revision,
  }),
};

/// A recording carrier for the pinned status + artifact and the two allowlisted
/// read actions. A write is never expected in these tests; if one is attempted
/// it is recorded, not dispatched anywhere.
class _RecordingConnection extends DshConnection {
  _RecordingConnection(this.artifact) : super(Uri.parse('http://127.0.0.1:1'));

  final Uint8List artifact;
  final calls = <String>[];
  final bodies = <Map<String, Object?>>[];

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async {
    calls.add(path);
    expect(followRedirects, false);
    if (path.endsWith('/artifact')) {
      expect(headers?['x-paw-scope'], 'a' * 64);
      return DshHttpResponse(200, 'application/octet-stream', artifact);
    }
    if (!path.endsWith('/status')) {
      // The surrounding shell (plugins/contributions) is outside this test.
      return _json(200, const {});
    }
    return _json(200, {
      'read_only': false,
      'write_enabled': true,
      'version': pawExpectedVersion,
      'shared_html_sha256': pawExpectedSiteSha256,
      'transport': 'dsh-existing-http-v2',
      'scope_binding': 'a' * 64,
      'available_read_actions': ['project'],
      'available_write_actions': ['save_project'],
    });
  }

  DshHttpResponse _json(int status, Map<String, Object?> value) =>
      DshHttpResponse(status, 'application/json', Uint8List.fromList(utf8.encode(jsonEncode(value))));

  @override
  Future<DshHttpResponse> postBytes(
    String path,
    List<int> bytes, {
    Map<String, String>? query,
    String contentType = 'application/octet-stream',
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
    DshHttpAbort? abort,
  }) async {
    expect(followRedirects, false);
    final body = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
    bodies.add(body);
    expect(body['scope_binding'], 'a' * 64);
    if (path.endsWith('/write')) {
      return _json(200, {
        'result': {'structuredContent': {'kind': 'strategy_project', 'conversation_id': _conversation, 'revision': _revision}},
      });
    }
    if (body['action'] == 'project') {
      return _json(200, {
        'result': {
          'structuredContent': {
            'kind': 'strategy_project',
            'conversation_id': _conversation,
            'project_id': _project,
            'revision': _revision,
          },
        },
      });
    }
    return _json(200, {
      'result': {
        'structuredContent': {'kind': 'strategy_project_list', 'items': []},
      },
    });
  }
}

HostConnection _host(DshConnection connection) => HostConnection(client: DshClient(connection), isLocal: true);

/// Pumps the portal with the real ChatScreen as the DSH world and returns its
/// container plus the live-host notifier.
Future<ProviderContainer> _pumpPortal(WidgetTester tester, ChatHarness harness, HostConnection host) async {
  final live = StateProvider<HostConnection?>((_) => host);
  usePhoneView(tester);
  await tester.pumpWidget(
    testApp(
      const Scaffold(body: WorldPortal(dsh: ChatScreen())),
      overrides: [
        ...harness.overrides,
        readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
        pawWorkbenchStorageProvider.overrideWith((ref, key) async => const {'local': {}, 'session': {}}),
      ],
    ),
  );
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byType(WorldPortal)));
}

Future<void> _openWorkbench(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('world-card-workbench')));
  await tester.pumpAndSettle();
}

void main() {
  final fixture = _fixturePath();

  test('the checked-in pin is the exact canonical page and adapter', () {
    final bytes = _fixtureBytes();
    expect(sha256.convert(bytes).toString(), pawExpectedSiteSha256);
    expect(sha256.convert(utf8.encode(pawWorkbenchAdapter)).toString(), pawExpectedAdapterSha256);
    expect(pawExpectedVersion, '23.1.4');
    // Deferred disposal: pagehide must let its synchronous storage-bridge
    // messages go out before the bridge is marked disposed. The fake WebView
    // does not run this JavaScript, so pin the contract in the adapter bytes;
    // the real Chromium iframe teardown probe is the lead's receipt.
    expect(pawWorkbenchAdapter, contains('queueMicrotask'));
    expect(pawWorkbenchAdapter, contains('pagehide'));
  }, skip: fixture == null);

  test('the pinned page graph re-reads the project and refuses a moved id or revision before discussing', () {
    final source = utf8.decode(_fixtureBytes());
    // The hand-off button exists only for the DSH host transport.
    expect(source, contains('data-handoff-dsh'));
    // It re-reads the original project and compares the exact project id and
    // revision (both the receipt and the parsed page) before transport.discuss.
    expect(
      source,
      matches(RegExp(r'project_id!==\w+\|\|\w+\.revision!==\w+\|\|')),
      reason: 'the pinned bytes must keep the re-read + revision equality guard',
    );
    expect(
      source,
      matches(RegExp(r'\{kind:"project",conversation_id:[\w.]+,project_id:\w+,revision:\w+\}')),
      reason: 'the discuss pin must carry conversation_id, project_id and revision',
    );
  }, skip: fixture == null);

  testWidgets('discuss from the pinned page lands in the selected DSH composer with the exact project and revision, '
      'and only an explicit send dispatches', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = _RecordingConnection(_fixtureBytes());
    addTearDown(conn.close);
    final host = _host(conn);
    final harness = ChatHarness(
      session: 'conv-current-9',
      states: const {'conv-current-9': ChatState(loading: false)},
      connectionOverride: activeConnectionProvider.overrideWithValue(AsyncData(host)),
    );
    final container = await _pumpPortal(tester, harness, host);
    await _openWorkbench(tester);

    expect(web.controllers, hasLength(1));
    expect(
      conn.calls.where((path) => path.startsWith('/dsh-go/v1/paw-workbench')),
      ['/dsh-go/v1/paw-workbench/status', '/dsh-go/v1/paw-workbench/artifact'],
    );
    final controller = web.controller;
    final nonce = _nonceOf(controller.htmlLoads.single);
    // Opening the original project: the page reads it through the native host,
    // and the reply carries the exact project id and latest revision back.
    controller.post(
      'PawHostNative',
      jsonEncode({
        'nonce': nonce,
        'id': 1,
        'op': 'read',
        'action': 'project',
        'args': {'conversation_id': _conversation},
      }),
    );
    await tester.pumpAndSettle();
    expect(conn.bodies.last['action'], 'project');
    expect(conn.bodies.last['args'], {'conversation_id': _conversation});
    expect(controller.scripts.last, contains(_project));
    expect(controller.scripts.last, contains('"revision":$_revision'));
    controller.post('PawHostNative', jsonEncode(_discussWire(2, nonce: nonce)));
    await tester.pumpAndSettle();

    // The prompt is in the composer of the conversation selected at click time.
    final field = tester.widget<TextField>(find.byType(TextField));
    final text = field.controller!.text;
    expect(text, contains('project=$_conversation'));
    expect(text, contains('project_id=$_project'));
    expect(text, contains('revision=$_revision'));
    expect(text, contains(_discussText));
    expect(container.read(currentSessionProvider), 'conv-current-9');
    expect(container.read(composerInsertProvider), isNull, reason: 'the chat took the pending hand-off');

    // The page got an explicit acceptance reply; the person has not sent yet.
    expect(
      controller.scripts.any((s) => s.contains('__pawNativeReply') && s.contains('"accepted":true')),
      isTrue,
    );
    expect(harness.controllers['conv-current-9']!.sent, isEmpty, reason: 'no automatic send');
    expect(conn.bodies.where((body) => body['action'] == 'save_project'), isEmpty, reason: 'hand-off is read-only');

    // The only dispatch is the person's own send.
    await tester.tap(find.byIcon(AppIcons.send));
    await pumpFrames(tester, 4);
    expect(
      harness.controllers['conv-current-9']!.sent,
      [text.trim()],
      reason: 'the composer inserts a trailing space; the message is the trimmed prompt',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('a stale revision is still only placed in the composer for read-back; it is never sent or written', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = _RecordingConnection(_fixtureBytes());
    addTearDown(conn.close);
    final host = _host(conn);
    final harness = ChatHarness(
      session: 'conv-current-9',
      states: const {'conv-current-9': ChatState(loading: false)},
      connectionOverride: activeConnectionProvider.overrideWithValue(AsyncData(host)),
    );
    final container = await _pumpPortal(tester, harness, host);
    await _openWorkbench(tester);
    final controller = web.controller;
    // 53 is the pre-save revision: the page's own guard must refuse it before
    // discussing; if it ever reached the host, the native side must not send or
    // write on its own and the prompt must still carry the stale number.
    controller.post(
      'PawHostNative',
      jsonEncode(_discussWire(1, nonce: _nonceOf(controller.htmlLoads.single), revision: 53)),
    );
    await tester.pumpAndSettle();
    final text = tester.widget<TextField>(find.byType(TextField)).controller!.text;
    expect(text, contains('revision=53'));
    expect(container.read(currentSessionProvider), 'conv-current-9');
    expect(harness.controllers['conv-current-9']!.sent, isEmpty);
    expect(conn.bodies.where((body) => body['action'] == 'save_project'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('switching conversations keeps each draft and leaves the hand-off in the conversation selected at click time', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = _RecordingConnection(_fixtureBytes());
    addTearDown(conn.close);
    final host = _host(conn);
    final harness = ChatHarness(
      session: 'conv-one',
      states: const {
        'conv-one': ChatState(loading: false),
        'conv-two': ChatState(loading: false),
      },
      connectionOverride: activeConnectionProvider.overrideWithValue(AsyncData(host)),
    );
    final container = await _pumpPortal(tester, harness, host);

    // Write a draft in conv-one.
    await tester.tap(find.byKey(const ValueKey('world-card-dsh')));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'conv-one draft');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('world-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PAW 插件工作台').last);
    await tester.pumpAndSettle();

    // The person switches to conv-two, then hands the project over.
    container.read(currentSessionProvider.notifier).select('conv-two');
    await tester.pumpAndSettle();
    final controller = web.controller;
    final nonce = _nonceOf(controller.htmlLoads.single);
    // Opening the original project: the page reads it through the native host,
    // and the reply carries the exact project id and latest revision back.
    controller.post(
      'PawHostNative',
      jsonEncode({
        'nonce': nonce,
        'id': 1,
        'op': 'read',
        'action': 'project',
        'args': {'conversation_id': _conversation},
      }),
    );
    await tester.pumpAndSettle();
    expect(conn.bodies.last['action'], 'project');
    expect(conn.bodies.last['args'], {'conversation_id': _conversation});
    expect(controller.scripts.last, contains(_project));
    expect(controller.scripts.last, contains('"revision":$_revision'));
    controller.post('PawHostNative', jsonEncode(_discussWire(2, nonce: nonce)));
    await tester.pumpAndSettle();

    expect(container.read(currentSessionProvider), 'conv-two');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, contains('project_id=$_project'));
    expect(harness.controllers['conv-two']!.sent, isEmpty);

    // conv-one keeps only its own draft; conv-two keeps the hand-off.
    container.read(currentSessionProvider.notifier).select('conv-one');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'conv-one draft');
    container.read(currentSessionProvider.notifier).select('conv-two');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, contains('project_id=$_project'));
    expect(harness.controllers['conv-one']!.sent, isEmpty);
    expect(harness.controllers['conv-two']!.sent, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('switching hosts keeps each host page, project route and draft bucket apart', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final bytes = _fixtureBytes();
    final localConn = _RecordingConnection(bytes);
    final sshConn = _RecordingConnection(bytes);
    addTearDown(localConn.close);
    addTearDown(sshConn.close);
    final local = _host(localConn);
    final ssh = HostConnection(client: DshClient(sshConn), isLocal: false, kind: HostKind.ssh, hostId: 'studio');
    final live = StateProvider<HostConnection?>((_) => local);
    const drafts = <String, Map<String, Map<String, String>>>{
      'local:default': {
        'local': {'paw.draft': 'local-object'},
        'session': {},
      },
      'ssh:studio': {
        'local': {'paw.draft': 'remote-object'},
        'session': {},
      },
    };
    usePhoneView(tester);
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: PawWorkbenchWorld(active: true, onExit: () {}, onDiscuss: (_, _) async {}),
        ),
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(local)),
          readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
          pawWorkbenchStorageProvider.overrideWith((ref, key) async => drafts[key]!),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(web.controllers, hasLength(1));
    final localFirst = web.controller;
    localFirst.post(
      'PawHostNative',
      jsonEncode({'nonce': _nonceOf(localFirst.htmlLoads.single), 'op': 'route', 'hash': '#/project/conv-local-11'}),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(tester.element(find.byType(PawWorkbenchWorld)));
    container.read(live.notifier).state = ssh;
    await tester.pumpAndSettle();
    expect(web.controllers, hasLength(2));
    final sshPage = web.controllers.last;
    expect(sshPage.htmlLoads.single, isNot(contains('conv-local-11')));
    expect(tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage)).storage['local']!['paw.draft'], 'remote-object');
    sshPage.post(
      'PawHostNative',
      jsonEncode({'nonce': _nonceOf(sshPage.htmlLoads.single), 'op': 'route', 'hash': '#/project/conv-ssh-22'}),
    );
    await tester.pump();

    container.read(live.notifier).state = local;
    await tester.pumpAndSettle();
    expect(web.controllers, hasLength(3));
    final localAgain = web.controllers.last;
    expect(localAgain.htmlLoads.single, contains('conv-local-11'));
    expect(localAgain.htmlLoads.single, isNot(contains('conv-ssh-22')));
    expect(tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage)).storage['local']!['paw.draft'], 'local-object');
    expect(localConn.calls, hasLength(4));
    expect(sshConn.calls, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('a reconnected host restores its own page and project, not a late route from another connection', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = _RecordingConnection(_fixtureBytes());
    addTearDown(conn.close);
    final host = _host(conn);
    final live = StateProvider<HostConnection?>((_) => host);
    usePhoneView(tester);
    await tester.pumpWidget(
      testApp(
        Scaffold(body: PawWorkbenchWorld(active: true, onExit: () {}, onDiscuss: (_, _) async {})),
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(host)),
          readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
          pawWorkbenchStorageProvider.overrideWith((ref, key) async => const {'local': {}, 'session': {}}),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final first = web.controller;
    first.post(
      'PawHostNative',
      jsonEncode({'nonce': _nonceOf(first.htmlLoads.single), 'op': 'route', 'hash': '#/project/conv-before-reconnect'}),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(tester.element(find.byType(PawWorkbenchWorld)));
    container.read(live.notifier).state = null;
    await tester.pumpAndSettle();
    expect(find.textContaining('正在恢复'), findsOneWidget);
    first.post(
      'PawHostNative',
      jsonEncode({'nonce': _nonceOf(first.htmlLoads.single), 'op': 'route', 'hash': '#/project/conv-late'}),
    );
    await tester.pump();

    container.read(live.notifier).state = host;
    await tester.pumpAndSettle();
    expect(web.controllers, hasLength(2));
    final recovered = web.controllers.last;
    expect(recovered.htmlLoads.single, contains('conv-before-reconnect'));
    expect(recovered.htmlLoads.single, isNot(contains('conv-late')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);
}
