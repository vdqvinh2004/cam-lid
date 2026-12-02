# Tasks: Sleep-setting read-back and revert detection

**Feature context:** `033-sleep-setting-readback` · **Status:** 0/8 checked. Sources: [spec.md](spec.md).

## Phase 1 — Read source (FR-001, FR-003)

- [ ] T001 Give the Standard backend an injected registry reader built on `NativeHelperEnvironment` (`booleanProperty("SleepDisabled")`). Missing key or a non-boolean value throws, so the caller treats it as unknown.
- [ ] T002 Use the reader for admission, acquire read-back, restore read-back and recovery. `pmset` still writes.
- [ ] T003 Tests: missing key, true, false, non-boolean; the existing `decodeDisabled` tests stay for diagnostics.

## Phase 2 — Revert detection (FR-002, D3, D4)

- [ ] T010 In renewal, read back for mechanisms that report one. If an acknowledged enable now reads off, end the lease with `sleepSettingReverted`, journal the restore as done elsewhere, and do not write.
- [ ] T011 Reason text in English and Vietnamese, menu, Activity, `camlid status`, `camlid commands` refusal list, and a safety notification.
- [ ] T012 Tests with a fake clock: revert detected at the next renewal, no second write, Strict unchanged.

## Phase 3 — Diagnostics and checks (FR-004, SC-002, SC-003)

- [ ] T020 `camlid diagnose` and the Sleep diagnostics window show the registry and `pmset -g` values side by side.
- [ ] T021 Attended check SC-002 on this Mac, recorded here. A second Mac (SC-003) when one is available.
