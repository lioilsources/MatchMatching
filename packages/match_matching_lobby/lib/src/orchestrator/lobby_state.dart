import '../protocol/messages.dart';
import 'peer.dart';

/// The lobby state machine's states — see docs/PROTOCOL.md for the full
/// transition table. Every transition is logged and counted.
sealed class LobbyState {
  const LobbyState();

  String get label;

  List<RosterEntry> get roster => const [];

  @override
  String toString() => label;
}

class LobbyIdle extends LobbyState {
  const LobbyIdle();

  @override
  String get label => 'IDLE';
}

class LobbyRequestingPermissions extends LobbyState {
  const LobbyRequestingPermissions();

  @override
  String get label => 'REQUESTING_PERMISSIONS';
}

class LobbyBrowsing extends LobbyState {
  const LobbyBrowsing({required this.windowEnds});

  /// When the browse window (browseWindow + per-instance jitter) elapses
  /// and this node gives up searching and becomes host.
  final DateTime windowEnds;

  @override
  String get label => 'BROWSING';
}

/// Manual-join mode: browsing with no deadline, showing every visible host.
/// Nothing happens until the user picks one (joinLobby) — this node never
/// auto-connects and never falls back to hosting.
class LobbySelecting extends LobbyState {
  const LobbySelecting({required this.lobbies});

  /// Every lobby currently visible (including full ones, which are shown
  /// but not joinable), sorted by host name then id for a stable list.
  final List<DiscoveredLobby> lobbies;

  @override
  String get label => 'SELECTING';
}

class LobbyConnecting extends LobbyState {
  const LobbyConnecting({required this.target, required this.attempt});

  final DiscoveredLobby target;

  /// 1-based; bounded by LobbyTimings.connectMaxAttempts.
  final int attempt;

  @override
  String get label => 'CONNECTING';
}

class LobbyHandshaking extends LobbyState {
  const LobbyHandshaking({required this.target});

  final DiscoveredLobby target;

  @override
  String get label => 'HANDSHAKING';
}

class LobbyClientState extends LobbyState {
  const LobbyClientState({
    required this.lobbyId,
    required this.hostPeerId,
    required List<RosterEntry> roster,
  }) : _roster = roster;

  final String lobbyId;
  final String hostPeerId;
  final List<RosterEntry> _roster;

  @override
  List<RosterEntry> get roster => _roster;

  @override
  String get label => 'IN_LOBBY_AS_CLIENT';
}

class LobbyHostingState extends LobbyState {
  const LobbyHostingState({required List<RosterEntry> roster})
      : _roster = roster;

  final List<RosterEntry> _roster;

  @override
  List<RosterEntry> get roster => _roster;

  @override
  String get label => 'HOSTING';
}

/// Waiting out hostLossRediscoveryDelay before re-browsing after the host
/// disappeared.
class LobbyRediscovering extends LobbyState {
  const LobbyRediscovering({required this.resumesAt});

  final DateTime resumesAt;

  @override
  String get label => 'REDISCOVERING';
}

/// Terminal until the user restarts; the log shows why.
class LobbyFailed extends LobbyState {
  const LobbyFailed({required this.reason});

  final String reason;

  @override
  String get label => 'FAILED';
}
