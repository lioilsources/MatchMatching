import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/backend/lobby_backend.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';

import 'harness.dart';

void main() {
  test('watchdog retries with counters, then gives up back to BROWSING', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      expect((h.orch.state as LobbyConnecting).attempt, 1);
      expect(h.log.counters[CounterNames.connectAttempts], 1);

      async.elapse(h.timings.connectAttemptTimeout);
      async.flushMicrotasks();
      expect((h.orch.state as LobbyConnecting).attempt, 2);
      expect(h.log.counters[CounterNames.connectRetries], 1);
      expect(h.backend.disconnectCalls, [peerA]);

      async.elapse(h.timings.connectAttemptTimeout);
      async.flushMicrotasks();
      expect((h.orch.state as LobbyConnecting).attempt, 3);
      expect(h.log.counters[CounterNames.connectRetries], 2);

      async.elapse(h.timings.connectAttemptTimeout);
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyBrowsing>(),
          reason: 'attempt 3 exhausted -> full discovery restart');
      expect(h.log.counters[CounterNames.connectFailures], 1);
      expect(h.backend.connectCalls, [peerA, peerA, peerA]);
    });
  });

  test('PeerLost mid-connect retries immediately without waiting watchdog',
      () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.disconnected(async, peerA);
      expect((h.orch.state as LobbyConnecting).attempt, 2);
      expect(h.log.counters[CounterNames.connectRetries], 1);
      expect(h.backend.connectCalls, [peerA, peerA]);
    });
  });

  test('another lobby appearing during connect is recorded but ignored', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async, peerId: peerA, hostId: hostIdA);
      h.found(async, peerB, h.beacon(hostIdB));
      async.elapse(h.timings.discoveryGrace * 2);
      expect(h.orch.state, isA<LobbyConnecting>());
      expect((h.orch.state as LobbyConnecting).target.peerId, peerA);
      expect(h.backend.connectCalls, [peerA]);
    });
  });

  test('orchestrator-initiated disconnect echo does not double-retry', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      // Watchdog fires -> orchestrator disconnects peer, retries (attempt 2).
      async.elapse(h.timings.connectAttemptTimeout);
      async.flushMicrotasks();
      expect((h.orch.state as LobbyConnecting).attempt, 2);
      // Backend now echoes the disconnect we initiated.
      h.disconnected(async, peerA, reason: 'local disconnect echo');
      expect((h.orch.state as LobbyConnecting).attempt, 2,
          reason: 'echo must not consume another attempt');
      expect(h.log.counters[CounterNames.connectRetries], 1);
    });
  });

  test('connect backend error retries like a timeout', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachConnecting(async);
      h.backend.emit(const BackendErrorEvent(
          operation: 'connect', message: 'simulated failure'));
      async.flushMicrotasks();
      expect((h.orch.state as LobbyConnecting).attempt, 2);
      expect(h.log.counters[CounterNames.backendErrors], 1);
    });
  });

  group('keepBrowsingUntilConnected capability (iOS Multipeer)', () {
    test('browsing stays alive during connect, stops after connected', () {
      fakeAsync((async) {
        final h = Harness(
            capabilities:
                const BackendCapabilities(keepBrowsingUntilConnected: true));
        h.reachConnecting(async);
        expect(h.backend.browsing, isTrue,
            reason: 'MC invite lives on the browser — must not stop yet');
        h.connected(async, peerA);
        expect(h.backend.browsing, isFalse);
      });
    });

    test('default capability stops browsing when connect begins', () {
      fakeAsync((async) {
        final h = Harness();
        h.reachConnecting(async);
        expect(h.backend.browsing, isFalse);
      });
    });
  });
}
