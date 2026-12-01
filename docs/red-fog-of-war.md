# RED Fog of War (experimental)

A guide for server owners and testers. Branch: `feature/red-fog-of-war`.

## 1. What it is

Normally the RED Director (the AI commander that plans RED attacks, CAP and SEAD) knows the whole map: where every
BLUE player is, which BLUE zones have SAMs and how strong every BLUE zone is. With RED Fog of War, the Director plans
from what its own sensors (EWR, AWACS, SAM radars, ground units and aircraft) have **detected** and still
**remember**. Memories fade over time. For things it has never seen, it uses careful assumptions ("priors") so it does
not attack blind into defenses. The Director does not micromanage any more units than before. Only the information it
reads changes. This applies to the RED Director in PvE only. BLUE, PvP and the player mission board are unchanged.

**Default = original mission.** Every switch is `false` in the shipped configs. With every switch off, or with the
`RedFogOfWar` table missing, the mission behaves exactly as the original: no new scheduler, no new save data and no
files are written.

**How the switches combine**

- `enabled` is the master switch. If it is not `true`, nothing happens, whatever the other switches say.
- A feature is active only when `enabled = true` **and** its own switch is `true`.
- A switch that is missing or has any value other than `true` counts as off.
- Sensor polling starts only when `enabled` and at least one of these is on: `debugMarkers`, `detectedPlayers`,
  `detectedSams`, `detectedStrength`, `blurKillEvidence`, `externalExport`. (`blurAienShooter` and `externalImport`
  do not need the picture.)
- Suggested first step: `enabled` + `detectedPlayers` (+ `debugMarkers` while testing). This removes the clearest
  cheat, knowing where players are, without changing target-strength balance.

## 2. Switches

| Switch | What changes when on | What stays ground truth (known gaps) | What to observe |
|---|---|---|---|
| `enabled` | Master switch only | — | Nothing by itself |
| `debugMarkers` | F10 markers of the RED picture. Behavior does not change | — | `RED picture: ...` markers on the F10 map. **Visible to all players**: debug only |
| `detectedPlayers` | RED pressure, CAP escort needs and RedReactive pressure count only detected BLUE players, at their last known position | BLUE player **count** (CAP limit); CAP target zones near player spawns; `_blueOccupiedRedZones`, `_capPointNearCapablePlayer`, raw `coalition.getPlayers` reads | An undetected player does not attract RED reactions. A detected player shows `(player)` |
| `detectedSams` | "Does this zone have SAMs?" and SAM threat ranges come from remembered radars, or assumptions for unseen zones | Other SEAD readers (`GetSeadThreatFacts`, other catalog users). Threat range is not scaled by confidence. The RED catalog can be up to 30 s old | RED SEAD/route choices follow `sam` markers, not hidden SAMs |
| `detectedStrength` | BLUE zone readiness = mix of the last observed value and the prior, weighted by confidence | Routine CAP target value (`.built`), captured-zone CAS, built/upgrade counts, eligibility checks | RED treats unseen BLUE zones as having average strength |
| `blurAienShooter` | When AIEN reacts to fire, the shooter position has a random error: up to 300 m if detected, up to 2000 m if not | Counter-battery fire and dismount distance use the exact position. Points on invalid terrain are rejected by the existing check | RED ground reactions land near the shooter, not exactly on it |
| `blurKillEvidence` | Positions of killed BLUE aircraft that the Director learns from are exact only if RED tracked the victim, otherwise blurred up to 2000 m | RED victims stay exact (their own position). Only Director intelligence changes, never rewards, credits or messages | Nothing visible. Check that rewards and messages are unchanged |
| `externalExport` | Writes `Missions\Saves\redpicture.lua` every RED Director tick (30 s) | The file is written in place, so a reader can catch a half-written file | The file appears and updates |
| `externalImport` | Reads `Missions\Saves\redpicture_adjust.lua` each tick, applies allowed tuning keys, then renames the file | Never changes a switch. On its own, it does not start sensor polling | The file is renamed to `.consumed.lua` and a log line appears |

## 3. Tuning

| Key | Default | Meaning |
|---|---|---|
| `sensorsPerStep` | 8 | Sensors polled per step (limits CPU use) |
| `stepSec` | 1 | Seconds between sensor steps |
| `halfLifeSec` | `{ air = 120, ground = 900, sam = 3600 }` | Seconds until a memory's confidence halves |
| `dropBelow` | 0.05 | A contact is forgotten below this confidence |
| `samKnownThreshold` | 0.3 | A remembered radar or tracked victim counts as known from this confidence up |
| `playerKnownThreshold` | 0.3 | A remembered player counts as known from this confidence up |
| `samPrior` | `{ airbase = 0.6, default = 0.3 }` | Chance that an unseen zone is assumed SAM-defended (decided once per zone, so it does not flicker) |
| `samPriorRange` | 25000 | Metres. Assumed threat range of an unseen defended zone |
| `readinessPrior` | 0.6 | Assumed readiness when no BLUE zone has been observed |
| `shooterErrorDetectedM` | 300 | Metres. Maximum blur for a detected shooter |
| `shooterErrorUndetectedM` | 2000 | Metres. Maximum blur for an undetected shooter or untracked victim |

Confidence is `0.5 ^ (age / halfLife)`. With the defaults:

- an air contact is forgotten after about 9-10 min;
- a player counts as known for about 3.5 min after the last detection;
- a ground contact is forgotten after about 65 min;
- a SAM radar counts as known for about 1 h 45 min.

A number `<= 0` or a wrong type falls back to the default.

### External adjust file (`externalImport`)

Put `redpicture_adjust.lua` in `Saved Games\DCS\Missions\Saves\`:

```lua
return { halfLifeSec = { air = 90 }, samPrior = { default = 0.4 } }
```

(Setting a global `RedPictureAdjust = { ... }` also works.)

- The file runs in an empty sandbox: no `os`, `io`, `print` or `RedFogOfWar`. Binary chunks are rejected. Size
  limit: 64 KB.
- Only these numeric keys are applied, clamped to their range: `sensorsPerStep` 1-50 (integer), `stepSec` 0.5-30,
  `halfLifeSec.air` 10-7200, `halfLifeSec.ground` / `.sam` 60-86400, `dropBelow` 0.001-0.5,
  `samKnownThreshold` / `playerKnownThreshold` 0.05-0.95, `samPrior.airbase` / `.default` 0-1,
  `samPriorRange` 1000-150000, `readinessPrior` 0-1, `shooterErrorDetectedM` 0-5000,
  `shooterErrorUndetectedM` 0-20000.
- Other keys, the switches, non-numbers and NaN are ignored. A `0` falls back to the default, so use a small value
  such as `0.001` instead.
- After it is applied, the file is renamed to `redpicture_adjust.consumed.lua`, replacing any older one. dcs.log
  shows `RedPicture: adjust applied: <keys>`. If the file has errors, nothing changes, the file stays in place and
  dcs.log shows `RedPicture: adjust file ignored: <error>` once.
- With `externalExport`, `redpicture.lua` in the same folder holds the global `RedPictureExport`: tracks, zone
  intel, SAM assumptions (times as ages in seconds), `version = 1` and `exportedAt`.

## 4. How to enable

### a) External config (live servers)

Edit `Saved Games\DCS\Missions\Saves\Foothold Config.lua` (WW2 Normandy: `Foothold Config WW2.lua`). Add or edit the
`RedFogOfWar` table:

```lua
RedFogOfWar = {
    enabled = true,
    detectedPlayers = true,
    debugMarkers = true,
}
```

The table you write **replaces the whole table**. Fields you leave out fall back to the defaults: switches off,
tuning at default values. An older external config with no `RedFogOfWar` table keeps the feature off, and the
Config Manager does not flag it as outdated. Restart the mission after you edit the file.

### b) Config Manager

In the manager, the table is listed as **RED Fog of War (experimental)** in the *Difficulty* section, after "Director
Air-Combat Intelligence" (in WW2 Normandy, after "AI Spawn Speed Scaling"). Each switch is a true/false cell with a label (for example "Enable RED fog of war (master
switch)"). Set `enabled` and the switches you want to `true`, then save or install the config as usual. If your
installed config is older and has no table, copy the block between `-- RED_FOG_OF_WAR_CONFIG_BEGIN` and
`-- RED_FOG_OF_WAR_CONFIG_END` from `Common Scripts\Foothold Config.lua` into it.

### c) Test build (no config editing)

1. Download the branch as a ZIP: on GitHub, select branch `feature/red-fog-of-war` → **Code** → **Download ZIP**.
   Extract it.
2. Unblock the downloaded files in PowerShell. Run this in the extracted folder:
   `Get-ChildItem -Recurse | Unblock-File`
3. Build a test copy (the original `.miz` is never modified):

   ```powershell
   powershell -ExecutionPolicy Bypass -File tools\build-test-miz.ps1 -Mission SY -Switches enabled,debugMarkers,detectedPlayers
   ```

   - `-Mission` is a unique part of the `.miz` name: `SY` (Syria), `PG`, `CA`, `AF`, `GCW`, `IRAQ`, `Ko`,
     `SI_North`, `SI_extended`, `SA`, `Normandy`.
   - `-Switches` is a comma-separated list. The default is `enabled,debugMarkers`.
   - Output: `build\<mission>_RFW_TEST.miz`. The copy contains the branch's `zoneCommanderv2.lua`, its config with
     the requested switches set to `true`, and `AIEN.lua` when the mission includes it.
4. Copy the `.miz` to `Saved Games\DCS\Missions`.
5. In DCS, use **Multiplayer → New Server** to host it as a local multiplayer server. Join a BLUE slot.
   Single player only gives spectator/F10.
6. If you use an external `Missions\Saves\Foothold Config.lua`, it overrides the copy. Add the same `RedFogOfWar`
   table there too, or temporarily move the file away.

## 5. Verification checklist

**Timings:** the Director starts about 30 s after mission start and ticks every 30 s. Markers and the picture
refresh on each tick.

**Marker format:** `RED picture: <category> <type> (player) conf <0.00-1.00> age <seconds>s`. The category is
`air`, `ground` or `sam`. `(player)` appears only for player aircraft.

**dcs.log:** `Saved Games\DCS\Logs\dcs.log`. Search for `ERROR` lines that mention `zoneCommanderv2.lua:` or
`AIEN.lua:`. There should be none that were not also in the control run.

**How to report:** for each step, give the map, switches, step number and OK/FAIL. Add a screenshot of the F10
marker (if any) and the matching `dcs.log` lines with their timestamps.

### 0. Control run (all switches off)

- [ ] Build with `-Switches enabled` only, or use the original mission.
- [ ] Play 15-20 min: no `RED picture` markers, no `redpicture*.lua` files in `Missions\Saves`.
- [ ] Note any `ERROR` lines in `dcs.log`. They are the baseline for the other runs.

### 1. `debugMarkers`

- Preconditions: `enabled,debugMarkers`.
- [ ] In the cockpit, before takeoff, open the F10 map after about 30-60 s: `RED picture` markers appear.
- [ ] Take off near RED radars: your aircraft appears as `air <type> (player)`, and the marker moves on each refresh.
- [ ] Leave RED coverage: `age` grows and `conf` falls. The marker disappears after about 9-10 min.
- [ ] No new `ERROR` lines.

### 2. `detectedPlayers`

- Preconditions: `enabled,debugMarkers,detectedPlayers`.
- [ ] Fly low or far from RED sensors: no `(player)` marker for you, and RED does not react to you.
- [ ] Climb into RED radar coverage: the `(player)` marker appears, and RED CAP/pressure reactions can follow.
- [ ] Hide again: you still count for about 3.5 min (while `conf >= 0.3`), then RED no longer reacts to you.
- [ ] Known gap: RED still knows how many BLUE players are online. Do not report this as a failure.

### 3. `detectedSams`

- Preconditions: `enabled,debugMarkers,detectedSams`. BLUE zones with SAMs (for example a Hawk, Patriot or NASAMS).
- [ ] Early in the mission, RED SEAD/strike choices treat unseen BLUE zones as possibly defended (airbases more
  often).
- [ ] When a RED sensor sees a BLUE SAM radar, a `sam` marker appears. RED SEAD toward that zone becomes consistent
  with it.
- [ ] No new `ERROR` lines.

### 4. `detectedStrength`

- Preconditions: `enabled,debugMarkers,detectedStrength`.
- [ ] RED attack operations still start, and they do not all go to never-observed BLUE zones.
- [ ] No new `ERROR` lines.

### 5. `blurAienShooter` (missions with AIEN)

- Preconditions: `enabled,blurAienShooter`.
- [ ] Attack RED ground units: their reactions (moves, fire support) go toward an area near you, not your exact
  position.
- [ ] No new `ERROR` lines mentioning `AIEN.lua:`.

### 6. `blurKillEvidence`

- Preconditions: `enabled,blurKillEvidence`.
- [ ] Kill and lose aircraft: rewards, credits and kill messages are the same as in the control run.
- [ ] No new `ERROR` lines.

### 7. Save and reload

- Preconditions: any picture switch on, for example `enabled,debugMarkers,detectedPlayers`.
- [ ] Play until markers exist. Wait for a save, then restart the server and load the same campaign.
- [ ] After about 30-60 s, the remembered contacts reappear with the right `age` (times are saved as ages).
- [ ] No new `ERROR` lines on load.

### 8. CPU

- [ ] Compare server frame rate/stutter with the control run on the same map and phase. Report any difference and
  your `sensorsPerStep`/`stepSec` values.

### 9. External export/import

- Preconditions: `enabled,externalExport,externalImport`.
- [ ] After about 30-60 s, `Saved Games\DCS\Missions\Saves\redpicture.lua` appears, and its time changes every
  30 s.
- [ ] Create `redpicture_adjust.lua` there (example in §3). Within 30 s it is renamed to
  `redpicture_adjust.consumed.lua`, and `dcs.log` shows `RedPicture: adjust applied: ...`.
- [ ] Write a broken adjust file (for example `return {`): it stays in place, and `dcs.log` shows
  `RedPicture: adjust file ignored: ...` once. The mission keeps running.
- [ ] Put `enabled = true` or another switch in the adjust file: it is ignored.

## 6. Known gaps and rollback

Known gaps (by design, these stay ground truth for now):

- RED still knows the BLUE player count.
- Some player-position reads.
- Other SEAD readers.
- Some strength reads.
- AIEN counter-battery fire and dismount distance.
- RED victim positions.

See §2 for each switch. Also, toggling a switch mid-mission can briefly serve cached values (up to 15-30 s), or mix
saved and fogged readiness.

**Rollback:** set `enabled = false` (or remove the `RedFogOfWar` table) and restart the mission. Everything returns
to the original behavior. Saved picture data is then ignored and no longer written.

## 7. Offline tests

Install LuaJIT 2.1 (the Lua 5.1 dialect, as in DCS), for example `winget install DEVCOM.LuaJIT`. Then, from the
repository root:

```powershell
luajit tests/red_picture_test.lua .
```

All tests should pass (`0 failed`). They load the shipped code blocks directly from `Common Scripts\`. They check
that every switch is `false` in both configs, and they cover the picture logic against DCS stubs. They cannot check
real detection, CPU cost or marker rendering: use the checklist above for that.
