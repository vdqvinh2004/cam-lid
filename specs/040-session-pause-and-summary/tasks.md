# Tasks: Pause a session, and a per-session summary

**Feature context:** `040-session-pause-and-summary` · **Status:** 0/9 checked. Sources: [spec.md](spec.md).

## Phase 1 — Pause (FR-001 to FR-003)

- [ ] T001 Paused state in the session state machine: release the assertion and end the helper lease with a restore; keep mode, Timed end and agent selection.
- [ ] T002 Resume at the pause end or on request, re-running every admission check; a failure ends the session with its reason; resume after wake if the Mac slept.
- [ ] T003 Dashboard, status menu, `camlid pause --for 30m|1h|--until-resumed`, `camlid resume`; "Paused until HH:MM" everywhere; English and Vietnamese.
- [ ] T004 Simulator tests for SC-001.

## Phase 2 — Summary (FR-004, FR-005)

- [ ] T010 Collect per-session totals (lid-closed time, battery at start and end, agents seen, pauses) and write one summary row at the end, including safety stops and recovery.
- [ ] T011 Activity view shows the summary row; `camlid logs export` includes it with redaction.
- [ ] T012 Unit tests for SC-002.

## Phase 3 — Checks

- [ ] T020 SC-003 on this Mac, recorded here.
- [ ] T021 README updated.
