import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/loopback_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';

import 'harness.dart';

/// Zero jitter so both nodes' browse windows end at the same instant and
/// both become host — the exact split-brain the tie-break must resolve.
const _noJitter = LobbyTimings(browseJitterMax: Duration.zero);

LobbyOrchestrator _node(LoopbackHub hub, String id, String name) =>
    LobbyOrchestrator(
      backend: LoopbackBackend(hub),
      identity: Identity(instanceId: id, displayName: name),
      log: LogBus(nodeLabel: name),
      timings: _noJitter,
    );

void main() {
  test('simultaneous hosts: exactly the larger id yields (while empty)', () {
    fakeAsync((async) {
      final hub = LoopbackHub();
      final a = _node(hub, hostIdA, 'a'); // smaller id — must keep hosting
      final z = _node(hub, 'zzzzzzzz-0000-4000-8000-00000000000z', 'z');
      a.start();
      z.start();
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 30));

      expect(a.state, isA<LobbyHostingState>());
      expect(z.state, isA<LobbyClientState>());
      expect(z.counters[CounterNames.splitBrainYields], 1);
      expect(a.counters[CounterNames.splitBrainYields], 0);
      expect(a.roster.length, 2);
      expect(z.roster.length, 2);

      a.dispose();
      z.dispose();
      async.flushMicrotasks();
    });
  });

  test('20x simultaneous 3-node start never ends split-brained', () {
    for (var round = 0; round < 20; round++) {
      fakeAsync((async) {
        final hub = LoopbackHub();
        // Rotate ids across rounds so different nodes win the tie-break.
        final ids = [
          '${round.toRadixString(16).padLeft(8, 'a')}-0000-4000-8000-000000000001',
          '${(round * 7).toRadixString(16).padLeft(8, 'b')}-0000-4000-8000-000000000002',
          '${(round * 13).toRadixString(16).padLeft(8, 'c')}-0000-4000-8000-000000000003',
        ];
        final nodes = [
          for (var i = 0; i < 3; i++) _node(hub, ids[i], 'n$i'),
        ];
        for (final n in nodes) {
          n.start();
        }
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 60));

        final hosts = nodes.where((n) => n.state is LobbyHostingState);
        final clients = nodes.where((n) => n.state is LobbyClientState);
        expect(hosts.length, 1,
            reason: 'round $round: exactly one host must remain');
        expect(clients.length, 2,
            reason: 'round $round: everyone else joined');
        expect(hosts.single.roster.length, 3,
            reason: 'round $round: full roster on host');

        for (final n in nodes) {
          n.dispose();
        }
        async.flushMicrotasks();
      });
    }
  });

  test('host with members never yields to a rival', () {
    fakeAsync((async) {
      final h = Harness(); // FakeBackend-driven host
      h.reachHosting(async);
      h.memberJoins(async, peerB, hostIdB);
      expect(h.orch.roster.length, 2);

      // A rival with a smaller id shows up — normally we would yield.
      h.found(async, 'rival-peer', h.beacon(hostIdA));
      expect(h.orch.state, isA<LobbyHostingState>(),
          reason: 'lobby has members -> keep hosting no matter what');
      expect(h.log.counters[CounterNames.splitBrainYields], 0);
      expect(h.backend.advertised, isNotNull);
    });
  });

  test('empty host with smaller id keeps hosting when rival appears', () {
    fakeAsync((async) {
      final h = Harness(instanceId: hostIdA); // sorts below the rival
      h.reachHosting(async);
      h.found(async, 'rival-peer', h.beacon(hostIdB));
      expect(h.orch.state, isA<LobbyHostingState>());
      expect(h.log.counters[CounterNames.splitBrainYields], 0);
    });
  });

  test('empty host with larger id yields and connects to the rival', () {
    fakeAsync((async) {
      final h = Harness(); // myId sorts above hostIdA
      h.reachHosting(async);
      h.found(async, 'rival-peer', h.beacon(hostIdA));
      expect(h.orch.state, isA<LobbyConnecting>());
      expect(h.log.counters[CounterNames.splitBrainYields], 1);
      expect(h.backend.advertised, isNull, reason: 'stopped advertising');
      expect(h.backend.connectCalls, ['rival-peer']);
    });
  });
}
