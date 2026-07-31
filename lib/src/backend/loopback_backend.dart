import 'dart:async';
import 'dart:typed_data';

import '../core/identity.dart';
import '../protocol/beacon.dart';
import 'backend_event.dart';
import 'lobby_backend.dart';

/// In-memory hub connecting any number of [LoopbackBackend]s in one process.
/// Used by tests and by the in-app loopback demo (spawn N nodes on one
/// screen, watch the election happen in the log).
class LoopbackHub {
  final List<LoopbackBackend> _members = [];

  void _register(LoopbackBackend backend) => _members.add(backend);

  void _unregister(LoopbackBackend backend) => _members.remove(backend);

  Iterable<LoopbackBackend> _others(LoopbackBackend self) =>
      _members.where((b) => !identical(b, self));

  LoopbackBackend? _byId(String instanceId) {
    for (final b in _members) {
      if (b._identity?.instanceId == instanceId) return b;
    }
    return null;
  }
}

/// Peer id on the loopback hub = the remote node's instanceId.
class LoopbackBackend implements LobbyBackend {
  LoopbackBackend(this.hub, {this.latency = const Duration(milliseconds: 5)});

  final LoopbackHub hub;

  /// Simulated one-way delivery delay, so event ordering resembles a network.
  final Duration latency;

  final _events = StreamController<BackendEvent>.broadcast();
  Identity? _identity;
  LobbyBeacon? _advertised;
  bool _browsing = false;
  final Set<String> _connected = {};
  bool _disposed = false;

  @override
  String get name => 'loopback';

  @override
  BackendCapabilities get capabilities => const BackendCapabilities();

  @override
  Stream<BackendEvent> get events => _events.stream;

  void _emitLater(BackendEvent event) {
    Timer(latency, () {
      if (!_disposed) _events.add(event);
    });
  }

  @override
  Future<bool> ensurePermissions() async => true;

  @override
  Future<void> initialize(Identity identity) async {
    _identity = identity;
    hub._register(this);
  }

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) async {
    final wasAdvertising = _advertised != null;
    _advertised = beacon;
    for (final other in hub._others(this)) {
      if (other._browsing) {
        other._emitLater(PeerFound(
          peerId: _identity!.instanceId,
          beacon: beacon,
          source: DiscoverySource.loopback,
        ));
      }
    }
    // Suppress "wasAdvertising" refreshes producing duplicate PeerFound?
    // No — real networks redeliver beacons too; the orchestrator dedupes.
    if (wasAdvertising) return;
  }

  @override
  Future<void> stopAdvertising() async {
    if (_advertised == null) return;
    _advertised = null;
    for (final other in hub._others(this)) {
      if (other._browsing) {
        other._emitLater(PeerLost(
          peerId: _identity!.instanceId,
          source: DiscoverySource.loopback,
        ));
      }
    }
  }

  @override
  Future<void> startBrowsing() async {
    _browsing = true;
    for (final other in hub._others(this)) {
      final beacon = other._advertised;
      if (beacon != null) {
        _emitLater(PeerFound(
          peerId: other._identity!.instanceId,
          beacon: beacon,
          source: DiscoverySource.loopback,
        ));
      }
    }
  }

  @override
  Future<void> stopBrowsing() async => _browsing = false;

  @override
  Future<void> connect(String peerId) async {
    final target = hub._byId(peerId);
    if (target == null || target._advertised == null) {
      _emitLater(BackendErrorEvent(
          operation: 'connect', message: 'peer $peerId not reachable'));
      return;
    }
    _connected.add(peerId);
    target._connected.add(_identity!.instanceId);
    _emitLater(PeerConnected(peerId: peerId));
    target._emitLater(
        PeerConnected(peerId: _identity!.instanceId, inbound: true));
  }

  @override
  Future<void> disconnect(String peerId) async {
    if (!_connected.remove(peerId)) return;
    final target = hub._byId(peerId);
    _emitLater(PeerDisconnected(peerId: peerId, reason: 'local disconnect'));
    if (target != null && target._connected.remove(_identity!.instanceId)) {
      target._emitLater(PeerDisconnected(
          peerId: _identity!.instanceId, reason: 'remote disconnect'));
    }
  }

  @override
  Future<void> sendTo(String peerId, Uint8List bytes) async {
    if (!_connected.contains(peerId)) return;
    hub._byId(peerId)?._emitLater(
        DataReceived(peerId: _identity!.instanceId, bytes: bytes));
  }

  @override
  Future<void> stopAll() async {
    await stopAdvertising();
    await stopBrowsing();
    for (final peerId in _connected.toList()) {
      await disconnect(peerId);
    }
  }

  @override
  Future<void> dispose() async {
    await stopAll();
    hub._unregister(this);
    _disposed = true;
    await _events.close();
  }
}
