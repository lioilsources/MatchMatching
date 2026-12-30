import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

void main() {
  test('hello is sent immediately on transport connect', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      expect(h.orch.state, isA<LobbyHandshaking>());
      final hello = h.lastSentTo(peerA);
      expect(hello, isA<HelloMessage>());
      expect((hello as HelloMessage).instanceId, h.identity.instanceId);
      expect(hello.protocolVersion, 1);
    });
  });

  test('handshake timeout -> back to BROWSING', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      async.elapse(h.timings.handshakeTimeout);
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.log.counters[CounterNames.handshakeTimeouts], 1);
      expect(h.backend.disconnectCalls, contains(peerA));
    });
  });

  test('reject -> counter + back to BROWSING', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      h.receive(async, peerA, const RejectMessage(reason: 'lobby full'));
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.log.counters[CounterNames.handshakeRejects], 1);
    });
  });

  test('welcome with wrong protocol version -> leave + BROWSING', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      h.receive(async, peerA,
          const WelcomeMessage(protocolVersion: 99, lobbyId: hostIdA, roster: []));
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.log.counters[CounterNames.handshakeRejects], 1);
    });
  });

  test('welcome from a non-target peer is ignored', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      h.receive(async, peerB,
          const WelcomeMessage(lobbyId: hostIdB, roster: []));
      expect(h.orch.state, isA<LobbyHandshaking>(),
          reason: 'a rogue welcome must not hijack the handshake');
    });
  });

  test('disconnect during handshake -> BROWSING', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.connected(async, peerA);
      h.disconnected(async, peerA);
      expect(h.orch.state, isA<LobbyBrowsing>());
    });
  });
}
