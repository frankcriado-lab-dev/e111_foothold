# Red Fog of War (RedPicture)

The RED Director decides on detected and remembered information instead of ground truth.
Design: `odd/design/red-fog-of-war.md` (slices in §10). Branch: `feature/red-fog-of-war`.

## Specs

- **S1** Realism goal (user, verbatim): "La ide u objetivo es aplicar mayor realismo a la misión en tiempo real. [...] No es necesario microgestionar cada acción de la IA simplemente asegurarse de que las parametrización o configuración es acorde en funcióna la situación del escenario en ese momento." Priority chosen: fog of war.
- **S2** Switches (user, verbatim): "Cada feature o cada cambio ha de poder activarse o quedar todo igual para que cuando se pase a producción el usuario tenga posibilidad de dejarla originalmente por defecto o utilizar cada actualización que vayamos implementando." Every switch defaults to `false`; with all switches off, behavior is identical to the original mission.
- **S3** Testing outside DCS (user, verbatim): "Mira si hay forma de probar los LUA fuera de DCS." then "1. instalalo 2. haz lo que creas mejor, ten en cuenta que es windows." Interpreter: LuaJIT 2.1 (Lua 5.1 dialect, as DCS), installed with winget `DEVCOM.LuaJIT`.
- **S4** Placement and values (user, verbatim): "dentro del zoneCommanderv2.lua. De momento dejemos esos valores como aceptables." Code lives in `Common Scripts/zoneCommanderv2.lua`; design §5 defaults are accepted.
- **S5** (T3, `detectedPlayers`, from design §3.5-§3.6 and §4; user: "arranca T3"). When `RedFogOfWar.enabled` and `RedFogOfWar.detectedPlayers` are both `true`, and only for the RED Director in PvE (`Director:_redPictureActive()`), every RED use of the exact player snapshot (choke point C1 `getPlayerSnapshot` as read by `_playerFrontlineActivityScores`, the RedReactive pressure builder, and C5 `getClosestCapZonesToPlayers` as used by `_capAttackTargetRelevant`) reads the RED picture instead: only BLUE player aircraft whose track confidence is `>= playerKnownThreshold` (new tuning key, default `0.3`, added to `RedPicture.DEFAULTS` and both shipped configs), at their last known position, with the same return shape the consumer expects. Rows whose DCS object no longer exists are skipped. Unseen players exert no pressure. With either switch off, PvP on, or for BLUE, every call site returns exactly what it returns today (same function, same table).

## Tasks

| ID | Specs | Content | Route | Commit |
|---|---|---|---|---|
| T0 | — | git baseline (`git init`, user-chosen) | inline | upstream f5488a9 (main = leka1986/Lekas-Foothold 2.6.7) |
| T1 | S2-S4 | Slice 1: `RedFogOfWar` config, `RedPicture` pure core, persistence block, LuaJIT tests | inline | 28a5b6d (native assess: medium, review not due) |
| T2 | S1-S2 | Slice 2: sensor ingest, consolidate hook, F10 debug markers (`debugMarkers`) | inline | 2971b0a (native assess: medium, review not due) |
| T3 | S1-S2 | Slice 3: C1/C5 + RedReactive swaps (`detectedPlayers`) | | |
| T4 | S1-S2 | Slice 4a: C2/C3 swaps (`detectedSams`) | | |
| T5 | S1-S2 | Slice 4b: C4 swap + direct `.built`/`.upgrades` reads (`detectedStrength`) | | |
| T6 | S1-S2 | Slice 5: position blur (`blurAienShooter`, `blurKillEvidence`) | | |
| T7 | S1-S2 | Slice 6 (phase B): external export/import | | |

## Log

- **L1** (2026-11-29, original request) "La ide u objetivo es aplicar mayor realismo a la misión en tiempo real. Eso se podría conseguir si se analizara la imagen del tablero o escenario en tiempo real (no se si es una comunicación API con DCS) y toda la parametrización personalizada pudiese fructuar en función a esa imagen. No es necesario microgestionar cada acción de la IA simplemente asegurarse de que las parametrización o configuración es acorde en funcióna la situación del escenario en ese momento."
- **L2** User chose fog of war as the realism priority; in-mission Lua first, external brain later.
- **L3** User: "1. Cada feature o cada cambio ha de poder activarse o quedar todo igual [...] 2. Mira si hay forma de probar los LUA fuera de DCS."
- **L4** User: "1. instalalo 2. haz lo que creas mejor, ten en cuenta que es windows. 3. dentro del zoneCommanderv2.lua. De momento dejemos esos valores como aceptables."
- **L5** The folder was not a git repo; the user chose `git init` + baseline commit + feature branch. LuaJIT 2.1 installed (`%LOCALAPPDATA%\Programs\LuaJIT\bin\luajit.exe`). Bash/WSL is unavailable here: use PowerShell.
- **L7** T1 evidence: RED 16/16 failing before code; GREEN `luajit tests/red_picture_test.lua` 16 passed, 0 failed; `loadfile` compiles zoneCommanderv2.lua and both configs. Core block between `-- RED_PICTURE_CORE_BEGIN/END`; config between `-- RED_FOG_OF_WAR_CONFIG_BEGIN/END`; Director gate `Director:_redPictureActive()`; save key `redPicture` written only when active and a picture exists. Not verifiable outside DCS: the Director export/restore wiring (needs an in-game save/reload with `enabled = true`).
- **L8** T2 evidence: RED 3 new helper tests failing; GREEN 24 passed, 0 failed (core helpers + Director wiring against DCS stubs, block `-- RED_PICTURE_DIRECTOR_BEGIN/END`), file compiles. S2 pinned: with `enabled=false`, master on without a consuming switch, PvP, or BLUE Director, no scheduler starts and no picture exists. Sensors = RED group controllers; contacts kept only if alive and BLUE; SAM = `SAM SR`/`SAM TR` attribute. Debug markers use `markToAll` (visible to all, debug only), capped at 200, redrawn each Director tick. Not verifiable outside DCS: real detection results, CPU cost, marker rendering.
- **L11** T3 decisions (parent, derived from S5): C1-A: swap `_playerFrontlineActivityScores` only when `self.side == RED` and not own guidance; the 3 PvE BLUE sites that read the RED director's frontline scores (~77614, ~79942, ~80000) use ground truth when the gate is active, so BLUE stays unchanged. C5-A: `getClosestCapZonesToPlayers` reads no player positions (only `getBluePlayersCount()` for the CAP limit), so C5 is left unchanged and documented as a known gap (RED still knows how many BLUE players are online).
- **L6** Slice 1 decision: `RedFogOfWar` is NOT added to `FootholdConfigTrackedTableNames`, so older external configs do not get an "outdated" warning; the internal default (all false) applies. Saved times are stored as ages, because mission time restarts on reload.
- **L9** User asked to push main and the changes to GitHub. Fork+private is impossible, so the user chose a private repo with the author's history. Upstream `https://github.com/leka1986/Lekas-Foothold` HEAD f5488a9 matched the local snapshot (only `packages.lock.json` differed: a local build artifact, the upstream version was kept). Branches rebuilt: `main` = upstream/main; `feature/red-fog-of-war` = f609a7d (design doc), 28a5b6d (T1), 2971b0a (T2), 669fff9 (build-test-miz.ps1). Pushed to `origin` = `git@github.com:frankcriado/e111_foothold.git`; push to `upstream` disabled. Old local branches `local-baseline`/`local-feature` kept as a backup.
- **L10** In-game check (user, Syria `Foothold_SY_extended` _RFW_TEST, hosted as a local multiplayer server, BLUE F-16C): step 1 cockpit OK; step 2 "RED picture" markers visible before takeoff OK; step 3 own F-16C shown as `(player)` and moving with refreshes OK; step 4 (forget after ~10 min) not tested in game (covered by offline decay tests); step 6 dcs.log: user found `zoneCommander` lines, error lines not yet confirmed. Single-player launch only gives spectator/F10 (Foothold needs multiplayer).
