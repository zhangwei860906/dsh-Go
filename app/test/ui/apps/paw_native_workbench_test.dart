import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/paw_workbench_store.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/ui/apps/paw_app_page.dart';
import 'package:dsh_app/ui/apps/paw_native_document.dart';
import 'package:dsh_app/ui/apps/paw_native_read_page.dart';
import 'package:dsh_app/ui/apps/paw_native_release.g.dart';
import 'package:dsh_app/ui/apps/paw_workbench_transport.dart';
import 'package:dsh_app/ui/apps/paw_workbench_world.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../shell/golden_harness.dart';
import '../../web/support/fake_webview.dart';

class FixtureConnection extends DshConnection {
  FixtureConnection(this.artifact) : super(Uri.parse('http://127.0.0.1:1'));
  final Uint8List artifact;
  final calls = <String>[];
  bool scopeChanged = false;
  bool writeUnknown = false;
  bool readOnly = false;
  bool advertiseContradictoryWrite = false;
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
    expect(maxResponseBytes, isNotNull);
    if (path.endsWith('/artifact')) {
      expect(headers?['x-paw-scope'], 'a' * 64);
      return scopeChanged
          ? _json(403, {'code': 'PAW_SCOPE_CHANGED'})
          : DshHttpResponse(200, 'application/octet-stream', artifact);
    }
    expect(path.endsWith('/status'), true);
    return _json(200, {
      'read_only': readOnly,
      'write_enabled': !readOnly,
      'version': pawExpectedVersion,
      'shared_html_sha256': pawExpectedSiteSha256,
      'transport': 'dsh-existing-http-v2',
      'scope_binding': 'a' * 64,
      'available_read_actions': ['projects', 'ddc_products'],
      'available_write_actions': [if (!readOnly || advertiseContradictoryWrite) 'save_project'],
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
    expect(path, anyOf('/dsh-go/v1/paw-workbench/read', '/dsh-go/v1/paw-workbench/write'));
    expect(followRedirects, false);
    expect(maxResponseBytes, 4 * 1024 * 1024);
    final body = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
    bodies.add(body);
    expect(body['scope_binding'], 'a' * 64);
    if (scopeChanged) return _json(403, {'code': 'PAW_SCOPE_CHANGED'});
    if (path.endsWith('/write')) {
      if (writeUnknown) return _json(200, {'unknown': true, 'code': 'PAW_WRITE_RESULT_UNKNOWN'});
      return _json(200, {
        'result': {'structuredContent': {'kind': 'strategy_project', 'conversation_id': 'conv-1', 'revision': 9}},
      });
    }
    return _json(200, {
      'result': {
        'structuredContent': {'kind': 'strategy_project_list', 'items': []},
      },
    });
  }
}

void main() {
  test('scope continuity stays native and a changed lease retires all reads', () async {
    final conn = FixtureConnection(Uint8List(0));
    addTearDown(conn.close);
    final t = PawWorkbenchTransport(conn, expectedVersion: pawExpectedVersion, expectedSha256: pawExpectedSiteSha256);
    final status = await t.discover();
    expect(status.containsKey('scope_binding'), false);
    expect(t.available, contains('projects'));
    expect(t.writes, contains('save_project'));
    await t.read('projects', {'limit': 1});
    conn.scopeChanged = true;
    await expectLater(
      t.read('projects', {}),
      throwsA(isA<PawHostException>().having((e) => e.code, 'code', 'PAW_SCOPE_CHANGED')),
    );
    expect(t.available, isEmpty);
    await expectLater(t.read('projects', {}), throwsA(isA<PawHostException>()));
    t.close();
  });
  test('V2 read-only carrier admits reads and refuses writes before HTTP dispatch', () async {
    final conn = FixtureConnection(Uint8List(0))..readOnly = true;
    addTearDown(conn.close);
    final transport = PawWorkbenchTransport(conn, expectedVersion: pawExpectedVersion, expectedSha256: pawExpectedSiteSha256);
    final status = await transport.discover();
    expect(status['read_only'], true);
    expect(transport.available, contains('projects'));
    expect(transport.writes, isEmpty);
    await transport.read('projects', {});
    await expectLater(
      transport.write('save_project', {}),
      throwsA(isA<PawHostException>().having((e) => e.code, 'code', 'DSH_WRITE_CAPABILITY_UNAVAILABLE')),
    );
    expect(conn.bodies.map((body) => body['action']), ['projects']);
    conn.advertiseContradictoryWrite = true;
    await expectLater(
      transport.discover(),
      throwsA(isA<PawHostException>().having((e) => e.code, 'code', 'PAW_HOST_CONTRACT_MISMATCH')),
    );
    expect(transport.available, isEmpty);
  });
  test('scope change after discovery blocks artifact before rendering', () async {
    final conn = FixtureConnection(Uint8List(0));
    addTearDown(conn.close);
    final t = PawWorkbenchTransport(conn, expectedVersion: pawExpectedVersion, expectedSha256: pawExpectedSiteSha256);
    await t.discover();
    conn.scopeChanged = true;
    await expectLater(
      t.loadArtifact(),
      throwsA(isA<PawHostException>().having((e) => e.code, 'code', 'PAW_SCOPE_CHANGED')),
    );
    expect(t.available, isEmpty);
    t.close();
  });
  test('a write never retries and an unknown effect stays explicit', () async {
    final conn = FixtureConnection(Uint8List(0));
    addTearDown(conn.close);
    final t = PawWorkbenchTransport(conn, expectedVersion: pawExpectedVersion, expectedSha256: pawExpectedSiteSha256);
    await t.discover();
    await t.write('save_project', {'conversation_id': 'conv-1', 'expected_revision': 8, 'draft': {}});
    expect(conn.bodies, hasLength(1));
    expect(conn.bodies.single['action'], 'save_project');
    conn.writeUnknown = true;
    final unknown = await t.write('save_project', {'conversation_id': 'conv-1', 'expected_revision': 9, 'draft': {}});
    expect(unknown['unknown'], true);
    expect(conn.bodies, hasLength(2));
    t.close();
  });
  test('reject unverified product bytes and external navigation', () {
    expect(
      () => PawNativeDocument.verified(
        Uint8List.fromList([1]),
        reads: {'projects'},
        writes: {'save_project'},
        storage: const {},
      ),
      throwsA(isA<PawHostException>()),
    );
    expect(
      PawNativeReadPage.navigationPolicy(const NavigationRequest(url: 'https://example.com', isMainFrame: true)),
      NavigationDecision.prevent,
    );
    expect(
      PawNativeReadPage.navigationPolicy(const NavigationRequest(url: 'about:srcdoc', isMainFrame: false)),
      NavigationDecision.navigate,
    );
    expect(PawAppPage.workbenchSignInHosts, contains('chatgpt.com'));
  });
  final fixture = Platform.environment['PAW_FRONTEND_SITE_HTML'];
  test('exact canonical document rejects forged, repeated and unauthorized messages', () {
    final bytes = File(fixture!).readAsBytesSync();
    expect(
      () => PawNativeDocument.verified(bytes, reads: {'host_paper_confirm'}, writes: {'save_project'}, storage: const {}),
      throwsA(isA<PawHostException>()),
    );
    expect(
      () => PawNativeDocument.verified(bytes, reads: {'projects'}, writes: {'paper_confirm'}, storage: const {}),
      throwsA(isA<PawHostException>()),
    );
    final doc = PawNativeDocument.verified(
      bytes,
      reads: {'projects'},
      writes: {'save_project'},
      storage: const {
        'local': {'paw.draft': 'kept'},
        'session': {},
      },
    );
    expect(doc.html, contains('sandbox="allow-scripts allow-same-origin"'));
    expect(doc.html, contains("connect-src 'none'"));
    expect(doc.html, contains('paw.draft'));
    String wire(int id, {String? nonce, String op = 'read', String action = 'projects'}) => jsonEncode({
      'nonce': nonce ?? doc.nonce,
      'id': id,
      'op': op,
      'action': action,
      'args': {'limit': 1},
    });
    expect(doc.accept(wire(1, nonce: 'forged')), isNull);
    expect(doc.accept(wire(1, action: 'host_paper_confirm')), isNull);
    expect(doc.accept(wire(1))?.action, 'projects');
    expect(doc.accept(wire(1)), isNull);
    expect(doc.accept(wire(2, op: 'write', action: 'projects')), isNull);
    expect(doc.accept(wire(2, op: 'write', action: 'save_project'))?.op, 'write');
    final reply = doc.reply(
      2,
      payload: {
        'result': {'content': '</script>'},
      },
    );
    expect(reply, contains(r'\u003c/script\u003e'));
    expect(doc.reply(2, payload: {}), isNull);
    // Storage is fire-and-forget and never carries a pending id.
    expect(
      doc.accept(jsonEncode({'nonce': doc.nonce, 'op': 'storage', 'storage': 'local', 'storageOp': 'set', 'key': 'k', 'value': 'v'}))?.op,
      'storage',
    );
    expect(
      doc.accept(jsonEncode({'nonce': doc.nonce, 'op': 'storage', 'storage': 'evil', 'storageOp': 'set', 'key': 'k', 'value': 'v'})),
      isNull,
    );
    final discuss = doc.accept(jsonEncode({'nonce': doc.nonce, 'id': 3, 'op': 'discuss', 'text': '看一下', 'pin': '{"kind":"task"}'}));
    expect(discuss?.op, 'discuss');
    expect(doc.reply(3, payload: const {'accepted': true}), isNotNull);
    expect(doc.route('#/projects'), contains('__pawRoute'));
    doc.close();
    expect(doc.accept(wire(4)), isNull);
  }, skip: fixture == null);

  testWidgets('native loader uses only dedicated verified document and channel', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = FixtureConnection(File(fixture!).readAsBytesSync());
    addTearDown(conn.close);
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: PawNativeReadPage(
            connection: conn,
            onExit: () {},
            isAuthorized: () => true,
            storage: const {'local': {}, 'session': {}},
            onStorageChanged: (_, __, ___, ____) {},
            onDiscuss: (_, _) async {},
          ),
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(conn.calls, ['/dsh-go/v1/paw-workbench/status', '/dsh-go/v1/paw-workbench/artifact']);
    expect(web.controllers, hasLength(1));
    expect(web.controller.calls, contains('loadHtmlString'));
    expect(web.controller.loads, isEmpty);
    expect(web.controller.channels.keys, ['PawHostNative']);
    web.controller.post('PawHostNative', jsonEncode({'nonce': 'forged', 'id': 1, 'op': 'read', 'action': 'projects', 'args': {}}));
    await tester.pump();
    expect(conn.calls, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('third world restores the selected project after reconnect', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = FixtureConnection(File(fixture!).readAsBytesSync());
    final client = DshClient(conn);
    addTearDown(client.close);
    final host = HostConnection(client: client, isLocal: true);
    final live = StateProvider<HostConnection?>((_) => host);
    final route = ValueNotifier<String?>('#/produce');
    addTearDown(route.dispose);
    const originalProject = '#/project/conv-existing-51';

    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(body: PawWorkbenchWorld(active: true, onExit: () {}, onDiscuss: (_, _) async {}, routeRequested: route)),
        brightness: Brightness.light,
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(host)),
          pawWorkbenchStorageProvider.overrideWith((ref, hostKey) async => const {'local': {}, 'session': {}}),
          readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(conn.calls, ['/dsh-go/v1/paw-workbench/status', '/dsh-go/v1/paw-workbench/artifact']);
    expect(web.controller.loads, isEmpty);
    final page = tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage));
    expect(page.isAuthorized(), isTrue);
    final first = web.controller;
    final nonce = RegExp(r'const nonce="([a-f0-9]+)"').firstMatch(first.htmlLoads.single)!.group(1);
    first.post('PawHostNative', jsonEncode({'nonce': nonce, 'op': 'route', 'hash': originalProject}));
    await tester.pump();

    final container = ProviderScope.containerOf(tester.element(find.byType(PawWorkbenchWorld)));
    container.read(live.notifier).state = null;
    await tester.pumpAndSettle();
    expect(page.isAuthorized(), isFalse);
    expect(find.textContaining('正在恢复'), findsOneWidget);
    first.post('PawHostNative', jsonEncode({'nonce': nonce, 'op': 'route', 'hash': '#/project/late-route'}));
    await tester.pump();

    container.read(live.notifier).state = host;
    await tester.pumpAndSettle();
    expect(conn.calls, [
      '/dsh-go/v1/paw-workbench/status',
      '/dsh-go/v1/paw-workbench/artifact',
      '/dsh-go/v1/paw-workbench/status',
      '/dsh-go/v1/paw-workbench/artifact',
    ]);
    expect(web.controllers, hasLength(2));
    final recovered = web.controllers.last.htmlLoads.single;
    expect(recovered, contains(originalProject));
    expect(recovered, isNot(contains('#/project/late-route')));
    expect(route.value, '#/produce');
    expect(web.controllers.every((controller) => controller.loads.isEmpty), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  test('workbench drafts stay host-scoped and survive a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PawWorkbenchStore();
    await store.load('local:default');
    store.apply('local:default', 'local', 'set', 'paw.draft', 'local-object');
    store.apply('ssh:studio', 'local', 'set', 'paw.draft', 'remote-object');
    expect((await store.load('local:default'))['local']!['paw.draft'], 'local-object');
    expect((await store.load('ssh:studio'))['local']!['paw.draft'], 'remote-object');
    // A value over the original page limit never evicts a valid draft.
    store.apply('local:default', 'local', 'set', 'too-big', 'x' * (64 * 1024 + 1));
    expect((await store.load('local:default'))['local']!.containsKey('too-big'), false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final restarted = PawWorkbenchStore();
    expect((await restarted.load('local:default'))['local']!['paw.draft'], 'local-object');
    expect((await restarted.load('ssh:studio'))['local']!['paw.draft'], 'remote-object');
  });

  testWidgets('switching worlds keeps the loaded page and its object', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final conn = FixtureConnection(File(fixture!).readAsBytesSync());
    addTearDown(conn.close);
    final client = DshClient(conn);
    addTearDown(client.close);
    final host = HostConnection(client: client, isLocal: true);
    final live = StateProvider<HostConnection?>((_) => host);
    final active = ValueNotifier<bool>(true);
    addTearDown(active.dispose);
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, value, _) => PawWorkbenchWorld(active: value, onExit: () {}, onDiscuss: (_, _) async {}),
          ),
        ),
        brightness: Brightness.light,
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(host)),
          pawWorkbenchStorageProvider.overrideWith((ref, hostKey) async => const {'local': {}, 'session': {}}),
          readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(web.controllers, hasLength(1));
    final loaded = conn.calls.length;
    active.value = false;
    await tester.pumpAndSettle();
    expect(conn.calls, hasLength(loaded));
    expect(web.controllers, hasLength(1));
    active.value = true;
    await tester.pumpAndSettle();
    expect(conn.calls, hasLength(loaded));
    expect(web.controllers, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('switching connections keeps each host draft bucket', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    final bytes = File(fixture!).readAsBytesSync();
    final localConn = FixtureConnection(bytes);
    final sshConn = FixtureConnection(bytes);
    final localClient = DshClient(localConn);
    final sshClient = DshClient(sshConn);
    addTearDown(localClient.close);
    addTearDown(sshClient.close);
    final local = HostConnection(client: localClient, isLocal: true);
    final ssh = HostConnection(client: sshClient, isLocal: false, kind: HostKind.ssh, hostId: 'studio');
    final live = StateProvider<HostConnection?>((_) => local);
    final asked = <String>[];
    const drafts = <String, Map<String, Map<String, String>>>{
      'local:default': {'local': {'paw.draft': 'local-object'}, 'session': {}},
      'ssh:studio': {'local': {'paw.draft': 'remote-object'}, 'session': {}},
    };
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(body: PawWorkbenchWorld(active: true, onExit: () {}, onDiscuss: (_, _) async {})),
        brightness: Brightness.light,
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(local)),
          pawWorkbenchStorageProvider.overrideWith((ref, hostKey) async {
            asked.add(hostKey);
            return drafts[hostKey]!;
          }),
          readListLiveConnectionProvider.overrideWith((ref) => ref.watch(live)),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(asked, ['local:default']);
    expect(tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage)).storage['local']!['paw.draft'], 'local-object');
    final container = ProviderScope.containerOf(tester.element(find.byType(PawWorkbenchWorld)));
    container.read(live.notifier).state = ssh;
    await tester.pumpAndSettle();
    expect(asked, ['local:default', 'ssh:studio']);
    expect(tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage)).storage['local']!['paw.draft'], 'remote-object');
    container.read(live.notifier).state = local;
    await tester.pumpAndSettle();
    // The store serves the first host's bucket from memory; switching back
    // must not reload it from disk or hand the other host's bucket to the page.
    expect(asked, ['local:default', 'ssh:studio']);
    expect(tester.widget<PawNativeReadPage>(find.byType(PawNativeReadPage)).storage['local']!['paw.draft'], 'local-object');
    expect(localConn.calls, hasLength(4));
    expect(sshConn.calls, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: fixture == null);

  testWidgets('third world stays in the app when the host is unavailable', (tester) async {
    final web = FakeWebViewPlatform();
    WebViewPlatform.instance = web;
    var exits = 0;
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(body: PawWorkbenchWorld(active: true, onExit: () => exits++, onDiscuss: (_, _) async {})),
        brightness: Brightness.light,
        overrides: [readListLiveConnectionProvider.overrideWithValue(null)],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('当前主机没有可核实'), findsOneWidget);
    expect(web.controllers, isEmpty);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(web.controllers, isEmpty);
    await tester.tap(find.text('系统首页'));
    expect(exits, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
