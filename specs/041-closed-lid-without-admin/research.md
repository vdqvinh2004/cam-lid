# Closed lid without an administrator password: experiments (spec 041)

Run on the owner's Mac (Mac17,3, macOS 27.0.1, build 26A434) on 2026-12-03, attended. E7 and E8 ran on AC, E6 on battery. Settings:
system sleep after 1 minute, display sleep after 30 minutes, no external display. The owner approved the lid-open dry
run, E7, E8 and then E6. E5 and D2 were not approved and were not run.

## Method (T001)

A scratch probe, never shipped and now removed, did what D1 describes:

- `lidprobe hold <s>` set selector 12 (`kPMSetClamshellSleepState`) from an ordinary user process. It held a
  `PreventUserIdleSystemSleep` assertion with a 36-second timeout, and every 10 seconds renewed that assertion and
  touched a lease file.
- `lidprobe agent` ran from a throw-away user LaunchAgent (`RunAtLoad`, `KeepAlive`). Every 2 seconds it checked the
  lease: older than 30 seconds meant the owner was gone, so it cleared the bit.
- Each experiment script started a hold, waited for the lid to close, and 10 seconds later killed according to the
  variant. A watchdog cleared the bit 5 minutes after the kill, whatever happened.

Times come from the probe's log and from powerd in the unified log.

## Results

| Run | What was killed | Lid | Agent cleared the bit | Mac slept ("Clamshell Sleep") | Kill to sleep |
|---|---|---|---|---|---|
| Dry run | hold (SIGKILL) | open | 29 s after the kill (lease 30.9 s old) | (lid open) | — |
| E7 | hold (SIGKILL) | closed 14:21:32.8 | 14:22:06.3 (lease 31.4 s old) | 14:22:11.3 | **28.3 s** |
| E8a | hold and agent (SIGKILL together) | closed 14:47:50.6 | 14:48:21.6, by the agent launchd restarted 0.9 s after the kill (lease 30.3 s old) | 14:48:26.6 | **26.6 s** |
| E8b | agent removed (`launchctl bootout`), then hold SIGKILLed | closed 14:52:20.9 | never: no agent | only when the watchdog cleared the bit at 14:57:31 | **no sleep in 5 min** |

### E7 and E8a: recovery works and is within the 45-second limit

Clearing the bit with the lid closed sleeps the Mac 5 seconds later, as E4 found in October. The time from kill to
sleep is the 30-second lease, up to 2 seconds of agent polling, and those 5 seconds. Killing the agent with the app
does not matter: `KeepAlive` restarts it within a second, and the lease file still shows the app is gone.

### E8b: with no agent, idle sleep does not end the hold

The Mac stayed awake with the lid closed for the whole 5 minutes until the watchdog cleared the bit, although the
system sleep timer is 1 minute and the probe's own assertion died with it. What held it, from `pmset -g log` at the
clear:

- powerd's own `PreventUserIdleSystemSleep` "Prevent sleep while display is on". With the bit set and the lid closed,
  powerd still treats the display as on. It logged "Turning off display for Clamshell Sleep" only when the bit was
  cleared. So the display sleep timer (30 minutes here) comes before any idle sleep.
- Assertions from other apps: about 20 coreaudiod `PreventUserIdleSystemSleep` contexts, open since the lid opened at
  14:51:28, and a desktop automation tool's `PreventUserIdleDisplaySleep` from 14:53:48. Any such assertion extends the hold for as long
  as it lasts.

**So the bound in the worst case is not idle sleep.** It is at least the display sleep timer, and has no limit while
any other app holds an idle assertion. Only the agent, the app or a restart clears the bit (a restart clears it: E6 of
the October research).

E8b is wider than D3's E8, which kills the app and the agent together (E8a). It is the case where the user switches the
agent off in Login Items while a hold is running, and then the app dies before it notices.

## E6: closed-lid hold on battery (partial: 22 min 37 s of the 30)

A hold with the agent running. The lid closed at 15:16:25 with the charger removed. A runner logged every 30 seconds
and would have ended the hold at 45 °C. The owner opened the lid at 15:39:02, before the 30 minutes.

| Measure | Result |
|---|---|
| Time closed on battery | 22 min 37 s (1,357 s) |
| Sleeps, dark wakes | none (`pmset -g log`, powerd) |
| Bit lost by powerd | no: the hold ran every 30 s throughout, and powerd logged no clamshell sleep until the lid opened |
| Battery charge | 90% at the start and at the end (about 0.7 A drawn at the end) |
| Battery temperature (SMC `TB0T`–`TB2T`, hottest) | 31.6 °C at the start, 32.0 °C at most, 30.8 °C at the end |
| End | the runner saw the lid open and ended the hold (SIGTERM cleared the bit) |

On battery, nothing in powerd cleared the bit or slept the Mac in those 22 minutes, and the Mac stayed cool. The
owner accepted this as E6 on 2026-12-03 and did not want the remaining 7 minutes run. A hold ending by itself with
the lid closed on battery was not seen.

## What this means for D1

- The app must check that its agent is enabled (`SMAppService.agent` status) before it sets the bit and on every tick
  of a hold. If the agent is not enabled, it clears the bit and ends the session with a reason. Then E8b needs both the
  agent switched off and the app killed within one tick.
- A forced logout ends the user's LaunchAgents with the app. If the app is killed before it clears the bit, nothing
  clears it until restart. Not tested.

## Not run

- **E5** (display connect and remove; dark wake, then full wake): there is no external display, and it was not
  approved this time. It is the open risk named in October: powerd may clear the bit by itself.
- **D2** (observing another app from outside): not approved this time.

## Go/no-go (D5): not decided

| D5 condition | Result |
|---|---|
| E5–E7: the bit is kept, or its loss is detected and the session ends with a reason | E7 met. E6: kept for 22 min 37 s on battery, accepted by the owner. **E5 not run.** |
| Recovery after an app kill within 45 seconds | **Met:** 28.3 s (E7), 26.6 s (E8a). |
| E8: the Mac does not stay awake without limit | **Met for E8 as written** (E8a: 26.6 s). **Not met** when the agent is switched off (E8b), which the app must guard as above. |

Nothing found so far rules the design out. It cannot be called go until E5 has run.
