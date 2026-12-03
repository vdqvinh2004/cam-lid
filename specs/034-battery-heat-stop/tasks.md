# Tasks: Battery heat stop with the lid closed

**Feature context:** `034-battery-heat-stop` · **Status:** 10/13 checked. Sources: [spec.md](spec.md).

## Phase 1 — Research (D1, D2, D6)

- [x] T001 Can the root daemon read sources 1–4 (IOHID, `AppleSmartBattery`, SMC)? Test with a throw-away root tool on this Mac, with the owner's approval. Record per source here and in D6.
  Done 2026-12-03: a root LaunchDaemon (system domain) read source 1 at 31.3 °C and source 3 at 31.3 °C; source 2 absent (as for the app); the die sensors also read. The daemon was removed after the read.
- [ ] T002 Record the sensor names on this Mac and, when possible, on a second model. Done in part on 2026-12-02: six "gas gauge battery" services at 28.0–28.7 °C, lid open; no `Temperature` key in `AppleSmartBattery` on macOS 27.0.1.
- [x] T003 Source 3: which SMC battery keys exist on this Mac, read without root, and do they match source 1 within 2 °C?
  Done 2026-12-02 (Mac17,3, macOS 27.0.1, uid 501): `AppleSMC` opens without root (selector 2, 80-byte `SMCKeyData_t`); 2,430 keys. `TB0T`, `TB1T`, `TB2T` are `flt` and read 27.8–27.9 °C, idle with the lid open, within 1 °C of source 1 (28.0–28.7 °C). `TG*` keys read NaN (not battery).
- [ ] T004 Source 4 thresholds: log the hottest die sensor and source 1 every 5 s through an attended closed-lid session (idle, a build, an agent run, on AC and on battery). Choose the die warning, stop, re-entry and hold time so that the die proxy stops no later than source 1 would at 45 °C, and does not stop in the normal runs. Record the data and the values here and in D2.

## Phase 2 — Rule (FR-001 to FR-003)

- [x] T010 `BatteryHeatSource` (id, source, read closure; tests pass fakes) for sources 1–3 in `CamLidApp/BatteryHeatSource.swift`; source 1 reuses `HIDThermalReader`'s open client. Source 4 waits for T004. Live read 2026-12-02: gas gauge 29.0 °C (chosen), SMC 29.0 °C, `AppleSmartBattery` none.
- [x] T011 `BatteryHeatChain`: picks at the first read and whenever the lid is open and the chosen source failed or none was found; never with the lid closed (see D1, as built). Skipped sources are kept for Details and status.
- [x] T012 `BatteryHeatGuard` in `SafetyPolicy`: 45 °C held 30 s → `batteryHot`; then `batteryCooling` with the lid closed until below 40 °C; stale or failed → `batteryTemperatureUnknown`; `unsupported` never blocks; lid-open sessions untouched; thermal rule unchanged. Die-proxy thresholds wait for T004.
- [x] T013 `batteryHot`, `batteryCooling`, `batteryTemperatureUnknown` in English and Vietnamese: menu and notification (`safetyLabel`), Activity, `camlid status` (reason codes). `camlid commands` lists no safety codes, so nothing to add. `chipHot`/`chipCooling` come with T004.
- [x] T014 Helper rule, only for sources T001 says the daemon can read (D6). Readers moved to `Packages/CamLidSensors`; `BatteryHeatBackstop` (45 °C held 60 s, lid closed) in `PowerLeaseService`; `ThermalPolicyTests.batteryHeatBackstopStopsOnlyAHotClosedLidHeldSixtySeconds`. Helper version 3; the version guard now reads a version with a trailing comment and fingerprints the sensor package too.
- [x] T015 `SafetyTests.batteryHeatStop`, `batteryHeatSourceStates` (SC-001); `BatteryHeatChainTests` (SC-002, die-proxy part with T004). The simulator reads `batteryTemperature` from a scenario's health through `HealthSnapshot` decoding.

## Phase 3 — Display and checks (FR-004, FR-005, SC-003)

- [x] T020 Dashboard row "Battery temperature" (attention at 42 °C); Details line "Heat protection: …"; `camlid status` `health.batteryTemperature` and `health.heatProtection {source, skipped}` (FR-005 as built).
- [ ] T021 SC-003 on this Mac, recorded here.
- [x] T022 README safety section.
