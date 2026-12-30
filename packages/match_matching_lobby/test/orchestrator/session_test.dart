import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/loopback_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

const _noJitter = LobbyTimings(browseJitterMax: Duration.zero);
const _latency = Duration(milliseconds: 5);

LobbyOrchestrator _node(LoopbackHub hub, String id, String name) =>
    LobbyOrchestrator(
      backend: LoopbackBackend(hub, latency: _latency),
      identity: Identity(instanceId: id, displayName: name),
      log: LogBus(nodeLabel: name),
      timings: _noJitter,
    );

/// 3-node loopback lobby converged: returns (host, client1, client2).
(LobbyOrchestrator, LobbyOrchestrator, LobbyOrchestrator) converge(
    FakeAsync async, LoopbackHub hub) {
  final a = _node(hub, 'aaaaaaaa-0000-4000-8000-000000000001', 'alice');
  final b = _node(hub, 'bbbbbbbb-0000-4000-8000-000000000002', 'bob');
  final c = _node(hub, 'cccccccc-0000-4000-8000-000000000003', 'carol');
  a.start();
  b.start();
  c.start();
  async.flushMicrotasks();
  async.elapse(const Duration(seconds: 60));
  expect(a.state, isA<LobbyHostingState>(), reason: 'lowest id hosts');
  expect(b.state, isA<LobbyClientState>());
  expect(c.state, isA<LobbyClientState>());
  return (a, b, c);
}

void main() {
  test('3 nodes converge: one host, full roster everywhere', () {
    fakeAsync((async) {
      final (a, b, c) = converge(async, LoopbackHub());
      for (final n in [a, b, c]) {
        expect(n.roster.length, 3, reason: n.identity.displayName);
        expect(n.roster.where((e) => e.isHost).length, 1);
      }
      expect(a.counters[CounterNames.membersJoined], 2);
    });
  });

  test('chat relays through host to every other member with seq', () {
    fakeAsync((async) {
      final (a, b, c) = converge(async, LoopbackHub());
      c.sendChat('hello from carol');
      async.elapse(const Duration(milliseconds: 100));

      expect(a.chat.entries.single.text, 'hello from carol');
      expect(a.chat.entries.single.isLocal, isFalse);
      expect(b.chat.entries.single.text, 'hello from carol',
          reason: 'host must relay to the other client');
      expect(b.chat.entries.single.seq, 1);
      expect(c.chat.entries.single.isLocal, isTrue);

      a.sendChat('hi from host');
      async.elapse(const Duration(milliseconds: 100));
      expect(b.chat.entries.length, 2);
      expect(c.chat.entries.length, 2);
    });
  });

  test('ping loop measures RTT = 2x link latency on both sides', () {
    fakeAsync((async) {
      final (a, b, _) = converge(async, LoopbackHub());
      async.elapse(_noJitter.pingInterval * 3);
      async.elapse(const Duration(milliseconds: 100));

      final hostRtt = a.counters.rttByPeer['bob'];
      expect(hostRtt, isNotNull, reason: 'host pings members');
      expect(hostRtt!.last.inMilliseconds, _latency.inMilliseconds * 2);

      final clientRtt = b.counters.rttByPeer.values;
      expect(clientRtt, isNotEmpty, reason: 'clients ping the host');
      expect(clientRtt.first.last.inMilliseconds, _latency.inMilliseconds * 2);
    });
  });

  test('graceful leave: bye shrinks roster everywhere', () {
    fakeAsync((async) {
      final (a, b, c) = converge(async, LoopbackHub());
      c.stop();
      async.elapse(const Duration(milliseconds: 200));
      expect(c.state, isA<LobbyIdle>());
      expect(a.roster.length, 2);
      expect(b.roster.length, 2);
      expect(a.counters[CounterNames.membersLeft], 1);
    });
  });

  test('host leave: members rediscover and re-converge on a new host', () {
    fakeAsync((async) {
      final (a, b, c) = converge(async, LoopbackHub());
      a.stop();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 60));

      final rest = [b, c];
      expect(rest.where((n) => n.state is LobbyHostingState).length, 1,
          reason: 'a new host must be elected');
      expect(rest.where((n) => n.state is LobbyClientState).length, 1);
      expect(b.counters[CounterNames.reconnects] +
              c.counters[CounterNames.reconnects],
          greaterThanOrEqualTo(1));
    });
  });

  test('silent member is evicted after peerTimeout (host side)', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachHosting(async);
      h.memberJoins(async, peerB, hostIdB, name: 'ghost');
      expect(h.orch.roster.length, 2);

      // The member never answers pings or sends anything.
      async.elapse(const Duration(seconds: 10));
      expect(h.log.counters[CounterNames.peerTimeouts], 1);
      expect(h.log.counters[CounterNames.membersLeft], 1);
      expect(h.orch.roster.length, 1);
      expect(h.backend.advertised!.members, 1,
          reason: 'beacon member count must shrink again');
    });
  });

  test('host answers pings with echoing pong', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachHosting(async);
      h.memberJoins(async, peerB, hostIdB);
      h.receive(async, peerB, const PingMessage(nonce: 77, t0Ms: 123));
      final pong =
          h.sentTo(peerB).whereType<PongMessage>().single;
      expect(pong.nonce, 77);
      expect(pong.t0Ms, 123);
    });
  });

  test('welcome roster contains host first with isHost flag', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachHosting(async);
      h.memberJoins(async, peerB, hostIdB, name: 'guest');
      final welcome = h.sentTo(peerB).whereType<WelcomeMessage>().single;
      expect(welcome.lobbyId, h.identity.instanceId);
      expect(welcome.roster.first.isHost, isTrue);
      expect(welcome.roster.map((e) => e.displayName), ['me', 'guest']);
    });
  });

  test('lobby full -> reject with reason', () {
    fakeAsync((async) {
      final h = Harness(
          timings: const LobbyTimings(browseJitterMax: Duration.zero));
      h.reachHosting(async);
      // maxMembers defaults to 8; fill with 7 guests -> 8 total.
      for (var i = 0; i < 7; i++) {
        h.memberJoins(async, 'guest-$i', 'dddddd$i$i-0000-4000-8000-00000000000$i',
            name: 'g$i');
      }
      expect(h.orch.roster.length, 8);
      h.connected(async, 'guest-late', inbound: true);
      h.receive(
          async,
          'guest-late',
          const HelloMessage(
              instanceId: 'eeeeeeee-0000-4000-8000-00000000000e',
              displayName: 'late'));
      final reject =
          h.sentTo('guest-late').whereType<RejectMessage>().single;
      expect(reject.reason, 'lobby full');
      expect(h.orch.roster.length, 8);
    });
  });

  test('hello from an unannounced peer is ignored', () {
    fakeAsync((async) {
      final h = Harness();
      h.reachHosting(async);
      // No PeerConnected first — a rogue hello out of nowhere.
      h.receive(async, 'rogue',
          const HelloMessage(instanceId: hostIdB, displayName: 'rogue'));
      expect(h.orch.roster.length, 1);
      expect(h.sentTo('rogue'), isEmpty);
    });
  });
}
