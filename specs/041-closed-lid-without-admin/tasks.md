# Tasks: Closed lid without an administrator password (research)

**Feature context:** `041-closed-lid-without-admin` · **Status:** 0/8 checked. Sources: [spec.md](spec.md).

## Phase 1 — Probes (no product code)

- [ ] T001 Extend the E1 probe (`e1 hold`) with a lease file and a throw-away user LaunchAgent that clears the bit when the lease is older than 30 s. Scratch only, not in the app.
- [ ] T002 D2: observe [other app] from outside while armed and while the lid closes, with the owner's approval. Record behaviour only.

## Phase 2 — Experiments (each attended and approved)

- [ ] T010 E5: display connect and remove, dark wake then full wake, during a hold.
- [ ] T011 E6: 30-minute hold on battery.
- [ ] T012 E7: SIGKILL the probe; time to clear and to sleep.
- [ ] T013 E8: SIGKILL probe and agent together; does idle sleep end it, and when.

## Phase 3 — Decision

- [ ] T020 Write `docs/research/closed-lid-without-admin-2026-12.md` with the tables and the D5 go/no-go.
- [ ] T021 If go: draft the product spec and the ADR amending ADR 0001 and ADR 0003. If no-go: record why in spec.md.
