// A role probe is a read, so a stalled relay/SSH host must not own an
// unbounded spinner. These tests pin the deadline that lets the PAW entry fall
// through to the read-only market surface instead of loading forever.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/state/paw_agent_sessions.dart';

/// A host that accepts the call and never answers, like a relay that stopped
/// forwarding without closing the stream.
class _SilentCarrier extends DshCarrier {
  @override
  String get kind => 'silent';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args,
          {Duration? timeout}) =>
      Completer<RpcResult>().future;

  @override
  Future<DshMuxLink> openLink(MuxOptions options) =>
      Future.error(const DshTransportException('no mux in tests'));

  @override
  Future<void> close() async {}
}

Matcher _admission(String code) => isA<PawAgentAdmissionException>()
    .having((e) => e.code, 'code', code);

void main() {
  test('a silent host fails the role probe closed instead of hanging', () async {
    final authority = PawAgentAuthority(
      DshClient.withCarrier(_SilentCarrier()),
      () => true,
    );
    final started = DateTime.now();
    await expectLater(
      authority.verifyRole(),
      throwsA(_admission('PAW_TRADING_ROLE_TIMEOUT')),
    );
    final elapsed = DateTime.now().difference(started);
    expect(elapsed, lessThan(const Duration(seconds: 30)),
        reason: 'the role probe must be bounded by roleProbeTimeout');
  }, timeout: const Timeout(Duration(seconds: 45)));
}
