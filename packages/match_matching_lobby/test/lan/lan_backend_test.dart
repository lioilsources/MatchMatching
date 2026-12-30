@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/backend/lan/lan_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';

/// Real-socket integration on one machine (UDP 47777 shared via reusePort —
/// hence the TestOn). No fake time here: real timers, generous timeouts.
void main() {
  late LanBackend host;
  late LanBackend guest;

  setUp(() async {
    host = LanBackend(log: LogBus(nodeLabel: 'host'));
    guest = LanBackend(log: LogBus(nodeLabel: 'guest'));
    await host.initialize(
        Identity(instanceId: 'aaaaaaaa-host', displayName: 'host'));
    await guest.initialize(
        Identity(instanceId: 'bbbbbbbb-guest', displayName: 'guest'));
  });

  tearDown(() async {
    await host.dispose();
    await guest.dispose();
  });

  test('UDP beacon discovery + TCP session round-trip', () async {
    final foundEvents = StreamController<PeerFound>();
    guest.events.listen((e) {
      if (e is PeerFound) foundEvents.add(e);
    });

    await guest.startBrowsing();
    await host.startAdvertising(const LobbyBeacon(
      hostInstanceId: 'aaaaaaaa-host',
      hostName: 'host',
      members: 1,
    ));

    final found = await foundEvents.stream.first
        .timeout(const Duration(seconds: 5));
    expect(found.beacon.hostInstanceId, 'aaaaaaaa-host');
    expect(found.beacon.tcpPort, greaterThan(0));
    // Same machine: the loopback path is the one that always works (the
    // broadcast/multicast paths depend on this box's routes) — see
    // test/lan/udp_beacon_test.dart.
    expect(
        found.source,
        anyOf(DiscoverySource.udpLoopback, DiscoverySource.udpBroadcast,
            DiscoverySource.udpMulticast));

    // Guest never sees its own beacons (it isn't advertising) and the host
    // filters its own echo — verified implicitly by hostInstanceId above.

    final guestConnected = guest.events
        .firstWhere((e) => e is PeerConnected)
        .timeout(const Duration(seconds: 5));
    final hostInbound = host.events
        .firstWhere((e) => e is PeerConnected)
        .timeout(const Duration(seconds: 5));
    await guest.connect(found.peerId);
    final connected = await guestConnected as PeerConnected;
    final inbound = await hostInbound as PeerConnected;
    expect(inbound.inbound, isTrue);

    // Guest -> host message.
    final hostGotData =
        host.events.firstWhere((e) => e is DataReceived);
    await guest.sendTo(connected.peerId, Uint8List.fromList([1, 2, 3]));
    final data = await hostGotData.timeout(const Duration(seconds: 5))
        as DataReceived;
    expect(data.bytes, [1, 2, 3]);

    // Host -> guest reply over the inbound link.
    final guestGotData =
        guest.events.firstWhere((e) => e is DataReceived);
    await host.sendTo(data.peerId, Uint8List.fromList([9, 9]));
    final reply = await guestGotData.timeout(const Duration(seconds: 5))
        as DataReceived;
    expect(reply.bytes, [9, 9]);

    // Disconnect propagates to the other side.
    final hostSawDisconnect =
        host.events.firstWhere((e) => e is PeerDisconnected);
    await guest.disconnect(connected.peerId);
    await hostSawDisconnect.timeout(const Duration(seconds: 5));
  });

  test('beacon refresh updates member count for browsers', () async {
    final beacons = StreamController<PeerFound>.broadcast();
    guest.events.listen((e) {
      if (e is PeerFound) beacons.add(e);
    });
    await guest.startBrowsing();
    const beacon = LobbyBeacon(
        hostInstanceId: 'aaaaaaaa-host', hostName: 'host', members: 1);
    await host.startAdvertising(beacon);
    await beacons.stream.firstWhere((e) => e.beacon.members == 1)
        .timeout(const Duration(seconds: 5));
    await host.startAdvertising(beacon.copyWith(members: 3));
    final updated = await beacons.stream
        .firstWhere((e) => e.beacon.members == 3)
        .timeout(const Duration(seconds: 5));
    expect(updated.beacon.members, 3);
  });
}
