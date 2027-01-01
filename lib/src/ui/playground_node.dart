import 'dart:io';

import 'package:match_matching_lobby/src/backend/lan/bonsoir_mdns.dart';
import 'package:match_matching_lobby/src/backend/lan/lan_backend.dart';
import 'package:match_matching_lobby/src/backend/lobby_backend.dart';
import 'package:match_matching_lobby/src/backend/loopback_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_p2p/match_matching_p2p.dart';

/// One selectable transport in the home-screen picker. M1/M2/M3 append
/// entries here as backends land.
class BackendChoice {
  const BackendChoice({
    required this.id,
    required this.label,
    required this.description,
    required this.build,
    this.timings = const LobbyTimings(),
  });

  final String id;
  final String label;
  final String description;
  final LobbyBackend Function(LogBus log) build;
  final LobbyTimings timings;
}

/// Hub shared by every in-process loopback node (main node + bots).
final LoopbackHub appLoopbackHub = LoopbackHub();

List<BackendChoice> availableBackends() => [
      if (P2pBackends.isSupported)
        BackendChoice(
          id: 'both',
          label: 'Both (what the games use)',
          description: 'LAN and phone-to-phone at once; each lobby listed once.',
          build: (log) => P2pBackends.lanAndDirect(log: log),
          timings: LobbyTimings.mobileLan,
        ),
      if (Platform.isIOS || Platform.isMacOS)
        BackendChoice(
          id: 'multipeer',
          label: 'Multipeer (Apple, no wifi)',
          description: 'True P2P via AWDL/Bluetooth — needs no router at all.',
          build: (log) => MultipeerBackend(log: log),
          timings: LobbyTimings.mobileLan,
        ),
      if (Platform.isAndroid)
        BackendChoice(
          id: 'nearby',
          label: 'Nearby (Android, no wifi)',
          description:
              'True P2P via Bluetooth/Wi-Fi Direct — needs no router at all.',
          build: (log) => NearbyBackend(log: log),
          timings: LobbyTimings.mobileLan,
        ),
      BackendChoice(
        id: 'lan',
        label: 'LAN (shared wifi)',
        description: 'UDP broadcast/multicast + mDNS discovery, TCP session. '
            'Works on all platforms on the same network.',
        build: (log) => LanBackend(
          log: log,
          mdns: BonsoirMdns(log: log),
          ensurePlatformPermissions: Platform.isAndroid
              ? () => acquireAndroidMulticastLock(log)
              : null,
        ),
        timings: (Platform.isIOS || Platform.isAndroid)
            ? LobbyTimings.mobileLan
            : const LobbyTimings(),
      ),
      BackendChoice(
        id: 'loopback',
        label: 'Loopback (in-process)',
        description: 'In-memory hub inside this app. Use "+ bot" to spawn '
            'extra nodes and watch the election happen.',
        build: (_) => LoopbackBackend(appLoopbackHub),
      ),
    ];

/// Everything one lobby participant consists of. The UI drives one primary
/// node; loopback bots are additional headless nodes in the same process.
class PlaygroundNode {
  PlaygroundNode({
    required String displayName,
    required this.choice,
    LogBus? log,
    String nodeLabel = '',
  })  : log = log ?? LogBus(nodeLabel: nodeLabel),
        identity = Identity.generate(displayName: displayName) {
    backend = choice.build(this.log);
    orchestrator = LobbyOrchestrator(
      backend: backend,
      identity: identity,
      log: this.log,
      timings: choice.timings,
    );
    this.log.session(
        'node "${identity.displayName}" id=${identity.instanceId} '
        'backend=${backend.name}');
  }

  final BackendChoice choice;
  final LogBus log;
  final Identity identity;
  late final LobbyBackend backend;
  late final LobbyOrchestrator orchestrator;

  Future<void> dispose() => orchestrator.dispose();
}
