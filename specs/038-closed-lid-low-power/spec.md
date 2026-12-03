# Feature Specification: Low Power Mode while closed on battery

**Status:** Draft 2026-12-02. From the feature review of 2026-12-02 (items 8 and 18). Approved by the owner on
2026-12-02, on by default. Implemented 2026-12-03, except T002 and SC-003 (attended).

## Goal

A Mac working with its lid closed on battery runs cooler and lasts longer. CamLid turns on Low Power Mode for that time
and puts it back afterwards. It never stops a session because the user chose Low Power Mode.

## Before this change (read in the code and on this Mac, 2026-12-02)

- CamLid neither reads nor changes Low Power Mode.
- Low Power Mode is a per-power-source system setting. On this Mac `pmset -g custom` shows `lowpowermode 1` under
  Battery Power and `0` under AC Power, so the owner already uses it on battery. Writing it needs root.
- The helper writes only `SleepDisabled` (Standard) and the clamshell bit (Strict), journaled, with read-back
  (ADR 0001, ADR 0003).

## Evidence from other projects (their documentation, not verified here)

- [other app]: turns on Low Power Mode while the lid is closed and a hold runs on battery; turns it off when the lid opens.
- [other app]: closed-lid Low Power Mode, restored when the lid opens.
- [other app]: stops its session when the user turns on Low Power Mode (CamLid will not do that, D2).

## Decisions

- **D1. When (owner decision: on by default).** While a closed-lid session runs, the lid is closed, the Mac is on
  battery and the battery-profile `lowpowermode` is 0, the helper sets it to 1. It sets it back to 0 when the lid opens,
  the charger is connected, the session ends or the lease lapses, but only if the value is still the 1 that CamLid wrote.
- **D2. The user's own choice.** If Low Power Mode is already on, CamLid does nothing and never turns it off. No session
  stops because of Low Power Mode.
- **D3. Which setting.** Only the battery profile (`pmset -b lowpowermode`). The AC profile is never touched.
- **D4. Ownership and recovery.** The write is journaled before it happens and read back after, like `SleepDisabled`.
  The 15-second recovery job and start-up recovery restore it if the app or the helper stopped. ADR 0008 records the
  helper's wider allowlist: one more setting, exact values 0 and 1, no client arguments.
- **D5. Helper reinstall.** The new request bumps the helper version. The app asks for a reinstall only when this
  setting is on and the installed helper is older. The release notes say so.

## Requirements

- **FR-001** Helper request to set or clear the battery-profile Low Power Mode for the current lease only.
- **FR-002** Journal before write and read-back after (D4). A value changed by someone else is left alone, and Activity
  records it.
- **FR-003** Every restore path of D1 and D4, each covered by a test.
- **FR-004** The helper refuses the request without a live lease, and on AC.
- **FR-005** The app applies D1 and D2. Low Power Mode is never a stop reason.
- **FR-006** Setting "Low Power Mode while closed on battery" in Settings › Closed Lid, on by default; `camlid config`
  key; `camlid status` shows whether CamLid turned it on.
- **FR-007** Activity records "Low Power Mode on/off by CamLid".
- **FR-008** README and SECURITY.md describe the extra setting the helper may change.

## Success criteria

- **SC-001** Helper unit tests: journal order, read-back, restore only an owned value, refusal without a lease or on AC.
- **SC-002** App and simulator tests: on with lid closed on battery; off on lid open, AC, end; untouched when the user
  had it on; never a stop reason.
- **SC-003** Attended on this Mac, after setting Battery Power `lowpowermode` to 0 for the test and back afterwards:
  close the lid on battery during a session; Low Power Mode turns on; open the lid; it turns off. Recorded here.

## As built (2026-12-03)

- **Helper (FR-001 to FR-004):** `LowPowerControl` in `CamLidPowerService`. `PMSetBackend` gained exactly three
  commands: `pmset -g custom` (read; the `lowpowermode` row under `Battery Power:`, a missing row is a failure) and
  `pmset -b lowpowermode 1|0`. Ownership lives in its own `DurableRecoveryJournal` at
  `/private/var/db/CamLidPowerHelper/lowpower`: pending before the write, acknowledged after the read-back, put back
  when the journal says CamLid wrote it. `PowerLeaseService.poll` (every second) drives it while a lease is active,
  from the same safety reading (lid, power source); `restore` (every lease end) puts it back first, before the sleep
  setting; `start` and the recovery job (only while no lease is live) put back a leftover value.
- **Wire:** `PowerRequest.lowPowerWhileClosed` on `acquire` and `renew` (so a changed setting reaches the current
  lease); `PowerReply.lowPower` is `on`, `off`, `userOn`, `changedElsewhere` or `unavailable`, absent from an older
  helper.
- **Version (D5):** `PowerHelperVersion.current` 3, `minimumCompatible` 2: `HelperInstaller.status` asks for a
  reinstall only below the minimum. An installed version 2 helper keeps working; with the setting on, Activity says once
  per session that the helper needs a reinstall for Low Power Mode. Since 2026-12-03 Settings also says it under the
  toggle, and the Dashboard shows "A newer closed-lid helper is ready to install" with the reinstall action whenever an
  app update ships a newer helper (owner's request), both from `HelperController.outdated` (the version in the helper's pins): the owner's first trial on battery saw no
  Low Power Mode with a version 2 helper, and the Activity line alone was missed.
- **App (FR-005 to FR-007):** setting `lowPowerWhileClosed` (missing means on) in Settings › Closed Lid › Battery,
  shown while battery sessions are allowed, and in `camlid config`. Activity rows `lowPowerOn`, `lowPowerOff`,
  `lowPowerChangedElsewhere`, `lowPowerUnavailable`, `lowPowerNeedsHelperUpdate`; `camlid status` has
  `lowPowerByCamLid`. The app learns the state from the next renewal (at most 10 s after the lid closes).
- **Docs:** [ADR 0008](../../docs/adr/0008-helper-low-power-mode-while-closed.md), README (How closed lid works),
  SECURITY.md.
- **Tests:** `LowPowerTests` (helper: decoding, journal order, every restore path, the user's own value, a change by
  someone else, no retry after a failure, start and recovery job); `lowPowerModeRidesOnTheLeaseAndActivityRecordsIt`,
  `actionsMapToTheHelpersRequestShapes`, `lowPowerWhileClosedIsOnByDefault`, `aDifferentSignerOrANewerHelperNeedsTheOwner`.
- **On this Mac:** the battery profile already has `lowpowermode 1` (2026-12-02), so CamLid leaves it alone here;
  T002 and SC-003 need it set to 0 for the trial and back afterwards, with the owner.

## Out of scope

The AC profile, other power settings, fan or charging control.
