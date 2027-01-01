/// Local multiplayer lobby: find nearby hosts, join, and exchange messages.
library;

export 'src/backend/backend_event.dart' show DiscoverySource;
export 'src/backend/composite_backend.dart';
export 'src/backend/lan/bonsoir_mdns.dart';
export 'src/backend/lan/lan_backend.dart';
export 'src/backend/lobby_backend.dart';
export 'src/backend/loopback_backend.dart';
export 'src/core/identity.dart';
export 'src/core/log/log_bus.dart';
export 'src/core/log/log_entry.dart';
export 'src/orchestrator/lobby_orchestrator.dart';
export 'src/orchestrator/lobby_state.dart';
export 'src/orchestrator/peer.dart';
export 'src/protocol/beacon.dart';
export 'src/protocol/constants.dart';
export 'src/protocol/messages.dart' show RosterEntry;
