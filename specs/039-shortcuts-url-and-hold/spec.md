# Feature Specification: Shortcuts actions, a `camlid://` URL scheme, and holding for a running process or until a time

**Status:** Implemented 2026-12-03, except SC-002 (attended). From the feature review of 2026-12-02 (items 11 and 12).

## Goal

People can start and stop CamLid from Shortcuts, Spotlight, launchers and scripts, and use Shortcuts automations as
triggers (Wi-Fi, time of day, Focus, charger) without CamLid building its own trigger engine. The CLI can hold the Mac
awake for a process that is already running, or until a clock time.

## Before this change

- App Intents and Shortcuts were "Deferred: not needed for the agent-first product" in spec 023's comparison.
- No URL scheme is registered (`CamLidApp/Info.plist`).
- `camlid start --mode timed --duration 45m` takes a duration only. `camlid run -- <command>` holds while a command it
  starts runs (ADR 0006). There is no way to hold for a process that is already running.
- Deployment target macOS 14; App Intents are available.

## Evidence from other projects (their documentation, not verified here)

- [other app]: no built-in triggers by design; Shortcuts actions "Set Enabled State" and "Adjust Time"; its own URL scheme.
- [other app]: `other-app://activate?minutes=X`, `deactivate`, `toggle`.
- [other app]: `other-app://start?duration=60`, `?until=18:00`, Shortcuts actions; CLI `-w PID`.
- [other app]: `other-app://arm`, `disarm`. [other app]: `other-app://` commands.
- [other app]: `--pid`, `--use-parent-pid`, `--expire-at`.

## Decisions

- **D1. Shortcuts actions.** Start Auto; Start Timed (duration, or until a time); Stop; Adjust Time (add or remove
  minutes); Pause and Resume (spec 040); Get Status (mode, remaining time, reason, agents working). Offered as App
  Shortcuts so they show in Spotlight. Every action goes through the same command path as the Dashboard and the CLI.
- **D2. URL scheme.** `camlid://start?mode=auto`, `camlid://start?mode=timed&minutes=N` (or `hours=`, or
  `until=HH:MM`), `camlid://stop`, `camlid://toggle`. Any app or web page can open a URL, so the scheme never changes
  settings, never touches the helper or the closed-lid setting, never replaces a running session, and keeps every
  duration within `runCapMinutes`. Activity records the source as "URL".
- **D3. Until a time.** `--until HH:MM` (CLI), `until=` (URL) and the Shortcuts parameter set a Timed session that ends
  at the next occurrence of that local time. The `runCapMinutes` limit still applies.
- **D4. Hold for a process.** `camlid hold --pid <pid>` keeps the Mac awake while that process lives. The process must
  belong to the same user. The CLI stays in the foreground and renews like `run`, using the same admission (ADR 0006,
  amended: an explicit PID the user names, never applied to an agent on its own). `--parent` names the CLI's parent
  process, for scripts.
- **D5. No AppleScript dictionary.** Shortcuts and the URL scheme cover scripting. *Recommended.*

## Requirements

- **FR-001** App Intents for D1, localized in English and Vietnamese, with parameter validation that matches the CLI's
  refusal reasons.
- **FR-002** URL scheme for D2, registered in `Info.plist`, with a parser that refuses anything outside D2 and records
  the refusal reason.
- **FR-003** `--until` for `camlid start`, `camlid session duration` and the URL, as D3.
- **FR-004** `camlid hold --pid|--parent` as D4, with the same renewal and the same 20-admission limit as `run`.
- **FR-005** `camlid commands` lists the new flags and reasons. `camlid status` shows the source of the session (UI,
  CLI, Shortcuts, URL).
- **FR-006** ADR 0006 gains an amendment for D4.

## Success criteria

- **SC-001** Unit tests: URL parser accepts only D2 and refuses settings, helper, replace and over-cap durations;
  `until` across midnight; `hold --pid` refuses a PID of another user and a PID that does not exist; the hold ends
  within 10 seconds of the process exiting.
- **SC-002** On this Mac: a Shortcuts automation "When I join Wi-Fi X → Start Auto" starts a session; `open
  camlid://stop` stops it; `camlid hold --pid $(pgrep -n make)` holds until the build ends. Recorded here.

## As built (2026-12-03)

- **URL (D2):** `CamLidURL.parse` (`CamLidCLI`) is the whole grammar: scheme `camlid`, no user, port, fragment or
  path, at most 256 bytes, no repeated or valueless parameter. `start` takes only `mode`, and for Timed exactly one of
  `minutes`, `hours` (1 to 8) or `until`; the length must be 5 to 480 minutes and at most `runCapMinutes`. Refusals:
  `urlInvalid`, `urlUnknownAction`, `urlInvalidParameter`, `urlInvalidDuration`, `urlDurationOverLimit`. macOS gives a
  URL to either CamLid process: the main one runs the `open-url` operation, the utility window process forwards it
  (`UtilityUIEvent.openURL`). `camlid open-url <url>` takes the same path. A start goes through `startFromControl`
  without `--replace` or `--closed-lid`; a refused link (parse or start) is recorded as `urlRefused` with the reason.
  Toggle acts as ⌃⌥⌘K: stop when a session runs, else start Auto.
- **Until (D3):** `DurationText.minutesUntil` finds the next occurrence of `HH:MM` in local time, rounds part minutes
  up, and reads more than 480 minutes as 480; the session limit then caps it as any timer. Less than 5 minutes away is
  `untilTooSoon`. `camlid start --until`, `camlid session duration --until`, the URL and the Shortcuts action use it.
- **Hold (D4):** `camlid hold --pid|--parent` runs in the CLI (`CommandHold`), next to `run`. It reads the process
  table (`sysctl KERN_PROC_PID`): owner uid, start time (tells a reused PID apart), zombie means exited. It admits as
  `camlid hold`, renews every 10 s, polls every second, and finishes on exit or Ctrl-C/SIGTERM. ADR 0006 amendment 1.
- **Shortcuts (D1):** `CamLidApp/CamLidIntents.swift` in the app target (macOS reads App Intents metadata from the app
  binary): Start Auto Session, Start Timed Session (Minutes or Until), Stop Session, Adjust Session Time (± minutes,
  as `session duration +Nm|-Nm`), Pause Session (30 minutes, 1 hour, until resumed), Resume Session, Get CamLid Status
  (a line from `camlid status`, which now carries `session.endsAt`). Each runs the `camlid` command over the control
  socket (`CommandLineTool.reply`), so it works whichever CamLid process runs it, and retries for about 3 s while a
  just-launched CamLid opens its socket. Titles and dialogs are localized in `CamLidApp/Localizable.xcstrings`;
  refusal text is the CLI's English hint. Siri phrases are English only.
- **Source (FR-005):** `SessionSource` (`ui`, `cli`, `shortcuts`, `url`). `sessionStarted` rows carry `source:<name>`,
  shown in Activity as "From …"; `camlid status` shows `session.source`. `camlid start --source shortcuts|url` sets
  it; `ui` cannot be claimed from the command line.
- **Tests:** `ShortcutsURLHoldTests` (CLI) and `URLAndSourceTests` (app).

## Out of scope

A built-in trigger engine, AppleScript, Siri phrases beyond the App Shortcuts defaults.
