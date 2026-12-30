import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

import 'harness.dart';

/// Event-order fuzzing: the orchestrator must survive arbitrary, adversarial
/// orderings (data before connect, duplicate finds, disconnects mid-anything)
/// without ever throwing, and always land in a legal state.
void main() {
  const peerIds = ['fuzz-p1', 'fuzz-p2', 'fuzz-p3'];
  const hostIds = [
    'f1f1f1f1-0000-4000-8000-000000000001',
    'f2f2f2f2-0000-4000-8000-000000000002',
    'f3f3f3f3-0000-4000-8000-000000000003',
  ];

  LobbyBeacon randomBeacon(Random rng) => LobbyBeacon(
        protocolVersion: rng.nextInt(10) == 0
            ? 99
            : ProtocolConstants.protocolVersion,
        hostInstanceId: hostIds[rng.nextInt(hostIds.length)],
        hostName: 'fz',
        members: 1 + rng.nextInt(8),
        maxMembers: 8,
      );

  Uint8List randomPayload(Random rng) {
    switch (rng.nextInt(10)) {
      case 0:
        return Uint8List.fromList(
            List.generate(rng.nextInt(64), (_) => rng.nextInt(256)));
      case 1:
        return utf8.encode('{"type":"unknown-${rng.nextInt(10)}"}');
      case 2:
        return HelloMessage(
                instanceId: hostIds[rng.nextInt(3)], displayName: 'fz')
            .encode();
      case 3:
        return WelcomeMessage(
                lobbyId: hostIds[rng.nextInt(3)], roster: const [])
            .encode();
      case 4:
        return const RejectMessage(reason: 'fuzz').encode();
      case 5:
        return RosterMessage(roster: [
          RosterEntry(
              instanceId: hostIds[rng.nextInt(3)],
              displayName: 'x',
              isHost: rng.nextBool()),
        ]).encode();
      case 6:
        return ChatMessage(
                fromInstanceId: hostIds[rng.nextInt(3)],
                fromName: 'fz',
                seq: rng.nextInt(100),
                text: 'fuzz',
                sentAtMs: rng.nextInt(1 << 30))
            .encode();
      case 7:
        return PingMessage(nonce: rng.nextInt(100), t0Ms: rng.nextInt(1 << 30))
            .encode();
      case 8:
        return PongMessage(nonce: rng.nextInt(100), t0Ms: rng.nextInt(1 << 30))
            .encode();
      default:
        return ByeMessage(instanceId: hostIds[rng.nextInt(3)]).encode();
    }
  }

  BackendEvent randomEvent(Random rng) {
    final peer = peerIds[rng.nextInt(peerIds.length)];
    switch (rng.nextInt(6)) {
      case 0:
        return PeerFound(
          peerId: peer,
          beacon: randomBeacon(rng),
          source: DiscoverySource
              .values[rng.nextInt(DiscoverySource.values.length)],
        );
      case 1:
        return PeerLost(
            peerId: peer,
            source: DiscoverySource
                .values[rng.nextInt(DiscoverySource.values.length)]);
      case 2:
        return PeerConnected(peerId: peer, inbound: rng.nextBool());
      case 3:
        return PeerDisconnected(peerId: peer, reason: 'fuzz');
      case 4:
        return DataReceived(peerId: peer, bytes: randomPayload(rng));
      default:
        return BackendErrorEvent(
            operation: rng.nextBool() ? 'connect' : 'send', message: 'fuzz');
    }
  }

  const legalLabels = {
    'IDLE',
    'REQUESTING_PERMISSIONS',
    'BROWSING',
    'CONNECTING',
    'HANDSHAKING',
    'IN_LOBBY_AS_CLIENT',
    'HOSTING',
    'REDISCOVERING',
    'FAILED',
  };

  for (var seed = 0; seed < 50; seed++) {
    test('seed $seed: 400 adversarial events, never throws, legal state', () {
      fakeAsync((async) {
        final rng = Random(seed);
        final h = Harness();
        h.start(async);

        for (var i = 0; i < 400; i++) {
          h.backend.emit(randomEvent(rng));
          if (rng.nextInt(4) == 0) {
            async.elapse(Duration(milliseconds: rng.nextInt(3000)));
          }
          async.flushMicrotasks();
          expect(legalLabels, contains(h.orch.state.label),
              reason: 'seed $seed step $i');
        }

        // Machine still responds to time afterwards.
        async.elapse(const Duration(seconds: 30));
        expect(legalLabels, contains(h.orch.state.label));
      });
    });
  }
}
