# Feature Specification: Battery heat stop with the lid closed ("bag mode")

**Status:** Battery rule implemented 2026-12-02 (sources 1–3, FR-001 to FR-005 for the app); the helper backstop of D6
on 2026-12-03 (T001, T014). Open: T004 (die-proxy thresholds, then source 4 joins the chain) and the attended
SC-003. From the competitor review of 2026-12-02 (item 3). Owner decisions 2026-12-02: battery thresholds 42/45 °C
confirmed; a source chain so Macs without a battery sensor keep closed lid (D1, D4).

## Goal

A closed-lid session stops when the battery gets hot, before macOS's thermal pressure rises. A Mac working in a bag
heats its battery first. Thermal pressure on Apple silicon rises late because it tracks the chip.

## Before this change (read in the code and on this Mac, 2026-12-02)

- Heat stops use macOS thermal pressure only. Fair is fine. Serious stops after 30 seconds without a break. Critical
  or an unknown reading stops at once (README, `SafetyPolicy`). The app and the helper use the same rule.
- `TemperatureReader` reads the hottest `PMU tdie` sensor over the IOHID event system. It is used for display only,
  never for a stop.
- On this Mac (Mac17,3, macOS 27.0.1) `AppleSmartBattery` publishes no `Temperature` key. The same IOHID path lists
  six services named "gas gauge battery", which read 28.0–28.7 °C with the lid open and the Mac idle. No root was
  needed.

## Evidence from other projects (their documentation, not verified here)

- awake (Illyism): pauses with the lid closed at a battery temperature of 40 °C or more; resumes 2 °C lower.
- Lidnight: warns at 42 °C, sleeps at 45 °C.
- lidsomnia: `batteryTempLimitC` 45, called "bag mode".
- cocaffeinate: die temperature of 92 °C or more forces sleep.
- Clamshell: blocks re-arming until the Mac has cooled.

## Decisions

- **D1. Source chain (owner decision 2026-12-02).** The first source that gives a valid reading on this Mac, in this
  order. The choice is made when the app starts and again after a wake, and it never changes during a session.
  1. "gas gauge battery" IOHID services, highest reading. Read on this Mac.
  2. `AppleSmartBattery` `Temperature` key (hundredths of a degree), present on some earlier macOS builds. Absent on
     this Mac.
  3. SMC battery keys `TB0T`–`TB2T`, read without root (T003: readable on this Mac, within 1 °C of source 1).
  4. Proxy: hottest `PMU tdie` die sensor, which every Apple silicon Mac has and `TemperatureReader` already reads. It
     is not the battery's temperature, so it has its own thresholds (D2).
  5. macOS thermal pressure alone. It is always applied anyway (D5).

  Battery readings outside 0–100 °C are invalid. Die readings use the existing validity check (0–125 °C).

  As built: the chain picks at the first read and again whenever the lid is open and the chosen source fails or none
  was found. It never picks again while the lid is closed. That covers launch, wake and "the next session" without a
  wake hook, and a closed-lid session never moves to another source. Source 4 is not in the chain until T004 gives it
  thresholds; until then such a Mac is "macOS thermal state only".
- **D2. Thresholds.** Sources 1–3 (battery, owner-confirmed 2026-12-02): warning at 42 °C (spec 036 sends it); stop at
  45 °C held for 30 seconds; after a heat stop, a closed-lid session cannot start again until the reading is below
  40 °C. Source 4 (die proxy): warning, stop and re-entry values come from measurements on this Mac (T004), with a hold
  time of minutes, not seconds, because die temperature jumps with short bursts of work. Fixed constants, not settings.
- **D3. Scope.** Applies while the lid is closed during a closed-lid session, on battery and on AC. Charging a hot
  battery is worse, not safer. A lid-open session is not affected.
- **D4. Never blocks for a missing sensor (owner decision 2026-12-02).** A Mac where sources 1–4 all fail still uses
  closed lid, protected by thermal pressure only. Settings › Closed Lid › Details names the source in use, for example
  "Heat protection: chip temperature (this Mac has no battery sensor)" or "Heat protection: macOS thermal state only".
  If the chosen source's reading goes stale (more than 10 seconds, the same projection as the die reading; it is read
  every 5 seconds) or fails during a closed-lid session, the session stops with `batteryTemperatureUnknown`. Like the
  other `…Unknown` reasons, that stop clears itself once readings return, without a hand re-arm. The next session
  picks again from the chain.
- **D5. Thermal pressure stays.** The existing thermal-pressure rule applies on every Mac, whatever the source. It is
  not replaced. The constitution says CPU must not replace thermal monitoring; nothing here uses CPU load.
- **D6. Helper.** The app enforces the rule. If the root daemon can read the app's chosen source, the helper also stops
  at that source's stop value held for twice the app's hold time (wider, so the app acts first). That is decided by T001, not assumed. If the app dies, the 30-second
  lease ends the session anyway.
  T001 result (2026-12-03, Mac17,3, macOS 27.0.1, owner ran `sudo`): a root LaunchDaemon in the system domain (uid 0,
  parent launchd, its own audit session) read source 1 at 31.3 °C and source 3 at 31.3 °C, the same as the app; source
  2 is absent here as it is for the app. As built: the readers moved to a shared package, `CamLidSensors`, used by the
  app and the helper. The helper reads the first valid source in the chain's order on each safety read and stops its
  hold as `batteryHot` at 45 °C held 60 s with the lid closed (`BatteryHeatBackstop` in `CamLidPowerWire`, whose limits
  the app's rule takes, halving the hold). A missing reading never stops the helper: the app stops on it, and the lease
  covers a dead app. It ships in helper version 3, so it reaches a Mac when the helper is reinstalled with that version.

## Requirements

- **FR-001** A heat reader for each source of D1, behind one protocol with a fake for tests, and the chain that picks
  the source. The reading is taken every 5 seconds while the lid is closed during a closed-lid session.
- **FR-002** The stop rule, re-entry rule and per-source thresholds of D2, and the rules of D4, in `SafetyPolicy`
  beside the thermal rule, so the simulator exercises them.
- **FR-003** The stop names its cause in the menu, Activity, `camlid status` and a safety notification: `batteryHot`
  (sources 1–3) or `chipHot` (source 4). The re-entry refusal names its own cause (`batteryCooling`, `chipCooling`).
- **FR-004** The Dashboard health row shows the reading next to the die temperature, labelled with its source.
- **FR-005** `camlid status` (`health.batteryTemperature`, `health.heatProtection` with the source in use and the
  sources the last pick skipped) and Settings › Closed Lid › Details report the source and the current reading. Built in
  `status`, not `diagnose`: `diagnose` answers "why is the Mac awake" and has its own schema.

## Success criteria

- **SC-001** Unit tests for the battery sources: 44.9 °C does not stop; 45 °C for 29 seconds does not stop; 45 °C for
  30 seconds stops; re-entry refused at 40.0 °C and allowed at 39.9 °C; a stale reading stops.
- **SC-002** Unit tests for the chain: each source failing in turn picks the next one; with all of sources 1–4 failing,
  closed lid is still allowed and the thermal-pressure rule still stops; the source never changes mid-session; the die
  proxy uses its own thresholds.
- **SC-003** On this Mac: source 1 is read during a real closed-lid session, and the value moves with load. With
  source 1 disabled in a debug build, source 4 is chosen and shown in Details. Recorded here. No attempt is made to
  heat the Mac to a stop threshold on purpose.

## Out of scope

Fan control (constitution). Changing the thermal-pressure rule.
