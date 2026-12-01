# SKALA Changelog

---

## Session 5 — 2026-11-13 (v3.2)

Suite-wide notes are in `../REVIEW-2026-11-13.md`.

### Bug fix (High): `start` queued during exit switched the reactor back on
`controller.lua` — On exit the launcher sets `running=false` and commands the
reactor off, but the controller thread still finished its tick and ran any
queued command. A `start` arriving in that tick (late Colossus auto-start, a
START tap just before EXIT) turned the reactor on with nothing left running.
The loop now stops before `processCommands()` once shutdown has begun, clears
the queue, and commands the reactor off itself as its last act.

### Bug fix (High): Ctrl+C did nothing in headless mode
`skala.lua` — Ctrl+C is delivered as an `interrupted` event and `os.sleep()`
discards events. Headless mode now listens for it. The comms, watchdog and
alarm threads are also guarded, so a Ctrl+Alt+C that lands in one of them
shuts Skala down instead of silently killing that thread.

### Bug fix (Medium): stale no-output timer false-SCRAMed the next start
`controller.lua` — `_noOutputSince` was only reset while the reactor was
running. Stop during spool-up, start again 30s+ later: instant
"NO OUTPUT" SCRAM. Reset whenever the reactor is idle and on every start.

### Bug fix (Minor): trend display stuck after a stop
`controller.lua` — the reset in `checkTrends()` was unreachable, so the REACT
tab kept showing the last "SCRAM in ~Ns".

### Bug fix (Minor): UI crash left a blank screen
`skala.lua` — the GPU stayed bound to the off-screen buffer. Now restored.

### UI
`ui.lua` — OVER tab groups turbines properly (LP x2 instead of LP1 x1, LP2 x1).
The alarm thread sleeps instead of waking (and beeping) on every signal.

---

## Session 4 — Full-suite audit (2026-09-24, Claude)

Verified in a simulated OC environment (see `../_tests/`); every fix below
has a scenario that fails on the Session 3 code and passes now.

### Bug fix (Critical): reconnected tank was never re-adopted
`controller.lua` — On `component_removed` the tank proxy was nil'd, but
`handleComponentAdded` had no tank branch, and `collectTank(nil)` returned
early without touching `dest.stored`. After an unplug/replug, clearing the
SCRAM and restarting ran the reactor against a frozen last reading — the
sim ran the water tank dry with no SCRAM. Fixed: tank addresses are
remembered and re-adopted; `collectTank(nil)` reports 0; the safety loop
and `canStart()` both require both tanks present.

### Bug fix (Critical): safety checks skipped if reactor turned on externally
`controller.lua` — Heat/coolant/water checks ran only `if shared.rxOn`,
which only Skala sets. A reactor switched on by redstone or a lever ran
completely unmonitored. Now uses `rxRunning()` = commanded on OR
`producesEnergy()`.

### Bug fix (High): reactor sensor loss used a frozen heat value
`controller.lua` — Failed `getHeat()` calls were swallowed by `pcall` and
the last value stayed. Now a failed heat read while running → SCRAM
"REACTOR SENSOR READ FAILED".

### Bug fix (High): disconnects during sensor reads were missed
`controller.lua` — OpenOS `os.sleep()` pulls and discards events, so a
`component_removed` arriving during the `os.sleep(0)` yields in
`collectAll()` never reached the main loop. Added `reconcileComponents()`,
a once-per-tick presence check of every critical address.

### Bug fix (High): remote setcfg could push heat SCRAM to 100%
`controller.lua` — `HEAT_SCRAM_F`/`HEAT_WARN_F` accepted up to 1.0 over an
unauthenticated modem. Capped at 0.40 (IC2 starts burning blocks at 40%
hull heat). Older on-disk overrides above the cap are ignored on load.

### Bug fix (Moderate): retried command could run twice
`controller.lua` — If an ack was lost, Colossus resent and Skala executed
again (a repeated `clr` could clear a fresh SCRAM). Now dedupes on
(sender, seq, cmd) for 60s and just re-acks.

### Bug fix (Moderate): trend warnings wrote to disk every tick
`controller.lua` — `fileLog` in `checkTrends` sat outside the
`warnLog` rate-limit. Now only writes when the warning is actually logged.
Same treatment for repeated `ERR setActive` lines.

### Bug fix (Minor): "no output" false-SCRAM risk on a cold fluid reactor
`controller.lua` — Check now also requires `huOut == 0` (fluid mode emits
heat, not EU, and can sit at 0 hull heat).

### Improvement: start pre-flight
`canStart()` now refuses when tanks are missing or heat/coolant/water are
already past SCRAM limits (was start → immediate SCRAM).

### Improvement: rotor wear warning
`BLADE_CRIT` was only used for UI colour; now logs a rate-limited warning.

### UI fixes
`ui.lua` — Heat colours/tags follow the live thresholds instead of
hardcoded 5%/10%. Button hit-test is exactly the button row (a tap on the
status strip could hit SCRAM/START).

---

## Session 3

### Bug fix: Remote start accepted in MANUAL mode
`controller.lua` — The modem command handler was inserting all remote commands
unconditionally, including `"start"`. A Colossus `start` command would start
the reactor even with a local operator in MANUAL mode. Fixed by filtering at
the network layer: remote `"start"` is now rejected with a log entry when
`shared.mode == "MANUAL"`. All other remote commands (stop, scram, clr, mode
changes) are still honored.

---

## Session 2 — Safety audit

### Bug fix (Critical): `rxSet()` poisoned `shared.rxOn` on `setActive` failure
`controller.lua` — If `r.setActive(false)` threw during a SCRAM, the `pcall`
caught the error but `shared.rxOn = on` still executed, setting it to `false`.
The safety loop would then believe the reactor was off and skip all heat,
coolant, and turbine checks — leaving a hot reactor completely unmonitored.
Fixed: `shared.rxOn` only updates when the call succeeds. On a failed shutdown,
SCRAM flags are set inline directly (not via `doSCRAM`, which would recurse).

### Bug fix (Critical): Tank disconnection used stale data, caused no SCRAM
`controller.lua` — Tanks were not in `CRITICAL_ADDRS`, so
`handleComponentRemoved` never fired for them. In `collectTank`, every sensor
read was wrapped in `pcall`; if the proxy died, reads silently failed and
`dest.stored` kept its last value. The coolant/water SCRAM thresholds would
then check a plausible old reading and not fire. Fixed on three fronts:
`buildCriticalSet` now registers both tank addresses; `handleComponentRemoved`
nils out the tank proxy on disconnect; `collectTank` tracks whether any read
succeeded and zeroes `stored` on total failure, so the SCRAM threshold fires
instead of running on stale data.

### Bug fix (Moderate): nil proxy in safety loop silently skipped the check
`controller.lua` — The turbine and HX safety loops guarded with `if t.proxy`
and `if hx.proxy`, silently skipping the `isWorkAllowed()` check when the proxy
was nil. A device disconnecting mid-tick would be missed until the
`component_removed` event was processed at the end of the tick. Fixed: nil
proxy on a registered device is now treated as an immediate fault and triggers
SCRAM directly.

---

## Session 1 — Bug sweep and supercap removal

### Feature removed: Supercap / AUTO control
`controller.lua`, `shared.lua`, `skala.lua`, `ui.lua` — Removed the supercap
system entirely: `CFG.SUPERCAP_ENABLED`, `CFG.SUPERCAP`, `CFG.CAP_ON_F`,
`CFG.CAP_OFF_F`, `SC_PROXY`, `collectCap()`, `runAuto()`, `shared.capD`, and
the supercap UI block in the REACT tab. Also removed now-unused helpers
`fmtEU` and `lpad` from `ui.lua`.

### Bug fix: Screensaver did not update after state change
`ui.lua` — `drawScreensaver()` was only called once, on the transition into
screensaver mode. If the reactor state changed (SCRAM, mode change, etc.) while
the screensaver was active, the display was not updated. Fixed by calling
`drawScreensaver()` every tick while active.

### Bug fix: Command queue processed in LIFO order
`controller.lua` — `processCommands` used `table.remove(shared.commands, #shared.commands)`,
popping from the tail while `table.insert` appends to the tail. Commands were
processed newest-first. A "start" followed by "stop" would execute as "stop"
then "start", leaving the reactor on. Fixed to `table.remove(shared.commands, 1)`.

### Bug fix: `shared.log` capped at 8 entries despite documenting 30
`controller.lua` / `shared.lua` — `addLog` enforced `> 8` but `shared.lua`
documented the log as max 30 entries. Fixed to 30.

### Bug fix: `fmtL` ML threshold inconsistency
`controller.lua` — Used `n >= 1e7` as the threshold to format as ML; `ui.lua`
used `n >= 1e6`. Values between 1 M–10 M displayed differently in the trend
log vs the COOL tab. Fixed controller to `1e6`.
