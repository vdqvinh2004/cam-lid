# Feature Specification: Shortcuts actions, a `camlid://` URL scheme, and holding for a running process or until a time

**Status:** Draft 2026-12-02. From the feature review of 2026-12-02 (items 11 and 12). Not implemented.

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

## Out of scope

A built-in trigger engine, AppleScript, Siri phrases beyond the App Shortcuts defaults.
