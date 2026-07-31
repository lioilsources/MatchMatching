# MatchMatching — P2P Lobby Playground

Cross-platform playground for testing peer-to-peer host/client matchmaking
with **extensive on-screen logging** (timestamps, state transitions, retry &
failure counters, per-peer RTT) — built for debugging on physical devices
without a console.

**The model:** one lobby per network. Every node browses first; the first
node that finds nothing becomes the host and waits; everyone who starts
later discovers the lobby and joins automatically. Members chat/ping in
real time through the host (star topology).

The language-agnostic protocol lives in **[docs/PROTOCOL.md](docs/PROTOCOL.md)**
— any other app (Unity/C#, Flutter, native) can implement it in its own
stack and be wire-compatible. The manual device checklist is in
**[docs/TEST-MATRIX.md](docs/TEST-MATRIX.md)**.

## Transports

| Backend | Platforms | Discovery | Needs router? |
|---|---|---|---|
| **Multipeer** | iOS | MultipeerConnectivity (AWDL/BT) | no |
| **Nearby** | Android | Nearby Connections, P2P_STAR (BT/Wi-Fi Direct) | no |
| **LAN** | all 5 | UDP broadcast + multicast **and** mDNS in parallel — the log shows which path actually delivered | same network |
| **Loopback** | all | in-process hub (`+ bot` button spawns extra nodes) | – |

All matchmaking logic (election, split-brain tie-break, retries, reconnect,
handshake, roster, RTT) lives in one transport-agnostic Dart state machine
(`lib/src/orchestrator/lobby_orchestrator.dart`). The native layers are dumb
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
flutter test                            # 124 unit tests (state machine under
                                        # fake time, protocol, fuzzing, sockets)
dart run tool/multi_node_test.dart      # spawns real OS processes: convergence,
                                        # chat relay, host-kill re-election,
                                        # 20x simultaneous start (--quick: 3x)
dart run tool/lan_node.dart --name x    # one headless LAN node (JSON-lines IO)
```

What still needs physical devices: the Multipeer/Nearby native pipes, OS
permission prompts, and radio behavior — see docs/TEST-MATRIX.md.
