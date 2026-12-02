# Tasks: Early warnings, clearer notifications and phone alerts

**Feature context:** `036-warnings-and-phone-alerts` · **Status:** 0/16 checked. Sources: [spec.md](spec.md).

## Phase 1 — Decision record

- [ ] T001 ADR 0007: network use for opt-in phone alerts (amends the privacy rule in the README and ADR 0004's "only the update check"). Fields sent, destinations, defaults, and secret storage.

## Phase 2 — Warnings and content (FR-001 to FR-004)

- [ ] T010 New category `warning` in `NotificationCategory`, on by default with the others.
- [ ] T011 Battery-floor warning: once per session, on battery, when the charge is 5 points or less above the floor.
- [ ] T012 Timed-end warning: once, 10 minutes before the end, for Timed sessions longer than 20 minutes.
- [ ] T013 Battery-heat warning at 42 °C (spec 034).
- [ ] T014 Specific bodies for every category: the agent display names and the reason text; English and Vietnamese. No project names, paths or session IDs.
- [ ] T015 Unit tests: each warning fires once, not on AC (battery), not for short Timed sessions; body content has no excluded fields.

## Phase 3 — Phone alerts (FR-005 to FR-011)

- [ ] T020 Alert model: event kind, agent display names, battery percent, reason text. One formatter shared by both channels.
- [ ] T021 ntfy sender: server URL (HTTPS, default `https://ntfy.sh`), generated topic, optional access token; topic and token in the Keychain.
- [ ] T022 Telegram sender: bot token and chat ID in the Keychain; "Find chat ID" reads `getUpdates` once on the user's click.
- [ ] T023 Rules: off by default; same categories as local notifications; "only while the lid is closed or the screen is locked", on by default; at most 20 alerts an hour; one retry after 30 s, then drop and record the reason code.
- [ ] T024 Settings section next to the notification categories, with a Test button per channel.
- [ ] T025 CLI parity: `camlid alerts status|test|set|clear`; secrets read from standard input, never from arguments.
- [ ] T026 Tests with a fake URL session: payloads, HTTPS-only, rate limit, retry, no secrets in logs or exports.

## Phase 4 — Checks and docs

- [ ] T030 SC-003 on the owner's phone with both channels, recorded here.
- [ ] T031 README Privacy and SECURITY.md updated; release notes say what is sent.
