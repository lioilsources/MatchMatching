# Manual multi-device test matrix

What automation cannot cover: OS permission prompts, radio behavior
(AWDL/Bluetooth), firewalls, cross-OS-version quirks. Run per pair, record
pass/fail and **export the trace (JSON) from both devices** via the app's
share button — traces become regression fixtures for the simulated backend.

A worked order for running these — which phase needs which devices, with
the commands — is in **[RUNBOOK.md](RUNBOOK.md)**.

## How to run a scenario

1. Start the app on device A, pick the backend, **Auto**. Wait for
   `HOSTING`. (S11/S12 use the **Host**/**Join** buttons instead — Join
   shows the host list in the Lobby tab.)
2. Start on device B. Expect it to land in `IN_LOBBY_AS_CLIENT` without any
   manual input.
3. Exchange a chat message both ways; check per-peer RTT appears.
4. Check the Counters tab: which `peersFound.*` source fired on each device?
5. Run the scenario column, export logs, note the result here.

## Scenarios

| # | Scenario | Expected |
|---|---|---|
| S1 | Cold start, A then B | B joins A; roster 2 on both |
| S2 | Simultaneous start | exactly one host after ≤ ~10 s (`splitBrainYields` ≤ 1) |
| S3 | Kill host app | survivor re-hosts or rejoins ≤ 15 s (`reconnects` = 1) |
| S4 | Client walks out of range / wifi off | host evicts ≤ ~8 s (`peerTimeouts`) |
| S5 | Host backgrounds the app (mobile) | note behavior per OS version |
| S6 | Screen lock on host (mobile) | note behavior |
| S7 | First-run permission prompt DENIED | app shows FAILED or silent-timeout hint, no crash |
| S8 | Permission later granted in Settings | restart node recovers |
| S9 | Bluetooth off (Multipeer/Nearby) | note whether discovery still works (wifi-only path) |
| S10 | 3+ devices | one lobby, full roster, chat reaches all |
| S11 | Manual mode: A+B press Host, C presses Join | C lists both hosts (SELECTING), joins the picked one; the other host keeps hosting alone |
| S12 | Manual mode: C's chosen host killed | C returns to the host list ≤ 15 s and can join the survivor |
| S13 | Full-size lobby: host + 7 clients (the doodlebugs shape) | roster of 8 on every device, chat from any client reaches all others, RTT listed per peer |
| S14 | One device too many joins the S13 lobby | it is refused with `lobby full` (`handshakeRejects` = 1) and stays in the host list / keeps browsing; the lobby of 8 is undisturbed |
| S15 | S13 lobby, one client walks out of range | host evicts it ≤ ~8 s, roster drops to 7 on every device, and the freed seat can be taken by another device |

**S13–S15 on Multipeer**: 8 is the ceiling, not a setting —
`kMCSessionMaximumNumberOfPeers` is 8 *including* the host, so an Apple
local-coop lobby is host + 7 clients. The host stops advertising while full
(a rejected latecomer would occupy an MCSession slot no host can free), so
on iOS S14's device sees the lobby *disappear* from the list rather than go
grey; on LAN it stays listed and marked Full. A lobby of 9 needs the LAN
transport and a router.

## LAN (shared wifi) pairs — phase 3 scope

| Pair | S1 | S2 | S3 | S4 | S10 | discovery source seen | notes / trace files |
|---|---|---|---|---|---|---|---|
| macOS ↔ macOS (2 apps, 1 stroj) | | | | | | | |
| macOS ↔ macOS (2 stroje) | | | | | | | |
| macOS ↔ Windows | | | | | | ⚠ Defender firewall prompt on first bind | |
| macOS ↔ Linux | | | | | | Linux mDNS needs avahi-daemon | |
| Windows ↔ Linux | | | | | | | |
| iOS ↔ macOS | | | | | | expect `mdns` (UDP needs multicast entitlement) | |
| iOS ↔ iOS | | | | | | | |
| iOS ↔ Android | | | | | | | |
| Android ↔ Android | | | | | | needs MulticastLock (M3) | |
| Android ↔ desktop | | | | | | | |

Per-OS-version rows worth duplicating: iOS 15 / 16 / 17 / 18, Android 10 /
12 / 13 / 14+, macOS 14 / 15 (15+ adds the local-network prompt), Windows
10 / 11.

## Multipeer (iOS ↔ iOS, no router) — phase 1 scope (M2)

Precondition: wifi ON but not associated to any network (or airplane mode +
wifi & BT radios on).

| Pair | S1 | S2 | S3 | S7 | S9 | S11 | notes |
|---|---|---|---|---|---|---|---|
| iPhone (iOS 17) ↔ iPhone (iOS 18) | | | | | | | |
| iPhone ↔ iPad | | | | | | | |
| iPhone 12 mini (host) ↔ MacBook Pro (join), v0.2.1, 1. 1. 2027 | | | | | | ✓ one host | no cable, no Wi-Fi network; 4 runs (2× Multipeer, 2× Both), each joined on the first try, 2.6–3.1 s from the tap to the lobby, chat both ways. In Both the LAN found nothing and the log says `connecting over "multipeer"` |

Apple local coop, both target shapes on this transport:

| Shape | Devices | Scenarios | Result |
|---|---|---|---|
| doodlebugs: one host, everyone joins | 3 → 8 | S1, S10, S13, S14, S15 | |
| Kiran: pick your host from the list | 3 (2 hosts + 1 joiner) | S11, S12 | |

What to watch in the log on this transport (it has no equivalent elsewhere):
`MC invitation … declined, session at capacity`, `cannot cut … sending bye`,
and how long the advertiser restart after each join keeps browsers from
seeing the lobby.

## Nearby (Android ↔ Android, no router) — phase 2 scope (M3)

| Pair | S1 | S2 | S3 | S7 | S9 | notes |
|---|---|---|---|---|---|---|
| Android 13 ↔ Android 14 | | | | | | permission flow logged step-by-step |

## Known environment gotchas

- **iOS Local Network prompt** has no query API: if all counters stay 0 for
  ~10 s, suspect a denied prompt → Settings → Privacy → Local Network.
- **Windows Defender**: declining the firewall prompt silently kills UDP
  listening; remove the rule in `wf.msc` to re-trigger it.
- **iOS UDP broadcast** without the `com.apple.developer.networking.multicast`
  entitlement may silently drop — mDNS is the expected discovery source there.
- **A VPN on the test machine** (Tailscale et al. add a second default route)
  makes limited-broadcast and multicast sends fail with `EHOSTUNREACH`. That
  is now contained to the failing path — watch `beaconPathFailures` and the
  `beaconsSent.<path>` counters to see which paths this network carries.
- **Guest wifi / AP isolation** blocks everything peer-to-peer on LAN — test
  on a normal home network segment.
- Simulators/emulators: Multipeer does not work on the iOS Simulator, Nearby
  does not work on Android emulators. LAN mode works on both.
