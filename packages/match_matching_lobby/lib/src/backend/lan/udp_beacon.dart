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

/// One delivery path of the beacon, with a socket of its own.
///
/// The per-path socket is not a luxury: when a send fails (a VPN's extra
/// default route makes 255.255.255.255 and multicast unroutable — macOS
/// errno 65 "No route to host"), dart:io leaves that socket permanently
/// unwritable, every later `send` returning 0. Sharing one socket across
/// paths therefore silences the *working* paths too, and the host emits
/// exactly one beacon in its whole lifetime. One socket per path contains
/// the damage; [_rebind] gives a path a fresh socket so it can come back
/// when the network does.
class BeaconPath {
  BeaconPath(this.via, this.target);

  /// Tag carried in the datagram so receivers log which path delivered.
  final String via;
  final InternetAddress target;

  RawDatagramSocket? socket;
  int consecutiveFailures = 0;

  /// False after a failed send, until one succeeds again — transitions are
  /// logged once instead of every 500 ms.
  bool delivering = true;
  bool rebinding = false;

  @override
  String toString() => '$via -> ${target.address}';
}

typedef SendSocketFactory = Future<RawDatagramSocket> Function(String via);

Future<RawDatagramSocket> _openSendSocket(String via) async {
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  socket.broadcastEnabled = true;
  socket.multicastHops = 1;
  // Draining the socket keeps dart:io's write events flowing and surfaces
  // send errors instead of swallowing them into an unwritable socket.
  socket.listen((_) {}, onError: (Object _) {});
  return socket;
}

/// UDP side of LAN discovery: the host sprays the beacon every
/// [LobbyTimings.beaconInterval] down every path at once for maximum reach
/// (doodlebugs + Kiran lessons):
///   1. loopback 127.0.0.1 — other nodes on this machine, radio-independent,
///   2. limited broadcast 255.255.255.255,
///   3. /24-directed broadcast (dart:io exposes no netmask),
///   4. multicast 239.47.77.77.
/// Each datagram carries a `via` tag so receivers can log *which* path
/// actually delivered — that measurement is the playground's purpose.
class UdpBeacon {
  UdpBeacon({
    required this.log,
    this.timings = const LobbyTimings(),
    this.port = ProtocolConstants.udpDiscoveryPort,
    this.openSendSocket = _openSendSocket,
  });

  final LogBus log;
  final LobbyTimings timings;
  final int port;

  /// Injectable so tests can hand a path a dead socket (see
  /// test/lan/udp_beacon_test.dart).
  final SendSocketFactory openSendSocket;

  final List<BeaconPath> _paths = [];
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
    _localIp = await resolveLocalIp();
    await _openPaths();
    log.discovery('UDP beacon every ${timings.beaconInterval.inMilliseconds} '
        'ms to :$port via ${_paths.join(', ')} '
        '(local ip: ${_localIp?.address ?? 'unknown'})');
    _sendTimer = Timer.periodic(timings.beaconInterval, (_) => _sendOnce());
    _sendOnce();
  }

  Future<void> _openPaths() async {
    final wanted = <BeaconPath>[
      BeaconPath('loopback', InternetAddress.loopbackIPv4),
      BeaconPath('broadcast', InternetAddress('255.255.255.255')),
      if (_localIp != null)
        BeaconPath('directed', directedBroadcastFor(_localIp!)),
      BeaconPath('multicast', InternetAddress(ProtocolConstants.multicastGroup)),
    ];
    for (final path in wanted) {
      try {
        path.socket = await openSendSocket(path.via);
        _paths.add(path);
      } catch (e) {
        log.warn(LogCategory.discovery, 'beacon path $path unavailable: $e');
      }
    }
  }

  void _sendOnce() {
    final beacon = _beacon;
    if (beacon == null) return;
    for (final path in _paths) {
      final socket = path.socket;
      if (socket == null) continue; // being rebound
      var sent = 0;
      try {
        final payload = utf8.encode(
            jsonEncode(beacon.toJson()..['via'] = path.via));
        sent = socket.send(payload, path.target, port);
      } catch (e) {
        // Some networks refuse some paths (e.g. multicast) — that's data.
        log.warn(LogCategory.discovery, 'beacon via ${path.via} threw: $e');
      }
      if (sent > 0) {
        log.counters.inc(CounterNames.beaconsSent);
        log.counters.inc('${CounterNames.beaconsSentVia}${path.via}');
        if (!path.delivering) {
          log.discovery('beacon path $path is delivering again');
          path.delivering = true;
        }
        path.consecutiveFailures = 0;
        continue;
      }
      _onPathFailure(path);
    }
  }

  /// A path whose send returned 0 keeps a dead socket forever (see
  /// [BeaconPath]) — log the transition once, then hand it a fresh socket
  /// every so often so a path that was merely down comes back on its own.
  void _onPathFailure(BeaconPath path) {
    path.consecutiveFailures++;
    if (path.delivering) {
      path.delivering = false;
      log.counters.inc(CounterNames.beaconPathFailures);
      log.warn(
          LogCategory.discovery,
          'beacon path $path stopped delivering (send returned 0 — no route? '
          'VPN default route and AP isolation both do this); other paths '
          'continue');
    }
    if (path.consecutiveFailures % _rebindEveryFailures == 0) {
      _rebind(path);
    }
  }

  /// How many consecutive failures before a path gets a fresh socket
  /// (4 * 500 ms = every 2 s).
  static const int _rebindEveryFailures = 4;

  Future<void> _rebind(BeaconPath path) async {
    if (path.rebinding) return;
    path.rebinding = true;
    final dead = path.socket;
    path.socket = null;
    dead?.close();
    try {
      final fresh = await openSendSocket(path.via);
      if (_sendTimer == null) {
        fresh.close(); // stopped advertising while we were rebinding
      } else {
        path.socket = fresh;
      }
    } catch (e) {
      log.warn(LogCategory.discovery, 'rebinding beacon path $path failed: $e');
    } finally {
      path.rebinding = false;
    }
  }

  Future<void> stopAdvertising() async {
    _sendTimer?.cancel();
    _sendTimer = null;
    _beacon = null;
    for (final path in _paths) {
      path.socket?.close();
      path.socket = null;
    }
    _paths.clear();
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
      final via = raw is Map ? raw['via'] : null;
      if (via == 'multicast') source = DiscoverySource.udpMulticast;
      if (via == 'loopback') source = DiscoverySource.udpLoopback;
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
  }
}
