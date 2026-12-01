# Suite simulation tests
Written by Claude (Anthropic), directed by DestroOmega.

Headless regression tests: `ocmock.lua` fakes just enough of OpenComputers/OpenOS
(components, events, os.sleep, modem, filesystem) to run the real controllers.
Needs desktop Lua 5.3 (or Python with `pip install lupa`, then use
`python runlua.py . <test> <args>` in place of `lua5.3 <test> <args>`).
Run from this folder:

    lua5.3 test_skala.lua ../Skala
    lua5.3 test_skala_exit.lua ../Skala race
    lua5.3 test_skala_exit.lua ../Skala noout
    lua5.3 test_skala_ui.lua ../Skala
    lua5.3 test_vulcan.lua ../Vulcan/vulcan.lua
    lua5.3 test_vulcan.lua ../Vulcan/vulcan.lua hard      (Ctrl+Alt+C)
    lua5.3 test_nodes.lua prom ../Prometheus/reactor.lua
    lua5.3 test_nodes.lua ice  ../Icarus/lce.lua
    lua5.3 test_colossus.lua ../Colossus
    lua5.3 test_colossus_control.lua ../Colossus tick
    lua5.3 test_colossus_control.lua ../Colossus alerts
    lua5.3 test_colossus_control.lua ../Colossus emerg
    lua5.3 test_ui.lua ../Colossus
    lua5.3 test_colossus_stats.lua ../Colossus stall
    lua5.3 test_colossus_stats.lua ../Colossus ok

Bifrost/Asgard tests (added 2026-12 by Claude Opus 5.5). These need a copy of
the repo with a signed manifest and a test key, and write to the temp folder
given; run them with `runlua.py` (they use its PYFS/PYSH helpers):

    python ../tools/release.py keygen            (with GTNH_OC_KEY=<temp key file>)
    python runlua.py . test_bifrost.lua <repo copy> <temp dir> <key hex>
    python runlua.py . test_bifrost_run.lua <repo copy> <temp dir> <key hex>
    python runlua.py . test_bifrost_service.lua <repo copy> <temp dir> <key hex>
    python runlua.py . test_boot.lua <repo copy> <key hex>     (writes to / — container only)
    python runlua.py . test_colossus_bifrost.lua ../Colossus comms|control|exit
    python runlua.py . test_nodes_bifrost.lua skala ../Skala exit|resume
    python runlua.py . test_nodes_bifrost.lua vulcan ../Vulcan/vulcan.lua exit|resume
    python runlua.py . test_nodes_bifrost.lua icarus ../Icarus/lce.lua exit|resume

Memory soaks (print Lua memory each simulated hour; added 2026-12 by Claude Opus 5.5):

    lua5.3 soak_colossus.lua ../Colossus control 6
    lua5.3 soak_colossus.lua ../Colossus comms 6
    lua5.3 soak_ui.lua ../Colossus 3
    lua5.3 soak_nodes.lua skala ../Skala 24
    lua5.3 soak_nodes.lua vulcan ../Vulcan/vulcan.lua 6
    lua5.3 soak_nodes.lua prom ../Prometheus/reactor.lua 6
    lua5.3 soak_nodes.lua ice ../Icarus/lce.lua 6

Each prints PASS/FAIL lines. The mock is not OC — it can't prove in-game
behaviour (GT sensor text, real timing), only the controller logic.

## Event model (corrected 2026-11)

The mock follows OpenOS's own `lib/event.lua`: `event.pull` returns as soon as
a matching signal arrives and throws non-matching ones away, `os.sleep` eats
events, and listeners see everything. Plain **Ctrl+C is an `interrupted`
event** (`M.interruptAt = t`); only **Ctrl+Alt+C raises an error**
(`M.hardInterruptAt = t`). The earlier mock raised an error for plain Ctrl+C,
so the "Ctrl+C turns it off" checks passed while the real programs ignored it.
The mock still does not run threads, so "which thread receives Ctrl+Alt+C"
is not simulated.
