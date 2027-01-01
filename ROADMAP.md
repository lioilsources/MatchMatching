# ROADMAP — MatchMatching

Flutter hřiště a balíček `match_matching_lobby` pro P2P lobby (Multipeer, Nearby, LAN) s logem na obrazovce.

Rozdíl mezi plánem a skutečným stavem k **1. 1. 2027**, ověřeno proti hlavní větvi repa. Co z repa ověřit nejde, je označené „neověřeno“.

## Stav

- Stav: aktivní (založeno 2026-07, lobby jako balíček 2026-12-30)
- Poslední commit 2026-12-30
- Sdílené balíčky: žádné; chybí Ol1n Pass, telemetrie, žádost o hodnocení
- v0.2.0: plugin `match_matching_p2p` s nativním kódem, LAN a napřímo zároveň, binární zprávy, opravený Nearby beacon, CI.
- v0.2.1: Multipeer má vlastní typ služby `mm-direct`; dřív si ho LAN spletla s hostitelem v síti a první pokus o spojení padal. iPhone 12 mini a Mac se bez sítě a bez kabelu spojily napoprvé (1. 1. 2027). Zbývá zkouška dvou Androidů, iPhonu s Androidem a scénáře S1–S9.
- v0.2.2: časování hry i pro LAN v `lanAndDirect`, hledání už neodchází do mobilní sítě.
- v0.2.3: hře stačí závislost na `match_matching_p2p`, lobby je v něm.

## Zbývá

- [ ] Hra napřímo bez wifi ve všech hrách: knihovna hotová (v0.2.3), iPhone napřímo ověřen, zbývá zkouška Androidu; pak Kittens, Mutants, Archion, Kirian v3, Rajón (`Prompts/00-PLAN-hra-naprimo.md`)
- [ ] Zkouška na zařízeních: fáze 1 Multipeer (2–3 iOS) a fáze 2 LAN, scénáře S1–S15 nejsou zapsané ve `docs/TEST-MATRIX.md` (tabulka dvojic je prázdná) (`docs/RUNBOOK.md`)
- [ ] Exportovat trace z obou konců každé dvojice a udělat z nich regresní fixtury (`docs/RUNBOOK.md`)
- [ ] Nativní roury Multipeer/Nearby, oprávnění a rádio ověřit na fyzických zařízeních (README „Test“)
- [ ] Android MulticastLock pro LAN (v matici označeno M3) (`docs/TEST-MATRIX.md`) (neověřeno)
- [ ] Nasadit balíček ve hrách doodlebugs a Kiran přes git závislost (tag `v0.1.0`) (README) (neověřeno)

## Údržba

Po milníku odškrtni hotové, doplň nové a oprav datum. Podrobnosti patří do plánů, tady je jen výtah.
