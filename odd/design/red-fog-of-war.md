# Red Fog of War (RedPicture) — Design

Status: **slices 1-2 implemented** (config, pure core, persistence, sensor ingest, consolidate,
debug markers, tests); slices 3-6 pending. Current hook lines: consolidate right after
`_consumeAirCombatIntelligence(now)` in the RED `Director:update`; ingest starts at the end of
`Director:init`. Sensors are RED group controllers (`coalition.getGroups`), polled round-robin.
Scope: RED Director in PvE. Tracking: `odd/tasks/red-fog-of-war.md`.
Tests: `luajit tests/red_picture_test.lua` from the repository root (LuaJIT 2.1 = Lua 5.1 dialect).
All line references are to `Common Scripts/zoneCommanderv2.lua` (ZC) unless noted, at the
6.5.6 snapshot analysed on this branch. Items marked *(unverified)* still need a read.

---

## 1. Goal and non-goals

**Goal.** The red Director decides on what red sensors have detected and still remember,
not on ground truth. It never micromanages units: it changes the information the existing
decision logic consumes.

**Non-goals.**
- No change to how the Director scores, builds or authorizes operations.
- No change to BLUE, PvP, the player mission board (`selectMissionTarget`), or AIEN tactics.
- No image analysis. DCS exposes the battlefield as data; we use that data.
- No external process in this phase (see §9 for the prepared interface).

**Invariant (requirement R1).** Every feature and every change ships behind its own
independent switch, and every switch defaults to off. With all switches off (the default),
behavior is identical to the original mission. A server owner can enable each update
individually, or none at all. This applies to every future slice, not only fog of war.

---

## 2. Current state (verified evidence)

Red decision inputs fall into three classes:
- **a.** Knowledge a real commander has: zone ownership, connections, income, own forces, history.
- **b.** Exact enemy zone contents: strength, SAM radars, SAM positions and ranges.
- **c.** Exact player positions.

Class **a** is most of the scoring weight and stays as is. Classes **b** and **c** flow
through a few choke points:

| # | Choke point | Line | Class | Callers | Used for |
|---|---|---|---|---|---|
| C1 | `getPlayerSnapshot` via `_playerFrontlineActivityScores` | 61226 / 76589 (read 76785) | c | ~41 | target score player term, CAP escort need (`_redPackageNeedsCap` 91236), region `playerPressure` (77061), RedReactive pressure (31694) |
| C2 | `_hasSeadTargets` / `_hasLongRangeSeadTargets` → `HasRedDirectorSeadTargets` | 75330 / 75340 → 37459-37505 | b | 25 + 4 | target score, doctrine (88344), runway-strike SEAD gate (89188), route groups (87244, 87286), long-range threat near target (89291) |
| C3 | `GetSeadThreatCatalog(BLUE, redDirectorOnly=true)` | 37486 | b | 2 in the Director (80227, 87414) | SAM exposure penalty, route exposure |
| C4 | `_operationTargetReadiness` (reads `_combatStrengthSnapshot`, built at 53433) | 89011 | b | 17 | target score, strike facts (87920), feint readiness (91002) |
| C5 | `getClosestCapZonesToPlayers` | Director site 86609 | c | 1 relevant | `_capAttackTargetRelevant` (86583) in `_authorizePhase` |

Direct reads that bypass these choke points: `.built` at 81701, 83894 and 85508,
`.upgrades` at 83893, and `_combatStrengthSnapshot` at 84890. Only 85508 has been read in
context; the others are *(unverified)*.

Other perfect-information inputs outside the Director:
- blue air awareness through `CapRef` (76840-76866) and `getActiveBlueAirCombatByTargetzone` (62534);
- exact kill-evidence positions (43184);
- the exact AIEN shooter position (`AIEN.lua:15385`).

Existing sensor code that is not used for decisions:
- AIEN `getDetectedTargets` (`AIEN.lua:9513`);
- EWRS detection (`EWRS.lua:1335, 1406`);
- MOOSE `DETECTION_*` / `INTEL`.

---

## 3. Architecture

```
            DCS sensors (EWR, AWACS, SAM search radars, ground units, recon)
                               │  Controller:getDetectedTargets (round-robin, budgeted)
                               ▼
  ┌──────────────────────── RedPicture ────────────────────────┐
  │ contacts:    air/ground tracks, last known pos, time, conf │
  │ zoneIntel:   per enemy zone: strength, radars, last seen   │
  │ query API:   playerSnapshot(), hasSeadTargets(zone), ...   │
  │ persistence: export()/import() inside the Director save    │
  └────────────────────────────────────────────────────────────┘
                               │  replaces C1-C5 for RED when level ~= "off"
                               ▼
        Director scoring / operations / authorization (unchanged)
```

### 3.1 Tick and placement
- **Ingest** (sensor polling) runs on its own scheduler. Each step polls a bounded number
  of sensors (`sensorsPerStep`, default 8), one step every `stepSec` (default 1 s).
  The full sensor list is cycled round-robin, so the CPU cost per frame is bounded
  regardless of how many sensors exist.
- **Consolidate** (decay, zone intel roll-up) runs in `Director:update` (96972), between
  `_consumeAirCombatIntelligence` (97012) and `_observeRegions` (97017), at the Director tick
  (30 s by default).

### 3.2 Sensors
Red units considered sensors:
- EWR and AWACS: radar, long range.
- SAM search and track radars: radar.
- Ground units in red zones: visual and optical, short range.
- Red aircraft in flight: radar and visual, which gives CAP and recon value.
- *(later)* AIEN ISR/drone contacts.

Detection uses `Controller:getDetectedTargets` with the detection types relevant to each
sensor. Only enemy (BLUE) objects are kept.

### 3.3 Contact memory
For each detected object, keep a track:
`{ id, category (air|ground|sam), typeName, pos, vel?, firstSeen, lastSeen, isPlayer, sourceKind }`.
- **Confidence** is `conf = 0.5 ^ (age / halfLife)`, with a separate `halfLife` per category
  (air 120 s, ground 900 s, SAM 3600 s).
- A track is dropped when `conf < dropBelow` (0.05).
- Air track positions are reported as last known, never extrapolated beyond
  `maxExtrapolateSec` (0 by default, meaning no extrapolation).

### 3.4 Zone intelligence
For each blue zone, the latest observation, rolled up from tracks inside the zone radius:
`{ lastSeen, observedStrength (0..1), radars = { {type, pos, range, lastSeen} }, everSeen }`.

### 3.5 Unknown rules
This is the core design decision: what "I don't know" means at each choke point. Without
these rules, unseen zones would read as weak and undefended, which makes them **more**
attractive, and the AI would attack blind into defenses. A real commander assumes risk
instead.

| Choke point | Detected / remembered | Never seen or fully decayed |
|---|---|---|
| C1 player snapshot | detected air tracks marked as players, at their last known position, weighted by `conf` | absent (no pressure) — acceptable: unseen players exert no *known* pressure |
| C2 has SEAD targets | true if a remembered radar with `conf >= samKnownThreshold` (0.3) exists in the zone | **prior**: true with probability `samPrior` by zone kind (airbase 0.6, other 0.3), decided once per zone per assumption window, so the answer does not flicker |
| C3 SEAD threat catalog | remembered radars, range from the type table, scaled by `conf` | for never-seen blue zones, a *virtual* threat of `samPriorRange` at the zone center, weighted by `samPrior` |
| C4 target readiness | `conf * observed + (1 - conf) * prior` | `prior` = mean observed readiness of seen blue zones, or 0.6 if none |
| C5 CAP zones near players | uses C1's detected snapshot | as C1 |
| Direct `.built` / `.upgrades` reads | decided per site in T5 (§4, C4 row) | — |

All priors are config values (§5), so balance can be tuned without code changes.

### 3.6 Feature switches (R1)

Each behavior change has its own switch, and each defaults to `false`:

| Switch | Effect when `true` | Choke points |
|---|---|---|
| `detectedPlayers` | red pressure, CAP escort need and CAP relevance use detected players only | C1, C5, RedReactive |
| `detectedSams` | SAM presence and threat use detection + memory + priors | C2, C3 |
| `detectedStrength` | target readiness uses detection + memory + prior | C4 (+ direct reads) |
| `blurAienShooter` | AIEN shooter position is approximate | `AIEN.lua:15385` |
| `blurKillEvidence` | blue-victim kill positions are approximate | 43184 |
| `debugMarkers` | F10 markers of the red picture (no behavior change) | — |
| `externalExport` / `externalImport` | phase B file interface | §9 |

The RedPicture sensor ingest runs only if at least one switch that consumes it is `true`.
With every switch `false`, no new scheduler starts and no new save block is written.

The `partial` and `full` presets are documentation only (a suggested combination), never
a hidden switch:
- `partial` = `detectedPlayers`;
- `full` = `detectedPlayers + detectedSams + detectedStrength + blurAienShooter + blurKillEvidence`.

`detectedPlayers` alone is the suggested low-risk first step: it removes the clearest cheat,
which is knowing where players are, without touching target-strength balance.

### 3.7 Position blur (`blurAienShooter`, `blurKillEvidence`)
- **AIEN shooter (`AIEN.lua:15385`):** if `isTargetDetected` is true, use the position
  with an error of up to `shooterErrorDetectedM` (300 m). Otherwise use an error of up to
  `shooterErrorUndetectedM` (2000 m).
- **Kill evidence (43184):** first confirm which side the victim is on *(unverified)*.
  If the victim is red, its own position is legitimate knowledge, so keep it. If the
  victim is blue, the red side only knows the position if a sensor saw it, so apply the
  same rule as for the shooter.
- **Done (T6, S8).** Core `RedPicture.blurPoint(point, maxErrorM, rng)`: new table, uniform over the disk
  (`r = R * sqrt(u)`), `y` kept. Director-block helpers, both returning the given `point` table itself when off:
  - **Kill evidence finding:** `_recordDirectorAirCombatEvidence(killer, victimGroup, point, ...)` stores the
    *victim's* `target:getPoint()` at the kill. Two PvE writers: `_handleRewardAiKillEvidence` (AI killer, victim
    any side `~= killer`) and `_handleRewardEnemyKill` (player killer, so in PvE the victim is normally RED).
    `_resolveDirectorAirCombatEvidence` copies that point into both initiator and target of the kill event, and in
    PvE only the RED Director drains it (`_consumeAirCombatIntelligence`: `hostileAir` uses it as the BLUE shooter
    area when RED dies, `redAirSuccess` / `redGroundAirSuccess` as the BLUE victim position). So the consumer is
    always RED in PvE; PvP branches are untouched. Both PvE writers call
    `redPictureKillEvidencePoint(victimSide, victimId, point, now?, rng?)` (gate: `enabled` + `blurKillEvidence`,
    RED Director exists and `_redPictureActive()`): victim not BLUE = exact; BLUE victim tracked by `id_` with
    `confidence >= samKnownThreshold` = exact; else blurred within `shooterErrorUndetectedM`. The blur happens at
    record time (the victim object still exists). Gap: a RED victim's point, which `hostileAir` also treats as the
    shooter's area, stays exact (it is RED's own position).
  - **AIEN:** one guarded call right after `con:isTargetDetected(shooter)` (`AIEN.lua` ~15390):
    `type(RedPicture) == 'table' and RedPicture.isEnabled and RedPicture.isEnabled('blurAienShooter') and
    type(redPictureAienShooterPoint) == 'function'`, evaluated at call time. Helper
    `redPictureAienShooterPoint(reactingSide, detected, point, rng?)`: RED reacting group, PvE → radius
    `shooterErrorDetectedM` if `s_detected` else `shooterErrorUndetectedM`. All later uses of `a_pos` (close check,
    attack/fire-support reactions, `reportAIENEnemyPositionAttack`) see the blurred point; counter-battery still
    reads `shooter:getPoint()` (~15610) and the dismount distance (~15326) is exact (gaps).
  - **AIEN load-order finding:** not determinable from the repository (the DO SCRIPT triggers live inside the
    binary `.miz` files). AIEN.lua and zoneCommanderv2.lua only reference each other at run time (`bc:...`,
    `AIEN.ReactToSmoke`), so the call-time guard works in either order. `tools/build-test-miz.ps1` now also
    replaces `l10n/DEFAULT/AIEN.lua` when the mission contains it.

### 3.8 Gate
Every replacement is gated by
`self.side == RED and not pvp and RedFogOfWar.enabled and RedFogOfWar.<switch>`.
A missing `RedFogOfWar` table, a missing key, or any non-`true` value means off.
BLUE, PvP and the mission board keep today's code paths byte-for-byte.

---

## 4. Integration sites

| Site | Change |
|---|---|
| `_playerFrontlineActivityScores` (76785) | when gated, read `RedPicture:playerSnapshot()` instead of `getPlayerSnapshot`; same return shape (verified, T3: `BattleCommander:getPlayerSnapshot(side, now)` returns `{ side, builtAt, rows, byUnitId }`, row `{ unit, playerName, unitType, category, isAirplane, isHelicopter, point }`). **T3 finding:** in PvE the BLUE Director's `_observeRegions` / strategic-shadow code reads the RED Director's C1 result and cache signature (`pressureDirector = Director:getForSide(RED)`), so a swap inside C1 also fogs BLUE. **Done (T3, C1-A):** C1 reads `redPicturePlayerSnapshot` only when `self.side == RED`, not own guidance and the gate is active (`Director:_redPictureDetectsPlayers()`: switch on, PvE, picture exists); the 3 PvE readers use `Director:_redPicturePressureDirector()`, which returns the BLUE Director itself while RED reads detected players (else `getForSide(RED) or self`, as before); cache entries carry `redPicture = true` and a hit requires the same gate state |
| RedReactive `_redReactiveBuildPressureByPlayers` (31694) | swapped in T3 through the gated accessor `redPicturePlayerSnapshot(bc, side, now)` (RED-only system) |
| `Director:_hasSeadTargets` / `_hasLongRangeSeadTargets` (75330/75340) | **Done (T4, S6a)**, block `RED_PICTURE_SEAD_SITES`: inside the original RED-PvE-BLUE-zone branch, when `Director:_redPictureDetectsSams()` (switch on, PvE, RED, picture exists) the answer is `Director:_redPictureSamPresent(zone, longRange)`; else the original call. Verified original: `HasRedDirector[LongRange]SeadTargets` counts only radars whose type is in `BattleCommander.RED_DIRECTOR_SEAD_SENSOR_TYPES` (NASAMS radar, Hawk sr/tr, Patriot str); long range = DCS attribute `LR SAM`; range = `SAM_THREAT_RANGE_NM[ClassifySeadThreatFamily(typeName)]`, else LR 45 / MR 20 / 15 nm. The picture applies the same rules from the saved `typeName` (`Unit.getDescByName(typeName).attributes`, no object needed after reload). Zone kind: `airbase` when `zone.airbaseName`. A zone with remembered radars answers from them only (false if none qualifies, e.g. a known Hawk for long range); no remembered radar: `samAssumed` (observed-clear false, else prior) |
| `_samThreatExposure` (80227), route exposure (87414) | **Done (T4, S6b)**: both call `Director:_redPictureSeadThreatCatalog(side, redDirectorOnly, true)`, which returns exactly `GetSeadThreatCatalog(...)` unless `redDirectorOnly`, side BLUE and the gate. Verified shape: `{ rows, generation, expireAt }`, row `{ zone, zoneRef, rangeNm, point (zone center, may be nil), families, trackingFamilies }` (`trackingFamilies` is always `{}` for redDirectorOnly). Gated rows: one per eligible BLUE zone (same filter: active, not suspended unless idle, not hidden): remembered radars give the strongest radar's range and track position; a zone with none whose `samAssumed` source is `prior` (never seen or fully decayed) gets a virtual row of `samPriorRange / 1852` nm at the zone center (family `RedPicture prior`). Cached 30 s per Director like the original. No `conf`/`samPrior` weighting of range (S6 wording) |
| `_operationTargetReadiness` (89011) | **Done (T5, S7)**. Verified shape: `readiness (0..1 or nil), builtCount (nil when ratioOnly), upgradeTotal`; readiness = `_combatStrengthSnapshot.ratio` when the snapshot matches the zone side, else `#built / _regularSupplyUpgradeTotal` capped by supply efficiency; `nil` when the zone has no upgrade slots. The original is renamed `Director:_operationTargetReadinessTruth` (~89380); the public name is a wrapper in the Director block: gate `Director:_redPictureDetectsStrength()` (RED, PvE, `enabled` + `detectedStrength`, picture exists; strict boolean) and BLUE target zone → 1st value = `RedPicture.blendReadiness`; a `nil` readiness and the 2nd/3rd values stay ground truth; otherwise a tail call to the original. Recording: `_redPictureConsolidate` → `_redPictureRecordReadiness` calls the original (`ratioOnly = true`) and `setZoneReadiness` only for BLUE zones whose intel `lastSeen` moved in this consolidate. Direct reads (T5 decisions, lines as of T5): `_operationStrengthResult` (~89416) **swapped**: the remaining ratio comes from `Director:_redPictureStrengthRatio` (blend when gated, BLUE), because it is compared with the gated initial readiness; its eligibility check still reads the snapshot. **Gaps (documented, ground truth)**: `_routineCapTargetValue` `.built` ratio (82068, CAP target value, own formula with `_regularSupplyEfficiency`); `_capturedZoneCasAssignmentFacts` `capturedZone.built` (85875, needs real group names for `getAttackTask`); builtCount/upgradeTotal from C4 (`_tacticalStrikeTargetFacts` 88295, `_buildOperationReassessment` ~90692). **Not enemy knowledge**: `_zoneDefenseProfile` `.upgrades.red`/`.built` (84260-84261, RED's own zones) and the warehouse hub `_combatStrengthSnapshot` (85257, `strength.side == 1`, RED's own zones) |
| `_capAttackTargetRelevant` (86609) | when gated, use the detected player snapshot. **T3 finding:** `getClosestCapZonesToPlayers` reads no player position; it ranks CAP targets from player spawn anchors (`playerZoneSpawn`) and cached distances. Its only player input is the count `getBluePlayersCount()` (CAP limit). **Decided (T3, C5-A):** unchanged |
| `Director:update` (between 97012 and 97017) | `RedPicture:consolidate(now)` |
| Director persistence (`exportPersistence`, 93575; restore via `pendingPersistence`, 96985) | add an optional `redPicture` block; a missing block means an empty picture |
| `AIEN.lua:15385` | **Done (T6, S8)**: `blurAienShooter`, see §3.7 |

Known gap (T3, C5-A): the BLUE player count (`getBluePlayersCount()`) stays ground truth for RED, so RED still knows how many BLUE players are online and its CAP limit scales with them.

Not in scope (stay ground truth, documented as known gaps): blue AI air through `CapRef`
and `getActiveBlueAirCombatByTargetzone`, unless C1's swap turns out not to cover their
red uses *(to confirm)*.

---

## 5. Configuration

Added to `Common Scripts/Foothold Config.lua` and `Foothold Config WW2.lua`. Defaults
preserve today's behavior. This is a new optional table, not a change to existing keys.

```lua
RedFogOfWar = {
    enabled = false,           -- master switch; false = original behavior
    -- independent feature switches (R1); each defaults to false
    detectedPlayers = false,
    detectedSams = false,
    detectedStrength = false,
    blurAienShooter = false,
    blurKillEvidence = false,
    debugMarkers = false,      -- F10 markers of the red picture (admin/debug)
    externalExport = false,
    externalImport = false,
    -- tuning
    sensorsPerStep = 8,
    stepSec = 1,
    halfLifeSec = { air = 120, ground = 900, sam = 3600 },
    dropBelow = 0.05,
    samKnownThreshold = 0.3,
    playerKnownThreshold = 0.3, -- detectedPlayers (T3)
    samPrior = { airbase = 0.6, default = 0.3 },
    samPriorRange = 25000,     -- metres
    readinessPrior = 0.6,
    shooterErrorDetectedM = 300,
    shooterErrorUndetectedM = 2000,
}
```

The Config Manager (`tools/FootholdConfigManager`) does not know this table yet. Exposing it
there is a follow-up.

---

## 6. Code placement (open decision)

| Option | Pros | Cons |
|---|---|---|
| **A.** New section inside `zoneCommanderv2.lua` | no `.miz` trigger changes; loads in every mission as is | grows a 117k-line file |
| **B.** New `Common Scripts/RedPicture.lua` | isolated, easy to review and test | every `.miz` (11) needs a new DO SCRIPT trigger in the right load order; the shipped `.miz` files are binary artifacts |

Recommendation: **A**, written as a self-contained block with a single public table
(`RedPicture`) so it can be extracted later.

---

## 7. Risks

| Risk | Mitigation |
|---|---|
| Server CPU from sensor polling | bounded round-robin (`sensorsPerStep`); measure tick time with logging before release |
| Balance: AI too passive or too reckless | priors in config; `partial` level first; F10 debug markers to inspect the picture |
| Answers that flicker (attack, cancel, attack) | priors decided once per assumption window; slow decay; Director already has cooldowns |
| Old saves | the persistence block is optional; a missing block means an empty picture |
| BLUE or PvP regression (shared helpers) | strict gate (§3.8); `off` must be byte-identical in behavior |
| No automated test runner for in-DCS behavior | pure-Lua core (§8) tested outside DCS; in-game checks via debug markers and logs |

---

## 8. Verification plan

1. **Pure core outside DCS.** Decay, track merge, zone roll-up, unknown rules and priors
   are written as functions with no DCS API calls, and tested with plain Lua 5.1 and stub
   inputs.
   Findings: the repository has no Lua test runner (no busted or luacheck setup).
   `tools/test-configs/` only holds config copies. The Config Manager (C#) parses Lua 5.1
   for syntax validation only, and its self-test uses an external `luac` as an oracle.
   The CI (`.github/workflows/foothold-manager-signed.yml`) builds only the .NET manager.
   Proposed setup: a standalone Lua 5.1 interpreter (the dialect DCS uses), a `tests/`
   folder with plain-assert scripts, and minimal DCS stubs (`timer`, `env`, `coalition`,
   `Unit`, `Controller`).
2. **All switches off is unchanged.** Run a mission with every switch `false` and compare the Director
   logs and operations over the same seed and period against the baseline.
3. **`detectedPlayers`.**
   - A player flying outside red radar coverage generates no red pressure.
   - Once detected, the player appears in the red picture, shown by the F10 debug markers.
4. **`detectedSams` / `detectedStrength`.**
   - A never-seen blue zone still counts as SAM-defended according to the prior.
   - After recon detects a SAM, its exposure penalty uses the real range.
   - That penalty decays after `halfLife.sam`.
5. **Save and reload** keep the red picture.

---

## 9. File interface for an external brain (phase B, slice 6 / T7)

The mission already writes to `Missions/Saves` through `io`/`lfs` (`Utils.saveTable`, ZC:7241,
7312; `foothold.status`, ZC:45156). It also assumes a desanitized `MissionScripting.lua`
(`tools/FootholdConfigManager/MainForm.cs:2963`), so a file-based interface adds no new risk.

Both switches are gated like the others: RED Director, PvE, `enabled == true` and the switch
`== true`. Off = no file is read or written. Both run inside `Director:_redPictureConsolidate`
(every RED Director tick): the import first, the export last. All file access goes through
`RedPicture.io` (`savesDir`, `readFile`, `rename`, `remove`, `saveTable`, `log`), the test seam.
Missing `lfs`/`io`/`Utils` or any error is swallowed (`pcall`) and never stops the Director.

- **Export (`externalExport`).** Writes `<DCS>\Missions\Saves\redpicture.lua` once per consolidate
  with `Utils.saveTable`, as the global `RedPictureExport`: the `RedPicture.export` table
  (`tracks`, `zoneIntel`, `samAssumptions`, times as ages in seconds) plus `version = 1` and
  `exportedAt` (mission time). `externalExport` also starts the sensor ingest, so the file has
  content even when no other consumer switch is on.
- **Import (`externalImport`).** If `<DCS>\Missions\Saves\redpicture_adjust.lua` exists, its text is run
  by `RedPicture.loadAdjustText` in an **empty** environment (no `os`, `io`, `RedFogOfWar`,
  `print`...; binary chunks rejected). It must `return` a table or set a global
  `RedPictureAdjust` table. Example:

  ```lua
  return { halfLifeSec = { air = 90 }, samPrior = { default = 0.4 } }
  ```

  `RedPicture.applyAdjustments` writes into the live `RedFogOfWar` only the keys below, clamped
  to the range (inclusive); non-numbers, NaN, unknown keys and every switch are ignored. Then the
  file is renamed to `redpicture_adjust.consumed.lua` (an older consumed file is replaced); if the
  rename fails it is removed, and if that fails too the same text is never applied again. The
  applied keys are logged (`env.info`, `RedPicture: adjust applied: ...`). A malformed file
  changes nothing, stays in place (it may still be being written) and is logged once per error.

  | Key | Range |
  |---|---|
  | `sensorsPerStep` | 1-50, rounded to an integer |
  | `stepSec` | 0.5-30 |
  | `halfLifeSec.air` | 10-7200 |
  | `halfLifeSec.ground` | 60-86400 |
  | `halfLifeSec.sam` | 60-86400 |
  | `dropBelow` | 0.001-0.5 |
  | `samKnownThreshold`, `playerKnownThreshold` | 0.05-0.95 |
  | `samPrior.airbase`, `samPrior.default` | 0-1 |
  | `samPriorRange` | 1000-150000 (metres) |
  | `readinessPrior` | 0-1 |
  | `shooterErrorDetectedM` | 0-5000 |
  | `shooterErrorUndetectedM` | 0-20000 |

  Note: `RedPicture.config` only accepts numbers `> 0`, so an applied `0` falls back to the
  default; use a small value (for example `0.001`) instead. Director config fields are not
  adjustable (not built).

---

## 10. Implementation slices (proposal)

Each slice is one reviewable commit of about 400 lines or less.

| Slice | Content | Switch introduced (default `false`) |
|---|---|---|
| 1 | `RedFogOfWar` config table, the `RedPicture` pure core (tracks, decay, zone intel, priors) with tests, and the persistence block; no consumer is switched | `enabled` |
| 2 | Sensor ingest (round-robin), consolidate hook, F10 debug markers | `debugMarkers` |
| 3 | C1 and C5 swaps, plus RedReactive | `detectedPlayers` |
| 4a | C2-C3 swaps | `detectedSams` |
| 4b | C4 swap; review the direct `.built`/`.upgrades` sites | `detectedStrength` |
| 5 | Position blur | `blurAienShooter`, `blurKillEvidence` |
| 6 | *(phase B)* export/import file interface | `externalExport`, `externalImport` |

Every slice must prove that with its switch `false` the behavior is unchanged (§8.2).

---

## 11. Open questions

1. ~~Code placement~~ Decided: **A**, inside `zoneCommanderv2.lua` (§6).
2. ~~Prior values~~ Decided: the defaults in §5 are accepted as the starting point.
3. ~~Default level~~ Resolved by R1: every switch defaults to `false`; the server owner opts in.
4. *(unverified)* ~~The return shape of `getPlayerSnapshot` (61226)~~ (verified in T3, §4); the direct reads at 81701,
   83893-83894 and 84890; ~~which side the kill-evidence victim is on (43184)~~ (T6: the stored point is the
   victim's; the victim can be either side; consumer is the RED Director in PvE, §3.7); whether the C1
   swap covers the red uses of `CapRef`.
7. *(T6 decisions, parity first)* The kill-evidence blur is applied when the evidence is recorded, not when the
   Director consumes it; no picture yet counts as untracked (blurred). AIEN blur is placed after
   `isTargetDetected`, so the `s_close` check uses the blurred point too. `blurAienShooter` does not start the
   sensor ingest (it needs only the group's own detection). AIEN load order is unverified (inside the `.miz`).
5. *(to confirm)* T4 choices made without an answer from the parent (worker query timed out), each a
   one-line change: (Q1) only `RED_DIRECTOR_SEAD_SENSOR_TYPES` radars count, for parity with the original
   (fog removes knowledge, never adds targets); (Q2) a known non-LR radar answers long range `false`;
   (Q3) one catalog row per zone, not per radar; (Q4) the virtual threat applies to `samAssumed` source
   `prior` (never seen or fully decayed), not only never-seen. Known gap: a runtime switch toggle can serve
   a gated catalog up to 30 s old.
6. *(T5 decisions, parity first)* C4 keeps a `nil` readiness (no upgrade slots) and the ground-truth
   builtCount/upgradeTotal values; only the ratio is fogged. Recording uses the ratio-only original (the scalar every
   consumer reads). `_operationStrengthResult` is swapped for consistency with the gated initial readiness; the
   other direct reads are gaps or own-zone knowledge (§4, C4 row).
