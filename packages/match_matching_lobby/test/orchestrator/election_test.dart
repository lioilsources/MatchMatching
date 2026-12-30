import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';

import 'harness.dart';

void main() {
  test('no lobby found -> hosts exactly when window+jitter elapses', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.backend.browsing, isTrue);

      async.elapse(h.window - const Duration(milliseconds: 1));
      expect(h.orch.state, isA<LobbyBrowsing>(),
          reason: 'must not host before the window elapses');

      async.elapse(const Duration(milliseconds: 2));
      expect(h.orch.state, isA<LobbyHostingState>());
      expect(h.log.counters[CounterNames.hostElections], 1);
      expect(h.backend.advertised, isNotNull);
      expect(h.backend.advertised!.hostInstanceId, h.identity.instanceId);
      expect(h.backend.browsing, isTrue,
          reason: 'host keeps browsing as the split-brain guard');
    });
  });

  test('lobby found early -> becomes client, never hosts', () {
    fakeAsync((async) {
      // Long peerTimeout: the scripted FakeBackend host never answers pings
      // and this test is about the election, not about host-loss recovery.
      final h = Harness(timings: const LobbyTimings(peerTimeout: Duration(hours: 1)));
      h.reachClient(async);
      expect(h.orch.state, isA<LobbyClientState>());
      expect(h.orch.roster.length, 2);

      async.elapse(const Duration(seconds: 30));
      expect(h.orch.state, isA<LobbyClientState>());
      expect(h.log.counters[CounterNames.hostElections], 0);
      expect(h.backend.advertised, isNull);
    });
  });

  test('discovery grace: connect happens after grace, not immediately', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      h.found(async, peerA, h.beacon(hostIdA));
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.backend.connectCalls, isEmpty);

      async.elapse(h.timings.discoveryGrace);
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyConnecting>());
      expect(h.backend.connectCalls, [peerA]);
    });
  });

  test('multiple lobbies visible -> joins lexicographically smallest id', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      h.found(async, peerB, h.beacon(hostIdB)); // B arrives first
      h.found(async, peerA, h.beacon(hostIdA)); // A sorts lower
      async.elapse(h.timings.discoveryGrace);
      async.flushMicrotasks();
      expect(h.backend.connectCalls, [peerA]);
    });
  });

  test('full lobby is not a join candidate', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      h.found(async, peerA, h.beacon(hostIdA, members: 8, maxMembers: 8));
      async.elapse(h.timings.discoveryGrace);
      expect(h.orch.state, isA<LobbyBrowsing>());

      async.elapse(h.window);
      expect(h.orch.state, isA<LobbyHostingState>(),
          reason: 'only a full lobby visible -> host a new one');
    });
  });

  test('version-mismatched beacon is ignored entirely', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      h.found(async, peerA, h.beacon(hostIdA, v: 99));
      async.elapse(h.timings.discoveryGrace);
      expect(h.orch.state, isA<LobbyBrowsing>());
      expect(h.backend.connectCalls, isEmpty);
    });
  });

  test('own beacon echo is never treated as a lobby', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      h.found(async, 'self-echo', h.beacon(h.identity.instanceId));
      async.elapse(h.window + const Duration(milliseconds: 1));
      expect(h.orch.state, isA<LobbyHostingState>(),
          reason: 'nothing but our own echo -> host');
    });
  });

  test('beacon arriving inside grace straddling window end still joins', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      // Beacon lands 50 ms before the window ends; grace extends past it.
      async.elapse(h.window - const Duration(milliseconds: 50));
      h.found(async, peerA, h.beacon(hostIdA));
      async.elapse(const Duration(milliseconds: 51));
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyConnecting>(),
          reason: 'window timer must prefer joining over hosting');
      expect(h.log.counters[CounterNames.hostElections], 0);
    });
  });

  test('per-source discovery counters increment once per lobby+source', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      final beacon = h.beacon(hostIdA);
      h.found(async, peerA, beacon);
      h.found(async, peerA, beacon); // duplicate — same source
      expect(h.log.counters['peersFound.loopback'], 1);
    });
  });
}
