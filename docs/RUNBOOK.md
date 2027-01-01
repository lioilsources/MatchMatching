# Device test runbook

Step-by-step for proving the two target shapes on real hardware:

- **doodlebugs** — one host, everyone else joins it, up to a full lobby.
- **Kiran** — several hosts side by side, the joiner picks one from a list.

[TEST-MATRIX.md](TEST-MATRIX.md) is the *what* (scenario table, pairs to
record); this is the *how*, in the order to actually do it.

## Before you start

Two constraints decide the whole plan:

- **Multipeer and LAN do not see each other.** A Mac on the LAN backend will
  never appear in an iPhone's Multipeer host list. Anything Apple-transport
  needs Apple devices — the Kiran list needs **three iOS devices** (two
  hosts + one joiner), a full doodlebugs lobby would need eight.
- **Multipeer does not run on the iOS Simulator.** LAN does, on both
  simulators and emulators.

So: prove *correctness* on Multipeer with 2–3 devices (phase 1), and prove
*scale* on LAN where nodes are cheap (phase 2). Nothing in the state machine
is transport-specific — that is what makes the split legitimate.

Every phase ends with the same two artifacts: a filled row in TEST-MATRIX.md
and an exported trace from **both** ends (share button → *Share trace
(JSON)*). Traces from hardware are what later become regression fixtures.

---

## Signing on iOS

The Apple team is not in the repo. Put `DEVELOPMENT_TEAM = <your team id>` into
`ios/Flutter/Signing.local.xcconfig` (gitignored) before running on an iPhone.

---

## Phase 0 — regression on this machine (~3 min, before every session)

```sh
flutter test                                    # 153 tests, must be green
dart run tool/multi_node_test.dart --quick      # ~70 s, real processes
```

- [ ] `flutter test` green
- [ ] multi-node suite green

If one scenario fails, re-run it alone (`--only capacity-8`) before believing
it: the scenarios share UDP port 47777, which can produce a false failure
when they run back to back.

---

## Phase 1 — Apple correctness on Multipeer (2–3 iOS devices)

Precondition, or the result means nothing: **Wi-Fi on but joined to no
network** (or airplane mode with Wi-Fi and Bluetooth radios on). That is what
proves the routerless path. Backend picker → *Multipeer (iOS local wifi)*.

### 1a. doodlebugs shape — auto mode (2–3 devices)

Press **Auto** on every device.

| # | Do | Expect |
|---|---|---|
| S1 | Start A, wait for `HOSTING`, then start B | B reaches `IN_LOBBY_AS_CLIENT` with no input; roster 2 on both |
| S2 | Start A and B at the same instant | exactly one host within ~10 s; `splitBrainYields` ≤ 1 |
| S3 | Kill the host app | survivor re-hosts or rejoins ≤ 15 s; `reconnects` = 1 |
| S10 | Add a third device | one lobby, roster 3, chat reaches all |
| S7 | Fresh install, **deny** the local-network prompt | no crash; counters stay 0 (that flat log *is* the fingerprint) |
| S8 | Grant it in Settings → Privacy → Local Network, restart the node | recovers |
| S9 | Turn Bluetooth off | note whether discovery still works (Wi-Fi-only path) |

- [ ] S1  - [ ] S2  - [ ] S3  - [ ] S10  - [ ] S7  - [ ] S8  - [ ] S9

Also exchange a chat message both ways and check per-peer RTT appears in the
Lobby tab, and which `peersFound.*` counter fired (expect `native`).

### 1b. Kiran shape — manual mode (3 devices)

Device A: **Host**. Device B: **Host**. Device C: **Join**.

| # | Do | Expect |
|---|---|---|
| S11 | Look at C's Lobby tab | **both** hosts listed; C stays `SELECTING`, never auto-joins |
| | Tap A | C joins A; roster 2 on A and C |
| | Look at B | still `HOSTING` alone, `splitBrainYields` = 0 — a manual host never yields |
| S12 | Kill A | C is back in the host list ≤ 15 s with B listed, and can join B |

- [ ] S11  - [ ] S12

### What only this transport shows

Watch the log for these — they have no equivalent on LAN:

- `MC invitation … declined, session at capacity` — the framework ceiling
  refusing a peer before it burns a session slot.
- `cannot cut … sending bye` — eviction on a transport with no per-peer
  disconnect.
- Time between a join and the host being visible again: every join restarts
  the advertiser, and refreshes are coalesced to at most one per 750 ms.
  A visible gap longer than that is worth a trace.

---

## Phase 2 — scale on LAN (a full lobby without eight iPhones)

Backend picker → *LAN (shared wifi)*.

### 2a. One machine, many nodes

```sh
flutter build macos --debug
open -n build/macos/Build/Products/Debug/match_matching.app   # once per instance
```

`open -n` gives you a real second (third, …) app instance. The beacon's
`127.0.0.1` path means instances on one machine find each other even with
Wi-Fi off. For the boring seats, use headless nodes instead of clicking:

```sh
dart run tool/lan_node.dart --name host --mode host --max-members 8
dart run tool/lan_node.dart --name c1 --mode join     # …and c2 … c7
```

| # | Check | Expect |
|---|---|---|
| S13 | Fill to capacity | roster 8 everywhere; chat from any client reaches every other; per-peer RTT listed |
| S14 | Start one more joiner | refused with `lobby full`, `handshakeRejects` = 1; the lobby of 8 undisturbed |
| S15 | Cut one client's network | host evicts ≤ ~8 s (`peerTimeouts`), roster drops to 7 everywhere, and the freed seat can be taken again |

- [ ] S13  - [ ] S14  - [ ] S15

### 2b. Across a real network

Repeat S1/S2/S3/S10 with two Macs plus an iPhone on the LAN backend, so the
result is not just loopback. Record in the LAN pairs table:

- which path delivered — `peersFound.mdns` vs `udp-broadcast` vs
  `udp-loopback` (this measurement is the point of the playground),
- whether `beaconPathFailures` is non-zero. On a machine running a VPN it
  will be: Tailscale and friends add a second default route, which makes
  limited-broadcast and multicast sends fail. That is contained to the
  failing path now — the other paths keep delivering.

---

## Phase 3 — record

- [ ] Rows filled in TEST-MATRIX.md (S11–S12 Kiran, S13–S15 doodlebugs)
- [ ] Trace exported from **both** ends of each pair
- [ ] Anything surprising: note the device, OS version, and the log line

---

## Not a bug

| Seen | Why |
|---|---|
| On Multipeer, a full lobby **disappears** from the host list instead of going grey | The host stops advertising while full: a rejected latecomer would otherwise occupy an MCSession slot no host can free. On LAN it stays listed and marked *Full*. PROTOCOL.md §3.2 |
| An Apple lobby caps at 8 even when more is configured | `kMCSessionMaximumNumberOfPeers` is 8 *including* the host — host + 7 clients. The log says `lobby capped at 8 members by backend "multipeer"`. Nine nodes need the LAN transport and a router |
| A ninth auto-mode node starts its own lobby instead of waiting | Full lobbies are not joinable, so its browse window elapses and it hosts. Correct per PROTOCOL.md §3 |
| `beaconPathFailures` > 0 on a machine with a VPN | Expected; see phase 2b |
| Counters all 0 on iOS for ~10 s | Suspect a denied Local Network prompt — there is no API to query it |
