import 'dart:async';
import 'dart:typed_data';

import '../core/identity.dart';
import '../protocol/beacon.dart';
import 'backend_event.dart';
import 'lobby_backend.dart';

/// Fully scriptable backend for orchestrator unit tests: records every call,
/// emits nothing on its own — the test drives all events via [emit].
class FakeBackend implements LobbyBackend {
  FakeBackend({
    this.capabilities = const BackendCapabilities(),
    this.permissionsResult = true,
    this.permissionDelay = Duration.zero,
  });

  @override
  BackendCapabilities capabilities;

  bool permissionsResult;
  Duration permissionDelay;

  final _events = StreamController<BackendEvent>.broadcast();

  // Call log, asserted on by tests.
  int permissionRequests = 0;
  Identity? identity;
  LobbyBeacon? advertised;
  final List<LobbyBeacon> advertiseCalls = [];
  int stopAdvertisingCalls = 0;
  bool browsing = false;
  int startBrowsingCalls = 0;
  int stopBrowsingCalls = 0;
  final List<String> connectCalls = [];
  final List<String> disconnectCalls = [];
  final List<(String, Uint8List)> sent = [];
  bool disposed = false;

  @override
  String get name => 'fake';

  @override
  Stream<BackendEvent> get events => _events.stream;

  void emit(BackendEvent event) => _events.add(event);

  @override
  Future<bool> ensurePermissions() async {
    permissionRequests++;
    if (permissionDelay > Duration.zero) {
      await Future<void>.delayed(permissionDelay);
    }
    return permissionsResult;
  }

  @override
  Future<void> initialize(Identity identity) async => this.identity = identity;

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) async {
    advertised = beacon;
    advertiseCalls.add(beacon);
  }

  @override
  Future<void> stopAdvertising() async {
    stopAdvertisingCalls++;
    advertised = null;
  }

  @override
  Future<void> startBrowsing() async {
    browsing = true;
    startBrowsingCalls++;
  }

  @override
  Future<void> stopBrowsing() async {
    browsing = false;
    stopBrowsingCalls++;
  }

  @override
  Future<void> connect(String peerId) async => connectCalls.add(peerId);

  @override
  Future<void> disconnect(String peerId) async => disconnectCalls.add(peerId);

  @override
  Future<void> sendTo(String peerId, Uint8List bytes) async =>
      sent.add((peerId, bytes));

  @override
  Future<void> stopAll() async {
    advertised = null;
    browsing = false;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _events.close();
  }
}
