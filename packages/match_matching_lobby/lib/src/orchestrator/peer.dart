import '../backend/backend_event.dart';
import '../protocol/beacon.dart';
import '../protocol/messages.dart';

/// A lobby advertisement we can currently see, merged across every discovery
/// source that reported it (the same host is typically found by several).
class DiscoveredLobby {
  DiscoveredLobby({
    required this.peerId,
    required this.beacon,
    required DiscoverySource firstSource,
    required this.lastSeen,
  }) : sources = {firstSource};

  /// Backend address to connect() to.
  String peerId;
  LobbyBeacon beacon;
  final Set<DiscoverySource> sources;
  DateTime lastSeen;

  String get hostInstanceId => beacon.hostInstanceId;

  /// Visible only over the phone-to-phone radio (Multipeer, Nearby), not on a
  /// shared network; for a "direct" badge in the host list.
  bool get isDirectOnly =>
      sources.isNotEmpty && sources.every((s) => s == DiscoverySource.native);

  @override
  String toString() =>
      '$beacon via ${sources.map((s) => s.label).join('+')}';
}

/// A connected member, tracked by the host.
class LobbyMember {
  LobbyMember({
    required this.peerId,
    required this.entry,
    required this.lastHeard,
  });

  final String peerId;
  final RosterEntry entry;
  DateTime lastHeard;
}
