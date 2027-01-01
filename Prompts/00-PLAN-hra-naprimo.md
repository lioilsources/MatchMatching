# Hra napřímo bez wifi ve všech hrách pro víc telefonů

Zadání (Olin, 1. 1. 2027): knihovna umí spojit iPhony mezi sebou a Androidy mezi sebou, stránka
olin.now/spolu to ale neprodává. Přidat tuto možnost do všech kooperativních her přes MatchMatching.
Doplnění: Kirian bude mít co-op jen ve verzi 3, verze 2 zůstává, jak je.

Stav ověřen v kódu hlavních větví 1. 1. 2027. Na telefonech v tomto plánu zatím nic ověřeno není.

## 1. Co hráči slibujeme

**„Hrajte spolu i tam, kde není wifi ani signál.“** Vlak, chata, letadlo, tábor.

| Kdo hraje | Bez wifi | Na společné wifi nebo hotspotu |
|---|---|---|
| iPhone/iPad + iPhone/iPad | ano (Multipeer) | ano |
| Android + Android | ano (Google Nearby) | ano |
| iPhone + Android | **ne**, Multipeer a Nearby se nedomluví | ano |

Smíšená parta má jednu cestu: jeden zapne hotspot a ostatní se k němu připojí. Hra i web to řeknou
předem. Nikde nesmí být napsáno jen „funguje bez wifi“ bez téhle věty.

## 2. Kde jsme

### Knihovna: pro hry zatím umí jen wifi

Testovací appka umí všechno, balíček `match_matching_lobby` v0.1.0 ale hrám dá jen LAN:

1. **Nativní kód není v balíčku.** `MultipeerBackend.swift` a `NearbyBackend.kt` leží v testovací appce
   (`ios/Runner`, `android/app`). Hra s git závislostí je nedostane.
2. **Nearby hry s klíčem nenajde.** Jméno endpointu (`encodeEndpointName`) nenese `lobbyKey`, `appVersion`
   ani `locked`. Orchestrátor zahodí každé lobby s jiným klíčem, takže hra s `lobbyKey` na Androidu
   nikdy žádné neuvidí.
3. **Jeden orchestrátor = jeden transport.** Hra neumí hledat zároveň na wifi i napřímo.
4. **`sendAppData` posílá jen JSON.** Kirian (snímek světa ~60× za sekundu) a Rajón (binární vstupy)
   potřebují bajty.
5. **Chybí zkouška na zařízeních.** Tabulky v `docs/TEST-MATRIX.md` jsou prázdné.

### Hry

| Hra | Dnes mezi telefony | Napřímo iOS | Napřímo Android | Co udělat |
|---|---|---|---|---|
| Doodlebugs (Unity) | LAN + vlastní nativní kód | hotovo | jen se zapnutými mobilními daty | opravit volbu cesty, neportovat |
| Kirian **v3** | Bonjour + vlastní `multipeer_coop` | v kódu | chybí | přidat Nearby |
| Kirian v2 (2.10.x v App Store) | co-op vypnutý (`kCoopEnabled = false`) | – | – | **nesahat** |
| Kittens | knihovna, jen LAN | chybí | chybí | nová verze knihovny |
| Mutants | nic, plán `05-PLAN_SIT.md` | chybí | chybí | stavět rovnou na knihovně |
| Archion | LAN, ruční opsání IP adresy | chybí | chybí | `LobbyGameTransport` |
| Rajón | LAN přes kód místnosti, internet | chybí | chybí | roura pod lockstep |

Doodlebugs má podle `ConnectionManager.DetermineMode()` dvě omezení:

- Android volí Nearby, jen když je připojený přes mobilní data. V režimu letadlo nebo bez signálu zvolí LAN
  a druhý telefon nenajde.
- iPhone volí vždy Multipeer, nikdy LAN. iPhone s Androidem ani s počítačem se proto nespojí
  **ani na stejné wifi**, hotspot tedy nepomůže.

Mimo rozsah: Naproti a Bestiarena (jedno zařízení), Metropole (svět na serveru), DoggioWars (síť řídí
Luanti), PartyCockpit (hosté v prohlížeči). CONTACT (repo Ring) je vhodný kandidát, až poběží aspoň
jeho online verze.

## 3. Fáze

### F0: web říká pravdu a prodává, co už je (repo ol1n.now) – hotovo 1. 1. 2027

Nečeká na knihovnu. `pages/spolu.html` a `spolu.en.html`:

- Nahoru pruh **„Bez wifi. Bez internetu. Bez účtu.“** s dvojicemi iPhone + iPhone a Android + Android
  a větou o hotspotu pro smíšenou partu.
- „Napřímo bez wifi“ jako první karta i první sloupec tabulky. Ve sloupci rozlišit `iPhone`, `Android`,
  `oba`, místo jednoho ✓.
- Opravit nepřesnosti:
  - Kirian: „co-op od verze 3“. V obchodě je 2.10.8, kde je co-op vypnutý.
  - „Zařízení se najdou samy“ neplatí pro Archion (opisuje se IP adresa) ani Rajón (zadává se kód).
- Doodlebugs: napřímo je hlavní argument, patří na první řádek i do `apps/doodlebugs/meta.md`. Do opravy
  v F3 napsat, že iPhone hraje jen s iPhonem nebo iPadem a Android napřímo potřebuje zapnutá mobilní data.
- Hra dostane značku „Napřímo“, až když je ve verzi, kterou si hráč může stáhnout. Do té doby je
  v sekci „Připravuji“.

Hotovo, když stránka sedí s tabulkou v kapitole 2 a build webu projde.

### F1: knihovna v0.2.0 – hotovo 1. 1. 2027, mimo rozpoznání vypnutého Bluetooth

- **Nový plugin `packages/match_matching_p2p`** (iOS, macOS, Android) s přesunutým Swiftem a Kotlinem.
  Oddělený od `match_matching_lobby`, aby hra jen s LAN nedostala Google Play Services a oprávnění
  Bluetooth. Testovací appka ho používá jako každá jiná hra.
- **Nearby beacon v2:** přidat klíč, verzi appky a zámek. Nejdřív `docs/PROTOCOL.md` §6.3. Pozor na limit
  délky jména endpointu; dlouhé jméno hostitele zkrátit podle bajtů, ne znaků. Test: hra A nevidí lobby hry B.
- **`CompositeBackend`:** LAN a napřímo zároveň.
  - Lobby nalezené dvěma cestami se ukáže jednou (podle `hostInstanceId`), přednost má LAN.
  - Odmítnuté oprávnění jedné cesty nevypne druhou.
  - Kapacita je nejmenší ze zapnutých cest (Multipeer 8 včetně hostitele).
  - Hledání se po startu hry zastaví, protože Nearby jinak ruší wifi.
- **Binární zprávy** vedle JSON, spolehlivé a v pořadí. Nespolehlivý kanál až podle měření v F2.
- **Důvody pro hráče:** knihovna vrací kód (zapni Bluetooth, povol místní síť, starší verze hry, smíšená
  parta bez wifi), texty si překládá hra.
- CI: analyze a testy obou balíčků.

Hotovo, když testy projdou, tag `v0.2.0` je venku a Kittens se s ním sestaví pro iOS i Android.

### F2: zkouška na telefonech (rozhoduje o dalším)

K dispozici je **1× iPhone a 1× Android** (Olin, 1. 1. 2027):

- iPhone + Mac ověří Multipeer, protože ho umí i macOS. Dva iPhony spolu jsou stejná cesta.
- Android + Android s jedním telefonem ověřit nejde. Potřeba je druhý Android od testera.
- iPhone + Android ověří společnou wifi a hotspot.

Na obou stranách wifi zapnutá, ale nepřipojená. Podle `docs/RUNBOOK.md`:

- S1, S3, S4, S7, S9, S11 pro každou dvojici; výsledky a trace do `docs/`.
- Navíc režim letadlo se zapnutým Bluetooth a wifi, hostitel na pozadí, 10 minut hry v kuse.
- Změřit odezvu a propustnost: 200 B 30× za sekundu (Rajón) a skutečný snímek Kirianu 30× a 60× za sekundu.

Laťka: nalezení do 5 s, návrat po výpadku do 15 s, 10 minut bez rozpojení. Cesta, která neprojde,
se do her nedostane a web ji neslíbí.

### F3: hry, od nejlevnější

1. **Kittens** (už na knihovně): vyměnit `LanBackend` za `CompositeBackend`, doplnit oprávnění a texty.
   První ostrá zkouška knihovny.
2. **Mutants:** v `05-PLAN_SIT.md` nahradit vlastní LAN (S2), Multipeer (S4) i Nearby (S6) knihovnou.
   S1 (rozdělení hostitele) a S3 (spolehlivost) zůstávají.
3. **Archion:** `LobbyGameTransport` za stávající `GameTransport`. Zmizí i opisování IP adresy;
   ruční adresa zůstane jako záloha.
4. **Kirian v3:** iOS cestu (`multipeer_coop`) nechat. Android přes `match_matching_p2p` jako další kanál
   v `lib/net/channel.dart` a další zdroj v `CoopDiscovery`. Podle F2 případně snížit 60 snímků
   za sekundu a dopočítávat pohyb. Jen hlavní větev (v3), do větví 2.x nic. Nahrazuje fáze 2–3
   Kirianova plánu 22, který popisuje stav před Multipeerem.
5. **Rajón:** relay v appce (`lan_relay.dart`) dnes čeká WebSocket. Oddělit ho od socketu a pustit přes něj
   i rouru z knihovny. Kód místnosti zůstane pro wifi a internet, napřímo se vybírá ze seznamu.
   Nejvíc práce, proto poslední.
6. **Doodlebugs** (nezávisí na knihovně, může jít hned po F0): Android zapne Nearby vždy, když není na
   wifi, tedy i bez signálu a v režimu letadlo. iPhone s Androidem a počítačem na stejné wifi je větší
   krok: iOS potřebuje hledání přes Bonjour místo UDP broadcastu. Samostatný PR.

Každá hra jde vlastním PR a vlastní verzí. Ve všech stejně:

- Jedno tlačítko **„Hrát spolu“** a jeden seznam her v okolí, bez volby technologie. U hry je štítek
  „napřímo“ nebo „wifi“.
- Hra pro jednoho nezapíná rádia a o nic nežádá. Oprávnění až po ťuknutí na „Hrát spolu“, s větou proč.
- Prázdný seznam po 10 s ukáže nápovědu: Bluetooth, povolení místní sítě, hotspot pro iPhone + Android.
- Displej během hry nezhasíná. Po výpadku je vidět odpočet návratu, ne zamrzlá hra.

### F4: oprávnění a obchody

- iOS: `NSLocalNetworkUsageDescription`, `NSBluetoothAlwaysUsageDescription`, `NSBonjourServices`
  s `_matchmatching._tcp`, `_mm-direct._tcp` a `_mm-direct._udp` (Kittens má jen první). macOS: síť a Bluetooth v entitlements.
- Android: `BLUETOOTH_SCAN/ADVERTISE/CONNECT`, `NEARBY_WIFI_DEVICES` (13+) a poloha jen do Androidu 12.
  Poloha u dětské hry (Mutants) odrazuje: na Androidu 12 a starším nabídnout napřímo až na vyžádání.
- `docs/privacy.html` a Data safety každé hry: spojení jen mezi telefony, nic neodchází na server.
  Poznámka pro App Review, proč hra chce Bluetooth a jak co-op vyzkoušet na dvou zařízeních.
- Popis v obchodě: věta o hře bez wifi v prvním odstavci. Screenshot „Hrajte spolu i bez wifi“ dělá
  MacBook podle handoffu v `Prompts/` dané hry.

### F5: propagace

Po vydání každé hry ve stejný den: značka „Napřímo“ na /spolu, řádek na stránce hry, návrh příspěvku do
promo bota (schvaluje Olin). Nejsilnější záběr je video: dva telefony v režimu letadlo, hra běží.

## 4. Pořadí a závislosti

```
F0 web ───────────────► hned
F1 knihovna ─► F2 telefony ─► Kittens ─► Mutants ─► Archion ─► Kirian v3 ─► Rajón
Doodlebugs: oprava Androidu hned, zkouška ve stejném sezení jako F2
```

F4 a F5 patří ke každé hře zvlášť. Odeslání do obchodů vždy až na Olinovo „vydej do obchodu“.

## 5. Rizika

| Riziko | Co s ním |
|---|---|
| Nearby nebo Multipeer na skutečných telefonech zlobí | F2 je před hrami; hra má vždy i LAN |
| Android bez služeb Google (Huawei) | napřímo se nenabídne, zůstane LAN |
| Kirian: 60 plných snímků za sekundu je na Bluetooth moc | měření v F2, pak méně snímků a dopočet |
| iOS uspí hru na pozadí a spojení spadne | návrat do hry s odpočtem, varování hostiteli |
| Web slíbí, co v obchodě ještě není | značka až s vydanou verzí |

## 6. Rozhodnutí pro Olina

1. Telefony na F2: jeden iPhone a jeden Android (Olin, 1. 1. 2027).
2. Mutants: Android napřímo **ano** (Olin, 1. 1. 2027).
