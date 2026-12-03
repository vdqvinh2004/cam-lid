# CamLid

A native macOS menu bar app that keeps a Mac awake with the lid closed while AI coding agents work, and lets it
sleep when they are done.

**Status: signed with the project's own release certificate, not notarized by Apple, tested on one Mac.** Closed-lid operation has passed attended trials on
Mac17,3 with macOS build 26A434 only ([trial record](specs/014-persistent-helper/g2-trial.md)). On any other model or
macOS build it stays off unless you explicitly choose "Allow on this untested Mac" in Settings › Closed Lid. Releases are
signed with a self-signed certificate, not an Apple Developer ID, and not notarized ([why](docs/adr/0004-distribution-through-github-releases.md)).

## Download

Get `CamLid-<version>-macos-arm64.zip` from the [Releases](https://github.com/vdqvinh2004/cam-lid/releases) page
(Apple silicon, macOS 14 or later). Each release's notes list the zip's SHA-256, the certificate fingerprint, the helper
version and the code hashes of the app, its root helper and its command-line tool; check them before you run it.

1. Unzip it and move **CamLid.app** to `/Applications`.
2. macOS refuses the first launch because the app is not notarized. Open it once, then *System Settings › Privacy &
   Security › Open Anyway*, or run `xattr -dr com.apple.quarantine /Applications/CamLid.app`.
3. Continue with [Install and use](#install-and-use).

Updating: *Check for Updates…* asks GitHub for the newest release when you click it and opens the Releases page. Settings
› General can also check once a day (off by default). The check itself downloads nothing, and nothing is downloaded or installed unless you click *Update to <version>*. If a session is running, CamLid asks before it stops the session for the restart, and stops it only after the download and checks have passed. A release is signed with CamLid's own certificate, so the installed helper keeps
working with the new app; CamLid asks you to reinstall the helper only when the helper itself changed, and the release
notes say so. An app you sign ad hoc yourself needs **Reinstall helper…** after every rebuild.

## What it does

- **Auto** keeps the Mac awake while the agents you selected are working, then waits for "Sleep when done" and lets
  the Mac sleep. **Timed** keeps it awake for a chosen time, or until you stop it when you pick Infinite. Battery and
  thermal safety stops still apply.
- **Agents are observed from outside only** ([ADR 0002](docs/adr/0002-observer-only-agent-activity.md)). CamLid
  installs no hooks, plugins or wrappers and never edits an agent's configuration.
  - Orca: read-only `orca` CLI status of its panes.
  - Terminal agents: Claude Code, Codex, OpenCode, Freebuff, Codebuff, Pi, Copilot CLI, Gemini CLI, Qwen Code, Cursor
    CLI, Kiro CLI, Droid, Crush, Auggie, Continue CLI, Kilo Code CLI, Cline CLI, OpenHands, Mistral Vibe, Aider, Amp,
    Goose and Antigravity's `agy`. Working or idle is estimated from the CPU activity of the agent and its child
    processes, shown as "(estimated)" ([spec 015](specs/015-agent-activity-observer/spec.md)). The threshold was
    measured for Claude Code, Codex and OpenCode; the others use the same threshold, unmeasured. CPU in an agent's
    first 25 seconds after launch is not counted as work. Only agents you select in Settings › Agents can keep the
    Mac awake.
  - Claude Code, Codex and Pi also count as working for a moment after they write their own session file. CamLid
    reads only the file's modification time, never its contents
    ([spec 037](specs/037-agent-signal-accuracy/calibration.md)). Activity shows which signal decided "working":
    CPU, GPU, session files or chat panel.
  - Local models: Ollama, LM Studio and llama.cpp server (`llama-server`) are judged by the GPU time of the server and
    its child processes, as well as by CPU. The GPU time is read from the I/O Registry, which needs no permission. This
    was measured with Ollama only.
  - An agent run in an IDE's integrated terminal (VS Code, Cursor, JetBrains, Zed…) is a terminal agent and counts under
    its own name.
  - An IDE's own agent shows as a chip of that IDE (VS Code, Cursor, Windsurf, Antigravity). The Claude Code and Codex
    extensions start their CLI with no terminal under the editor's helper process, and VS Code's built-in Copilot runs as
    `copilot-runtime`; CamLid counts such a process, and its CPU, for the IDE
    ([ADR 0002](docs/adr/0002-observer-only-agent-activity.md), amendment 2026-11-28). It was checked on a real VS Code
    1.148 with the Claude Code extension, idle only; Cursor, Windsurf and Antigravity use the same rule on their helper
    names and were not checked on a real install.
  - Agent panels that run inside the editor's own process (Copilot Chat, Cursor's agent, Windsurf Cascade, Cline and Roo
    in the editor) have no process of their own. For VS Code, Cursor, Devin (Windsurf), Kiro and Zed, CamLid samples the CPU
    of the editor's application and its helpers (not of what runs under them) as that editor's activity. It is an
    estimate that also rises while the editor does other work, and each editor has its own threshold (0.10 for VS Code
    and Kiro, 0.15 for Cursor, Devin and Zed). Seen end to end on real installs: a VS Code Copilot Chat answer took the
    editor from 0.00 to 0.35–0.47 of a core and the chip read "working" about 6 seconds later, then "idle" about 45
    seconds after the answer ended; a Cursor agent answer 0.25–0.6; a Devin local-agent answer 0.35–0.79 (its own
    `devin acp` processes stayed near 0); a Zed agent answer with a ChatGPT subscription 0.28–0.39, with no other
    process. Kiro's answer showed only a few seconds at 0.07–0.29, close to its threshold, so a short answer there can
    be missed. Like every agent, an editor holds the Mac awake only if you select it in Settings › Agents.
  - **VS Code can also be read more exactly, with the Accessibility permission.** While Copilot writes an answer, the
    chat shows a Cancel button (seen on VS Code 1.148, English); when CamLid sees it, VS Code counts as working at once,
    before its CPU shows it. In tests the button appeared as the prompt was sent and went when the answer ended; a wait
    on the network with low CPU was not seen. CamLid asks for Accessibility only while VS Code is selected in
    Settings › Agents, never at launch, and says what it is for there. It reads the role and description of buttons in
    VS Code's window, no text, titles or values, and clicks nothing. To let it, CamLid switches on VS Code's accessibility
    tree (as a screen reader does; it stays on until VS Code restarts), which cost VS Code about 0.01 of a core in a
    test. Without the permission, or in another language, the CPU estimate above is used.
  - An agent started inside Orca's terminal is counted as Orca's, not under its own name; run it outside Orca to see it
    under its own name.
  - Watched programs: optional rules that keep the Mac awake while a given program runs.
- **Music and audio.** Music sources you turn on in Settings › Agents keep Auto awake while they play. **Any audio** (off by
  default) does the same for any other app that plays sound: the hold starts after three seconds of output and ends a minute
  after the sound stops. Activity names the app.
- **Language.** English or Tiếng Việt in Settings › General › Language, following macOS by default. The About window is in the menu.
- **Safety stops** on low battery, high thermal pressure, unplugged charger (unless "Allow on battery" is on),
  sustained CPU load (optional) and session time limits. Missing readings never count as healthy. Thermal rule (the
  app and the helper use the same one): Fair is fine, Serious stops after 30 seconds without a break, Critical or an
  unknown reading stops at once. A stop names its cause in the menu, in Activity and in `camlid status`.
- **Battery heat stop with the lid closed** (a Mac working in a bag heats its battery before thermal pressure rises).
  45 °C held for 30 seconds stops the session; closed lid stays refused until the battery is below 40 °C. CamLid reads
  the battery from the first source this Mac has: the battery's own sensors, the `AppleSmartBattery` registry value,
  then the SMC battery keys, all without administrator rights. A Mac with none of them keeps closed lid, protected by
  macOS thermal state only; Settings › Closed Lid › Details and `camlid status` (`health.heatProtection`) say which.
  If the chosen sensor stops answering with the lid closed, the session stops. The helper (from helper version 3) also
  stops its hold at 45 °C held for 60 seconds, as a backstop if the app's rule does not act.
- **Pause** (Dashboard, status menu, `camlid pause`): for 30 minutes, 1 hour or until resumed, the session holds
  nothing, so the Mac sleeps as usual. It resumes by itself at the end (after a wake if the Mac slept), only if a start
  would be allowed then. A pause does not extend a Timed session.
- **Session summary.** When a session ends, Activity gets one row: mode, duration, time with the lid closed, battery
  used (on battery), agents seen, pauses and why it ended. A session cut short by a crash gets its row at the next
  launch, marked "ended by recovery".
- **Notifications and early warnings** (Settings › General › Notifications, each category off until you turn it on):
  work finished or failed, safety stops, recovery problems, and warnings before a stop: the battery within 5 points of
  its minimum, a Timed session (longer than 20 minutes) 10 minutes before it ends, the battery at 42 °C. Each warning
  comes once per session. Notifications name the agent and the reason. The same notices can reach your phone through
  ntfy or a Telegram bot (see Privacy).
- **When a session ends with the lid closed, the Mac sleeps** (unless an external display is connected).
- **Lid open.** A session keeps the Mac awake while the lid is open, through a verified power assertion, without the
  helper. The closed-lid option still needs the helper.
- **Shortcut ⌃⌥⌘K** starts or stops Auto from any app. It needs no Accessibility permission.

## How closed lid works

Keeping a closed Mac awake needs root, so CamLid installs a small helper (a LaunchDaemon) once, with your
administrator password ([ADR 0001](docs/adr/0001-persistent-helper-and-strict-experimental-mode.md),
[spec 014](specs/014-persistent-helper/spec.md)).

- **Standard (default)** sets the system `SleepDisabled` setting while a session runs and restores it afterwards.
- The helper only acts for a signed CamLid app whose signing certificate (or, for ad-hoc builds, exact code hash) it
  pinned at install ([ADR 0005](docs/adr/0005-stable-signing-certificate-for-the-helper-pin.md)), holds a 30-second lease
  that the app renews every 10 seconds, and restores the setting when the lease lapses (app quit, crash or hang).
- An independent recovery job runs every 15 seconds and restores the setting if the helper itself is gone.
- A journal records what CamLid changed, so the setting is restored after a crash or restart.
- **Low Power Mode while closed on battery** (Settings › Closed Lid › Battery, on by default; `camlid config set
  lowPowerWhileClosed false` turns it off): while the lid is closed on battery, the helper turns on the battery
  profile's Low Power Mode if it is off, and turns it off again when the lid opens, the charger is connected or the
  session ends. If you had it on already, CamLid leaves it alone. It is journaled and restored like the sleep setting
  ([ADR 0008](docs/adr/0008-helper-low-power-mode-while-closed.md)); a helper installed before it keeps working
  without it, and Activity says when a reinstall is needed.
- **Lock when the lid closes:** during a session that keeps the Mac awake with the lid closed, CamLid locks the screen
  as the lid closes. macOS does not do this by itself while the Mac stays awake (checked on 2026-12-03). If the
  screen does not lock within 2 seconds, the session stops and the Mac sleeps, which locks it. There is no setting
  ([spec 035](specs/035-lid-close-lock-and-mute/lock-feasibility.md)).
- **Mute speakers when the lid closes** (Settings › Closed Lid, off by default; `camlid config set muteOnLidClose
  true`): while the lid is closed during a session, CamLid mutes the built-in speakers. It does not mute while an
  external display is connected or sound goes to headphones. When the lid opens or the session ends, it unmutes them
  only if it muted them and they are still muted. A mute you set yourself stays
  ([spec 035](specs/035-lid-close-lock-and-mute/spec.md)).
- **Strict (experimental)** blocks only lid-close sleep, through a kernel setting that a restart clears, and is
  offered only on Macs that passed its trials ([ADR 0003](docs/adr/0003-strict-mode-lid-only-on-the-persistent-helper.md),
  [spec 016](specs/016-strict-lid-only/spec.md)).

Known conflict: [other app]'s helper resets the sleep setting and interrupts closed lid. While [other app] is running,
Settings › Closed Lid warns about it.

## Requirements

- macOS 14 or later on Apple silicon. Closed-lid tests so far: Mac17,3 with macOS build 26A434 (see Status above).
- Xcode 27 (Swift 6.4, macOS 27 SDK) to build it yourself.

## Build

```sh
xcodebuild -project CamLid.xcodeproj -scheme CamLid -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$HOME/CamLidBuild" \
  CODE_SIGNING_ALLOWED=NO build
ditto "$HOME/CamLidBuild/Build/Products/Release/CamLid.app" /Applications/CamLid.app
```

The build signs the app and its embedded helper ad hoc. To sign with a stable certificate instead (so rebuilds and
updates keep the installed helper), run `scripts/make-signing-identity.sh` once, then
`CAMLID_SIGN_IDENTITY="CamLid Release Signing" scripts/release.sh`. Without that variable the script refuses to build;
`scripts/release.sh --adhoc` makes a local test build named `-ADHOC`, not for publication. `project.yml` is the XcodeGen source
(`xcodegen generate` after changing targets).

Tests, one command per package:

```sh
swift test --package-path Packages/CamLidCore
swift test --package-path Packages/CamLidPowerHelper
swift test --package-path Packages/CamLidPowerWire
swift test --package-path Packages/LidRecoveryJournal
swift test --package-path Packages/LidNativeAdapter
swift test --package-path Packages/LidRecoveryBroker
```

## Install and use

1. Open `/Applications/CamLid.app`; its icon appears in the menu bar.
2. Settings › Closed Lid: click **Install helper…**, enter your password, then turn on **Keep awake with the lid
   closed**. Details shows this Mac and whether it was tested.
3. Settings › Agents: select the agents that may keep the Mac awake.
4. In the menu bar Dashboard, click **Auto** or **Timed**. Click the active mode again to stop.

A release signed with the project's certificate keeps the installed helper working; the release notes say when a helper
reinstall is needed. An ad-hoc local build changes the app's code hash, so click **Reinstall helper…** after each such
build. To remove the helper (restoring the sleep setting first), click **Remove helper…** or run
`sudo camlid helper uninstall`.

## Command line

The `camlid` tool talks to the running app over a same-user local socket. It ships inside the app; put it on your
PATH with `sudo ln -s /Applications/CamLid.app/Contents/Helpers/camlid /usr/local/bin/camlid` (the quarantine flag must
be cleared first, see Download).

```sh
camlid commands                 # every command, its flags, reply fields and refusal reasons (start here)
camlid status --json            # state, agents, health, helper lease
camlid start --mode auto        # same path as the Dashboard; refuses with a reason code
camlid start --mode timed --duration 45m --replace   # switch a running session; durations need a unit
camlid start --mode timed --until 18:30   # end at the next 18:30 local time (still capped by the session limit)
camlid session duration 2h      # change a running Timed session's timer; +15m / -15m adds or takes away
camlid pause --for 30m          # hold nothing for 30m or 1h (or --until-resumed); the Timed end does not move
camlid resume                   # hold again, if a start would be allowed now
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

### Shortcuts and links

CamLid offers Shortcuts actions, also in Spotlight: Start Auto Session, Start Timed Session (minutes, or until a time),
Stop Session, Adjust Session Time, Pause Session, Resume Session and Get CamLid Status. Use them in Shortcuts automations
(when you join a Wi-Fi network, at a time of day, when a Focus starts) to start and stop CamLid without a built-in
trigger engine. They go through the same checks as `camlid`.

Any app or script can open a `camlid://` link: `camlid://start?mode=auto`, `camlid://start?mode=timed&minutes=45`
(or `hours=2`, or `until=18:30`), `camlid://stop` and `camlid://toggle`. Because any web page can open a link, a link
never changes a setting, never asks for the lid to stay closed, never replaces a running session, and never asks for
longer than the session limit. Refused links are recorded in Activity with the reason. Activity and `camlid status`
show where each session was started from: CamLid, the command line, Shortcuts or a link.

`camlid commands` is the authoritative list. Contracts: [CLI v1](specs/003-native-foundation/contracts/cli.md) and
[CLI v0.3](specs/031-cli-parity/contracts/cli-v0.3.md).

AI agents can learn the command from a skill file. Settings › General › *Let AI agents
use CamLid* writes that one file, `~/.agents/skills/camlid/SKILL.md`, in your home folder, where agents on this Mac can read
it. Turning it off removes it again unless you have
changed it. It is off by default; CamLid never writes it at launch.

## License

MIT, see [LICENSE](LICENSE). The agent marks bundled for identification remain the trademarks of their owners
([TRADEMARKS.md](Packages/CamLidCore/Sources/CamLidApp/Resources/TRADEMARKS.md)); the license does not cover them.
CamLid has no third-party code dependencies.

## Privacy

History stays on the Mac (14 days or 20 MiB). It records mode changes, safety stops and agent states, never prompts,
code or transcripts. Exports replace session IDs with salted pseudonyms and keep only the provider kind. The network use is the update check: one request to GitHub's public releases API, with no account, cookies or system
profile, when you click *Check for Updates…* or, if you turn on the daily check (off by default), once a day. From 0.3 on, the download of a release from GitHub happens only when you click *Update to <version>*. The agent
skill writes a file on your Mac and sends nothing. The music and audio holds read only whether an app is producing
sound, never its content, and need no new permission. Only if you select VS Code in Settings › Agents does CamLid ask for
Accessibility, to find the Cancel button of its chat; it reads button labels, never text.

Phone alerts (Settings › General › Phone alerts, or `camlid alerts`) are off by default. If you turn on ntfy or a
Telegram bot, CamLid sends the text of each notification you chose (agent names and the reason, never paths, projects,
prompts or session IDs) and the battery percent, over HTTPS, to that service only, at most 20 an hour, and by default
only while the lid is closed or the screen is locked. The topic and tokens stay in your Keychain. See
[ADR 0007](docs/adr/0007-opt-in-phone-alerts.md).

## Project documents

- [Specs by milestone](specs/README.md) with tasks and status.
- Decisions: [ADR 0001](docs/adr/0001-persistent-helper-and-strict-experimental-mode.md),
  [ADR 0002](docs/adr/0002-observer-only-agent-activity.md),
  [ADR 0003](docs/adr/0003-strict-mode-lid-only-on-the-persistent-helper.md),
  [ADR 0004](docs/adr/0004-distribution-through-github-releases.md),
  [ADR 0005](docs/adr/0005-stable-signing-certificate-for-the-helper-pin.md),
  [ADR 0006](docs/adr/0006-command-wrapper-amends-observer-only.md),
  [ADR 0007](docs/adr/0007-opt-in-phone-alerts.md),
  [ADR 0008](docs/adr/0008-helper-low-power-mode-while-closed.md).
- [Security policy](SECURITY.md) and [contributing](CONTRIBUTING.md); `scripts/release.sh` builds a release.
- [Constitution](.specify/memory/constitution.md).

## Limits

- Qualified on one Mac model and macOS build; other combinations are untested.
- Agent activity for terminal agents is an estimate: a model thinking silently for a long time can look idle. Claude
  Code, Codex, OpenCode, Antigravity, Pi, Copilot CLI and Kiro CLI were measured while working on 2026-11-28 (Copilot has its own,
  lower threshold because it waits on the network); for the others only an idle agent was measured (signed out) and
  Codebuff read above the threshold, so a Codebuff left open may hold the Mac awake: deselect it in Settings › Agents
  if it does. A long answer from a network-bound agent such as Pi can show almost no CPU and look idle. The session-file
  signal covers a turn's steps and about the first 45 seconds of one answer, because these agents write between steps
  and not while an answer streams. Two Claude Code or Pi sessions in the same folder count each other's writes.
- Not notarized: macOS asks you to approve the first launch. From 0.3 on, an in-app update is checked against CamLid's own release certificate, not against Apple.
- Apple silicon only.
- No fan or charging control.
- The lid-open hold and `camlid run` were checked on one Mac only.
- Strict is experimental and offered only on tested Macs.
