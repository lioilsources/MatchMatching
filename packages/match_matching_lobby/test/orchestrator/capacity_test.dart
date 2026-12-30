import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/lobby_backend.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

/// Lobby capacity, and what a transport that cannot hold or cut peers does
/// to it. This is the doodlebugs shape (one host, everyone else joins) at
/// its edge: Apple's MCSession takes 8 peers *including* the host, so
/// "host + 8 clients" is a lobby the transport cannot carry — the host must
/// stop offering seats it does not have.
void main() {
  /// Multipeer's shape: hard ceiling, no per-peer kick, disruptive refresh.
  const multipeerLike = BackendCapabilities(
    keepBrowsingUntilConnected: true,
    canDisconnectIndividualPeers: false,
    advertiseRefreshIsDisruptive: true,
    maxSessionMembers: ProtocolConstants.multipeerMaxSessionMembers,
  );

  String guestId(int i) => 'dddddd$i$i-0000-4000-8000-00000000000$i';

  void fill(FakeAsync async, Harness h, int count) {
    for (var i = 0; i < count; i++) {
      h.memberJoins(async, 'guest-$i', guestId(i), name: 'g$i');
    }
  }

  group('capacity', () {
    test('the transport ceiling clamps a larger configured lobby', () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike, maxMembers: 12);
        h.startHosting(async);
        expect(h.orch.capacity, 8, reason: 'kMCSessionMaximumNumberOfPeers');
        expect(h.backend.advertised!.maxMembers, 8,
            reason: 'browsers must see the real ceiling, not the wish');
        expect(
            h.log.entries.where((e) => e.text.contains('capped at 8 members')),
            isNotEmpty);
      });
    });

    test('a lobby smaller than the ceiling is left alone', () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike, maxMembers: 4);
        h.startHosting(async);
        expect(h.orch.capacity, 4);
      });
    });

    test('a full lobby stays listed (as full) when latecomers can be evicted',
        () {
      fakeAsync((async) {
        final h = Harness(maxMembers: 4);
        h.reachHosting(async);
        fill(async, h, 3);
        expect(h.orch.roster.length, 4);
        expect(h.backend.advertised, isNotNull,
            reason: 'the host list shows full lobbies, greyed out');
        expect(h.backend.advertised!.isFull, isTrue);
        expect(h.backend.stopAdvertisingCalls, 0);
      });
    });

    test('host stops advertising when full and resumes when a seat frees', () {
      fakeAsync((async) {
        // A backend that cannot kick anyone: an accepted latecomer would sit
        // in the session forever, so the host must stop offering seats.
        final h = Harness(
            capabilities: const BackendCapabilities(
                canDisconnectIndividualPeers: false),
            maxMembers: 4);
        h.reachHosting(async);
        expect(h.backend.advertised, isNotNull);

        fill(async, h, 3); // host + 3 = 4 = full
        expect(h.orch.roster.length, 4);
        expect(h.backend.advertised, isNull,
            reason: 'a full lobby must not keep offering seats');
        expect(h.backend.stopAdvertisingCalls, 1);
        expect(h.log.entries.where((e) => e.text.contains('lobby full')),
            isNotEmpty);

        h.receive(async, 'guest-1',
            const ByeMessage(instanceId: 'dddddd11-0000-4000-8000-000000000001'));
        expect(h.orch.roster.length, 3);
        expect(h.backend.advertised, isNotNull,
            reason: 'a seat freed up — advertise again');
        expect(h.backend.advertised!.members, 3);
      });
    });

    test('the client that arrives one seat too late is rejected, not counted',
        () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike);
        h.startHosting(async);
        fill(async, h, 7); // host + 7 = 8 = the MCSession ceiling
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
        expect(h.log.counters[CounterNames.handshakeRejects], 1);
      });
    });
  });

  group('backend without per-peer disconnect (MCSession)', () {
    test('evicting a member asks it to leave instead of pretending to cut it',
        () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike);
        h.startHosting(async);
        fill(async, h, 2);
        expect(h.orch.roster.length, 3);

        // Member goes silent: peerTimeout fires on the next ping tick.
        async.elapse(h.timings.peerTimeout + h.timings.pingInterval);
        expect(h.log.counters[CounterNames.peerTimeouts], greaterThan(0));
        expect(h.sentTo('guest-0').whereType<ByeMessage>(), isNotEmpty,
            reason: 'the peer we cannot cut must be asked to leave');
        expect(h.backend.disconnectCalls, contains('guest-0'));
        expect(h.orch.roster.map((e) => e.displayName), isNot(contains('g0')));
      });
    });

    test('a ghost peer\'s real disconnect is not swallowed as our own echo',
        () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike);
        h.startHosting(async);
        fill(async, h, 2);
        async.elapse(h.timings.peerTimeout + h.timings.pingInterval);
        final afterEviction = h.orch.roster.length;

        // The link we could not cut finally dies. With a stale "intentional
        // disconnect" marker this event would be dropped as an echo — and on
        // a re-join the peer would find its old seat still taken.
        h.disconnected(async, 'guest-0', reason: 'session notConnected');
        expect(h.orch.roster.length, afterEviction);
        expect(
            h.log.entries.where((e) => e.text.contains('disconnect echo')),
            isEmpty);
      });
    });

    test('a client can still drop the host — the session is its only link',
        () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike);
        h.reachManualConnecting(async);
        h.connected(async, peerA); // HANDSHAKING — hello sent
        h.receive(async, peerA, const RejectMessage(reason: 'lobby full'));
        expect(h.backend.disconnectCalls, contains(peerA));
        // Marked as intentional: the echo must not be read as a host loss.
        h.disconnected(async, peerA, reason: 'local disconnect');
        expect(h.log.counters[CounterNames.reconnects], 0);
      });
    });
  });

  group('advertise refresh on a disruptive backend', () {
    test('a burst of joins collapses into one re-advertise', () {
      fakeAsync((async) {
        final h = Harness(capabilities: multipeerLike);
        h.startHosting(async);
        final afterStart = h.backend.advertiseCalls.length;

        fill(async, h, 4); // four joins inside the debounce window
        expect(h.backend.advertiseCalls.length, afterStart,
            reason: 'restarting the advertiser mid-burst kills in-flight '
                'invitations');

        async.elapse(h.timings.advertiseRefreshDebounce +
            const Duration(milliseconds: 1));
        expect(h.backend.advertiseCalls.length, afterStart + 1);
        expect(h.backend.advertised!.members, 5,
            reason: 'the coalesced refresh carries the final count');
      });
    });

    test('a backend with cheap refreshes still updates immediately', () {
      fakeAsync((async) {
        final h = Harness();
        h.reachHosting(async);
        final afterStart = h.backend.advertiseCalls.length;
        fill(async, h, 2);
        expect(h.backend.advertiseCalls.length, afterStart + 2);
        expect(h.backend.advertised!.members, 3);
      });
    });
  });
}
