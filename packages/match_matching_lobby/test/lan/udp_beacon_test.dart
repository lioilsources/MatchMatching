@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/backend/lan/udp_beacon.dart';
import 'package:match_matching_lobby/src/core/log/counters.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';

/// The bug this file exists for: one failing UDP send leaves that socket
/// permanently unwritable in dart:io (macOS errno 65 when a VPN owns a second
/// default route, AP isolation, a downed interface). With a single shared
/// send socket the host emitted exactly ONE beacon in its lifetime and every
/// later joiner was invisible to it — silently, since `send` just returns 0.
///
/// A closed socket also returns 0 from `send`, which is how a dead path is
/// simulated here without depending on the machine's network.
void main() {
  const port = 47996;

  late LogBus log;
  late UdpBeacon host;
  late UdpBeacon guest;

  const beacon = LobbyBeacon(
      hostInstanceId: 'aaaaaaaa-host',
      hostName: 'host',
      members: 1,
      tcpPort: 47778);

  /// Real socket for [alive] paths, a pre-closed one for everything else.
  SendSocketFactory factoryWith(Set<String> alive, List<String> opened) =>
      (via) async {
        opened.add(via);
        final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        socket.broadcastEnabled = true;
        socket.listen((_) {}, onError: (Object _) {});
        if (!alive.contains(via)) socket.close();
        return socket;
      };

  setUp(() {
    log = LogBus(nodeLabel: 'host');
    guest = UdpBeacon(log: LogBus(nodeLabel: 'guest'), port: port);
  });

  tearDown(() async {
    await host.dispose();
    await guest.dispose();
  });

  test('a dead path does not silence the working ones', () async {
    final opened = <String>[];
    host = UdpBeacon(
      log: log,
      port: port,
      openSendSocket: factoryWith({'loopback'}, opened),
    );

    final seen = <DiscoverySource>[];
    guest.onBeacon = (b, ip, source) => seen.add(source);
    await guest.startListening();
    await host.startAdvertising(beacon,
        resolveLocalIp: () async =>
            InternetAddress('192.168.1.2')); // devconv:allow-ip

    expect(opened, ['loopback', 'broadcast', 'directed', 'multicast']);

    // Three beacon intervals: the loopback path must deliver every time,
    // even though three of the four paths are dead from the first tick on.
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(seen.length, greaterThanOrEqualTo(3),
        reason: 'the working path must keep delivering: got $seen');
    expect(seen, everyElement(DiscoverySource.udpLoopback));
    expect(log.counters['${CounterNames.beaconsSentVia}loopback'],
        greaterThanOrEqualTo(3));
    expect(log.counters['${CounterNames.beaconsSentVia}multicast'], 0);
  });

  test('a dead path is reported once and then rebound, not spammed', () async {
    final opened = <String>[];
    host = UdpBeacon(
      log: log,
      port: port,
      openSendSocket: factoryWith({'loopback'}, opened),
    );
    await host.startAdvertising(beacon,
        resolveLocalIp: () async =>
            InternetAddress('192.168.1.2')); // devconv:allow-ip
    await Future<void>.delayed(const Duration(milliseconds: 1700));

    // One warning per broken path, not one per beacon interval.
    final warnings = log.entries
        .where((e) => e.text.contains('stopped delivering'))
        .toList();
    expect(warnings.length, 3, reason: warnings.map((e) => e.text).join('\n'));
    expect(log.counters[CounterNames.beaconPathFailures], 3);

    // Each broken path was handed a fresh socket meanwhile (every 4 misses),
    // so a path that is merely down comes back without restarting the host.
    expect(opened.where((via) => via == 'multicast').length,
        greaterThanOrEqualTo(2));
    expect(opened.where((via) => via == 'loopback').length, 1,
        reason: 'a delivering path is never rebound');
  });

  test('beacon updates reach browsers on every interval', () async {
    host = UdpBeacon(
      log: log,
      port: port,
      openSendSocket: factoryWith({'loopback'}, []),
    );
    final members = <int>[];
    guest.onBeacon = (b, ip, source) => members.add(b.members);
    await guest.startListening();
    await host.startAdvertising(beacon, resolveLocalIp: () async => null);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    // Refresh in place, exactly as the host does when someone joins.
    await host.startAdvertising(beacon.copyWith(members: 3),
        resolveLocalIp: () async => null);
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    expect(members.first, 1);
    expect(members.last, 3, reason: 'member count must reach browsers: $members');
  });
}
