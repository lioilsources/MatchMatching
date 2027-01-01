# MatchMatching

## Účel
Hřiště pro P2P lobby (host/klient) s podrobným logem přímo na obrazovce, určené k ladění na fyzických zařízeních.
Vlastní logika žije v balíčku `packages/match_matching_lobby`, spojení bez wifi v pluginu `packages/match_matching_p2p`, kořenová appka je jen testovací stolice.
Cílové tvary: doodlebugs (jeden host + až 7 klientů) a Kiran (víc hostů vedle sebe, joiner vybírá ze seznamu).

## Build a test
```
flutter analyze --no-fatal-infos && flutter test                                  # kořenová appka
(cd packages/match_matching_lobby && flutter test)               # stavový automat, protokol, sockety, fuzz
(cd packages/match_matching_p2p && flutter test)                 # kódování beaconu pro Multipeer a Nearby
dart run tool/multi_node_test.dart --quick                       # reálné OS procesy (~70 s); --only <scénář>
dart run tool/lan_node.dart --name x --mode auto|host|join       # jeden headless LAN uzel
```
CI (`.github/workflows/ci.yml`) pouští analyze a testy; multi-node jen místně. Scénáře multi-node sdílejí UDP port, falešný pád prověř samostatným `--only`.
Fyzická zařízení: `docs/RUNBOOK.md` (postup) a `docs/TEST-MATRIX.md` (scénáře S1–S15, tabulka dvojic).

## Mapa
- `packages/match_matching_lobby/lib/src/orchestrator/` — `LobbyOrchestrator`, jeden transportně nezávislý stavový automat (volba hostitele, split-brain, retry, reconnect, handshake, roster, RTT)
- `packages/match_matching_lobby/lib/src/backend/` — transporty: `lan/` (UDP + mDNS paralelně), `composite_backend.dart` (víc transportů naráz), `loopback_backend.dart`, `fake_backend.dart`
- `packages/match_matching_lobby/lib/src/protocol/` — beacon, framing, zprávy; jazykově nezávislý kontrakt v `docs/PROTOCOL.md`
- `packages/match_matching_p2p/` — `darwin/match_matching_p2p/Sources/match_matching_p2p/MultipeerBackend.swift` (iOS, macOS), `android/.../NearbyBackend.kt`: nativní roury, každý callback se loguje pod `NATIVE`
- `lib/src/ui/` — obrazovky stolice (log, čítače, lobby); `tool/` — headless uzel a multi-node suite

## Invarianty
- Logika jen v orchestrátoru; nativní vrstvy jsou „hloupé roury“ a nic nevyhodnocují.
- Multipeer, Nearby a LAN se navzájem nevidí, hostitel proto inzeruje na všech naráz (`CompositeBackend`); Multipeer neběží na iOS simulátoru (testuje se na zařízeních).
- Kapacita lobby `maxMembers` zahrnuje hosta (výchozí 8); transport ji může snížit.
- Auto i manuální režim jsou na drátě kompatibilní.
- Změna protokolu = nejdřív `docs/PROTOCOL.md`, jiné appky ho implementují samostatně.

## Kam dál
- Použití v herní appce (git závislost, `LobbyOrchestrator(lobbyKey: …)`): `README.md`
- Protokol: `docs/PROTOCOL.md`; testy na hardwaru: `docs/RUNBOOK.md`, `docs/TEST-MATRIX.md`
- Plán nasazení do her (hra napřímo bez wifi): `Prompts/00-PLAN-hra-naprimo.md`
