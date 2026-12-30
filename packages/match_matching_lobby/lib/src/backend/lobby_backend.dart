import 'dart:typed_data';

import '../core/identity.dart';
import '../protocol/beacon.dart';
import 'backend_event.dart';

/// Backend quirks the orchestrator must honor.
class BackendCapabilities {
  const BackendCapabilities({
    this.keepBrowsingUntilConnected = false,
    this.needsPermissions = false,
    this.canDisconnectIndividualPeers = true,
    this.advertiseRefreshIsDisruptive = false,
    this.maxSessionMembers,
  });

  /// iOS MultipeerConnectivity: the invitation lives on the live
  /// MCNearbyServiceBrowser, so browsing must NOT stop until the session
  /// reaches Connected (hard-won doodlebugs lesson).
  final bool keepBrowsingUntilConnected;

  final bool needsPermissions;

  /// False for MultipeerConnectivity: MCSession disconnects wholesale, so a
  /// host cannot kick one member. The orchestrator then evicts by asking the
  /// peer to leave (bye) and dropping it from the roster, and must not expect
  /// a PeerDisconnected of its own making.
  final bool canDisconnectIndividualPeers;

  /// True for MultipeerConnectivity: MCNearbyServiceAdvertiser's
  /// discoveryInfo is immutable, so refreshing the member count tears the
  /// advertiser down and back up — which browsers see as lost+found and which
  /// can cancel invitations already in flight. The orchestrator coalesces
  /// refreshes on such backends.
  final bool advertiseRefreshIsDisruptive;

  /// Hard transport ceiling on members in one lobby, host included (null =
  /// no transport limit). MultipeerConnectivity: kMCSessionMaximumNumberOfPeers
  /// is 8 *including the local peer*, i.e. a host plus 7 clients.
  final int? maxSessionMembers;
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
