import 'dart:typed_data';

import '../core/identity.dart';
import '../protocol/beacon.dart';
import 'backend_event.dart';

/// Backend quirks the orchestrator must honor.
class BackendCapabilities {
  const BackendCapabilities({
    this.keepBrowsingUntilConnected = false,
    this.needsPermissions = false,
  });

  /// iOS MultipeerConnectivity: the invitation lives on the live
  /// MCNearbyServiceBrowser, so browsing must NOT stop until the session
  /// reaches Connected (hard-won doodlebugs lesson).
  final bool keepBrowsingUntilConnected;

  final bool needsPermissions;
}

/// The discovery+session surface every transport implements
/// (modeled on doodlebugs' ILocalCoopBackend).
///
/// Implementations are dumb pipes: no retries, no elections, no protocol
/// knowledge — all of that lives in the orchestrator where it's testable.
abstract class LobbyBackend {
  String get name;

  BackendCapabilities get capabilities;

  /// Raw event stream; single orchestrator listener assumed.
  Stream<BackendEvent> get events;

  /// Request whatever OS permissions this transport needs. Must be safe to
  /// call repeatedly. Returns false when the user denied.
  Future<bool> ensurePermissions();

  Future<void> initialize(Identity identity);

  /// Start (or refresh — beacons carry a live member count) advertising the
  /// given lobby. Re-callable while already advertising.
  Future<void> startAdvertising(LobbyBeacon beacon);

  Future<void> stopAdvertising();

  Future<void> startBrowsing();

  Future<void> stopBrowsing();

  /// Open a session to an advertised peer; success/failure arrives as
  /// PeerConnected / PeerDisconnected / BackendErrorEvent.
  Future<void> connect(String peerId);

  Future<void> disconnect(String peerId);

  /// Send one whole protocol message (backend adds stream framing if needed).
  Future<void> sendTo(String peerId, Uint8List bytes);

  /// Stop advertising + browsing + drop all sessions.
  Future<void> stopAll();

  Future<void> dispose();
}
