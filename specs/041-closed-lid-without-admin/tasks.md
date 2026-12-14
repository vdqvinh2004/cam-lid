# Tasks: Closed lid without an administrator password (research)

**Feature context:** `041-closed-lid-without-admin` · **Status:** 4/8 checked. Sources: [spec.md](spec.md).

## Phase 1 — Probes (no product code)

- [x] T001 Extend the E1 probe (`e1 hold`) with a lease file and a throw-away user LaunchAgent that clears the bit when the lease is older than 30 s. Scratch only, not in the app.
- [ ] T002 D2: observe another app from outside while armed and while the lid closes, with the owner's approval. Record behaviour only.

## Phase 2 — Experiments (each attended and approved)

- [ ] T010 E5: display connect and remove, dark wake then full wake, during a hold.
- [x] T011 E6: 30-minute hold on battery. *2026-12-03: 22 min 37 s, no sleep, bit kept, 32 °C at most; the owner accepted it without the last 7 minutes.*
- [x] T012 E7: SIGKILL the probe; time to clear and to sleep. *2026-12-03: 28.3 s to sleep.*
- [x] T013 E8: SIGKILL probe and agent together; does idle sleep end it, and when. *2026-12-03: launchd restarted the agent, sleep after 26.6 s; with the agent switched off, no sleep in 5 min (research.md).*

## Phase 3 — Decision

- [ ] T020 Write [research.md](research.md) with the tables and the D5 go/no-go. *Tables for E7 and E8 written; the go/no-go waits for E5.*
- [ ] T021 If go: draft the product spec and the ADR amending ADR 0001 and ADR 0003. If no-go: record why in spec.md.
