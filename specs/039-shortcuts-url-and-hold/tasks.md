# Tasks: Shortcuts actions, URL scheme, hold for a process or until a time

**Feature context:** `039-shortcuts-url-and-hold` · **Status:** 0/10 checked. Sources: [spec.md](spec.md).

## Phase 1 — Decision record

- [ ] T001 ADR 0006 amendment for `camlid hold --pid|--parent` (D4).

## Phase 2 — Command path (FR-003, FR-004)

- [ ] T010 `--until HH:MM` for `camlid start --mode timed` and `camlid session duration`; next occurrence of the local time; capped by `runCapMinutes`.
- [ ] T011 `camlid hold --pid|--parent` with the `run` admission, renewals and limit; same-user check; ends within 10 s of exit.

## Phase 3 — Shortcuts and URL (FR-001, FR-002, FR-005)

- [ ] T020 App Intents for D1 and an App Shortcuts provider; English and Vietnamese.
- [ ] T021 `camlid://` scheme in `Info.plist` and a strict parser (D2); refusals recorded with a reason.
- [ ] T022 Session source (UI, CLI, Shortcuts, URL) in Activity and `camlid status`; `camlid commands` updated.
- [ ] T023 Unit tests for SC-001.

## Phase 4 — Checks

- [ ] T030 SC-002 on this Mac, recorded here.
- [ ] T031 README Command line section and the agent skill updated.
