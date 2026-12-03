# Feature Specification: Closed lid without an administrator password (research)

**Status:** In progress. Research approved by the owner on 2026-12-02 (competitor review item 20). E7, E8 and a partial E6 ran
on 2026-12-03 ([research.md](research.md)); E5 and D2 are still to run. No product change until the go/no-go in D5.

## Question

Can CamLid keep a closed Mac awake for a user who never installs the root helper, with the same safety promises: a
lease that ends when the app stops, restoration after a crash, and sleep when the session ends with the lid closed?

## What is already known (CamLid's own research)

From [strict-lid-mechanism-2026-10-31](../../docs/research/strict-lid-mechanism-2026-10-31.md), on Mac17,3 / 26A434:

- Selector 12 (`kPMSetClamshellSleepState`) needs no privilege. Experiment E1: an unprivileged process set the bit,
  and the Mac stayed awake with the lid closed for 80 seconds with `SleepDisabled` at 0.
- The bit is kernel memory only, so a restart clears it. Clearing it with the lid closed makes the kernel sleep the Mac.
- E4: the bit outlives the process that set it (SIGKILL). An unprivileged clear from another process restored lid
  sleep, and the Mac slept 5 seconds later.
- Open risks: powerd can clear the bit on display changes and on dark-to-full wakes (E5, not run); there is no
  read-back; it is undocumented and may change in any macOS update.
- Strict today runs this bit inside the root helper (ADR 0003). Per that research, the helper is needed for recovery,
  not for the write.

## Evidence from other projects (their documentation, not verified here)

- Clamshell: "no sudo, no privileged helper, no kernel extension" for its core; arms by holding Option while closing
  the lid (needs a lid-angle sensor) or from the menu bar; optional modules use a helper approved in Login Items. It
  does not name its mechanism.
- StillOn: "uses an undocumented lid interface", Fn while closing.
- Amphetamine Enhancer's CDMManager clears the same selector from an ordinary app.

## Decisions

- **D1. Candidate design.** "Strict without the helper": the app sets selector 12 and holds an expiring idle assertion,
  as the helper's `LidOnlyLeaseMechanism` does today. Recovery comes from a user LaunchAgent registered with
  `SMAppService.agent`. It needs no password, and the user can see and switch it off in System Settings › Login Items.
  The agent clears the bit when the app's lease lapses (30 seconds), the same lease as today. *To be tested.*
- **D2. Observation of Clamshell.** Observe only from outside, with the owner's approval and a trial copy, without
  decompiling: `pmset -g log`, `pmset -g assertions`, `ioreg` root-domain properties and `log stream` for powerd while
  it is armed and while the lid closes. Clean-room rule as in spec 023: behaviour only, no code or assets.
- **D3. Remaining experiments, each attended and approved at the time.**
  - E5: connect and remove a display, and run a dark wake followed by a full wake, during a hold.
  - E6: a 30-minute hold on battery.
  - E7: SIGKILL the app, then measure how long the LaunchAgent takes to clear the bit and the Mac to sleep.
  - E8: SIGKILL the app and the LaunchAgent together, then check whether the Mac sleeps on idle with the bit set, and
    after how long.
- **D4. Product shape if it goes.** A third closed-lid choice, offered only on Macs that passed D3, under the same
  "tested Mac" rule as Strict. Standard and Strict with the helper stay. The UI says plainly that recovery depends on a
  user agent the user can switch off.
- **D5. Go/no-go.** Go only if E5–E7 show the bit is either kept, or its loss is detected and the session ends with a
  reason; recovery after an app kill is within 45 seconds; and E8 shows the Mac does not stay awake without limit. Any
  other result is recorded as no-go, as spec 019 T071 recorded its gate.
- **D6. Result so far (2026-12-03).** E7: the Mac slept 28.3 s after the probe was killed. E8 (probe and agent killed
  together): launchd restarted the agent, and the Mac slept after 26.6 s. With the agent switched off as well (E8b,
  beyond D3), the Mac stayed awake until the bit was cleared by hand 5 minutes later: powerd treats the display as on
  while the bit is set, and other apps' assertions block idle sleep. So D1 must also check the agent is enabled before
  setting the bit and on every tick, and end the session if it is not. E6 on battery: the bit held for 22 min 37 s
  with no sleep and the battery at 32 °C or less; the owner accepted this without the last 7 minutes. Go/no-go waits for E5.

## Deliverables

- [research.md](research.md): method, D2 observations, E5–E8 tables, decision. It lives in this folder so git tracks it.
- If go: a new product spec (not this one) and an ADR amending ADR 0001 and ADR 0003.

## Out of scope

Shipping anything. Private entitlements (`kIOPMAssertOnLidCloseEntitlement`). Kernel extensions. Decompiling any app.
