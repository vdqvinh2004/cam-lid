# Tasks: Sleep-setting read-back and revert detection

**Feature context:** `033-sleep-setting-readback` · **Status:** 7/8 checked. Sources: [spec.md](spec.md).

## Phase 1 — Read source (FR-001, FR-003)

- [x] T001 `PMSetBackend(execute:read:)`: an injected read-back; the helper passes `NativeHelperEnvironment.globalSleepDisabled` (registry), which throws on a missing or non-boolean key.
- [x] T002 Used for admission, acquire read-back, restore read-back, recovery and the 1-second poll (all go through `readDisabled`). After a write, the backend waits up to 2 s (40 × 50 ms) for the registry to show it, because powerd applies the preference after `pmset` exits; the caller's read-back still decides.
- [x] T003 Tests: `registryReadBackReplacesPMSetTextAndWaitsForTheWrite` (no `pmset -g`, lag waited for, missing key throws, a value that never arrives fails closed); the `decodeDisabled` tests stay.

## Phase 2 — Revert detection (FR-002, D3, D4)

- [x] T010 Already in place: `poll()` every second, `overrideChanged`, no second write (restore only writes 0).
- [x] T011 Already in place: reason text in English and Vietnamese ("Another app changed the sleep setting…").
- [x] T012 Already covered by existing `PowerServiceTests`.

## Phase 3 — Diagnostics and checks (FR-004, SC-002, SC-003)

- [x] T020 `camlid diagnose` and the Sleep diagnostics window: the registry value is read next to `pmset -g`; it covers a missing row, wins when both exist, and `globalSettingMismatch` reports a disagreement (`registryValueCoversAMissingRowAndMismatchIsReported`).
- [ ] T021 Attended: SC-002 on this Mac after the helper is reinstalled with this build (the change is in the helper), and SC-003 on a second Mac when one is available.
