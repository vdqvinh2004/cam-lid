# Feature Specification: Pause a session, and a summary of each session in Activity

**Pause removed 2026-12-03 (owner).** It added little: Auto already lets the Mac sleep when the work ends, stopping and
starting again loses nothing that Settings does not keep, a pause did not extend a Timed session (D3), and a closed lid
waited for the lid to open before resuming (D2), so the "carry it closed for a while" case did not work either. The
Dashboard row, the status menu item, `camlid pause` / `camlid resume`, the Pause and Resume Shortcuts actions, the
session's `paused` fields and the summary's pause count are gone. Only the summary (D4) remains. D1–D3, FR-001 to
FR-003, SC-001 and SC-003 below are history. Older Activity rows keep their readable pause reasons.

**Status:** Implemented 2026-12-02, except the Shortcuts actions (spec 039) and the attended SC-003. From the
feature review of 2026-12-02 (items 14 and 15).

**As built.**
- The pause is two fields on `ProtectionSession` (`paused`, `pausedUntilMonotonic`, nil for until resumed). The engine
  checks it before safety: while paused it answers `ready` with reason `paused`, so the assertion and the helper lease
  are released by the existing reconcilers. Safety is not checked while nothing is held; at the pause end the normal
  steps run, so a safety reason then latches a stop (D2). The Timed end is checked first (D3).
- D2's start checks at resume: the battery start level (`batteryEntryRefusal`) ends the session with its reason
  (`resumeRefused`); heat, power and the helper are the running session's checks; with the lid closed the session waits
  for the lid to open, as a new start does.
- The summary's "source" (Dashboard, CLI, shortcut) is not recorded: nothing records how a session started today. The
  running totals are kept in the app's preferences (one key, saved about once a minute and at each pause) so a crash
  still leaves a summary at the next launch.

## Goal

A user can let the Mac sleep normally for a while without ending the session and its settings. After a session ends,
Activity answers in one row: how long did it run, how long was the lid closed, how much battery did it use, and why did
it end.

## Before this change

- A session can only be stopped. Stopping loses the mode, the Timed end and the agent selection for that run.
- Activity records each transition (mode changes, safety stops, agent states) but no per-session summary.

## Evidence from other projects (their documentation, not verified here)

- [other app]: "Pause for 30 minutes or 1 hour".
- [other app]: each history entry records the lid-closed time, the battery change and the end reason.
- [other app]: a "Journal" of each hold.
- [other app]: a Statistics pane.

## Decisions

- **D1. Pause.** Pause for 30 minutes, 1 hour or until resumed. While paused, CamLid holds nothing: the power assertion
  is released and the helper lease ends with a restore, so the Mac sleeps on lid close and on idle as usual. *Recommended.*
- **D2. Resume.** At the end of a pause, or on Resume, the session takes its holds again only if every admission check
  passes (battery, heat, lid open for closed lid, helper). A failed check ends the session with that reason. If the Mac
  slept during the pause, the session resumes after the Mac wakes.
- **D3. Timed time.** A pause does not extend a Timed session. Its end time stays the same, and a pause that reaches the
  end ends the session.
- **D4. Summary.** When a session ends, Activity gets one summary row: mode, source, start and end time, duration, time
  with the lid closed, battery percent at start and end (on battery only), agents seen (display names), pauses, and the
  end reason. Exports include it with the existing redaction.

## Requirements

- **FR-001** Pause and Resume in the Dashboard (on the active mode's menu), the status menu, `camlid pause --for
  30m|1h|--until-resumed`, `camlid resume`, and the Shortcuts actions of spec 039.
- **FR-002** D1–D3 in the session state machine (`PolicyEngine`, which the simulator runs). Scenario files have no pause
  step yet, so the engine tests cover SC-001.
- **FR-003** The menu bar, the Dashboard and `camlid status` show "Paused until HH:MM".
- **FR-004** The summary row of D4, written once per session, also after a safety stop and after recovery from a crash
  at the next launch (marked "ended by recovery").
- **FR-005** `camlid logs export` includes summaries. No new kind of data is stored.

## Success criteria

- **SC-001** Simulator tests: pause releases every hold; resume re-checks admission; a pause past a Timed end ends the
  session; a pause across a sleep resumes after wake.
- **SC-002** Unit tests: one summary per session, with the fields of D4, after a normal end, a safety stop and recovery.
- **SC-003** On this Mac: pause a Standard session for 30 minutes, close the lid; the Mac sleeps. Recorded here.

## Out of scope

Statistics charts, weekly reports.
