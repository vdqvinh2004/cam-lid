# Feature Specification: Sleep-setting read-back from the registry, and revert detection

**Status:** Implemented 2026-12-02 (FR-001, FR-003, FR-004). FR-002 already existed (see D3). Open: the attended checks SC-002 and SC-003.

## Goal

Standard mode reads the system `SleepDisabled` value the same way on every macOS build, and notices when something else
turns it back off during a session.

## Before this change (read in the code, 2026-12-02)

- The helper's Standard backend reads the value by parsing the text of `pmset -g`
  (`PMSetBackend.readDisabled`, `decodeDisabled`). No row, two rows or an unknown value throw `invalidOutput`, so the
  helper fails closed. The value is never misread as "off".
- The helper already reads the same value from `IOPMrootDomain` in the registry
  (`NativeHelperEnvironment.globalSleepDisabled()`), but only to observe a foreign override.
- A lease renewal checks the cap, the heartbeat deadline and safety (`PowerLeaseService.renewalStop`). It does not
  read back whether the setting is still applied. Read-back happens at acquire, at restore, at start-up recovery and in
  the recovery job.
- On this Mac (Mac17,3, macOS 27.0.1, build 26A434) `pmset -g` lists `SleepDisabled 0`, and the registry has
  `"SleepDisabled" = No`.

## Evidence from other projects (not verified here)

- [other app]'s README says `pmset -g` no longer lists `SleepDisabled` on macOS 27 and reads the registry instead. That is
  not true on this Mac. It may be true on a Mac where the value was never written.
- [other site] cites an unlinked report: on an M2 MacBook Air with macOS 26.6.2, `disablesleep` read 1 for about 2 seconds
  and then went back to 0.

## Decisions

- **D1. Read source.** The registry value on `IOPMrootDomain` is the read-back for Standard. `pmset` stays the writer.
  The `pmset -g` text appears only in diagnostics. *Recommended.*
- **D2. Missing key.** If the registry has no `SleepDisabled` key, the value is "unknown". Admission is refused with a
  reason code, as `invalidOutput` is refused today. A missing key is never read as "off".
- **D3. Revert during a session.** Already in place before this spec: the helper's `poll()` runs every second during
  an active lease, calls `readApplied()`, and stops with `overrideChanged` when the value reads off ("Another app
  changed the sleep setting…"). Found while implementing; no new reason code is added. With D1 that check now reads the
  registry instead of starting `pmset -g` every second.
- **D4. No retry.** CamLid does not write the setting again after a revert. Another program or macOS changed it, and
  fighting over it is not safe.

## Requirements

- **FR-001** Standard admission, acquire read-back, restore read-back and recovery use the registry read (D1, D2).
- **FR-002** A Standard lease whose value reads off stops (D3, existing `overrideChanged`). Strict is unchanged: its mechanism reports no
  read-back (`readApplied` returns `nil`).
- **FR-003** The registry read is injected, so tests can supply missing, true, false and a non-boolean value.
- **FR-004** `camlid diagnose` shows both values, registry and `pmset -g`, and flags any mismatch.

## Success criteria

- **SC-001** Unit tests: registry read replaces `pmset -g`; a missing key throws (fails closed); a lagging registry is
  waited for up to 2 seconds; diagnostics cover a missing row and report a mismatch.
- **SC-002** On this Mac: while a Standard session runs, `sudo pmset -a disablesleep 0` from Terminal stops the session
  within 15 seconds, with `overrideChanged` in Activity. Attended, with the owner's approval.
- **SC-003** Second-Mac check, when one is available: a 10-minute Standard session on another model reads 1 throughout.
  This answers the 2-second revert report.

## Out of scope

Changing how the value is written. Strict mode.
