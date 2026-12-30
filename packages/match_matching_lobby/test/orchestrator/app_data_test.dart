import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/match_matching_lobby.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

const _bob = 'bbbbbbbb-1111-4000-8000-000000000001';
const _eve = 'eeeeeeee-1111-4000-8000-000000000002';

void main() {
  group('app data', () {
    test('the host learns the sender from the link, not from the payload', () {
      fakeAsync((async) {
        final h = Harness()..startHosting(async);
        final got = <AppData>[];
        h.orch.appData.listen(got.add);
        h.memberJoins(async, 'p1', _bob);
        h.receive(async, 'p1', const AppDataMessage(payload: {'from': _eve}));
        h.receive(async, 'stranger', const AppDataMessage(payload: {'x': 1}));
        expect(got.single.fromInstanceId, _bob);
      });
    });

    test('the host addresses one member and nothing is relayed', () {
      fakeAsync((async) {
        final h = Harness()..startHosting(async);
        h.memberJoins(async, 'p1', _bob);
        h.memberJoins(async, 'p2', _eve);
        expect(h.orch.sendAppData({'n': 1}, toInstanceId: _bob), isTrue);
        expect(h.orch.sendAppData({'n': 1}, toInstanceId: 'nobody'), isFalse);
        expect(h.lastSentTo('p1'), isA<AppDataMessage>());
        expect(h.lastSentTo('p2'), isNot(isA<AppDataMessage>()));
        h.receive(async, 'p1', const AppDataMessage(payload: {'n': 2}));
        expect(h.lastSentTo('p2'), isNot(isA<AppDataMessage>()));
      });
    });

    test('a client talks to its host only while in the lobby', () {
      fakeAsync((async) {
        final h = Harness();
        expect(h.orch.sendAppData({'n': 1}), isFalse);
        h.reachManualClient(async);
        final got = <AppData>[];
        h.orch.appData.listen(got.add);
        expect(h.orch.sendAppData({'n': 1}), isTrue);
        h.receive(async, peerA, const AppDataMessage(payload: {'n': 2}));
        expect(got.single.fromInstanceId, hostIdA);
      });
    });
  });

  group('running game', () {
    test('a dropped member may return, a stranger may not', () {
      fakeAsync((async) {
        final h = Harness()..startHosting(async);
        h.memberJoins(async, 'p1', _bob);
        h.orch.lock();
        async.flushMicrotasks();
        expect(h.backend.advertised!.locked, isTrue);

        h.disconnected(async, 'p1');
        h.memberJoins(async, 'p2', _eve);
        expect((h.sentTo('p2').last as RejectMessage).reason,
            LobbyOrchestrator.rejectLocked);
        h.memberJoins(async, 'p3', _bob);
        expect(h.orch.roster.map((e) => e.instanceId), [myId, _bob]);

        h.orch.unlock();
        h.memberJoins(async, 'p4', _eve);
        expect(h.orch.roster, hasLength(3));
      });
    });

    test('a member back on a new link replaces the old one, even when full',
        () {
      fakeAsync((async) {
        final h = Harness(maxMembers: 2)..startHosting(async);
        h.memberJoins(async, 'old', _bob);
        h.memberJoins(async, 'new', _bob);
        expect(h.orch.roster.map((e) => e.instanceId), [myId, _bob]);
        h.disconnected(async, 'old');
        expect(h.orch.roster, hasLength(2), reason: 'old link is only an echo');
        expect(h.orch.sendAppData({'n': 1}, toInstanceId: _bob), isTrue);
        expect(h.lastSentTo('new'), isA<AppDataMessage>());
      });
    });
  });

  test('lobbies of another app are invisible', () {
    fakeAsync((async) {
      final h = Harness()..startJoining(async);
      h.found(
          async,
          peerA,
          const LobbyBeacon(
              hostInstanceId: hostIdA,
              hostName: 'x',
              members: 1,
              lobbyKey: 'othergame'));
      expect(h.orch.visibleLobbies, isEmpty);
    });
  });

  test('mDNS prefers the IPv4 address', () {
    expect(BonsoirMdns.firstIpv4(['fe80::1', '127.0.0.9']), '127.0.0.9');
    expect(BonsoirMdns.firstIpv4(['fe80::1']), isNull);
  });

  // Real sockets: a refusal must reach the other phone before the link dies.
  test('over TCP the guest is told why it was refused', () async {
    LobbyOrchestrator node(String id, int version) {
      final log = LogBus(nodeLabel: id);
      return LobbyOrchestrator(
        backend: LanBackend(log: log),
        identity: Identity(instanceId: id, displayName: id),
        log: log,
        lobbyKey: 'test',
        appVersion: version,
      );
    }

    final host = node(hostIdA, 1);
    final guest = node(hostIdB, 2);
    addTearDown(host.dispose);
    addTearDown(guest.dispose);
    await host.startHosting();
    await guest.startJoining();
    Future<void> until(bool Function() done) async {
      final sw = Stopwatch()..start();
      while (!done()) {
        if (sw.elapsed > const Duration(seconds: 8)) fail('timed out');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    await until(() => guest.visibleLobbies.isNotEmpty);
    expect(guest.visibleLobbies.single.beacon.appVersion, 1);
    guest.joinLobby(hostIdA);
    await until(() => guest.lastReject != null);
    expect(guest.lastReject, LobbyOrchestrator.rejectAppVersion);
  }, testOn: 'mac-os || linux');
}
