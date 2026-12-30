import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';

void main() {
  const hostId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

  LobbyBeacon sample() => const LobbyBeacon(
        hostInstanceId: hostId,
        hostName: 'alice',
        tcpPort: 47778,
        members: 2,
        maxMembers: 8,
      );

  test('round-trips through encode/decode', () {
    final decoded = LobbyBeacon.decode(sample().encode())!;
    expect(decoded.hostInstanceId, hostId);
    expect(decoded.hostName, 'alice');
    expect(decoded.tcpPort, 47778);
    expect(decoded.members, 2);
    expect(decoded.maxMembers, 8);
    expect(decoded.protocolVersion, ProtocolConstants.protocolVersion);
    expect(decoded.lobbyKey, '');
  });

  test('rejects foreign app id', () {
    final json = sample().toJson()..['app'] = 'SOMEOTHERGAME';
    expect(LobbyBeacon.decode(utf8.encode(jsonEncode(json))), isNull);
  });

  test('rejects missing hostInstanceId', () {
    final json = sample().toJson()..remove('hostInstanceId');
    expect(LobbyBeacon.decode(utf8.encode(jsonEncode(json))), isNull);
  });

  test('never throws on garbage input', () {
    expect(LobbyBeacon.decode([0xff, 0x00, 0x9d]), isNull);
    expect(LobbyBeacon.decode(utf8.encode('not json')), isNull);
    expect(LobbyBeacon.decode(utf8.encode('[1,2,3]')), isNull);
    expect(LobbyBeacon.decode(utf8.encode('{}')), isNull);
  });

  test('ignores unknown fields (forward compatibility)', () {
    final json = sample().toJson()..['futureField'] = {'x': 1};
    final decoded = LobbyBeacon.decode(utf8.encode(jsonEncode(json)));
    expect(decoded, isNotNull);
    expect(decoded!.hostName, 'alice');
  });

  test('carries lobbyKey only when set', () {
    expect(sample().toJson().containsKey('lobbyKey'), isFalse);
    const keyed = LobbyBeacon(
        hostInstanceId: hostId, hostName: 'a', members: 1, lobbyKey: 'k1');
    expect(LobbyBeacon.decode(keyed.encode())!.lobbyKey, 'k1');
  });

  test('isFull and copyWith', () {
    expect(sample().copyWith(members: 8).isFull, isTrue);
    expect(sample().copyWith(members: 7).isFull, isFalse);
    expect(sample().copyWith(tcpPort: 1234).tcpPort, 1234);
  });
}
