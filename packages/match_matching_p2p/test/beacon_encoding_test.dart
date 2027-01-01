import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/match_matching_lobby.dart';
import 'package:match_matching_p2p/match_matching_p2p.dart';

LobbyBeacon _beacon(String name) => LobbyBeacon(
      hostInstanceId: 'aaaaaaaa-0000-4000-8000-00000000000a',
      hostName: name,
      members: 2,
      maxMembers: 5,
      lobbyKey: 'kittens',
      appVersion: 3,
      locked: true,
    );

void _expectSame(LobbyBeacon? got, LobbyBeacon want) {
  expect(got, isNotNull);
  expect(got!.hostInstanceId, want.hostInstanceId);
  expect(got.members, want.members);
  expect(got.maxMembers, want.maxMembers);
  // Without these a game never sees its own lobbies, or joins a running one.
  expect(got.lobbyKey, want.lobbyKey);
  expect(got.appVersion, want.appVersion);
  expect(got.locked, want.locked);
}

void main() {
  test('Multipeer and LAN never share a Bonjour service type', () {
    const direct = ProtocolConstants.multipeerServiceType;
    expect('_$direct._tcp', isNot(ProtocolConstants.mdnsServiceType));
    // Apple's limits: 1-15 lowercase letters, digits and single hyphens.
    expect(direct.length, lessThanOrEqualTo(15));
    expect(direct, matches(r'^[a-z0-9]+(-[a-z0-9]+)*$'));
  });

  test('Nearby carries the whole beacon', () {
    final b = _beacon('Olin|phone');
    final got =
        NearbyBackend.decodeEndpointName(NearbyBackend.encodeEndpointName(b));
    _expectSame(got, b);
    expect(got!.hostName, 'Olin/phone');
  });

  test('a long name is cut to the Nearby limit, never mid-character', () {
    final b = _beacon('🐛ž' * 60);
    final name = NearbyBackend.encodeEndpointName(b);
    expect(utf8.encode(name).length,
        lessThanOrEqualTo(NearbyBackend.maxEndpointNameBytes));
    final got = NearbyBackend.decodeEndpointName(name);
    _expectSame(got, b);
    expect(got!.hostName, startsWith('🐛ž🐛'));
    expect(got.hostName, isNot(contains('\uFFFD')));
  });

  test('foreign endpoint names are ignored', () {
    expect(NearbyBackend.decodeEndpointName(''), isNull);
    expect(NearbyBackend.decodeEndpointName("Jane's phone"), isNull);
    expect(NearbyBackend.decodeEndpointName('MM|1|id|1|8|old'), isNull);
  });

  test('Multipeer carries the whole beacon', () {
    final b = _beacon('Olin');
    _expectSame(
        MultipeerBackend.beaconFromInfo(MultipeerBackend.infoFromBeacon(b)), b);
  });
}
