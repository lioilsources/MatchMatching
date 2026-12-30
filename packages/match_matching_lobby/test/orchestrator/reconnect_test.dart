import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

void main() {
  test('host disconnect -> delay -> BROWSING -> rejoin new host', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachClient(async);

      h.disconnected(async, peerA, reason: 'host died');
      expect(h.orch.state, isA<LobbyRediscovering>());
      expect(h.log.counters[CounterNames.reconnects], 1);

      async.elapse(h.timings.hostLossRediscoveryDelay -
          const Duration(milliseconds: 1));
      expect(h.orch.state, isA<LobbyRediscovering>(),
          reason: 'must wait out the settle delay');

      async.elapse(const Duration(milliseconds: 2));
      expect(h.orch.state, isA<LobbyBrowsing>());

      // A new host appears; we join it.
      h.found(async, peerB, h.beacon(hostIdB, name: 'newhost'));
      async.elapse(h.timings.discoveryGrace);
      async.flushMicrotasks();
      h.connected(async, peerB);
      h.receive(
          async,
          peerB,
          WelcomeMessage(lobbyId: hostIdB, roster: [
            const RosterEntry(
                instanceId: hostIdB, displayName: 'newhost', isHost: true),
            RosterEntry(
                instanceId: h.identity.instanceId,
                displayName: 'me',
                isHost: false),
          ]));
      expect(h.orch.state, isA<LobbyClientState>());
      expect((h.orch.state as LobbyClientState).lobbyId, hostIdB);
    });
  });

  test('host bye -> same rediscovery flow', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachClient(async);
      h.receive(async, peerA, const ByeMessage(instanceId: hostIdA));
      expect(h.orch.state, isA<LobbyRediscovering>());
      expect(h.log.counters[CounterNames.reconnects], 1);
    });
  });

  test('silent host -> peer timeout -> rediscovery', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachClient(async);
      // Host never sends anything again; our pings go unanswered.
      async.elapse(const Duration(seconds: 10));
      expect(h.log.counters[CounterNames.peerTimeouts], 1);
      expect(h.log.counters[CounterNames.reconnects], 1);
      expect(
          h.orch.state,
          anyOf(isA<LobbyRediscovering>(), isA<LobbyBrowsing>(),
              isA<LobbyHostingState>()));
    });
  });

  test('roster updates from host are applied', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachClient(async);
      expect(h.orch.roster.length, 2);
      h.receive(
          async,
          peerA,
          RosterMessage(roster: [
            const RosterEntry(
                instanceId: hostIdA, displayName: 'host', isHost: true),
            RosterEntry(
                instanceId: h.identity.instanceId,
                displayName: 'me',
                isHost: false),
            const RosterEntry(
                instanceId: hostIdB, displayName: 'carol', isHost: false),
          ]));
      expect(h.orch.roster.length, 3);
      expect(h.orch.roster.last.displayName, 'carol');
    });
  });

  test('stop() sends bye and returns to IDLE', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachClient(async);
      h.orch.stop();
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyIdle>());
      expect(h.lastSentTo(peerA), isA<ByeMessage>());
    });
  });
}
