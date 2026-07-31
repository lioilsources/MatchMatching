# Manual multi-device test matrix

What automation cannot cover: OS permission prompts, radio behavior
(AWDL/Bluetooth), firewalls, cross-OS-version quirks. Run per pair, record
pass/fail and **export the trace (JSON) from both devices** via the app's
share button — traces become regression fixtures for the simulated backend.

## How to run a scenario

1. Start the app on device A, pick the backend, Start. Wait for `HOSTING`.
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

| Pair | S1 | S2 | S3 | S7 | S9 | notes |
|---|---|---|---|---|---|---|
| iPhone (iOS 17) ↔ iPhone (iOS 18) | | | | | | |
| iPhone ↔ iPad | | | | | | |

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
- **Guest wifi / AP isolation** blocks everything peer-to-peer on LAN — test
  on a normal home network segment.
- Simulators/emulators: Multipeer does not work on the iOS Simulator, Nearby
  does not work on Android emulators. LAN mode works on both.
