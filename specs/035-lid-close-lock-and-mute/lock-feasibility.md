# Lock on lid close: what macOS does, and how CamLid could lock (spec 035 D1, T002)

Read on the owner's Mac (Mac17,3, macOS 27.0.1, build 26A434), 2026-12-03. Nothing was locked, muted or changed to
write this note.

## What macOS does today (D1, from the system log)

- **Screen lock setting:** "Require password: immediately" (`sysadminctl -screenLock status` reports
  `screenLock delay is immediate`).
- **Every lid close with sleep locks.** The unified log kept 13 days (2026-11-20 to 2026-12-03). Every lid close that
  led to "Clamshell Sleep" also logged a `loginwindow` lock request with reason 5, in the same second, and the screen
  read locked before the Mac slept. This happened 14 times in the 3 days read in full. The lock request follows
  loginwindow's "system will sleep" message (`SleepWakeCallback`, message `0xe0000280`).
- **No closed-lid session in the log.** In those 13 days, no lid close was followed by the Mac staying awake. The two
  that were not followed by a logged sleep (2026-11-20 17:01 and 2026-11-26 02:11) still locked at once. Their sleep
  was not in the log, so they settle nothing.
- **Still open:** with "Require password: immediately", the internal display turning off may lock the screen even
  without sleep. Without that setting it may not. Only an attended trial settles this (T001):
  1. Start a Standard closed-lid session.
  2. Close the lid for 1 minute.
  3. Open the lid. A password prompt means the Mac locked.

  CamLid's log query reads the result afterwards without anyone watching the screen. Look for
  `setScreenIsLocked: … setting to 1` near `Sending clamshell state closed: 1`.

## How CamLid could lock (T002)

| Option | Works with the lid closed and the Mac awake? | Notes |
|---|---|---|
| `pmset displaysleepnow` (public) | No, not reliably | It locks only through the "after display off" setting. With the lid closed the internal display is already off. |
| Starting the screen saver (public) | No | Same dependency, and nothing is on screen. |
| Posting Control-Command-Q as a key event | Yes | Needs the Accessibility permission. Fragile; it acts as a keystroke into whatever app is in front. |
| `SACLockScreenImmediate()` in `/System/Library/PrivateFrameworks/login.framework` (private) | Yes | The call behind the menu's Lock Screen command. Present on this macOS: checked with `dlopen` and `dlsym`, never called. Used by awake (Illyism) for this purpose. No permission needed. |

**Choice: `SACLockScreenImmediate`.** It meets each item the constitution requires for an undocumented mechanism:

- **Bounded:** it is called once per lid closing, only during a session that keeps the Mac awake with the lid closed,
  and only if the screen is not locked already.
- **Verification:** the session dictionary must report `CGSSessionScreenIsLocked` within 2 seconds. That is the same
  read `PhoneAlerts.screenLocked()` already uses.
- **Restoration:** there is nothing to restore. Locking is undone only by the user unlocking.
- **Unsupported path:** if the symbol is missing, or the screen is not locked within 2 seconds, the session stops with
  a reason code and the Mac sleeps. Sleep locks through the path the log shows above. This is D3.

The lock code is built only if T001 finds the Mac opening unlocked (D1).

## T001 result (2026-12-03, attended)

The trial ran on CamLid 0.5.2 as installed, with a timed closed-lid session in Strict mode (the owner's saved mode). The
helper lease was verified, the Mac was on battery at 44%, and "Require password" was set to immediately.

- The lid closed at 13:18:13 and opened at 13:24:49. The Mac did not sleep.
- `loginwindow` logged no lock request in that time.
- The owner opened the lid to the desktop with no password prompt.

**macOS does not lock when the lid closes while the Mac is kept awake, even with "Require password: immediately".** The
lock code is therefore built (D2, D3). Standard mode was not tried: it keeps the Mac awake through the sleep setting
rather than the lid bit, and neither path sends the "will sleep" message that triggers the lock.

## The lock call on this Mac (2026-12-03, attended)

A standalone program made the same call and read-back as `ScreenLock.lockNow` and `PhoneAlerts.screenLocked`, with the
lid open and the owner present:

- `SACLockScreenImmediate` returned 0.
- The screen read locked (`CGSSessionScreenIsLocked`) 0.14 s after the call, well within the 2 s limit.

What is still open for SC-002: the whole path with the lid closed, run by a release build that the helper accepts.
