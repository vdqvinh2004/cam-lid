<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
  <img src="docs/assets/icon-light.png" alt="CamLid app icon" width="128" height="128">
</picture>

# CamLid

**Close the lid. Your AI agents keep working.**

A native macOS menu bar app that keeps a Mac awake, even with the lid closed, while AI coding agents work,
and lets it sleep when they are done.

[![Latest release](https://img.shields.io/github/v/release/vdqvinh2004/cam-lid?include_prereleases&label=release)](https://github.com/vdqvinh2004/cam-lid/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-black)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

[Download](#installation) · [Features](#features) · [Command line](#command-line) · [How closed lid works](docs/closed-lid.md) · [Privacy](#privacy) · [Build](#building-from-source)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/dashboard-dark.png">
  <img src="docs/assets/dashboard-light.png" alt="CamLid Dashboard: an Auto session keeps the Mac awake with the lid closed while Claude Code and Codex work" width="380">
</picture>

</div>

> [!WARNING]
> **Signed with the project's own release certificate, not notarized by Apple, tested on one Mac.** Closed-lid
> operation has passed attended trials on Mac17,3 with macOS build 26A434 only
> ([trial record](specs/014-persistent-helper/g2-trial.md)). On any other model or macOS build it stays off unless you
> explicitly choose "Allow on this untested Mac" in Settings › Closed Lid. Releases are signed with a self-signed
> certificate, not an Apple Developer ID ([why](docs/adr/0004-distribution-through-github-releases.md)).

## Why CamLid

An agent run can take an hour. Close the lid to walk away and macOS sleeps, and the run stops. Leave the lid open and
the Mac stays awake long after the agent is done. CamLid watches the agents you choose, keeps the Mac awake while they
work, with the lid open or closed, and lets it sleep when they finish, with battery and heat stops on the way.

## Features

- **Auto** keeps the Mac awake while the agents you selected are working, then waits for "Sleep when done" and lets
  the Mac sleep. **Timed** keeps it awake for a chosen time, or until you stop it when you pick Infinite.
- **Closed lid** through a small root helper that restores the sleep setting if the app quits, crashes or hangs
  ([details](docs/closed-lid.md)). With the lid open, a verified power assertion is enough and no helper is needed.
- **Observer only.** CamLid installs no hooks, plugins or wrappers and never edits an agent's configuration
  ([how agents are seen](docs/agent-detection.md)).
- **Music and audio.** Music sources you turn on in Settings › Agents keep Auto awake while they play. **Any audio** (off
  by default) does the same for any other app that plays sound: the hold starts after three seconds of output and ends a
  minute after the sound stops. Activity names the app.
- **Safety stops** on low battery, high thermal pressure, unplugged charger (unless "Allow on battery" is on),
  sustained CPU load (optional) and session time limits. Missing readings never count as healthy. Thermal rule (the
  app and the helper use the same one): Fair is fine, Serious stops after 30 seconds without a break, Critical or an
  unknown reading stops at once. With the lid closed, a battery at 45 °C for 30 seconds also stops the session
  ([battery heat](docs/closed-lid.md#battery-heat)). A stop names its cause in the menu, in Activity and in
  `camlid status`.
- **When a session ends with the lid closed, the Mac sleeps** (unless an external display is connected). During a closed-lid session the screen
  locks as the lid closes, and the built-in speakers can be muted (off by default).
- **Session summary.** When a session ends, Activity gets one row: mode, duration, time with the lid closed, battery
  used (on battery), agents seen and why it ended. A session cut short by a crash gets its row at the next launch,
  marked "ended by recovery".
- **Notifications and early warnings** (Settings › Notifications, each category off until you turn it on): work
  finished or failed, safety stops, recovery problems, and warnings before a stop: the battery within 5 points of its
  minimum, a Timed session (longer than 20 minutes) 10 minutes before it ends, the battery at 42 °C. Each warning comes
  once per session. Notifications name the agent and the reason. The same notices can reach your phone through ntfy or
  a Telegram bot (see [Privacy](#privacy)).
- **Shortcut ⌃⌥⌘K** starts or stops Auto from any app. It needs no Accessibility permission.
- **Command line, Shortcuts and `camlid://` links** for scripts and automations.
- **English and Tiếng Việt** in Settings › General › Language, following macOS by default.

### Supported agents

| Kind | Agents | How "working" is judged |
| --- | --- | --- |
| Orca | Orca panes | Read-only `orca` CLI status |
| Terminal agents | Claude Code, Codex, OpenCode, Freebuff, Codebuff, Pi, Copilot CLI, Gemini CLI, Qwen Code, Cursor CLI, Kiro CLI, Droid, Crush, Auggie, Continue CLI, Kilo Code CLI, Cline CLI, OpenHands, Mistral Vibe, Aider, Amp, Goose, Antigravity's `agy` | CPU of the agent and its child processes (estimated); Claude Code, Codex and Pi also by their session file's modification time |
| Local models | Ollama, LM Studio, llama.cpp server | GPU and CPU time of the server |
| Editors | VS Code, Cursor, Windsurf (Devin), Antigravity, Kiro, Zed | The editor's agent processes and CPU; VS Code more exactly with Accessibility |
| Watched programs | Any program you add | While it runs |

Only agents you select in Settings › Agents can keep the Mac awake. Thresholds, measurements and caveats are in
[How CamLid sees agents](docs/agent-detection.md).

## Installation

Requires **macOS 14 or later on Apple silicon**.

1. Download `CamLid-<version>-macos-arm64.zip` from [Releases](https://github.com/vdqvinh2004/cam-lid/releases). Each
   release's notes list the zip's SHA-256, the certificate fingerprint, the helper version and the code hashes of the
   app, its root helper and its command-line tool; check them before you run it.
2. Unzip it and move **CamLid.app** to `/Applications`.
3. macOS refuses the first launch because the app is not notarized. Open it once, then *System Settings › Privacy &
   Security › Open Anyway*, or run `xattr -dr com.apple.quarantine /Applications/CamLid.app`.

### Quick start

1. Open `/Applications/CamLid.app`; its icon appears in the menu bar.
2. Settings › Closed Lid: click **Install helper…**, enter your password, then turn on **Keep awake with the lid
   closed**. Details shows this Mac and whether it was tested.
3. Settings › Agents: select the agents that may keep the Mac awake.
4. In the menu bar Dashboard, click **Auto** or **Timed**. Click the active mode again to stop.

To remove the helper (restoring the sleep setting first), click **Remove helper…** or run `sudo camlid helper uninstall`.

### Updating

*Check for Updates…* opens Settings › Updates, where *Check for Updates* asks GitHub for the newest release. The same
tab can also check once a day (off by default). The check itself downloads nothing, and nothing is downloaded or
installed unless you click *Update to &lt;version&gt;*. If a session is running, CamLid asks before it stops the session for
the restart, and stops it only after the download and checks have passed. A release is signed with CamLid's own
certificate, so the installed helper keeps working with the new app; CamLid asks you to reinstall the helper only when
the helper itself changed, and the release notes say so. An app you sign ad hoc yourself needs **Reinstall helper…**
after every rebuild.

## Command line

The `camlid` tool talks to the running app over a same-user local socket. It ships inside the app; put it on your
PATH with `sudo ln -s /Applications/CamLid.app/Contents/Helpers/camlid /usr/local/bin/camlid` (the quarantine flag must
be cleared first, see [Installation](#installation)).

```sh
camlid commands                 # every command, its flags, reply fields and refusal reasons (start here)
camlid status --json            # state, agents, health, helper lease
camlid start --mode auto        # same path as the Dashboard; refuses with a reason code
camlid start --mode timed --duration 45m --replace   # switch a running session; durations need a unit
camlid start --mode timed --until 18:30   # end at the next 18:30 local time (still capped by the session limit)
camlid session duration 2h      # change a running Timed session's timer; +15m / -15m adds or takes away
camlid run -- make build        # keeps the Mac awake while this command runs; needs CamLid running
camlid alerts set ntfy on       # phone alerts; secrets come on stdin: printf %s "$T" | camlid alerts set telegram on --secret token
camlid hold --pid 4242          # keeps it awake while a process of yours that is already running lives (--parent for scripts)
camlid stop
camlid config get --json
camlid config set runCapMinutes 120   # one setting; an unchanged value writes nothing
camlid helper status            # install | uninstall | trust need administrator rights
camlid diagnose --json          # "Why is my Mac awake?"
camlid logs export --redacted --output events.json
camlid simulate --scenario scenario.json --use-current-config   # offline run with your saved settings
```

`camlid commands` is the authoritative list. Contracts: [CLI v1](specs/003-native-foundation/contracts/cli.md) and
[CLI v0.3](specs/031-cli-parity/contracts/cli-v0.3.md).

<details>
<summary><b>Shortcuts, <code>camlid://</code> links and the agent skill</b></summary>

<br>

CamLid offers Shortcuts actions, also in Spotlight: Start Auto Session, Start Timed Session (minutes, or until a time),
Stop Session, Adjust Session Time and Get CamLid Status. Use them in Shortcuts automations (when you join a Wi-Fi
network, at a time of day, when a Focus starts) to start and stop CamLid without a built-in trigger engine. They go
through the same checks as `camlid`.

Any app or script can open a `camlid://` link: `camlid://start?mode=auto`, `camlid://start?mode=timed&minutes=45`
(or `hours=2`, or `until=18:30`), `camlid://stop` and `camlid://toggle`. Because any web page can open a link, a link
never changes a setting, never asks for the lid to stay closed, never replaces a running session, and never asks for
longer than the session limit. Refused links are recorded in Activity with the reason. Activity and `camlid status`
show where each session was started from: CamLid, the command line, Shortcuts or a link.

AI agents can learn the command from a skill file. Settings › Agents › CamLid skill › *Let AI agents use CamLid*
writes that one file, `~/.agents/skills/camlid/SKILL.md`, in your home folder, where agents on this Mac can read it.
Turning it off removes it again unless you have changed it. It is off by default; CamLid never writes it at launch.

</details>

## Privacy

History stays on the Mac (14 days or 20 MiB). It records mode changes, safety stops and agent states, never prompts,
code or transcripts. Exports replace session IDs with salted pseudonyms and keep only the provider kind.

The network use is the update check: one request to GitHub's public releases API, with no account, cookies or system
profile, when you click *Check for Updates…* or, if you turn on the daily check (off by default), once a day. From 0.3
on, the download of a release from GitHub happens only when you click *Update to &lt;version&gt;*. The agent skill writes a
file on your Mac and sends nothing. The music and audio holds read only whether an app is producing sound, never its
content, and need no new permission. Only if you select VS Code in Settings › Agents does CamLid ask for
Accessibility, to find the Cancel button of its chat; it reads button labels, never text.

Phone alerts (Settings › Notifications › Phone alerts, or `camlid alerts`) are off by default. If you turn on ntfy or a
Telegram bot, CamLid sends the text of each notification you chose (agent names and the reason, never paths, projects,
prompts or session IDs) and the battery percent, over HTTPS, to that service only, at most 20 an hour, and by default
only while the lid is closed or the screen is locked. The topic and tokens stay in your Keychain. See
[ADR 0007](docs/adr/0007-opt-in-phone-alerts.md).

## Building from source

Requires Xcode 27 (Swift 6.4, macOS 27 SDK).

CamLidCore uses [CamKit](https://github.com/vdqvinh2004/cam-kit), the Cam Group package shared with [CamNotch](https://github.com/vdqvinh2004/cam-notch) and
[cam-face](https://github.com/vdqvinh2004/cam-face) (design
components, language switch, About window, GitHub release updates). SwiftPM and Xcode fetch it at the pinned version.

```sh
xcodebuild -project CamLid.xcodeproj -scheme CamLid -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/CamLidBuild" \
  CODE_SIGNING_ALLOWED=NO build
ditto "$HOME/CamLidBuild/Build/Products/Release/CamLid.app" /Applications/CamLid.app
```

The build signs the app and its embedded helper ad hoc. An ad-hoc build changes the app's code hash, so click
**Reinstall helper…** after each one. To sign with a stable certificate instead (so rebuilds and updates keep the
installed helper), run `scripts/make-signing-identity.sh` once, then
`CAMLID_SIGN_IDENTITY="CamLid Release Signing" scripts/release.sh`. Without that variable the script refuses to build;
`scripts/release.sh --adhoc` makes a local test build named `-ADHOC`, not for publication. `project.yml` is the
XcodeGen source (`xcodegen generate` after changing targets).

Tests, one command per package:

```sh
swift test --package-path Packages/CamLidCore
swift test --package-path Packages/CamLidPowerHelper
swift test --package-path Packages/CamLidPowerWire
swift test --package-path Packages/LidRecoveryJournal
swift test --package-path Packages/LidNativeAdapter
swift test --package-path Packages/LidRecoveryBroker
```

CamLid has no third-party code dependencies.

## Limitations

- Qualified on one Mac model and macOS build; other combinations are untested. Strict mode is experimental and offered
  only on tested Macs ([what it changes](docs/closed-lid.md)).
- Agent activity for terminal agents is an estimate: a model thinking silently for a long time can look idle
  ([accuracy](docs/agent-detection.md#accuracy)).
- Not notarized: macOS asks you to approve the first launch. From 0.3 on, an in-app update is checked against CamLid's
  own release certificate, not against Apple.
- Apple silicon only. No fan or charging control.
- The lid-open hold and `camlid run` were checked on one Mac only.
- Another keep-awake app whose helper resets the sleep setting interrupts closed lid. While one is running, Settings ›
  Closed Lid warns about it.

## Documentation

- [How closed lid works](docs/closed-lid.md) and [how CamLid sees agents](docs/agent-detection.md).
- [Specs by milestone](specs/README.md) with tasks and status.
- Decisions: [ADR 0001](docs/adr/0001-persistent-helper-and-strict-experimental-mode.md),
  [ADR 0002](docs/adr/0002-observer-only-agent-activity.md),
  [ADR 0003](docs/adr/0003-strict-mode-lid-only-on-the-persistent-helper.md),
  [ADR 0004](docs/adr/0004-distribution-through-github-releases.md),
  [ADR 0005](docs/adr/0005-stable-signing-certificate-for-the-helper-pin.md),
  [ADR 0006](docs/adr/0006-command-wrapper-amends-observer-only.md),
  [ADR 0007](docs/adr/0007-opt-in-phone-alerts.md),
  [ADR 0008](docs/adr/0008-helper-low-power-mode-while-closed.md).
- [Constitution](.specify/memory/constitution.md).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems privately as described in [SECURITY.md](SECURITY.md),
not in public issues.

## License

MIT, see [LICENSE](LICENSE). The agent marks bundled for identification remain the trademarks of their owners
([TRADEMARKS.md](Packages/CamLidCore/Sources/CamLidApp/Resources/TRADEMARKS.md)); the license does not cover them.
