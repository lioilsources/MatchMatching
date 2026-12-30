import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

void main() {
  const idA = 'aaaaaaaa-0000-4000-8000-000000000001';
  const idB = 'bbbbbbbb-0000-4000-8000-000000000002';

  test('hello round-trip', () {
    final msg = LobbyMessage.decode(
        const HelloMessage(instanceId: idA, displayName: 'alice').encode());
    expect(msg, isA<HelloMessage>());
    msg as HelloMessage;
    expect(msg.instanceId, idA);
    expect(msg.displayName, 'alice');
    expect(msg.protocolVersion, 1);
  });

  test('welcome round-trip with roster', () {
    final msg = LobbyMessage.decode(WelcomeMessage(
      lobbyId: idA,
      roster: const [
        RosterEntry(instanceId: idA, displayName: 'alice', isHost: true),
        RosterEntry(instanceId: idB, displayName: 'bob', isHost: false),
      ],
    ).encode());
    expect(msg, isA<WelcomeMessage>());
    msg as WelcomeMessage;
    expect(msg.lobbyId, idA);
    expect(msg.roster.length, 2);
    expect(msg.roster.first.isHost, isTrue);
    expect(msg.roster.last.displayName, 'bob');
  });

  test('chat round-trip preserves seq and timestamps', () {
    final msg = LobbyMessage.decode(const ChatMessage(
      fromInstanceId: idB,
      fromName: 'bob',
      seq: 42,
      text: 'ahoj',
      sentAtMs: 123456789,
    ).encode());
    msg as ChatMessage;
    expect(msg.seq, 42);
    expect(msg.text, 'ahoj');
    expect(msg.sentAtMs, 123456789);
  });

  test('ping/pong echo contract', () {
    final ping = LobbyMessage.decode(
        const PingMessage(nonce: 7, t0Ms: 1000).encode()) as PingMessage;
    final pong = LobbyMessage.decode(
        PongMessage(nonce: ping.nonce, t0Ms: ping.t0Ms).encode())
        as PongMessage;
    expect(pong.nonce, 7);
    expect(pong.t0Ms, 1000);
  });

  test('reject and bye round-trip', () {
    final reject = LobbyMessage.decode(
        const RejectMessage(reason: 'lobby full').encode()) as RejectMessage;
    expect(reject.reason, 'lobby full');
    final bye = LobbyMessage.decode(
        const ByeMessage(instanceId: idA).encode()) as ByeMessage;
    expect(bye.instanceId, idA);
  });

  test('unknown message type decodes to null (MUST-ignore rule)', () {
    expect(
        LobbyMessage.decode(utf8.encode('{"type":"hologram","x":1}')), isNull);
  });

  test('unknown extra fields are ignored (MAY-ignore rule)', () {
    final msg = LobbyMessage.decode(utf8.encode(jsonEncode({
      'type': 'ping',
      'nonce': 1,
      't0Ms': 2,
      'futureField': [1, 2, 3],
    })));
    expect(msg, isA<PingMessage>());
  });

  test('malformed input never throws', () {
    expect(LobbyMessage.decode([0xde, 0xad]), isNull);
    expect(LobbyMessage.decode(utf8.encode('nope')), isNull);
    expect(LobbyMessage.decode(utf8.encode('123')), isNull);
    expect(LobbyMessage.decode(utf8.encode('{"type":"hello"}')),
        isNull); // missing required fields
  });
}
