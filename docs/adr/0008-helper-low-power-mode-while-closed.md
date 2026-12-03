# ADR 0008: The helper may turn on Low Power Mode while closed on battery

- **Status:** Accepted (owner decision, 2026-12-02; spec 038)
- **Affects:** `LowPowerControl`, `PowerLeaseService`, `PMSetBackend`, `HelperStorage`, the wire's `lowPowerWhileClosed`
  and `lowPower`, `PowerHelperVersion` (3), Settings › Closed Lid, `camlid config`, README, SECURITY.md
- **Amends:** [ADR 0001](0001-persistent-helper-and-strict-experimental-mode.md), whose helper writes only the
  `SleepDisabled` setting (and, after [ADR 0003](0003-strict-mode-lid-only-on-the-persistent-helper.md), the
  clamshell bit).

## Context

A Mac working with its lid closed on battery runs warmer and drains faster than it needs to. Low Power Mode helps, and
[other app] and [other app] turn it on for that time. It is a per-power-source system setting (`pmset -b lowpowermode`) and
writing it needs root, so only the helper can do it.

## Decision

1. **One more setting.** The helper may write the battery profile's `lowpowermode`, with the exact values 0 and 1
   (`pmset -b lowpowermode 0|1`), and read it with `pmset -g custom`. No client argument reaches `pmset`; the AC
   profile is never touched.
2. **When.** Only while the helper holds a lease whose client asked for it (`lowPowerWhileClosed` on `acquire` or
   `renew`), the lid is closed and the Mac is on battery, and only when the value is 0. It goes back to 0 when the lid
   opens, the charger is connected, or the lease ends for any reason (release, lapse, safety stop, disconnect, helper
   stop).
3. **Ownership.** Before writing 1 the helper records the intent in a journal of its own
   (`/private/var/db/CamLidPowerHelper/lowpower`), reads the value back after, then records it acknowledged. Putting
   it back writes 0 only while the journal says CamLid wrote 1; finding 0 already means someone else changed it, and
   it is left alone and reported (`changedElsewhere`). A value that was 1 before is never touched.
4. **Recovery.** The next helper start and the 15-second recovery job put back a value an earlier run left written,
   the recovery job only while no lease is live in the main journal.
5. **Never a stop reason.** A failed read or write ends nothing: the helper reports `unavailable` and does not retry
   for that lease.
6. **Version.** `PowerHelperVersion.current` is 3; `minimumCompatible` stays 2, so an installed version 2 helper keeps
   working without it. The app says the helper needs a reinstall only when the setting is on and the helper's reply
   lacks the `lowPower` field.

## Consequences

- With the setting off (or a version 2 helper), the helper writes only what it wrote before.
- A Mac where the user keeps Low Power Mode on for battery (as on the owner's Mac on 2026-12-02) sees no change.
- An acquire racing the recovery job's check by milliseconds can lose its Low Power Mode for that closing; the
  setting is never left on.

## Verification

Spec 038 SC-001 and SC-002 (`LowPowerTests` in the helper package; `lowPowerModeRidesOnTheLeaseAndActivityRecordsIt`
and the configuration tests in the app package). SC-003 on this Mac is attended.
