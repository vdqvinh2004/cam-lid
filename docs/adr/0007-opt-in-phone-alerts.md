# ADR 0007: Opt-in phone alerts through ntfy or a Telegram bot

- **Status:** Accepted (owner decision, 2026-12-02; spec 036)
- **Affects:** `PhoneAlerts`, `AlertText`, `OutcomeNotifications`, Settings › General › Phone alerts, `camlid alerts`,
  README Privacy, SECURITY.md
- **Amends:** the privacy rule that the update check is CamLid's only network use (README, SECURITY.md, and
  [ADR 0004](0004-distribution-through-github-releases.md) as amended by spec 021). Spec 023 had excluded phone alerts
  for privacy and credentials; the owner reversed that on 2026-12-02.

## Context

A closed-lid session runs while the user is away from the Mac. A safety stop, a battery near its floor or a finished
agent is news they want on their phone. Other keep-awake apps send it through ntfy, Telegram, Slack or their own relay.

## Decision

1. Two channels, ntfy and a Telegram bot, **both off by default**. No other destination, no relay of CamLid's own.
2. **What is sent:** the title and body of the notification CamLid shows on the Mac, plus the battery percent. The text
   comes from fixed templates, agent display names from the built-in catalog, and reason labels (`AlertText`): never a
   path, project, window title, session ID, prompt, Mac name, user name, serial number or IP address. The destination
   sees the request's network address, as with any HTTPS request.
3. **Where:** ntfy at `https://ntfy.sh` or an HTTPS server the user names (root only, no path, user or query), as a JSON
   publish. Telegram at `https://api.telegram.org`, `sendMessage`, and `getUpdates` once when the user clicks *Find* to
   fill the chat ID. HTTPS only; an ephemeral session with no cookies, cache or stored credentials.
4. **Secrets:** the ntfy topic (CamLid makes a random 32-character one; on ntfy.sh a topic works like a password), the
   ntfy access token, the Telegram bot token and chat ID live only in the login keychain, under a service of their own
   (a QA copy has another). They are checked against a strict pattern before they are stored, since they end up in a
   URL path or a header. They never appear in preferences, Activity, logs, diagnostics, exports or `camlid alerts status`
   (which says only whether each is set). Settings shows the topic, which the user needs to subscribe. `camlid alerts
   set` reads a secret from standard input and refuses one typed on the command line.
5. **When:** the categories the user turned on for Mac notifications, whether or not macOS lets those show.
   *Only while the lid is closed or the screen is locked* is on by default. At most 20 alerts an hour (a test counts).
   A failed send is retried once after 30 seconds, then dropped; Activity records `phoneAlertDropped` with the channel
   and a fixed code (`networkError`, `httpStatus:403`, `rateLimited`…), never the request or the error text, which could
   carry the bot token.
6. **One way.** Nothing from the phone acts on the Mac.

## Consequences

- With both channels off, nothing changes: the update check stays the only network use.
- A user who turns a channel on trusts that service with the alert text and the battery percent. ntfy.sh topics are
  public to anyone who knows them; a self-hosted ntfy with a token, or Telegram, avoids that.
- An ad-hoc local build has a new code signature each time, so macOS may ask once for keychain access after a rebuild.
  Release builds keep one certificate (ADR 0005), so they do not.

## Verification

Spec 036 SC-001 and SC-002 (`PhoneAlertsTests`): payload fields, HTTPS only, rate limit, retry and drop, no secret in
preferences, Activity or the CLI. SC-003 on the owner's phone is attended.
