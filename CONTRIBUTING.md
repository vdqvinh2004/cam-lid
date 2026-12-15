# Contributing

Thanks for looking. CamLid changes how a Mac sleeps, so changes are held to a high bar for safety, not for size.

## Build and test
```sh
swift test --package-path Packages/CamLidCore
swift test --package-path Packages/CamLidPowerHelper
swift test --package-path Packages/CamLidPowerWire
swift test --package-path Packages/LidRecoveryJournal
swift test --package-path Packages/LidNativeAdapter
swift test --package-path Packages/LidRecoveryBroker
xcodebuild -project CamLid.xcodeproj -scheme CamLid -configuration Release -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
```
CamLidCore uses [CamKit](https://github.com/vdqvinh2004/cam-kit), the Cam Group package shared with CamNotch and cam-face
(design components, menus, launch at login, language switch, About window, GitHub release updates). SwiftPM and Xcode
fetch it at the pinned version. CamKit is the standard (owner decision, 2026-12-15): CamLid follows its DESIGN.md like
every Cam app, uses its parts instead of its own, and `scripts/release.sh` runs its `check-source.sh` and `check-app.sh`.
Xcode 27 (Swift 6.4) is the canonical toolchain. `project.yml` is the XcodeGen source (`xcodegen generate` after
changing targets). An ad-hoc build changes the app's code hash, so click *Reinstall helper…* after installing one; a
build signed with the release certificate keeps the installed helper working.

## Rules that are not negotiable
- **Observer only.** CamLid never installs hooks, plugins or wrappers into an agent and never edits an agent's
  configuration ([ADR 0002](docs/adr/0002-observer-only-agent-activity.md)).
- **Unknown is not healthy.** A missing reading stops or refuses; it never counts as safe.
- **A change to the helper needs tests, and a trial if it changes what the Mac does.** The recipes are in
  [specs/014-persistent-helper/g2-trial.md](specs/014-persistent-helper/g2-trial.md) and
  [specs/016-strict-lid-only/tasks.md](specs/016-strict-lid-only/tasks.md).
- Keep the app's UI native (SwiftUI/AppKit, system controls, accessibility labels, light and dark).

## Qualifying another Mac
A Mac listed in `QualifiedSupportRows` can turn closed lid on directly. On any other Mac the user must first choose
"Allow on this untested Mac" in Settings › Closed Lid. If you have another model or macOS build, run the trial recipe
above on it (lid closed, app kill, helper kill, restart) and open an issue with the model (`sysctl hw.model`), the
build (`sw_vers -buildVersion`), and the logs it asks for. A row is added only after the owner reviews the results.

## Pull requests
Small and focused, with tests. Describe what the Mac does differently. Do not commit signed builds or QA archives.

## Releases
`scripts/release.sh` builds the release zip and its notes; the owner uploads it (see
[ADR 0004](docs/adr/0004-distribution-through-github-releases.md)).
