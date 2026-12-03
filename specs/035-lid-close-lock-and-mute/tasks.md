# Tasks: Lock and optional mute when the lid closes

**Feature context:** `035-lid-close-lock-and-mute` · **Status:** 9/10 checked. T030 is attended (SC-002, SC-003). Sources: [spec.md](spec.md), [lock-feasibility.md](lock-feasibility.md).

## Phase 1 — Check and research (D1, D3)

- [x] T001 Attended on this Mac: Standard session, lid closed 1 minute, lid opened. Record locked or not, with the default screen-lock setting and with "Require password: immediately".
- [x] T002 If T001 finds an unlocked open: compare lock mechanisms (public options first; then `SACLockScreenImmediate` in `login.framework`) and write the feasibility note in this folder. Pick one and record it in D3.

## Phase 2 — Lock (FR-001, FR-002), only if T001 needs it

- [x] T010 Lock on the lid-closed transition during a closed-lid session, injected so tests use a fake.
- [x] T011 Failure path: stop the session with a reason code and let the Mac sleep (D3).
- [x] T012 One line in Settings › Closed Lid; English and Vietnamese.

## Phase 3 — Mute (D4, FR-003)

- [x] T020 CoreAudio default-output mute with the built-in-speaker and external-display checks, and ownership saved in preferences.
- [x] T021 Setting, off by default, in Settings › Closed Lid and `camlid config`.
- [x] T022 Unit tests for SC-004.

## Phase 4 — Checks

- [ ] T030 SC-002 and SC-003, attended, recorded here. The lock call itself is checked (0.14 s, lock-feasibility.md). *SC-002 passed 2026-12-03 (owner, test build 0.6.0, release-signed): the Mac asked for the password on open. SC-003 open.*
- [x] T031 README and SECURITY.md updated.
