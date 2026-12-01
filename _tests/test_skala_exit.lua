-- Skala regression tests (2026-11). Written by Claude (Anthropic), directed by DestroOmega.
--   lua5.3 test_skala_exit.lua ../Skala race    start queued in the exit tick
--   lua5.3 test_skala_exit.lua ../Skala noout   stale no-output timer
local SKALA, mode = arg[1], arg[2]
local M = dofile("ocmock.lua")
M.install(SKALA .. "/?.lua")
local RX = "4393696c-db55-4497-8bf7-81e5b94124b3"
local p = M.ic2reactor()
local spoolUntil = 0
p.getEmitHeat = function() return (p.active and M.t >= spoolUntil) and 800 or 0 end
local rx = M.addDevice(RX, "reactor_chamber", p)
M.addDevice("t1-lp", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
M.addDevice("hx-1",  "gt_machine", M.gtHX("multimachine.heatexchanger"))
M.addDevice("tank-w", "super.tank.tier.01", M.tank("Distilled Water", 5000000, 8000000))
M.addDevice("tank-c", "super.tank.tier.01", M.tank("Coolant", 3000000, 8000000))
local shared = require("shared")
shared.rxD  = { heat=0, maxHeat=1, euOut=0, huOut=0, active=false }
shared.watD = { stored=0, cap=1 }; shared.cooD = { stored=0, cap=1 }
shared.hxD  = { active=false, maint=false }
shared.trends = { heat={rate=0}, cool={rate=0}, water={rate=0} }
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function cmd(c) table.insert(shared.commands, c) end
M.at(4, function() cmd("clr") end)

if mode == "race" then
  -- Mid-tick (inside one of collectAll's yields) the launcher exits:
  -- running=false, emergencyOff(). A start command lands in the same tick.
  local armed = false
  local osl = package.loaded.os
  local realSleep = osl.sleep
  osl.sleep = function(s)
    if armed then
      armed = false
      cmd("start")
      shared.running = false
      rx.setActive(false)
    end
    return realSleep(s)
  end
  M.at(10, function() armed = true end)
  local ok, err = pcall(dofile, SKALA .. "/controller.lua")
  print("exit:", ok, err)
  check("start queued during exit does not switch the reactor back on", rx.active == false)
else
  M.at(5,   function() spoolUntil = 9; cmd("start") end)   -- ~3s before it emits heat
  M.at(7.5, function() cmd("stop") end)                      -- stopped during spool-up
  M.at(9,   function() check("trend display reset while stopped",
                         shared.trends.heat.scramIn == nil and shared.trends.heat.rate == 0) end)
  M.at(60,  function() spoolUntil = 62.5; cmd("start") end)  -- a normal start, a minute later
  M.at(66,  function()
    check("second start not false-SCRAMed by stale no-output timer",
          not shared.scram and shared.rxOn and rx.active)
    shared.running = false
  end)
  local ok, err = pcall(dofile, SKALA .. "/controller.lua")
  print("exit:", ok, err)
  check("reactor off after controller exit", rx.active == false)
end
for _, r in ipairs(results) do print(r) end
