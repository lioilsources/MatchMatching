/// Single source of truth for every protocol constant.
/// Mirrored in docs/PROTOCOL.md — keep both in sync.
class ProtocolConstants {
  ProtocolConstants._();

  /// Identifies our beacons among random UDP traffic on the port.
  static const String appId = 'MATCHMATCHING';

  /// Bumped on incompatible protocol changes; carried in beacon and hello.
  static const int protocolVersion = 1;

  static const int udpDiscoveryPort = 47777;

  /// Preferred TCP port for the host session; falls back to an ephemeral
  /// port (the real port is always advertised in the beacon).
  static const int tcpSessionPort = 47778;

  static const String multicastGroup = '239.47.77.77';

  /// mDNS service type (also listed in NSBonjourServices on Apple platforms).
  static const String mdnsServiceType = '_matchmatching._tcp';

  /// MultipeerConnectivity service type. Multipeer publishes it over Bonjour as
  /// `_mm-direct._tcp`, with its discoveryInfo as the TXT record. It must differ
  /// from [mdnsServiceType]: with the same name the LAN browser took the
  /// Multipeer port for the host's TCP session port.
  static const String multipeerServiceType = 'mm-direct';

  /// Multipeer/Bonjour service name: <=15 chars, lowercase, no underscores.
  static const String nativeServiceType = 'matchmatching';

  /// Upper bound on a single framed message; guards against garbage lengths.
  static const int maxFrameBytes = 1 << 20;

  /// First byte of a binary app message. Every other message is a JSON object
  /// and starts with '{', so older nodes just ignore binary ones.
  static const int binaryMarker = 0x00;

  static const int maxMembersDefault = 8;

  /// kMCSessionMaximumNumberOfPeers — verified against the iOS SDK, not
  /// folklore: 8 peers *including* the local one, so a host plus 7 clients.
  /// Any Apple local-coop lobby is capped here.
  static const int multipeerMaxSessionMembers = 8;
}

/// All timeouts and intervals of the lobby state machine.
/// Injectable so tests can run the machine under fake_async.
class LobbyTimings {
  const LobbyTimings({
    this.browseWindow = const Duration(milliseconds: 4000),
    this.browseJitterMax = const Duration(milliseconds: 2000),
    this.discoveryGrace = const Duration(milliseconds: 250),
    this.connectAttemptTimeout = const Duration(milliseconds: 5000),
    this.connectMaxAttempts = 3,
    this.hostLossRediscoveryDelay = const Duration(milliseconds: 2000),
    this.beaconInterval = const Duration(milliseconds: 500),
    this.beaconStaleAfter = const Duration(milliseconds: 3000),
    this.pingInterval = const Duration(milliseconds: 2000),
    this.peerTimeout = const Duration(milliseconds: 6000),
    this.handshakeTimeout = const Duration(milliseconds: 3000),
    this.advertiseRefreshDebounce = const Duration(milliseconds: 750),
  });

  /// How long a node browses before deciding nobody is hosting.
  final Duration browseWindow;

  /// Extra deterministic per-instance delay added to [browseWindow] so two
  /// nodes started at the same instant don't both become host.
  final Duration browseJitterMax;

  /// After the first beacon is seen while browsing, wait this long to let
  /// concurrent beacons arrive, then join the lexicographically smallest
  /// hostInstanceId — latecomers converge deterministically even when
  /// several hosts are (transiently) advertising.
  final Duration discoveryGrace;

  final Duration connectAttemptTimeout;
  final int connectMaxAttempts;

  /// Wait before re-browsing after the host disappears (host needs time to
  /// tear down, network needs time to settle).
  final Duration hostLossRediscoveryDelay;

  final Duration beaconInterval;
  final Duration beaconStaleAfter;
  final Duration pingInterval;
  final Duration peerTimeout;
  final Duration handshakeTimeout;

  /// Window in which member-count refreshes are coalesced into one
  /// re-advertise, on backends where re-advertising is disruptive
  /// (Multipeer). Longer than a burst of simultaneous joins, shorter than a
  /// human noticing a stale count in the host list.
  final Duration advertiseRefreshDebounce;

  /// Mobile radios wake up slower; doodlebugs used 10 s there vs 5 s desktop.
  static const LobbyTimings mobileLan =
      LobbyTimings(browseWindow: Duration(milliseconds: 10000));
}
