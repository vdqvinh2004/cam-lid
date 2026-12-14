# How closed lid works

Keeping a closed Mac awake needs root, so CamLid installs a small helper (a LaunchDaemon) once, with your
administrator password ([ADR 0001](adr/0001-persistent-helper-and-strict-experimental-mode.md),
[spec 014](../specs/014-persistent-helper/spec.md)).

- **Standard (default)** sets the system `SleepDisabled` setting while a session runs and restores it afterwards.
- The helper only acts for a signed CamLid app whose signing certificate (or, for ad-hoc builds, exact code hash) it
  pinned at install ([ADR 0005](adr/0005-stable-signing-certificate-for-the-helper-pin.md)), holds a 30-second lease
  that the app renews every 10 seconds, and restores the setting when the lease lapses (app quit, crash or hang).
- An independent recovery job runs every 15 seconds and restores the setting if the helper itself is gone.
- A journal records what CamLid changed, so the setting is restored after a crash or restart.
- **Low Power Mode while closed on battery** (Settings › Closed Lid › Battery, on by default; `camlid config set
  lowPowerWhileClosed false` turns it off): while the lid is closed on battery, the helper turns on the battery
  profile's Low Power Mode if it is off, and turns it off again when the lid opens, the charger is connected or the
  session ends. If you had it on already, CamLid leaves it alone. It is journaled and restored like the sleep setting
  ([ADR 0008](adr/0008-helper-low-power-mode-while-closed.md)); a helper installed before it keeps working
  without it, and Activity says when a reinstall is needed.
- **Lock when the lid closes:** during a session that keeps the Mac awake with the lid closed, CamLid locks the screen
  as the lid closes. macOS does not do this by itself while the Mac stays awake (checked on 2026-12-03). If the
  screen does not lock within 2 seconds, the session stops and the Mac sleeps, which locks it. There is no setting
  ([spec 035](../specs/035-lid-close-lock-and-mute/lock-feasibility.md)).
- **Mute speakers when the lid closes** (Settings › Closed Lid, off by default; `camlid config set muteOnLidClose
  true`): while the lid is closed during a session, CamLid mutes the built-in speakers. It does not mute while an
  external display is connected or sound goes to headphones. When the lid opens or the session ends, it unmutes them
  only if it muted them and they are still muted. A mute you set yourself stays
  ([spec 035](../specs/035-lid-close-lock-and-mute/spec.md)).
- **Strict (experimental)** blocks only lid-close sleep, through a kernel setting that a restart clears, and is
  offered only on Macs that passed its trials ([ADR 0003](adr/0003-strict-mode-lid-only-on-the-persistent-helper.md),
  [spec 016](../specs/016-strict-lid-only/spec.md)).

Known conflict: another keep-awake app whose helper resets the sleep setting interrupts closed lid. While one is
running, Settings › Closed Lid warns about it.

## Battery heat

A Mac working in a bag heats its battery before thermal pressure rises, so the lid-closed session has its own battery heat stop. 45 °C held for 30 seconds stops the session; closed lid stays refused until the battery is below 40 °C. CamLid reads the battery from the first source this Mac has: the battery's own sensors, the `AppleSmartBattery` registry value, then the SMC battery keys, all without administrator rights. A Mac with none of them keeps closed lid, protected by macOS thermal state only; Settings › Closed Lid › Details and `camlid status` (`health.heatProtection`) say which. If the chosen sensor stops answering with the lid closed, the session stops. The helper (from helper version 3) also stops its hold at 45 °C held for 60 seconds, as a backstop if the app's rule does not act.
