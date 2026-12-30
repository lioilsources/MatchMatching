import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

/// Manual mode: explicit Host (several hosts may coexist) and explicit Join
/// (SELECTING shows every visible host; the user picks one). The auto-mode
/// election and split-brain rules must NOT apply here.
void main() {
  group('manual host', () {
    test('startHosting -> HOSTING immediately, no browsing, no election', () {
      fakeAsync((async) {
        final h = Harness();
        h.startHosting(async);
        expect(h.orch.state, isA<LobbyHostingState>());
        expect(h.backend.advertised, isNotNull);
        expect(h.backend.advertised!.hostInstanceId, h.identity.instanceId);
        expect(h.backend.browsing, isFalse,
            reason: 'manual host has no split-brain guard to browse for');
        expect(h.log.counters[CounterNames.hostElections], 0,
            reason: 'an explicit host is not an election');
      });
    });

    test('never yields to a rival host, even with the lower-sorting id', () {
      fakeAsync((async) {
        // hostIdA sorts below myId — auto mode would yield to it.
        final h = Harness();
        h.startHosting(async);
        h.found(async, peerA, h.beacon(hostIdA));
        async.elapse(const Duration(seconds: 10));
        expect(h.orch.state, isA<LobbyHostingState>());
        expect(h.log.counters[CounterNames.splitBrainYields], 0);
        expect(h.backend.advertised, isNotNull);
        expect(h.backend.connectCalls, isEmpty);
      });
    });

    test('accepts members exactly like an auto-elected host', () {
      fakeAsync((async) {
        final h = Harness();
        h.startHosting(async);
        h.memberJoins(async, peerA, hostIdA, name: 'guest');
        expect(h.orch.roster.length, 2);
        expect(h.lastSentTo(peerA), isA<WelcomeMessage>());
        expect(h.backend.advertised!.members, 2);
      });
    });
  });

  group('manual join — SELECTING list', () {
    test('startJoining -> SELECTING with an empty list, browsing', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        final state = h.orch.state;
        expect(state, isA<LobbySelecting>());
        expect((state as LobbySelecting).lobbies, isEmpty);
        expect(h.backend.browsing, isTrue);
      });
    });

    test('every visible host is listed, sorted by name, full ones included',
        () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerB, h.beacon(hostIdB, name: 'zed'));
        h.found(async, peerA,
            h.beacon(hostIdA, name: 'amy', members: 8, maxMembers: 8));
        final state = h.orch.state as LobbySelecting;
        expect([for (final l in state.lobbies) l.beacon.hostName],
            ['amy', 'zed']);
        expect(state.lobbies.first.beacon.isFull, isTrue,
            reason: 'full lobbies stay visible (just not joinable)');
      });
    });

    test('beacon refresh updates the listed member count', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerA, h.beacon(hostIdA, members: 1));
        h.found(async, peerA, h.beacon(hostIdA, members: 3));
        final state = h.orch.state as LobbySelecting;
        expect(state.lobbies.single.beacon.members, 3);
      });
    });

    test('a lost host disappears from the list', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerA, h.beacon(hostIdA));
        h.found(async, peerB, h.beacon(hostIdB));
        h.backend.emit(
            const PeerLost(peerId: peerA, source: DiscoverySource.loopback));
        async.flushMicrotasks();
        final state = h.orch.state as LobbySelecting;
        expect([for (final l in state.lobbies) l.hostInstanceId], [hostIdB]);
      });
    });

    test('own echo and version-mismatched beacons are never listed', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, 'self-echo', h.beacon(h.identity.instanceId));
        h.found(async, peerA, h.beacon(hostIdA, v: 99));
        final state = h.orch.state as LobbySelecting;
        expect(state.lobbies, isEmpty);
      });
    });

    test('never auto-connects and never falls back to hosting', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerA, h.beacon(hostIdA));
        // Way past browse window + grace: auto mode would long have acted.
        async.elapse(h.window * 3);
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.backend.connectCalls, isEmpty);
        expect(h.backend.advertised, isNull);
        expect(h.log.counters[CounterNames.hostElections], 0);
      });
    });
  });

  group('manual join — joinLobby', () {
    test('happy path: pick a host -> CONNECTING -> IN_LOBBY_AS_CLIENT', () {
      fakeAsync((async) {
        final h = Harness(
            timings: const LobbyTimings(peerTimeout: Duration(hours: 1)));
        h.reachManualClient(async);
        expect(h.orch.state, isA<LobbyClientState>());
        expect(h.backend.connectCalls, [peerA]);
        expect(h.orch.roster.length, 2);
      });
    });

    test('unknown lobby id is refused, stays SELECTING', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerA, h.beacon(hostIdA));
        h.orch.joinLobby(hostIdB);
        async.flushMicrotasks();
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.backend.connectCalls, isEmpty);
      });
    });

    test('full lobby is refused locally, stays SELECTING', () {
      fakeAsync((async) {
        final h = Harness();
        h.startJoining(async);
        h.found(async, peerA, h.beacon(hostIdA, members: 8, maxMembers: 8));
        h.orch.joinLobby(hostIdA);
        async.flushMicrotasks();
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.backend.connectCalls, isEmpty);
      });
    });

    test('joinLobby outside SELECTING is ignored', () {
      fakeAsync((async) {
        final h = Harness();
        h.start(async); // auto mode
        h.found(async, peerA, h.beacon(hostIdA));
        h.orch.joinLobby(hostIdA);
        async.flushMicrotasks();
        expect(h.orch.state, isA<LobbyBrowsing>(),
            reason: 'auto mode ignores manual picks until grace elapses');
        expect(h.backend.connectCalls, isEmpty);
      });
    });
  });

  group('manual join — failure paths return to the list', () {
    test('connect attempts exhausted -> back to SELECTING, never hosts', () {
      fakeAsync((async) {
        final h = Harness();
        h.reachManualConnecting(async);
        for (var i = 0; i < h.timings.connectMaxAttempts; i++) {
          async.elapse(h.timings.connectAttemptTimeout);
          async.flushMicrotasks();
        }
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.log.counters[CounterNames.connectFailures], 1);
        expect(h.backend.advertised, isNull);
        // The list refills from live beacons after the reset.
        h.found(async, peerB, h.beacon(hostIdB));
        expect((h.orch.state as LobbySelecting).lobbies, hasLength(1));
      });
    });

    test('reject during handshake -> back to SELECTING', () {
      fakeAsync((async) {
        final h = Harness();
        h.reachManualConnecting(async);
        h.connected(async, peerA);
        h.receive(async, peerA, const RejectMessage(reason: 'lobby full'));
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.log.counters[CounterNames.handshakeRejects], 1);
      });
    });

    test('host loss -> REDISCOVERING -> back to SELECTING', () {
      fakeAsync((async) {
        final h = Harness(
            timings: const LobbyTimings(peerTimeout: Duration(hours: 1)));
        h.reachManualClient(async);
        h.disconnected(async, peerA, reason: 'host died');
        expect(h.orch.state, isA<LobbyRediscovering>());
        async.elapse(h.timings.hostLossRediscoveryDelay);
        async.flushMicrotasks();
        expect(h.orch.state, isA<LobbySelecting>());
        expect(h.log.counters[CounterNames.reconnects], 1);
        expect(h.backend.browsing, isTrue);
      });
    });
  });
}
