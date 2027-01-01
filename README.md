# MatchMatching — P2P Lobby Playground

Cross-platform playground for testing peer-to-peer host/client matchmaking
with **extensive on-screen logging** (timestamps, state transitions, retry &
failure counters, per-peer RTT) — built for debugging on physical devices
without a console.

**Two models:**

- **Auto** — one lobby per network. Every node browses first; the first
  node that finds nothing becomes the host and waits; everyone who starts
  later discovers the lobby and joins automatically.
- **Manual** — the user presses **Host** (several hosts may run at once)
  or **Join**, which shows a live list of every host on the network to
  pick from (the Kiran-style local-coop flow, generalized past two
  players).

Either way, members chat/ping in real time through the host (star
topology), and both modes are wire-compatible with each other.

A lobby holds `maxMembers` nodes **including the host** (default 8), and a
transport may lower that: Multipeer's `kMCSessionMaximumNumberOfPeers` is 8
counting the local peer, so an Apple local-coop lobby is a host plus seven
clients — the state chip shows the capacity actually in force.

The language-agnostic protocol lives in **[docs/PROTOCOL.md](docs/PROTOCOL.md)**
— any other app (Unity/C#, Flutter, native) can implement it in its own
stack and be wire-compatible. The device scenarios to record live in
**[docs/TEST-MATRIX.md](docs/TEST-MATRIX.md)**, and the order to run them in
(with the commands) in **[docs/RUNBOOK.md](docs/RUNBOOK.md)**.

## Use it in a game

Two Flutter packages; this app is only their test bench:

- `packages/match_matching_lobby`: the lobby and the LAN transport, pure Dart.
- `packages/match_matching_p2p`: play without a router, Multipeer and Nearby.
  Brings its native code and the Android permissions with it.

```yaml
dependencies:
  match_matching_p2p: # brings and exports match_matching_lobby
    git: {url: https://github.com/lioilsources/MatchMatching.git, path: packages/match_matching_p2p, ref: v0.2.3}
```

Do not list `match_matching_lobby` next to it, pub cannot resolve the two
together. A LAN-only game can depend on `match_matching_lobby` alone.

```dart
final backend = P2pBackends.lanAndDirect(
    log: log, timings: LobbyTimings.mobileLan); // Wi-Fi and direct at once
final lobby = LobbyOrchestrator(
    backend: backend, identity: identity, log: log,
    lobbyKey: 'mygame', appVersion: 1, timings: LobbyTimings.mobileLan);
```

Then `startHosting()` or `startJoining()` + `joinLobby(id)`, `sendAppData()` /
`appData` for JSON and `sendAppBytes()` / `appBytes` for binary messages, and
`lock()` when the game starts. `DiscoveredLobby.isDirectOnly` tells a direct
host from one on the Wi-Fi; `CompositeBackend.unavailable` says which transport
was refused its permissions. Start the lobby only after the player taps
"Play together": that is when the system asks for permissions.

The app itself declares, on iOS and macOS, `NSLocalNetworkUsageDescription`,
`NSBluetoothAlwaysUsageDescription` and `NSBonjourServices` with
`_matchmatching._tcp`, `_mm-direct._tcp` and `_mm-direct._udp`; the macOS sandbox also needs
`network.client`, `network.server` and `device.bluetooth`.

iPhone and Android cannot connect directly to each other: a mixed group needs a
shared Wi-Fi or a hotspot.

## Transports

| Backend | Platforms | Discovery | Needs router? |
|---|---|---|---|
| **Multipeer** | iOS, macOS | MultipeerConnectivity (AWDL/BT) | no |
| **Nearby** | Android | Nearby Connections, P2P_STAR (BT/Wi-Fi Direct) | no |
| **LAN** | all 5 | UDP loopback + broadcast + multicast **and** mDNS in parallel — the log shows which path actually delivered | same network |
| **Loopback** | all | in-process hub (`+ bot` button spawns extra nodes) | – |

All matchmaking logic (election, split-brain tie-break, retries, reconnect,
handshake, roster, RTT) lives in one transport-agnostic Dart state machine
(`packages/match_matching_lobby/lib/src/orchestrator/lobby_orchestrator.dart`). The native layers are dumb
pipes — every Swift/Kotlin callback is forwarded raw and logged under
`NATIVE` before interpretation.

## Run

```sh
flutter run -d macos        # or windows / linux / ios / android
```

Pick a backend, Start, and watch the Log/Counters tabs. Export logs (or a
JSON trace) via the share button — traces from real devices become
regression fixtures.

## Test

```sh
(cd packages/match_matching_lobby && flutter test)
                                        # unit tests (state machine under
                                        # fake time, protocol, capacity,
                                        # fuzzing, sockets)
dart run tool/multi_node_test.dart      # spawns real OS processes: convergence,
                                        # chat relay, host-kill re-election,
                                        # manual host-list join + host-loss
                                        # fallback, a full 8-node lobby with
                                        # one client too many, 20x simultaneous
                                        # start (--quick: 3x, --only <name>)
dart run tool/lan_node.dart --name x --mode auto|host|join [--max-members 8]
                                        # one headless LAN node (JSON-lines IO)
```

What still needs physical devices: the Multipeer/Nearby native pipes, OS
permission prompts, and radio behavior — see docs/TEST-MATRIX.md.
