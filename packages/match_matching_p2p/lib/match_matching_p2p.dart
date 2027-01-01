/// Play without a router: iPhone, iPad and Mac over Multipeer, Android over
/// Nearby Connections. The two do not talk to each other; a mixed group needs
/// a shared Wi-Fi or a hotspot.
library;

import 'package:flutter/foundation.dart';
import 'package:match_matching_lobby/match_matching_lobby.dart';

import 'src/multipeer_backend.dart';
import 'src/nearby_backend.dart';

// A game depends on this package only: pub cannot resolve both packages from
// git side by side, because the path dependency is pinned to a commit.
export 'package:match_matching_lobby/match_matching_lobby.dart';

export 'src/multipeer_backend.dart';
export 'src/nearby_backend.dart';

abstract final class P2pBackends {
  static bool get _isApple =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  static bool get _isAndroid =>
      defaultTargetPlatform == TargetPlatform.android;

  static bool get isSupported => !kIsWeb && (_isApple || _isAndroid);

  /// The direct transport of this platform, or null where there is none.
  static LobbyBackend? direct({required LogBus log}) {
    if (!isSupported) return null;
    return _isApple ? MultipeerBackend(log: log) : NearbyBackend(log: log);
  }

  /// What a game should use: the shared network first, the direct link where
  /// the platform has one.
  /// Pass the same [timings] as to the LobbyOrchestrator.
  static LobbyBackend lanAndDirect({
    required LogBus log,
    LobbyTimings timings = const LobbyTimings(),
  }) {
    final lan = LanBackend(
      log: log,
      mdns: BonsoirMdns(log: log),
      timings: timings,
      ensurePlatformPermissions: !kIsWeb && _isAndroid
          ? () => acquireAndroidMulticastLock(log)
          : null,
    );
    final p2p = direct(log: log);
    if (p2p == null) return lan;
    return CompositeBackend(children: [lan, p2p], log: log);
  }
}
