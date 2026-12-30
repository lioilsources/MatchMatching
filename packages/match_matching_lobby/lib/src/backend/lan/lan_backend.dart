import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../core/identity.dart';
import '../../core/log/log_bus.dart';
import '../../core/log/log_entry.dart';
import '../../protocol/beacon.dart';
import '../../protocol/constants.dart';
import '../backend_event.dart';
import '../lobby_backend.dart';
import 'mdns_strategy.dart';
import 'tcp_session.dart';
import 'udp_beacon.dart';

/// Shared-Wi-Fi transport: UDP + optional mDNS discovery, framed TCP
/// sessions. Runs on all five platforms; the only platform bits are
/// entitlements/permissions and (Android) a MulticastLock, handled outside.
///
/// peerId format everywhere: "ip:port" of the remote lobby's TCP endpoint
/// (for peers discovered) or of the remote socket (for inbound members).
class LanBackend implements LobbyBackend {
  LanBackend({
    required this.log,
    this.mdns,
    this.timings = const LobbyTimings(),
    Future<bool> Function()? ensurePlatformPermissions,
  })  : _ensurePlatformPermissions = ensurePlatformPermissions,
        _udp = UdpBeacon(log: log, timings: timings),
        _server = TcpSessionServer(log: log);

  final LogBus log;
  final MdnsStrategy? mdns;
  final LobbyTimings timings;

  /// Hook for platform glue (Android MulticastLock acquisition lives here
  /// once M3 lands); null means nothing to ask.
  final Future<bool> Function()? _ensurePlatformPermissions;

  final UdpBeacon _udp;
  final TcpSessionServer _server;
  final Map<String, TcpLink> _links = {};
  final _events = StreamController<BackendEvent>.broadcast();
  Identity? _identity;
  LobbyBeacon? _advertised;
  bool _browsing = false;

  @override
  String get name => 'lan';

  @override
  BackendCapabilities get capabilities => const BackendCapabilities();

  @override
  Stream<BackendEvent> get events => _events.stream;

  @override
  Future<bool> ensurePermissions() async =>
      await _ensurePlatformPermissions?.call() ?? true;

  @override
  Future<void> initialize(Identity identity) async {
    _identity = identity;
  }

  // ------------------------------------------------------------- advertising

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) async {
    final port = await _server.start(
      onInbound: _onInboundLink,
      onMessage: _onMessage,
      onClosed: _onLinkClosed,
    );
    final full = beacon.copyWith(tcpPort: port);
    final isUpdate = _advertised != null;
    _advertised = full;
    await _udp.startAdvertising(full);
    try {
      await mdns?.startAdvertising(full);
    } catch (e) {
      log.warn(LogCategory.discovery, 'mDNS advertise failed: $e');
      _events.add(BackendErrorEvent(
          operation: 'advertise-mdns', message: e.toString()));
    }
    log.discovery(
        '${isUpdate ? 'refreshed' : 'started'} advertising: $full');
  }

  @override
  Future<void> stopAdvertising() async {
    if (_advertised == null) return;
    _advertised = null;
    await _udp.stopAdvertising();
    try {
      await mdns?.stopAdvertising();
    } catch (e) {
      log.warn(LogCategory.discovery, 'mDNS stop-advertise failed: $e');
    }
    log.discovery('stopped advertising');
    // Keep the TCP server alive: connected members stay connected; a fresh
    // advertise reuses the same port.
  }

  // --------------------------------------------------------------- browsing

  @override
  Future<void> startBrowsing() async {
    if (_browsing) return;
    _browsing = true;
    _udp.onBeacon = (beacon, fromIp, source) {
      if (beacon.hostInstanceId == _identity?.instanceId) return; // own echo
      _events.add(PeerFound(
        peerId: '$fromIp:${beacon.tcpPort}',
        beacon: beacon,
        source: source,
      ));
    };
    _udp.onLost = (hostInstanceId, source) {
      // We key PeerLost by the last known peerId; the orchestrator matches
      // lobbies by hostInstanceId anyway, so losing the mapping is harmless.
      _events.add(PeerLost(peerId: hostInstanceId, source: source));
    };
    await _udp.startListening();
    try {
      await mdns?.startBrowsing(
        onFound: (beacon, ip, port) {
          if (beacon.hostInstanceId == _identity?.instanceId) return;
          _events.add(PeerFound(
            peerId: '$ip:$port',
            beacon: beacon,
            source: DiscoverySource.mdns,
          ));
        },
        onLost: (hostInstanceId) {
          _events.add(PeerLost(
              peerId: hostInstanceId, source: DiscoverySource.mdns));
        },
      );
    } catch (e) {
      log.warn(LogCategory.discovery, 'mDNS browse failed: $e');
      _events.add(
          BackendErrorEvent(operation: 'browse-mdns', message: e.toString()));
    }
  }

  @override
  Future<void> stopBrowsing() async {
    if (!_browsing) return;
    _browsing = false;
    await _udp.stopListening();
    try {
      await mdns?.stopBrowsing();
    } catch (e) {
      log.warn(LogCategory.discovery, 'mDNS stop-browse failed: $e');
    }
  }

  // ---------------------------------------------------------------- sessions

  @override
  Future<void> connect(String peerId) async {
    if (_links.containsKey(peerId)) {
      _events.add(PeerConnected(peerId: peerId));
      return;
    }
    final parts = peerId.split(':');
    if (parts.length != 2 || int.tryParse(parts[1]) == null) {
      _events.add(BackendErrorEvent(
          operation: 'connect', message: 'malformed peerId "$peerId"'));
      return;
    }
    log.connection('TCP connect to $peerId …');
    try {
      final socket = await Socket.connect(
        parts[0],
        int.parse(parts[1]),
        timeout: timings.connectAttemptTimeout,
      );
      _links[peerId] = TcpLink(
        peerId: peerId,
        socket: socket,
        log: log,
        onMessage: _onMessage,
        onClosed: _onLinkClosed,
      );
      _events.add(PeerConnected(peerId: peerId));
    } catch (e) {
      _events.add(
          BackendErrorEvent(operation: 'connect', message: '$peerId: $e'));
    }
  }

  void _onInboundLink(TcpLink link) {
    _links[link.peerId] = link;
    _events.add(PeerConnected(peerId: link.peerId, inbound: true));
  }

  void _onMessage(String peerId, Uint8List bytes) {
    _events.add(DataReceived(peerId: peerId, bytes: bytes));
  }

  void _onLinkClosed(String peerId, String reason) {
    if (_links.remove(peerId) != null) {
      _events.add(PeerDisconnected(peerId: peerId, reason: reason));
    }
  }

  @override
  Future<void> sendTo(String peerId, Uint8List bytes) async {
    final link = _links[peerId];
    if (link == null) {
      _events.add(BackendErrorEvent(
          operation: 'send', message: 'no link to $peerId'));
      return;
    }
    link.send(bytes);
  }

  @override
  Future<void> disconnect(String peerId) async {
    _links[peerId]?.destroy('local disconnect');
  }

  @override
  Future<void> stopAll() async {
    await stopAdvertising();
    await stopBrowsing();
    for (final link in _links.values.toList()) {
      link.destroy('stopAll');
    }
    _links.clear();
    await _server.stop();
  }

  @override
  Future<void> dispose() async {
    await stopAll();
    await _udp.dispose();
    await mdns?.dispose();
    await _events.close();
  }
}
