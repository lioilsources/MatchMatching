import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';

import '../../core/log/counters.dart';
import '../../core/log/log_bus.dart';
import '../../core/log/log_entry.dart';
import '../../protocol/beacon.dart';
import '../../protocol/constants.dart';
import '../backend_event.dart';
import 'network_info.dart';

/// UDP side of LAN discovery: the host sprays the beacon every
/// [LobbyTimings.beaconInterval] to three destinations for maximum reach
/// (doodlebugs + Kiran lessons):
///   1. limited broadcast 255.255.255.255,
///   2. /24-directed broadcast (dart:io exposes no netmask),
///   3. multicast 239.47.77.77.
/// Each datagram carries a `via` tag so receivers can log *which* path
/// actually delivered — that measurement is the playground's purpose.
class UdpBeacon {
  UdpBeacon({
    required this.log,
    this.timings = const LobbyTimings(),
    this.port = ProtocolConstants.udpDiscoveryPort,
  });

  final LogBus log;
  final LobbyTimings timings;
  final int port;

  RawDatagramSocket? _sendSocket;
  RawDatagramSocket? _listenSocket;
  Timer? _sendTimer;
  Timer? _pruneTimer;
  LobbyBeacon? _beacon;
  InternetAddress? _localIp;

  /// hostInstanceId -> (lastSeen, sources that delivered it).
  final Map<String, ({DateTime lastSeen, Set<DiscoverySource> sources})>
      _seen = {};

  void Function(LobbyBeacon beacon, String fromIp, DiscoverySource source)?
      onBeacon;
  void Function(String hostInstanceId, DiscoverySource source)? onLost;

  bool get isAdvertising => _sendTimer != null;
  bool get isListening => _listenSocket != null;

  // ------------------------------------------------------------- advertising

  Future<void> startAdvertising(LobbyBeacon beacon,
      {Future<InternetAddress?> Function() resolveLocalIp =
          primaryLocalIpv4}) async {
    _beacon = beacon;
    if (_sendTimer != null) return; // beacon updated in place
    _sendSocket ??=
        await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    _sendSocket!.broadcastEnabled = true;
    _localIp = await resolveLocalIp();
    log.discovery('UDP beacon every ${timings.beaconInterval.inMilliseconds} '
        'ms to :$port (local ip: ${_localIp?.address ?? 'unknown'})');
    _sendTimer = Timer.periodic(timings.beaconInterval, (_) => _sendOnce());
    _sendOnce();
  }

  void _sendOnce() {
    final beacon = _beacon;
    final socket = _sendSocket;
    if (beacon == null || socket == null) return;
    final targets = <(InternetAddress, String)>[
      (InternetAddress('255.255.255.255'), 'broadcast'),
      if (_localIp != null)
        (directedBroadcastFor(_localIp!), 'directed'),
      (InternetAddress(ProtocolConstants.multicastGroup), 'multicast'),
    ];
    for (final (address, via) in targets) {
      try {
        final payload = utf8.encode(
            jsonEncode(beacon.toJson()..['via'] = via));
        final sent = socket.send(payload, address, port);
        if (sent > 0) log.counters.inc(CounterNames.beaconsSent);
      } catch (e) {
        // Some networks refuse some paths (e.g. multicast) — that's data.
        log.warn(LogCategory.discovery, 'beacon via $via failed: $e');
      }
    }
  }

  Future<void> stopAdvertising() async {
    _sendTimer?.cancel();
    _sendTimer = null;
    _beacon = null;
  }

  // --------------------------------------------------------------- listening

  Future<void> startListening() async {
    if (_listenSocket != null) return;
    // reusePort lets several nodes on one machine share the port (the whole
    // point of same-machine testing); dart:io throws on it on Windows and
    // Android, where reuseAddress alone is enough / the best we can do.
    final reusePort =
        Platform.isMacOS || Platform.isLinux || Platform.isIOS;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
      reusePort: reusePort,
    );
    _listenSocket = socket;
    try {
      socket.joinMulticast(InternetAddress(ProtocolConstants.multicastGroup));
      log.discovery('joined multicast ${ProtocolConstants.multicastGroup}');
    } catch (e) {
      log.warn(LogCategory.discovery, 'multicast join failed: $e');
    }
    log.discovery('listening for beacons on :$port '
        '(reusePort: $reusePort)');
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = socket.receive();
      if (datagram == null) return;
      _onDatagram(datagram);
    });
    _pruneTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _prune());
  }

  void _onDatagram(Datagram datagram) {
    final beacon = LobbyBeacon.decode(datagram.data);
    if (beacon == null) return; // foreign traffic on our port
    log.counters.inc(CounterNames.beaconsReceived);

    var source = DiscoverySource.udpBroadcast;
    try {
      final raw = jsonDecode(utf8.decode(datagram.data));
      if (raw is Map && raw['via'] == 'multicast') {
        source = DiscoverySource.udpMulticast;
      }
    } catch (_) {}

    final entry = _seen[beacon.hostInstanceId];
    if (entry == null) {
      _seen[beacon.hostInstanceId] =
          (lastSeen: clock.now(), sources: {source});
    } else {
      _seen[beacon.hostInstanceId] =
          (lastSeen: clock.now(), sources: entry.sources..add(source));
    }
    onBeacon?.call(beacon, datagram.address.address, source);
  }

  void _prune() {
    final deadline = clock.now().subtract(timings.beaconStaleAfter);
    final stale = _seen.entries
        .where((e) => e.value.lastSeen.isBefore(deadline))
        .toList();
    for (final e in stale) {
      _seen.remove(e.key);
      log.discovery('beacon of ${e.key.substring(0, 8)} went stale '
          '(> ${timings.beaconStaleAfter.inMilliseconds} ms)');
      for (final source in e.value.sources) {
        onLost?.call(e.key, source);
      }
    }
  }

  Future<void> stopListening() async {
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _listenSocket?.close();
    _listenSocket = null;
    _seen.clear();
  }

  Future<void> dispose() async {
    await stopAdvertising();
    await stopListening();
    _sendSocket?.close();
    _sendSocket = null;
  }
}
