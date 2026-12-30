import 'dart:typed_data';

import '../protocol/beacon.dart';

/// Which discovery path produced a PeerFound — the playground's headline
/// measurement is which of these actually works on which platform.
enum DiscoverySource {
  /// Same machine (127.0.0.1) — several app instances or headless nodes on
  /// one box find each other with no radio involved.
  udpLoopback('udp-loopback'),
  udpBroadcast('udp-broadcast'),
  udpMulticast('udp-multicast'),
  mdns('mdns'),
  native('native'),
  loopback('loopback');

  const DiscoverySource(this.label);
  final String label;
}

/// Raw, uninterpreted events from a backend. The orchestrator is the only
/// component that assigns meaning to them.
sealed class BackendEvent {
  const BackendEvent();
}

/// An advertised lobby became visible.
class PeerFound extends BackendEvent {
  const PeerFound({
    required this.peerId,
    required this.beacon,
    required this.source,
  });

  /// Backend-scoped address of the advertiser (LAN: "ip:port",
  /// Multipeer/Nearby: the framework's endpoint/peer id).
  final String peerId;
  final LobbyBeacon beacon;
  final DiscoverySource source;
}

/// A previously visible lobby went away (or its beacon went stale).
class PeerLost extends BackendEvent {
  const PeerLost({required this.peerId, required this.source});

  final String peerId;
  final DiscoverySource source;
}

/// A transport-level connection is up (either we connected out, or — when
/// hosting — someone connected in).
class PeerConnected extends BackendEvent {
  const PeerConnected({required this.peerId, this.inbound = false});

  final String peerId;
  final bool inbound;
}

class PeerDisconnected extends BackendEvent {
  const PeerDisconnected({required this.peerId, this.reason = ''});

  final String peerId;
  final String reason;
}

/// One whole protocol message (backends handle any stream framing internally).
class DataReceived extends BackendEvent {
  const DataReceived({required this.peerId, required this.bytes});

  final String peerId;
  final Uint8List bytes;
}

class BackendErrorEvent extends BackendEvent {
  const BackendErrorEvent({required this.operation, required this.message});

  final String operation;
  final String message;
}
