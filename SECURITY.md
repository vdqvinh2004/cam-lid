# Security policy

CamLid installs a small **root helper** (a LaunchDaemon) that changes the Mac's sleep settings, so a flaw in it matters
more than in an ordinary menu bar app. Please report problems privately.

## Reporting a vulnerability
Use either private channel:
- GitHub's private vulnerability reporting: **Security › Report a vulnerability** on the repository
  (<https://github.com/vdqvinh2004/cam-lid/security/advisories/new>).
- Email to vdqvinh2004@gmail.com.

Please do not open a public issue for a security problem. Include the version, what you did, and what happened. This is a one-person project: expect a first answer
within about a week.

## What is in scope
- The helper accepting a caller it should refuse. It is meant to obey only an app signed with the project's release
  certificate under the identifier `com.camlid.CamLid`, or, for an ad-hoc local build, only the exact code hashes it
  was installed with.
- A way to leave the sleep setting changed after a session, an app crash, a helper crash or a restart.
- The helper writing Low Power Mode other than as ADR 0008 allows: the AC profile, a value other than 0 or 1, without a
  lease, on the charger, with the lid open, over a value the user set, or left on after the session.
- The installer or uninstaller doing more than its fixed operations, or touching files it should not.
- The lock on lid close (spec 035) locking the screen other than once per lid closing during a session that keeps the
  Mac awake, or leaving a closed Mac unlocked. It calls the private `SACLockScreenImmediate` (the call behind the Apple
  menu's Lock Screen). If the screen does not read locked within 2 seconds, the session must stop so the Mac sleeps.
  The optional speaker mute touches only the built-in speakers' mute, and unmutes only what it muted.
- The music and audio holds reading anything but CoreAudio's per-process output flag (no audio content, no new permission).
- The VS Code chat reader doing more than it says. With the Accessibility permission, which CamLid asks for only while VS
  Code is selected in Settings › Agents and never at launch, it reads the role and description of buttons in VS Code's
  window to find the chat's Cancel button. It must read no text, title or value, take no screenshot and act on nothing.
  To read Chromium's tree it sets `AXManualAccessibility` on VS Code, a change to that app's state that lasts until VS Code
  restarts. Without the permission nothing of this runs.
- Anything that makes the app send data off the Mac (it should not; the requests are the update check, once a day unless you turn it off in Settings › Updates, or when you click, from 0.3 on the release download that you start with *Update to <version>*, and phone alerts if you turn on ntfy or Telegram).
- Phone alerts ([ADR 0007](docs/adr/0007-opt-in-phone-alerts.md)), off by default: anything sent besides the
  notification text and the battery percent, to anywhere but the service you set up, or over anything but HTTPS; the
  ntfy topic or token or the Telegram token or chat ID appearing outside the Keychain (in preferences, Activity, logs,
  diagnostics, exports, `camlid alerts status` or a command line); anything from the phone acting on the Mac.

## What the helper is meant to guarantee
It accepts a fixed set of operations (inspect, acquire, renew, release) from the pinned app only; it holds a 30-second
lease that the app renews every 10 seconds and restores the sleep setting when the lease lapses; an independent
recovery job restores it if the helper itself is gone; and a restart clears the Strict mechanism. Besides the sleep
setting it writes only the battery profile's Low Power Mode, to exactly 0 or 1, while a lease holds a closed Mac on
battery and the value was 0, and puts back only a value it wrote ([ADR 0008](docs/adr/0008-helper-low-power-mode-while-closed.md)).
The design is in [ADR 0001](docs/adr/0001-persistent-helper-and-strict-experimental-mode.md) and
[ADR 0003](docs/adr/0003-strict-mode-lid-only-on-the-persistent-helper.md); the trials that tested it are in
[specs/014-persistent-helper/g2-trial.md](specs/014-persistent-helper/g2-trial.md).

## Known limits
- Installing or removing the helper from Settings asks for your administrator password. As root, CamLid first copies
  `CamLid.app` into a folder only root can write, checks the copy with the system's `codesign` against the running app's
  own designated requirement (the release certificate, or the exact code hash of a local build), and runs the copy only
  if it matches. A program running as your user that changes `CamLid.app` before you approve is refused before any of
  its code runs (since 0.5.1). Two cases stay outside this check: an app that was already changed before you opened it,
  and `sudo camlid helper install` typed in Terminal, which runs the tool as root directly. Before either, check the app
  with `codesign --verify --deep --strict /Applications/CamLid.app` and compare its certificate with the one in the
  release notes (`codesign -d -r- /Applications/CamLid.app`).
- The helper trusts only the certificate it was installed with. An ad hoc build is trusted by its exact code hash, so
  each rebuild needs a reinstall.
- The local control socket accepts commands from programs running as your user, as designed. It refuses other users.

## Verifying a download
Releases are signed with the project's own certificate, not an Apple Developer ID, and are not notarized. Compare the
SHA-256 of the zip, the certificate fingerprint and the code hashes of the app and helper with the release notes
(commands are in each release), or build it yourself from the tagged commit.

## Supported versions
Only the newest release.
