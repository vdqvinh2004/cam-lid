# Feature Specification: Lock and optional mute when the lid closes during a closed-lid session

**Status:** Implemented 2026-12-03. SC-002 (lock) passed on 2026-12-03, attended, on the release-signed test build 0.6.0. SC-003 (mute) is still to check. From the competitor review of
2026-12-02 (items 4 and 13). Lock decided by the owner on 2026-12-02: always lock, with no setting to turn it off.

## Goal

A Mac kept awake with its lid closed is never left unlocked for the next person who opens it. Optionally, it does not
play sound from its own speakers while closed.

## Before this change

- During a closed-lid session the Mac does not sleep, so "require password after sleep" may never apply. Whether macOS
  locks the session when the lid closes and the internal panel turns off depends on the screen-lock setting. This has
  not been checked on this Mac.
- CamLid neither locks the screen nor changes audio output.

## Evidence from other projects (their documentation, not verified here)

- awake (Illyism): calls `SACLockScreenImmediate()` when `AppleClamshellState` turns closed.
- Clamshell: optional "Password After Close", "Quiet Close" (mute on close) and "Bluetooth Off While Closed" modules.
- KeepMacAwake: "mute on lid close", off by default, shown only on MacBooks, not applied while an external display is
  on, and audio the user muted stays muted.
- Keepresso: closed-lid speaker mute, restored when the lid opens.
- Night Crew "On Call": keeps the Mac awake with the lid shut and the screen locked.

## Decisions

- **D1. Check first.** Record on this Mac whether the session is locked when the lid is opened after a closed-lid
  session, with the default screen-lock setting and with "Require password: immediately". If macOS always locks, the
  lock part of this spec only records that and adds no code.
  **So far (2026-12-03, [lock-feasibility.md](lock-feasibility.md)):** "Require password" is set to immediately. Every
  lid close in the 13 days of system log was followed by sleep, and each one locked together with the sleep. No lid
  close kept the Mac awake, so the question stays open until the attended trial.
  **T001 (2026-12-03, Strict):** the lid stayed closed for 6.6 minutes with the Mac awake. Nothing was locked, and the
  lid opened to the desktop. The lock code is needed.
- **D2. Lock (owner decision).** If D1 finds the Mac can open unlocked, CamLid locks the screen as soon as it sees the
  lid closed during a closed-lid session. There is no setting. Settings › Closed Lid says so in one line.
- **D3. Lock mechanism.** Chosen by T002: `SACLockScreenImmediate`, with the screen-locked read-back
  ([lock-feasibility.md](lock-feasibility.md)). Public API first. A private call such as `SACLockScreenImmediate` needs the
  feasibility note that the constitution requires for undocumented mechanisms, and an unsupported-state path: if the
  lock call fails or is missing, the closed-lid session stops and the Mac sleeps, which locks through the normal path.
- **D4. Mute.** "Mute speakers when the lid closes" in Settings › Closed Lid, off by default. It mutes the default
  output only when that is the built-in speakers. It is not applied while an external display is connected. When the
  lid opens or the session ends, CamLid unmutes only if it muted and the device is still muted. *Recommended.*

## Requirements

- **FR-001** The lock runs within 2 seconds of the lid reading turning closed, only during a session that keeps the
  Mac awake with the lid closed (Standard or Strict). A lid-open session is unaffected: the Mac sleeps.
- **FR-002** Lock failure is handled as in D3 and recorded in Activity with a reason code.
- **FR-003** Mute and unmute follow D4. Mute ownership is journaled in the app's preferences, so an unmute after a crash
  happens at the next launch, and only if the device is still muted.
- **FR-004** Activity records "locked on lid close" and "muted/unmuted"; no window titles or app names.
- **FR-005** CLI parity (spec 031): `camlid config set muteOnLidClose true|false`; `camlid status` shows the lock and
  mute state.

## Success criteria

- **SC-001** D1 result recorded here, with the macOS build and the screen-lock setting.
- **SC-002** If lock code is built: on this Mac, close the lid during a Standard session, open it 1 minute later; the
  password prompt is shown. Attended.
- **SC-003** Mute: music playing on built-in speakers stops being audible on close and is audible again on open; with
  headphones connected nothing changes; a mute the user set stays. Attended.
- **SC-004** Unit tests for the ownership rule (unmute only what CamLid muted) and the external-display exclusion.

## As built (2026-12-03, lock)

- `AppCoordinator.driveLidLock` runs on each refresh (every second during a session).
- On the first refresh with the lid closed while the helper holds a session's lease, it calls `SACLockScreenImmediate`
  (`ScreenLock.lockNow`), unless the screen already reads locked. This happens once per closing.
- The screen must read locked (`CGSSessionScreenIsLocked`) within 2 seconds.
  - If it does, Activity records `lidCloseLocked`.
  - If not, the session stops as a safety stop (`lidLockFailed`, "The screen couldn’t be locked with the lid closed").
    The Mac then sleeps, and sleep locks it.
- Settings › Closed Lid says "When the lid closes, CamLid locks the screen." There is no setting.
- `camlid status` gives `lidClose.locks` and `lidClose.lockFailed`.

## As built (2026-12-03, mute)

- `LidMute.decide` and `AudioOutputMute` (CoreAudio).
- The output must be the built-in device with transport `bltn` and data source `ispk`, so headphones on the jack are
  never muted.
- An unreadable display list counts as an external display, so it never mutes.
- The device UID is written to preferences (`lidMuteOwnedDevice`) before muting, so a crash is put right at the next
  launch.
- It judges each output device once per closing and does not retry a failure on that device. A new output while the lid
  is still closed is judged again: headphones that disconnect (Bluetooth out of range, a cable pulled) hand the sound to
  the built-in speakers, which are then muted (`LidMuteTests.headphonesThatDisconnectWhileClosedHandOverToMutedSpeakers`).
- It unmutes on open, at the end of the session, or when the setting goes off, only if the device is still muted.
- Activity records `lidCloseMuted`, `lidOpenUnmuted`, `lidMuteFailed` and `lidUnmuteFailed`.
- `camlid status` shows `lidClose.muteEnabled` and `lidClose.muted`.

## Out of scope

Turning Bluetooth or Wi-Fi off. Locking when no session runs.
