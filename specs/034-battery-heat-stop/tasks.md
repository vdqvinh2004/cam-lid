# Tasks: Battery heat stop with the lid closed

**Feature context:** `034-battery-heat-stop` · **Status:** 0/13 checked. Sources: [spec.md](spec.md).

## Phase 1 — Research (D1, D2, D6)

- [ ] T001 Can the root daemon read sources 1–4 (IOHID, `AppleSmartBattery`, SMC)? Test with a throw-away root tool on this Mac, with the owner's approval. Record per source here and in D6.
- [ ] T002 Record the sensor names on this Mac and, when possible, on a second model. Done in part on 2026-12-02: six "gas gauge battery" services at 28.0–28.7 °C, lid open; no `Temperature` key in `AppleSmartBattery` on macOS 27.0.1.
- [ ] T003 Source 3: which SMC battery keys exist on this Mac, read without root, and do they match source 1 within 2 °C?
- [ ] T004 Source 4 thresholds: log the hottest die sensor and source 1 every 5 s through an attended closed-lid session (idle, a build, an agent run, on AC and on battery). Choose the die warning, stop, re-entry and hold time so that the die proxy stops no later than source 1 would at 45 °C, and does not stop in the normal runs. Record the data and the values here and in D2.

## Phase 2 — Rule (FR-001 to FR-003)

- [ ] T010 One heat-reader protocol and a fake; readers for sources 1–4, reusing `TemperatureReader`'s IOHID client.
- [ ] T011 Source chain (D1): pick at launch and after wake, never mid-session; record failed sources and why.
- [ ] T012 Rule in `SafetyPolicy`: per-source stop, hold and re-entry (D2); a stale or failed chosen source stops; no source never blocks (D4); thermal pressure unchanged (D5).
- [ ] T013 Reasons `batteryHot`, `chipHot`, `batteryCooling` and `chipCooling` in English and Vietnamese, the menu, Activity, `camlid status`, `camlid commands` and a safety notification.
- [ ] T014 Helper rule, only for sources T001 says the daemon can read (D6).
- [ ] T015 Unit and simulator tests for SC-001 and SC-002.

## Phase 3 — Display and checks (FR-004, FR-005, SC-003)

- [ ] T020 Dashboard health row with the source label; Settings › Closed Lid › Details and `camlid diagnose` show the source in use and the failed ones.
- [ ] T021 SC-003 on this Mac, recorded here.
- [ ] T022 README safety section: which source each Mac uses and what "thermal state only" means.
