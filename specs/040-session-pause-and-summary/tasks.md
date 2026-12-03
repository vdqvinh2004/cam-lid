# Tasks: Pause a session, and a per-session summary

**Feature context:** `040-session-pause-and-summary` · **Status:** pause removed 2026-12-03 (see spec.md); the summary is done. Sources: [spec.md](spec.md).

## Phase 1 — Pause (FR-001 to FR-003) — removed 2026-12-03

- [x] T001 Paused state in the session state machine: release the assertion and end the helper lease with a restore; keep mode, Timed end and agent selection.
- [x] T002 Resume at the pause end or on request, re-running every admission check; a failure ends the session with its reason; resume after wake if the Mac slept.
- [x] T003 Dashboard (Pause menu, Resume button, header "Paused"), status menu (Pause ▸ 30 min / 1 hour / until resumed, Resume), `camlid pause --for 30m|1h` / `--until-resumed`, `camlid resume`; "Paused until HH:MM" in the reason line and `camlid status` (`session.pausedUntil`, `session.pausedText`); English and Vietnamese. The Shortcuts actions come with spec 039.
- [x] T004 SC-001 in `PolicyTests.swift` (`PauseTests`, the engine the simulator runs) and `SessionPauseSummaryTests` (the app).

## Phase 2 — Summary (FR-004, FR-005)

- [x] T010 Collect per-session totals (lid-closed time, battery at start and end, agents seen) and write one summary row at the end, including safety stops and recovery.
- [x] T011 Activity view shows the summary row; `camlid logs export` includes it with redaction.
- [x] T012 SC-002: `SessionTallyTests` (Core) and `SessionSummaryTests` (stop, recovery). A safety-stop end reads the latched reason (`writeSessionSummary`).

## Phase 3 — Checks

- [x] T020 ~~SC-003 on this Mac~~ dropped with the pause (2026-12-03).
- [x] T021 README updated.
