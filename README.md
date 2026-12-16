<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
  <img src="docs/assets/icon-light.png" alt="CamLid app icon" width="128" height="128">
</picture>

# CamLid

**Close the lid. Your AI agents keep working.**

A menu bar app that keeps your Mac awake, even with the lid closed, while it sees your AI coding agents work, and lets
it sleep when they finish. Heat, low battery or a pulled charger stops it first.

[![Download the latest release](https://img.shields.io/github/v/release/vdqvinh2004/cam-lid?style=for-the-badge&label=Download&logo=apple&color=F28C28)](https://github.com/vdqvinh2004/cam-lid/releases/latest)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-black)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[Website and demo](https://vdqvinh2004.github.io/cam-site/camlid/) · [Install](#install) · [Features](#features) · [Agents](#supported-agents) · [Command line](#command-line) · [Privacy](#privacy) · [Build](#build-from-source)

<picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/dashboard-light.png"><img src="docs/assets/dashboard.png" alt="CamLid Dashboard: an Auto session keeps the Mac awake while Orca works" width="480"></picture>

</div>

> [!WARNING]
> Not notarized by Apple, and closed lid is qualified on one Mac (Mac17,3, macOS 26A434,
> [trial record](specs/014-persistent-helper/g2-trial.md)). On other Macs closed lid stays off until you choose
> *Allow on this untested Mac* in Settings › Closed Lid.

## Features

### Keeps the Mac awake

- **Auto** keeps the Mac awake while a picked agent works, then lets it sleep after *Sleep when done* (2 minutes by
  default). **Timed** keeps it awake for a set time.
- **Closed lid** through a small root helper that keeps the Mac awake and locks the screen ([how](docs/closed-lid.md)).
  With the lid open, no helper is needed.
- **Music and audio** can keep an Auto session awake too (off by default).

### Sees your agents

- 30+ terminal agents, editors and local models, plus Orca panes ([list](#supported-agents)). CamLid only watches: it
  installs no hooks or plugins and never edits an agent's settings ([how](docs/agent-detection.md)).
- Only the agents you pick in Settings › Agents can keep the Mac awake.

### Layers of protection

Any of these ends the session, and the menu says which:

- **Heat:** macOS thermal pressure serious for 30 s, or critical at once. A battery at 45 °C with the lid closed; closed
  lid then stays refused until the battery is below 40 °C.
- **Battery:** below 20% (adjustable). Sessions run only on the charger by default, so unplugging stops one.
- **Time:** 2 hours for Auto and timers, 1 hour on battery (adjustable).
- **Unknown:** a sensor that cannot be read counts as unsafe, never as fine.
- **Crash:** if CamLid quits, crashes or hangs, the helper restores the sleep setting, and it keeps its own battery heat
  stop.

### Also

- **Notifications** when work ends or a safety stop is near, also to your phone through ntfy or Telegram (opt-in).
- **Shortcut ⌃⌥⌘K**, the `camlid` command line, Shortcuts actions and `camlid://` links.
- English and Tiếng Việt.

<p align="center">
  <picture><source media="(prefers-color-scheme: light)" srcset="docs/assets/agents-light.png"><img src="docs/assets/agents.png" alt="Settings › Agents: the agents and music sources that may delay sleep" width="420"></picture>
</p>

## Supported agents

| Kind | Agents | Working when |
| --- | --- | --- |
| Orca | Orca panes | the read-only `orca` CLI says so |
| Terminal | Claude Code, Codex, OpenCode, Freebuff, Codebuff, Pi, Copilot CLI, Gemini CLI, Qwen Code, Cursor CLI, Kiro CLI, Droid, Crush, Auggie, Continue CLI, Kilo Code CLI, Cline CLI, OpenHands, Mistral Vibe, Aider, Amp, Goose, Antigravity's `agy` | the agent and its child processes use CPU; Claude Code, Codex and Pi also by session file activity |
| Local models | Ollama, LM Studio, llama.cpp server | the server uses GPU or CPU |
| Editors | VS Code, Cursor, Windsurf, Antigravity, Kiro, Zed | the editor's agent processes work |
| Watched programs | any program you add | it runs |

Only the agents you select in Settings › Agents can keep the Mac awake. Thresholds and caveats:
[How CamLid sees agents](docs/agent-detection.md).

## Install

Requires **macOS 14 or later on Apple silicon**. CamLid has no Apple Developer ID, so macOS blocks the first launch.
You do these steps once.

1. Download `CamLid-<version>-macos-arm64.zip` from the
   [latest release](https://github.com/vdqvinh2004/cam-lid/releases/latest).
2. Unzip it and drag **CamLid.app** to **Applications**.
3. Open CamLid. macOS says it cannot verify the app: click **Done**, not *Move to Trash*.
4. Open **System Settings › Privacy & Security**, scroll down, click **Open Anyway** next to CamLid and confirm with
   your password. CamLid opens.

<details>
<summary>Or clear the block in Terminal</summary>

```sh
xattr -dr com.apple.quarantine /Applications/CamLid.app
```

</details>

<details>
<summary>Check the download first (recommended: CamLid installs a root helper)</summary>

Each release's notes list the zip's SHA-256 and the code hashes of the app, helper and CLI.

```sh
shasum -a 256 ~/Downloads/CamLid-*-macos-arm64.zip                 # must match the release notes
codesign -dv --verbose=2 /Applications/CamLid.app 2>&1 | grep Authority   # Authority=CamLid Release Signing
```

</details>

**Updates** install from *Settings › Updates*, checked against the same certificate, so you do not repeat these steps.

### Quick start

1. Click the CamLid icon in the menu bar.
2. Settings › Closed Lid: **Install helper…**, then turn on **Keep awake with the lid closed**.
3. Settings › Agents: pick the agents that may keep the Mac awake.
4. In the Dashboard, click **Auto** or **Timed**. Click it again to stop.

**Remove helper…** in Settings › Closed Lid (or `sudo camlid helper uninstall`) restores the sleep setting first.

## Command line

The `camlid` tool ships in the app and talks to it over a local socket:
`sudo ln -s /Applications/CamLid.app/Contents/Helpers/camlid /usr/local/bin/camlid`.

```sh
camlid commands                     # every command, flag and refusal reason
camlid status --json
camlid start --mode auto
camlid start --mode timed --duration 45m
camlid run -- make build            # awake while this command runs
camlid hold --pid 4242              # awake while a running process lives
camlid diagnose                     # why is my Mac awake?
camlid stop
```

Shortcuts actions and `camlid://start?mode=auto`, `camlid://stop`, `camlid://toggle` links do the same. A link never
changes a setting or replaces a running session. AI agents can learn the CLI from an opt-in skill file
(Settings › Agents › CamLid skill).

## Privacy

- History stays on the Mac (14 days or 20 MiB): mode changes, safety stops and agent states. Never prompts, code or
  transcripts.
- The only network use is the update check to GitHub (when you click, or daily if you turn it on), and phone alerts if
  you turn them on ([ADR 0007](docs/adr/0007-opt-in-phone-alerts.md)).
- Accessibility is asked for only if you pick VS Code, to read its chat's Cancel button label.

## Build from source

Requires Xcode 27 (Swift 6.4, macOS 27 SDK).

```sh
xcodebuild -project CamLid.xcodeproj -scheme CamLid -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/CamLidBuild" CODE_SIGNING_ALLOWED=NO build
swift test --package-path Packages/CamLidCore      # and the other packages in Packages/
```

An ad-hoc build changes the code hash, so click **Reinstall helper…** after each one. For a stable signature, run
`scripts/make-signing-identity.sh` once, then `CAMLID_SIGN_IDENTITY="CamLid Release Signing" scripts/release.sh`.

## Limitations

- Closed lid is qualified on one Mac model and macOS build.
- Terminal agent activity is an estimate: a model thinking silently can look idle
  ([accuracy](docs/agent-detection.md#accuracy)).
- Another keep-awake app that resets the sleep setting interrupts closed lid; Settings › Closed Lid warns about it.
- Apple silicon only.

## Documentation

[Closed lid](docs/closed-lid.md) · [Agent detection](docs/agent-detection.md) · [Specs](specs/README.md) ·
[Decisions](docs/adr) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

## License

MIT, see [LICENSE](LICENSE). Bundled agent marks remain their owners' trademarks
([TRADEMARKS.md](Packages/CamLidCore/Sources/CamLidApp/Resources/TRADEMARKS.md)).

---

<div align="center"><sub>
Part of the Cam apps: <b>CamLid</b> · <a href="https://github.com/vdqvinh2004/cam-notch">CamNotch</a> ·
<a href="https://github.com/vdqvinh2004/cam-face">CamFace</a>, built on <a href="https://github.com/vdqvinh2004/cam-kit">CamKit</a>.
</sub></div>
