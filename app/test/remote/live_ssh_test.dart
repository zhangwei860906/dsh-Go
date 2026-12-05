// Live end-to-end: real dartssh2 → real sshd → real `dsh web`, through the
// local forward, logged in with DshClient. Opt-in:
//
//   DSH_APP_LIVE_SSH=1 \
//   DSH_APP_LIVE_SSH_PORT=22422 DSH_APP_LIVE_SSH_USER=$USER \
//   DSH_APP_LIVE_SSH_KEY=/path/to/throwaway_ed25519 \
//   DSH_APP_LIVE_SSH_HOST_PUB=/path/to/host_ed25519.pub \
//   flutter test test/remote/live_ssh_test.dart
//
// Any sshd works. Without a system one, an unprivileged sshd on loopback is
// enough: host key + authorized_keys in a temp dir, `UsePAM no`,
// `StrictModes no`, `ListenAddress 127.0.0.1`, `Port 22422`, run with
// `/usr/bin/sshd -D -e -f <config>` (nothing in ~/.ssh is touched).
//
// The remote side gets an isolated temp HOME and DSH_HOME (exported by the
// bootstrap), so the account's real ~/.dsh and ~/.dsh-app-remote are never
// touched. No model prompts are sent.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/remote/ssh/remote_bootstrap.dart';
import 'package:dsh_app/remote/ssh/remote_shell.dart';
import 'package:dsh_app/remote/ssh/ssh_link.dart';
import 'package:dsh_app/remote/ssh/ssh_transport.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';

void main() {
  final env = Platform.environment;
  final enabled = env['DSH_APP_LIVE_SSH'] == '1';
  final skip = enabled ? false : 'set DSH_APP_LIVE_SSH=1 (see file header)';

  late Directory home;
  late SshHostConfig config;
  late SshSecrets secrets;
  late Map<String, String> remoteEnv;
  final links = <SshHostLink>[];

  setUpAll(() {
    if (!enabled) return;
    home = Directory.systemTemp.createTempSync('dsh-app-live-home-');
    remoteEnv = {'HOME': home.path, 'DSH_HOME': '${home.path}/.dsh'};
    config = SshHostConfig(
      id: 'ssh-live',
      name: '本机 SSH',
      host: env['DSH_APP_LIVE_SSH_HOST'] ?? '127.0.0.1',
      port: int.parse(env['DSH_APP_LIVE_SSH_PORT'] ?? '22'),
      user: env['DSH_APP_LIVE_SSH_USER'] ?? env['USER']!,
      auth: SshAuthMethod.privateKey,
      workingDirectory: '~/work',
    );
    secrets = SshSecrets(privateKey: File(env['DSH_APP_LIVE_SSH_KEY']!).readAsStringSync());
    Directory('${home.path}/work').createSync();
  });

  tearDownAll(() async {
    if (!enabled) return;
    for (final link in links) {
      await link.close();
    }
    // Stop the dsh web the tests started (same machine, same isolated HOME).
    await RemoteDshBootstrap(LocalProcessShell(), environment: remoteEnv).stop();
    home.deleteSync(recursive: true);
  });

  SshHostLink link(SshHostConfig c, {HostKeyPrompter? prompt}) {
    final l = SshHostLink(
      config: c,
      loadSecrets: () async => secrets,
      promptHostKey: prompt,
      remoteEnvironment: remoteEnv,
      backoff: Backoff(initial: const Duration(milliseconds: 200), max: const Duration(seconds: 1), maxAttempts: 6),
    );
    links.add(l);
    return l;
  }

  test('host key preflight matches ssh-keygen', () async {
    final key = await fetchHostKey(config);
    final pub = env['DSH_APP_LIVE_SSH_HOST_PUB'];
    if (pub != null) {
      final expected = Process.runSync('ssh-keygen', ['-lf', pub]).stdout.toString().split(' ')[1];
      expect(key.fingerprint, expected);
    }
    expect(key.shortType, 'ED25519');
    config = config.copyWith(hostKeyType: () => key.type, hostKeyFingerprint: () => key.fingerprint);
  }, skip: skip);

  test(
    'connect: start dsh, tunnel, log in, list and create sessions',
    () async {
      final l = link(config);
      final steps = <HostLinkStep>{};
      l.statuses.listen((s) {
        if (s.step != null) steps.add(s.step!);
      });
      final sw = Stopwatch()..start();
      final client = await l.open().timeout(const Duration(seconds: 90));
      // ignore: avoid_print
      print('connected in ${sw.elapsedMilliseconds} ms; remote port ${l.endpoint!.port}, local ${l.localPort}');
      expect(steps, HostLinkStep.values.toSet());
      expect(l.endpoint!.reused, isFalse);

      final before = await client.listSessions();
      final created = await client.createSession(cwd: l.resolvedWorkingDirectory);
      expect(l.resolvedWorkingDirectory, '${home.path}/work');
      final after = await client.listSessions();
      expect(after.map((s) => s.sessionId), contains(created.sessionId));
      expect(after.length, before.length + 1);
      // ignore: avoid_print
      print(
        'sessions: ${before.length} → ${after.length}; cwd ${after.firstWhere((s) => s.sessionId == created.sessionId).cwd}',
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a new reply arrives over SSH and again after the link drops',
    () async {
      if (config.hostKeyFingerprint == null) {
        final key = await fetchHostKey(config);
        config = config.copyWith(hostKeyType: () => key.type, hostKeyFingerprint: () => key.fingerprint);
      }
      final l = link(config);
      final client = await l.open().timeout(const Duration(seconds: 90));
      final model = await _FakeModel.start();
      addTearDown(model.close);
      const provider = 'custom-ssh-live';
      const modelId = 'ssh-live-model';
      final keyRef = deriveProviderKeyRef(provider);
      await client.saveProvider(
        ProviderProfile(
          route: provider,
          api: ProviderApi.openaiCompletions.wire,
          baseUrl: model.baseUrl,
          apiKeyEnv: keyRef,
          models: const [
            ProviderModelSpec(id: modelId, contextWindow: 8192, maxTokens: 1024, extra: {'reasoningEfforts': false}),
          ],
        ),
      );
      await client.setProviderKey('local-ssh-fixture', ref: keyRef);
      final sessionId = (await client.createSession(cwd: l.resolvedWorkingDirectory)).sessionId;
      await client.setModel(sessionId, provider: provider, model: modelId);

      Future<String> round(String text) async {
        final events = StreamIterator(
          client.watch(
            sessionId,
            options: const WatchOptions(includeHostEvents: false, includeConnectionEvents: false),
          ),
        );
        try {
          while (await events.moveNext().timeout(const Duration(seconds: 45))) {
            if (events.current is SessionSnapshotEvent) break;
          }
          await client.prompt(sessionId, text);
          while (await events.moveNext().timeout(const Duration(seconds: 45))) {
            if (events.current case AssistantMessageEvent(:final message) when message.text == model.reply) {
              return message.text;
            }
            if (events.current case TurnEndedEvent(:final reason)) {
              if (!reason.isCompleted) {
                throw StateError('turn ended ${reason.kind}: ${reason.error ?? reason.cancelCause ?? 'no detail'}');
              }
              break;
            }
          }
        } finally {
          await events.cancel();
        }
        throw StateError('no reply to "$text" over SSH');
      }

      expect(await round('first over ssh'), model.reply);
      l.debugDropTransport();
      final deadline = DateTime.now().add(const Duration(seconds: 45));
      while (!l.status.isConnected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(l.status.isConnected, isTrue);
      expect(await round('second over ssh'), model.reply);
      expect((await client.listSessions()).map((s) => s.sessionId), contains(sessionId));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'a dropped SSH connection recovers and the same client keeps working',
    () async {
      final l = links.last;
      final client = l.currentClient!;
      l.debugDropTransport();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(l.status.phase, isNot(HostLinkPhase.connected));
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (!l.status.isConnected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(l.status.isConnected, isTrue);
      expect(identical(l.currentClient, client), isTrue);
      final sessions = await client.listSessions().timeout(const Duration(seconds: 20));
      expect(sessions, isNotEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'second connection reuses the running dsh',
    () async {
      await links.last.close();
      final l = link(config);
      final client = await l.open().timeout(const Duration(seconds: 60));
      expect(l.endpoint!.reused, isTrue);
      expect(await client.listSessions(), isNotEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a wrong pinned key fails closed', () async {
    final l = link(config.copyWith(hostKeyFingerprint: () => 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'));
    await expectLater(
      l.open(),
      throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.hostKeyMismatch)),
    );
  }, skip: skip);

  test(
    'app state: active SSH host → HostConnection → new chat in the configured cwd',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secrets = MemorySecretStore();
      final c = ProviderContainer(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          // A plain test has no services binding; the real runtime controller
          // would open the dsh/runtime event channel the moment a session is
          // created. The SSH connection under test does not use it.
          localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true))),
          sshLinkFactoryProvider.overrideWithValue(
            (ref, cfg) => SshHostLink(
              config: cfg,
              loadSecrets: () => ref.read(hostsProvider.notifier).loadSecrets(cfg.id),
              remoteEnvironment: remoteEnv,
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final hosts = c.read(hostsProvider.notifier);
      await hosts.ready;
      await hosts.saveSsh(
        config,
        secrets: SshSecrets(privateKey: File(env['DSH_APP_LIVE_SSH_KEY']!).readAsStringSync()),
      );
      c.read(activeHostProvider.notifier).select(HostRef.ssh(config.id));
      final sub = c.listen(activeConnectionProvider, (_, _) {});
      addTearDown(sub.close);
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      while (c.read(activeConnectionProvider).value == null && DateTime.now().isBefore(deadline)) {
        if (c.read(activeConnectionProvider).hasError) fail('${c.read(activeConnectionProvider).error}');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final conn = c.read(activeConnectionProvider).value!;
      expect(conn.label, '本机 SSH · SSH');
      expect(conn.workingDirectory, '${home.path}/work');

      final sessions = c.listen(sessionsProvider, (_, _) {});
      addTearDown(sessions.close);
      final id = await c.read(sessionsProvider.notifier).create();
      final listed = await conn.client.listSessions();
      expect(listed.firstWhere((s) => s.sessionId == id).cwd, '${home.path}/work');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a rejected key is a clear auth error', () async {
    final other = Directory.systemTemp.createTempSync('dsh-app-live-key-');
    addTearDown(() => other.deleteSync(recursive: true));
    Process.runSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-f', '${other.path}/k']);
    final params = SshConnectParams(
      host: config.host,
      port: config.port,
      username: config.user,
      auth: SshAuthMethod.privateKey,
      secrets: SshSecrets(privateKey: File('${other.path}/k').readAsStringSync()),
    );
    await expectLater(
      DartSshTransport.connect(params, (_) => true),
      throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.authFailed)),
    );
  }, skip: skip);
}


/// Minimal OpenAI-compatible streaming peer for the live SSH round trip. It
/// never leaves the loopback interface and answers every completion with the
/// same plain-text reply.
class _FakeModel {
  _FakeModel(this._server);

  final HttpServer _server;
  final reply = 'ssh-live-reply';

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_FakeModel> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final model = _FakeModel(server);
    server.listen(model._handle);
    return model;
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.uri.path == '/v1/models') {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'data': [{'id': 'ssh-live-model', 'object': 'model'}]}));
      await request.response.close();
      return;
    }
    if (request.method != 'POST' || !request.uri.path.endsWith('/chat/completions')) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    await request.drain<void>();
    request.response.headers.contentType = ContentType('text', 'event-stream');
    String chunk(Map<String, Object?> delta, [String? finish]) => 'data: ${jsonEncode({
      'id': 'ssh-live',
      'object': 'chat.completion.chunk',
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    })}\n\n';
    request.response.write(chunk({'role': 'assistant', 'content': reply}));
    request.response.write(chunk(const {}, 'stop'));
    request.response.write('data: [DONE]\n\n');
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}
