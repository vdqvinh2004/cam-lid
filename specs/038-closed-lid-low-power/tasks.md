# Tasks: Low Power Mode while closed on battery

**Feature context:** `038-closed-lid-low-power` · **Status:** 10/12 checked (T002 and T030 are attended: they change this Mac's power settings and wait for the owner). Sources: [spec.md](spec.md).

## Phase 1 — Decision record and research

- [x] T001 ADR 0008: the helper may also write the battery-profile `lowpowermode` (exact values 0 and 1), journaled and restored like `SleepDisabled`. Amends ADR 0001's allowlist.
- [ ] T002 On this Mac, with the owner's approval: does `pmset -b lowpowermode 1` take effect within 2 seconds while on battery (`ProcessInfo.isLowPowerModeEnabled`, `pmset -g`), and does `0` restore it? Record here.

## Phase 2 — Helper (FR-001 to FR-004)

- [x] T010 Helper request "lowPower on/off" for the current lease only; journal before the write; read back after.
- [x] T011 Restore paths: lid opens, AC connected, session ends, lease lapses, recovery job, start-up recovery. Restore only if the value is still the one CamLid wrote.
- [x] T012 Helper version bump; the app asks for a helper reinstall when it needs this request; release notes say so. As built: version 3 with `minimumCompatible` 2, so a version 2 helper keeps working; the app asks (Activity, `lowPowerNeedsHelperUpdate`) only while the setting is on and the helper's reply lacks `lowPower`. The release notes are written at the next release.
- [x] T013 Helper tests with a fake backend: journal order, restore conditions, a foreign change is left alone.

## Phase 3 — App (FR-005 to FR-008)

- [x] T020 Rule in the app: on battery + lid closed + closed-lid session + Low Power Mode off → ask the helper; never stop a session because of Low Power Mode.
- [x] T021 Setting "Low Power Mode while closed on battery", on by default, in Settings › Closed Lid and `camlid config`.
- [x] T022 Activity records on and off; `camlid status` shows whether CamLid turned it on.
- [x] T023 Simulator and unit tests for SC-002.

## Phase 4 — Checks

- [ ] T030 SC-003 attended on this Mac, recorded here.
- [x] T031 README Closed Lid and SECURITY.md updated (the helper's allowlist grows by one setting).
