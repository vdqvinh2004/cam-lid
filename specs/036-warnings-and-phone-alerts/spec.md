# Feature Specification: Early warnings, clearer notifications and phone alerts

**Status:** Draft 2026-12-02. From the feature review of 2026-12-02 (items 5, 6 and 19). Phone alerts approved by
the owner on 2026-12-02, channels ntfy and Telegram bot. Implemented 2026-12-03, except SC-003 (attended).

## Goal

The user hears about a stop before it happens, every notification says what happened and to which agent, and someone
away from the Mac can get the same notices on their phone.

## Before this change (read in the code, 2026-12-02)

- Four categories: completion, failure, safety, restoration (`NotificationCategory`). The bodies are generic, for
  example "Tracked work settled. Check Activity for the sleep outcome." (`OutcomeNotifications.content`).
- Notifications come only after the fact. There is no warning before a battery-floor stop or before a Timed session
  ends.
- The only network use is the update check (README Privacy, ADR 0004 as amended by spec 021). Phone alerts were
  "Excluded: privacy and credentials" in spec 023's comparison. The owner reversed that on 2026-12-02.

## Evidence from other projects (their documentation, not verified here)

- [other app]: ntfy push with "Keep awake 1h" and "Sleep now" buttons, or a generic webhook; warns about 15 minutes
  before the battery floor and about 5 minutes before idle sleep.
- [other app]: Telegram bot or chat webhook, with an "only when away" mode.
- [other app], [other app], [other app]: their own phone apps and relays (not considered here).

## Decisions

- **D1. Warnings.** A new category, `warning`, with three events. Battery: once per session, on battery, when the charge
  is 5 points or less above the floor. Timed end: once, 10 minutes before the end, only for Timed sessions longer than
  20 minutes. Battery heat: at 42 °C (spec 034). *Recommended.*
- **D2. Content.** Each body names the agents by display name and gives the reason text that Activity uses. For example:
  "Claude Code and Codex are idle. The session ended; the Mac will sleep." No project names, paths, window titles,
  session IDs or prompts. *Recommended.*
- **D3. Channels (owner decision).** ntfy and Telegram bot. Both off by default.
- **D4. What is sent.** The same title and body as the local notification, plus the battery percent. Nothing else: no
  Mac name, user name, serial number or IP address from CamLid's side. The destination sees the request's network
  address, as any HTTPS request does. *Recommended.*
- **D5. ntfy.** Server URL, HTTPS only, default `https://ntfy.sh`. CamLid generates a random topic of at least 32
  characters, and the user can replace it (a topic works like a password). Optional access token for a protected
  server. Topic and token are kept in the Keychain.
- **D6. Telegram.** The user creates a bot and pastes its token. "Find chat ID" calls `getUpdates` once after the user
  has written to the bot, and fills the chat ID. Token and chat ID are kept in the Keychain. Messages go to
  `api.telegram.org` over HTTPS.
- **D7. When.** The phone gets the categories that local notifications have on. A switch "Only while the lid is closed
  or the screen is locked" is on by default. At most 20 alerts an hour. One retry after 30 seconds, then the alert is
  dropped and Activity records the reason code (never the secret).
- **D8. No actions from the phone.** Alerts are one-way. Buttons that act on the Mac (like [other app]'s) would need an
  inbound channel, which this spec does not add.

## Requirements

- **FR-001** The `warning` category and its three events (D1), on by default like the other categories.
- **FR-002** Each warning fires at most once per session.
- **FR-003** Bodies follow D2 for every category, in English and Vietnamese.
- **FR-004** A test fails if a body contains a path, a session ID or a project name.
- **FR-005** ntfy (D5) and Telegram (D6) senders behind one protocol, with a fake URL session for tests.
- **FR-006** Rules of D7, the same for both channels.
- **FR-007** Secrets live only in the Keychain. They never appear in preferences, Activity, logs, diagnostics or exports.
- **FR-008** Settings: a phone section next to the notification categories, with a Test button per channel.
- **FR-009** CLI parity (spec 031): `camlid alerts status|test|set|clear`. Secrets are read from standard input, never
  from command-line arguments.
- **FR-010** README Privacy, SECURITY.md and ADR 0007 state what is sent, where, and that it is off by default.
- **FR-011** No other network use is added. The update check is unchanged.

## Success criteria

- **SC-001** Unit tests for D1 and D2: thresholds, once per session, excluded fields.
- **SC-002** Unit tests for D5–D7 with a fake URL session: payload fields, HTTPS-only, rate limit, retry, no secret in
  any log or export.
- **SC-003** On the owner's phone: a Test alert and a real battery-floor warning arrive through both ntfy and Telegram.
  Recorded here.

## As built (2026-12-03)

- **Warnings (D1):** `SessionWarnings` (each once per session, none while paused): battery on battery power at or below
  the floor + 5; Timed timer over 20 minutes with 10 minutes or less left; battery temperature at or above
  `SafetyPolicy.batteryWarningCelsius` (42 °C) with any lid state. Activity rows `warningBatteryFloor`,
  `warningTimedEnd`, `warningBatteryHeat`. The `warning` category is off until chosen, like the other four: the
  categories were never on by default, so FR-001's "on by default like the others" is read as "like the others".
- **Text (D2):** `AlertText` builds every notification from templates, catalog agent titles (an unknown provider id is
  dropped) and `ActivityPresentation.readableReason`. `OutcomeNotifications.content(category:)` is gone.
- **Phone (D3–D7):** `PhoneAlerts` with `KeychainSecretStore` (service `com.camlid.CamLid.alerts`, a QA copy has its
  own) and `URLSessionPhoneTransport` (ephemeral). ntfy uses the JSON publish to the server root, so a Vietnamese title
  needs no header encoding. Telegram uses `sendMessage`; *Find* calls `getUpdates` once. Notifications reach the phone
  through `OutcomeNotifications.onAdmitted`, which passes the category check and a budget of its own (so a Mac
  notification macOS refuses does not use up the phone's), whatever the Mac's notification permission. A failed send
  is retried once after 30 s unless it is a configuration error; the drop is recorded as `phoneAlertDropped` with
  `<channel>:<code>`.
- **Settings (FR-008):** Settings › General › Phone alerts, under Notifications: ntfy (topic with Copy and New Topic,
  server, optional token, test), Telegram (bot token, chat ID with Find, test), away-only switch, last result. Tokens are
  write-only in the window; the topic is shown, since the user subscribes to it.
- **CLI (FR-009):** `camlid alerts status|set|test|clear`. `alerts set <ntfy|telegram|away-only> <on|off> [--server]
  [--secret topic|token|chat-id] [--find-chat]`; the CLI reads the secret from standard input and refuses `--secret
  kind=value`. `test` and `--find-chat` return at once (the control socket answers within 3 s); `alerts status` shows
  `lastResult`.
- **Docs:** [ADR 0007](../../docs/adr/0007-opt-in-phone-alerts.md), README (features, Privacy, Command line), SECURITY.md.
- **Tests:** `PhoneAlertsTests` (warnings, text, requests, away-only, rate limit, retry, chat lookup, no secret in
  preferences, Activity or CLI replies); `OutcomeNotificationsTests` updated.

## Out of scope

Phone apps, relays, actions from the phone, approving agent prompts, other chat and push services, generic webhooks.
