# MatchMatching Lobby Protocol — v1

Language-agnostic specification of the single-lobby P2P matchmaking model.
Any app (Unity/C#, Flutter/Dart, native) that implements this document is
wire-compatible with every other implementation on the same transport.

Status: **v1 complete** (pending refinements from physical-device testing —
see docs/TEST-MATRIX.md). The reference implementation is this repository;
constants live in `lib/src/protocol/constants.dart` and MUST stay in sync
with this document.

## 1. Model

A node starts in one of two modes. The wire format (§4) is identical in
both — modes are purely local policy and interoperate freely.

- **Auto mode** (the default): on one network there is at most **one
  lobby** (per `lobbyKey`, see §5). Every node runs the same algorithm:
  **browse first; join what you find; host only when you find nothing.**
- **Manual mode** (§3.1): the user explicitly hosts or explicitly joins.
  Several manual hosts on one network is a valid steady state; a joining
  node shows the **list of every visible host** and connects only to the
  one the user picks. (The one-lobby invariant holds among auto nodes
  only.)
- Topology is a **star**: the host is authoritative for membership (roster)
  and relays chat between members. Clients only ever talk to the host.
- A lobby is identified by the **host's `instanceId`** (`lobbyId`).
- `instanceId` is a UUIDv4 string generated fresh per app session.

## 2. Constants

| Constant | Value | Meaning |
|---|---|---|
| `protocolVersion` | 1 | carried in beacon + hello + welcome; mismatch ⇒ reject/ignore |
| `appId` | `MATCHMATCHING` | beacon filter |
| `udpDiscoveryPort` | 47777 | UDP beacon port (LAN transport) |
| `tcpSessionPort` | 47778 | preferred host TCP port; real port advertised in beacon |
| `multicastGroup` | 239.47.77.77 | UDP multicast group (LAN transport) |
| `mdnsServiceType` | `_matchmatching._tcp` | mDNS/Bonjour service type (LAN) |
| `multipeerServiceType` | `mm-direct` | MultipeerConnectivity service type |
| `nativeServiceType` | `matchmatching` | Multipeer/Nearby service id (≤15 chars, lowercase) |
| `browseWindow` | 4000 ms desktop / 10000 ms mobile-LAN | how long to search before hosting |
| `browseJitter` | +[0, 2000) ms | deterministic from own instanceId (e.g. FNV-1a hash % 2000) |
| `discoveryGrace` | 250 ms | after first beacon seen, wait for concurrent beacons, then pick |
| `connectAttemptTimeout` | 5000 ms | per-attempt watchdog |
| `connectMaxAttempts` | 3 | then restart discovery |
| `hostLossRediscoveryDelay` | 2000 ms | settle time before re-browsing |
| `beaconInterval` | 500 ms | host beacon period (LAN) |
| `beaconStaleAfter` | 3000 ms | browser forgets a lobby not re-announced |
| `pingInterval` | 2000 ms | keepalive/RTT ping period |
| `peerTimeout` | 6000 ms | no traffic from a peer ⇒ consider dead |
| `handshakeTimeout` | 3000 ms | transport connected → hello/welcome deadline |
| `maxFrameBytes` | 1 MiB | reject larger frames as corrupt |
| `maxMembers` | 8 (default) | whole lobby **including the host**; advertised in beacon |
| `advertiseRefreshDebounce` | 750 ms | coalesce member-count refreshes where re-advertising is disruptive (§6.2) |

`maxMembers` counts the host: 8 means one host and seven clients. A
transport MAY impose a lower ceiling of its own (§6.2: MultipeerConnectivity
holds 8 peers including the local one); the effective capacity is the
minimum of the two, and it is that value — not the wish — that the beacon
advertises.

## 3. State machine

Every node runs this machine. Every transition SHOULD be logged with a
timestamp; retries and failures SHOULD be counted (that is the point of the
playground).

```
IDLE
 └─ start() → REQUESTING_PERMISSIONS
REQUESTING_PERMISSIONS            (transport-specific OS permissions)
 ├─ granted → BROWSING            (browse window starts only now)
 └─ denied  → FAILED(permissions)
BROWSING                          (timer = browseWindow + jitter)
 ├─ first joinable lobby seen → wait discoveryGrace, then
 │      CONNECTING(lobby with lexicographically smallest hostInstanceId)
 │      (full lobbies and protocol-version mismatches are not joinable)
 └─ window elapses, nothing joinable → HOSTING
CONNECTING(target, attempt n ≤ connectMaxAttempts; watchdog per attempt)
 │   Backends flagged keepBrowsingUntilConnected (iOS Multipeer) MUST NOT
 │   stop browsing here — only after the session is Connected.
 ├─ transport connected → HANDSHAKING
 ├─ target lost mid-connect → retry immediately (n+1)
 ├─ watchdog, n < max → CONNECTING(n+1)          [counter connectRetries]
 └─ watchdog, n = max → BROWSING (fresh restart) [counter connectFailures]
HANDSHAKING                       (send hello; timer = handshakeTimeout)
 ├─ welcome (version ok) → IN_LOBBY_AS_CLIENT
 ├─ reject / version mismatch → drop link → BROWSING [counter handshakeRejects]
 └─ timeout / link dropped → BROWSING                [counter handshakeTimeouts]
IN_LOBBY_AS_CLIENT                (ping loop; roster pushed by host)
 ├─ host bye / disconnect / peerTimeout → REDISCOVERING [counter reconnects]
 └─ stop() → send bye → IDLE
REDISCOVERING                     (timer = hostLossRediscoveryDelay)
 └─ elapses → BROWSING
HOSTING                           (advertise + beacon; KEEP BROWSING)
 ├─ inbound connection → expect hello within handshakeTimeout, else drop
 ├─ valid hello → welcome + roster broadcast + refresh beacon count
 ├─ hello with bad version / lobby full → reject + drop
 ├─ member bye / disconnect / peerTimeout → roster broadcast + refresh beacon
 ├─ rival host beacon seen AND own lobby empty AND rival joinable
 │     AND myInstanceId > rivalInstanceId (ordinal string compare)
 │     → stop advertising → CONNECTING(rival)   [counter splitBrainYields]
 │   (smaller id, or lobby non-empty ⇒ keep hosting; the rival yields)
 └─ stop() → bye to all → IDLE
FAILED(reason)                    (terminal until user restarts)
```

### 3.1 Manual mode (host list)

Same wire protocol, different entry points and fallbacks. Auto and manual
nodes interoperate: an auto node may join a manual host and vice versa.

```
MANUAL HOST
 └─ startHosting() → REQUESTING_PERMISSIONS → HOSTING
    Exactly the HOSTING behavior of §3, except the node MUST NOT browse
    and MUST NOT yield to a rival host — concurrent lobbies are the
    point of manual mode. (No splitBrainYields, no hostElections count.)
SELECTING                         (manual join; browse with NO deadline)
 └─ startJoining() → REQUESTING_PERMISSIONS → SELECTING
 ├─ beacon seen / refreshed / stale → update the visible-host list only;
 │     the node NEVER auto-connects and NEVER falls back to hosting
 ├─ user picks a visible, non-full lobby → CONNECTING(picked)
 └─ stop() → IDLE
```

Manual-join fallbacks: everywhere §3 sends an auto node back to BROWSING
(connect give-up, handshake reject/timeout), a manual-join node returns to
**SELECTING**; host loss goes through REDISCOVERING to SELECTING. The
visible-host list SHOULD show full lobbies (marked, not joinable), expire
entries per `beaconStaleAfter`, and sort stably (hostName, then
hostInstanceId).

Notes:
- **Late-event immunity**: any timer/callback that fires after the state it
  belonged to was left MUST be ignored (epoch/token pattern).
- **Local-disconnect echo**: after a node disconnects a peer on purpose, the
  transport's disconnect notification for that peer MUST NOT be treated as a
  network failure (no extra retry).
- A new transport connection to a peer voids any pending expectations from
  its previous connection.

### 3.2 Capacity

- The host accepts a `hello` only while `members < capacity`; otherwise it
  answers `reject` with reason `"lobby full"` and drops the peer.
- A full host normally **keeps advertising** (with `members == maxMembers`)
  so browsers can list the lobby as full but unjoinable.
- Exception, and the reason capacity is a protocol concern at all: on a
  transport where the host **cannot disconnect one peer** (§6.2), a rejected
  latecomer keeps whatever transport slot it took. A host on such a
  transport MUST stop advertising while full, and resume when a seat frees.
- Where a host cannot cut a peer, eviction (timeout, full, version mismatch)
  is: send `bye`, drop from the roster, broadcast the new roster. The peer
  leaves on its own; the transport link may linger until it does. The host
  MUST NOT treat that lingering link's eventual disconnect as its own doing.

## 4. Wire format

Every message is one **UTF-8 JSON object** with a `"type"` field.

- **Stream transports (TCP):** prefix each message with a 4-byte
  **big-endian unsigned length** of the JSON payload. `[u32 len][payload]`.
- **Message transports (UDP datagrams, Multipeer, Nearby):** send the raw
  JSON bytes; the transport already preserves message boundaries.

Rules:
- Receivers MUST ignore unknown fields and MUST ignore unknown `type`s.
- Malformed data MUST be logged and dropped, never crash the node.
- Frames longer than `maxFrameBytes` mean a corrupt stream ⇒ drop the link.

### 4.1 Beacon (discovery advertisement — not a session message)

```json
{"app":"MATCHMATCHING","v":1,
 "hostInstanceId":"<uuid>","hostName":"alice",
 "tcpPort":47778,"members":2,"maxMembers":8,
 "lobbyKey":""}
```
Sent by the host every `beaconInterval` over UDP broadcast
(255.255.255.255 **and** subnet-directed) + multicast `239.47.77.77`, and
mirrored into the mDNS TXT record / native discovery info. `tcpPort` is 0
for transports where it is meaningless. Receivers ignore beacons whose
`app` or `v` don't match, and their **own** beacons (matching
`hostInstanceId`), not filtering by IP — so several nodes on one machine
can discover each other.

### 4.2 Session messages

| type | direction | fields |
|---|---|---|
| `hello` | client → host | `v`, `instanceId`, `displayName`, `av` (optional, §5) |
| `welcome` | host → client | `v`, `lobbyId`, `roster` |
| `reject` | host → client | `reason` (`"protocol version mismatch"`, `"lobby full"`, …) |
| `roster` | host → all | `roster` (on every membership change) |
| `chat` | any → host → relayed to all others | `from`, `fromName`, `seq` (per-sender), `text`, `sentAtMs` |
| `ping` | either | `nonce`, `t0Ms` (sender clock, ms) |
| `pong` | reply | echoes `nonce`, `t0Ms` verbatim — RTT = now − t0 on sender, no clock sync needed |
| `data` | host ↔ one member | `payload` (object, opaque to the lobby; never relayed) |
| `bye` | leaving node | `instanceId` |

`roster` element: `{"instanceId":"…","displayName":"…","isHost":true}`.
Host entry comes first by convention. Clients ping the host; the host pings
every member. Any received message refreshes the peer's liveness deadline.

## 5. Lobby isolation

`lobbyKey` (string, empty = open lobby) keeps apps and groups on one network
apart: browsers MUST ignore beacons whose `lobbyKey` differs from their own.
Every game sets its own key. mDNS TXT key: `key`.

`av` (int, optional, 0 = not used) is the app's own message version, in the
beacon and in `hello`. A browser SHOULD still list a lobby with another `av`
so it can tell the user to update; the host MUST reject such a `hello` with
`"app version mismatch"`.

`locked` (bool, optional; mDNS TXT `locked=1`) means the game is running. The
host rejects everyone except the members it had when it locked
(`"game in progress"`), so a member who dropped out can find the lobby and
come back. A `hello` with the `instanceId` of a current member replaces that
member's old link.

Bindings: LAN carries `av` and `locked`. Multipeer and Nearby do not carry
them yet, and Nearby does not carry `lobbyKey` either.

## 6. Transport bindings

### 6.1 LAN (shared Wi-Fi)
- Discovery: UDP beacons per §4.1 **and** mDNS `_matchmatching._tcp`
  (TXT: same fields as beacon) in parallel; first source to deliver wins,
  all sources are logged.
- Session: TCP to `hostInstanceId`'s advertised `tcpPort`, `TCP_NODELAY`,
  length-prefixed frames per §4.
- Android: hold a `MulticastLock` while listening. iOS: raw broadcast may
  require the `com.apple.developer.networking.multicast` entitlement — mDNS
  is the primary path there.
- The beacon goes out on four paths every interval: `127.0.0.1` (other nodes
  on this machine), `255.255.255.255`, the /24-directed broadcast, and the
  multicast group. Each datagram carries `"via"` naming its path so the
  receiver can record which one actually delivered.
- **Each path MUST own its socket.** A send that fails (a VPN owning a second
  default route makes limited broadcast and multicast unroutable — macOS
  `EHOSTUNREACH`) leaves that socket unwritable for good in some stacks,
  every later send returning 0 with no error raised. Sharing one socket
  therefore silences the paths that *do* work, and the host emits a single
  beacon for its whole lifetime. Implementations SHOULD also re-open a
  failing path's socket periodically so a path that was merely down recovers.

### 6.2 Apple MultipeerConnectivity (iOS, macOS)
- Service type `mm-direct`. Multipeer publishes it over Bonjour as
  `_mm-direct._tcp` with `discoveryInfo` as TXT, so it MUST differ from the LAN
  type: up to v0.2.0 both were `matchmatching`, and a LAN browser dialled the
  Multipeer port.
- Beacon fields travel in `discoveryInfo` as strings, keys:
  `id` (hostInstanceId), `name`, `v`, `members`, `max`, and when set `key`
  (lobbyKey), `av` (appVersion), `locked` (`1`).
- peerId = `MCPeerID.displayName`, formed as `<displayName>#<instanceId
  first 8 chars>` for uniqueness. Limit 63 **UTF-8 bytes**, over it MCPeerID
  raises an exception; shorten the name, never the id.
- Session: `MCSession(encryptionPreference: .required)`; the
  `didReceiveCertificate` delegate MUST call `certificateHandler(true)`;
  invitations are auto-accepted (`invitationHandler(true, session)`).
- The invite is issued via the live `MCNearbyServiceBrowser`
  (`invitePeer(_:to:withContext:timeout:)`, timeout 10 s) — therefore
  browsing MUST NOT stop until the session state reaches `.connected`
  (`keepBrowsingUntilConnected` capability).
- `discoveryInfo` is immutable per advertiser: refresh = restart advertiser,
  which browsers see as lost+found and which can kill an invitation already
  in flight — refreshes SHOULD be coalesced (`advertiseRefreshDebounce`).
- **`kMCSessionMaximumNumberOfPeers` is 8 including the local peer**, so an
  Apple local-coop lobby is at most a host plus 7 clients. Nine nodes do not
  fit one MCSession — that shape needs the LAN transport (and a router).
- MCSession has no per-peer disconnect; a client leaving = full
  `session.disconnect()`, a host cannot force-kick (eviction is roster-only
  plus a `bye`, per §3.2). Consequently a host MUST stop advertising while
  full, and the advertiser SHOULD decline invitations once the session is at
  the framework ceiling — an accepted-then-rejected peer would occupy a slot
  nobody can free.
- Messages are sent whole with `.reliable`; no framing.

### 6.3 Android Nearby Connections
- Service id `matchmatching`, `Strategy.P2P_STAR`; auto-accept both sides
  (`acceptConnection` in `onConnectionInitiated`).
- The beacon travels compactly as the advertising *endpoint name* (size
  limited to 131 UTF-8 bytes):
  `M2|<v>|<hostInstanceId>|<members>|<maxMembers>|<appVersion>|<flags>|<lobbyKey>|<hostName>`
  (`flags`: `L` = locked, otherwise empty; pipes in values replaced by `/`; the
  host name is cut to fit). Receivers ignore names that do not start with `M2|`.
  The older `MM|` form had no lobbyKey, so games with a key never saw it.
- peerId = Nearby endpointId. Payloads via `Payload.fromBytes`, no framing.
- Refresh member count = stop advertising, then start with the new endpoint name
  (a second start alone fails with `STATUS_ALREADY_ADVERTISING`).
- Runtime permissions by API level: 33+ `BLUETOOTH_SCAN/ADVERTISE/CONNECT`
  + `NEARBY_WIFI_DEVICES`; 31–32 the BLUETOOTH_* trio + `ACCESS_FINE_LOCATION`;
  ≤30 `ACCESS_FINE_LOCATION`. Every step of the flow is logged.

### 6.4 Several transports at once
A node may use the LAN and the direct link together (`CompositeBackend`). On the
wire nothing changes: a host advertises on each transport, and a browser merges
beacons with the same `hostInstanceId` into one lobby. A joiner tries the LAN
first and the next transport on a retry. The lobby takes the strictest limits of
its transports (Multipeer: 8 members, silent when full). Because the host relays,
members on different transports share one lobby.

### 6.5 Binary app messages
A message whose first byte is `0x00` is an opaque app payload (the rest of the
message), with the same rules as `data`: only between the host and one member,
never relayed. Everything else is a JSON object and starts with `{`. Keep one
message under 32 KB.

## 7. Platform permissions & entitlements checklist *(final at M4)*

| Platform | Requirement |
|---|---|
| iOS | `NSLocalNetworkUsageDescription`; `NSBonjourServices` listing `_matchmatching._tcp`, `_mm-direct._tcp` and `_mm-direct._udp`; Bluetooth usage strings for Multipeer |
| iOS (Multipeer) | no entitlement needed for AWDL/BT; the local-network prompt still fires on first advertise/browse and has no query API |
| macOS | `com.apple.security.network.client` **and** `.server` in Debug **and Release** entitlements; macOS 15+ shows a local-network prompt |
| Android | `INTERNET`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE` (+ runtime `MulticastLock`); Nearby: `BLUETOOTH_SCAN/ADVERTISE/CONNECT` (API 31+, `neverForLocation`), `NEARBY_WIFI_DEVICES` (33+), `ACCESS_FINE_LOCATION` (≤32) |
| Windows | first bind triggers the Defender firewall prompt — must be accepted |
| Linux | none (mDNS needs a running avahi-daemon) |

## 8. Test vectors

Regenerate with `dart run tool/print_test_vectors.dart`.

Beacon datagram (UDP payload, raw JSON bytes):
```json
{"app":"MATCHMATCHING","v":1,"hostInstanceId":"aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee","hostName":"alice","tcpPort":47778,"members":2,"maxMembers":8}
```
(The LAN sender adds a transport-diagnostic `"via":"broadcast|directed|multicast"`
field — receivers may use it to attribute the delivery path and must
otherwise ignore it, per the unknown-field rule.)

`hello` as sent over TCP — JSON payload:
```json
{"type":"hello","v":1,"instanceId":"bbbbbbbb-cccc-4ddd-8eee-ffffffffffff","displayName":"bob"}
```

`ping` framed for TCP (4-byte BE length `0x0000002e` = 46, then payload):
```
00 00 00 2e 7b 22 74 79 70 65 22 3a 22 70 69 6e 67 22 2c 22 6e 6f 6e
63 65 22 3a 31 2c 22 74 30 4d 73 22 3a 31 37 30 30 30 30 30 30 30 30
30 30 30 7d
```
payload = `{"type":"ping","nonce":1,"t0Ms":1700000000000}`

Two-node happy-path transcript (A starts first and hosts, B joins):
```
A: BROWSING (4s + jitter) → nothing → HOSTING, beacons every 500 ms
B: BROWSING → beacon of A → grace 250 ms → CONNECTING → TCP SYN :47778
B→A hello        {"type":"hello","v":1,"instanceId":"<B>","displayName":"bob"}
A→B welcome      {"type":"welcome","v":1,"lobbyId":"<A>","roster":[A,B]}
A: beacon now members:2
B→A ping / A→B pong (every 2 s, both directions host↔member)
B→A bye → A: roster broadcast, beacon members:1
```

Nearby endpoint name for the beacon above:
```
MM|1|aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee|2|8|alice
```
