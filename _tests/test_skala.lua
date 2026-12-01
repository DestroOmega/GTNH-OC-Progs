local SKALA = arg[1]
local M = dofile("ocmock.lua")
M.install(SKALA .. "/?.lua")
local RX = "4393696c-db55-4497-8bf7-81e5b94124b3"
local rx  = M.addDevice(RX, "reactor_chamber", M.ic2reactor())
M.addDevice("t1-lp", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
M.addDevice("t2-hp", "gt_machine", M.gtTurbine("multimachine.largehpturbine"))
M.addDevice("hx-1",  "gt_machine", M.gtHX("multimachine.heatexchanger"))
local tw = M.addDevice("tank-w", "super.tank.tier.01", M.tank("Distilled Water", 5000000, 8000000))
local tc = M.addDevice("tank-c", "super.tank.tier.01", M.tank("Coolant", 3000000, 8000000))
M.addDevice("modem-1", "modem", M.modem())

local shared = require("shared")
local results = {}
local function check(name, cond) results[#results+1] = (cond and "PASS " or "FAIL ") .. name end
local function cmd(c) table.insert(shared.commands, c) end

-- Scenario timeline
M.at(3,  function() check("boot latched in SCRAM", shared.scram and shared.smsg == "BOOT SCRAM") end)
M.at(4,  function() cmd("clr") end)
M.at(5,  function() cmd("start") end)
M.at(7,  function() check("started after clr", shared.rxOn and rx.active and not shared.scram) end)
-- pull the coolant tank WITHOUT an event (lost during os.sleep yield)
M.at(10, function() M.devices["tank-c"] = nil end)
M.at(12.5, function() check("tank loss detected without event -> SCRAM", shared.scram and shared.smsg:find("COOLANT TANK") ~= nil)
                    check("reactor off after tank loss", not rx.active) end)
M.at(14, function() M.devices["tank-c"] = { type="super.tank.tier.01", proxy=tc } end)
M.at(16, function() check("tank re-adopted after reconnect", shared.devices.tankCool == tc) end)
M.at(17, function() cmd("clr") end)
M.at(18, function() cmd("start") end)
M.at(20, function() check("restart ok after tank returns", shared.rxOn and not shared.scram) end)
-- coolant drains below scram
M.at(22, function() tc.stored = 100000 end)
M.at(24, function() check("coolant low -> SCRAM", shared.scram and shared.smsg:find("COOLANT LOW") ~= nil) end)
M.at(25, function() tc.stored = 3000000; cmd("clr") end)
M.at(26, function() cmd("start") end)
-- start refused when water is below scram
M.at(28, function() cmd("stop") end)
M.at(29, function() tw.stored = 500000 end)
M.at(31, function() cmd("start") end)
M.at(33, function() check("pre-flight refuses start with low water", not shared.rxOn and not rx.active) end)
M.at(34, function() tw.stored = 5000000 end)
-- reactor turned on externally while Skala thinks it's off, and it's hot
M.at(36, function() rx.active = true; rx.heat = 2000 end)
M.at(39, function() check("external start + heat caught -> SCRAM", shared.scram and shared.smsg:find("HEAT") ~= nil and not rx.active) end)
M.at(40, function() rx.heat = 0; cmd("clr") end)
M.at(41, function() cmd("start") end)
-- reactor sensor fails but component still listed
M.at(44, function() check("running again", shared.rxOn) ; rx.broken = true end)
M.at(47, function() check("sensor loss -> SCRAM", shared.scram and (shared.smsg:find("READ FAILED") or shared.smsg:find("SHUTDOWN FAILED")) ~= nil) end)
M.at(48, function() rx.broken = false end)
-- remote setcfg can't raise heat SCRAM past 0.40
M.at(50, function() table.insert(shared.commands, { cmd="setcfg", key="HEAT_SCRAM_F", val=0.9 }) end)
M.at(52, function() local c = package.loaded["controller_cfg"]; check("setcfg 0.9 rejected", c.HEAT_SCRAM_F == 0.10) end)
M.at(53, function() table.insert(shared.commands, { cmd="setcfg", key="HEAT_SCRAM_F", val=0.2 }) end)
M.at(55, function() local c = package.loaded["controller_cfg"]; check("setcfg 0.2 accepted", c.HEAT_SCRAM_F == 0.2) end)
-- Event path: water tank unplugged and replugged, both events delivered.
M.at(56, function() M.devices["tank-w"] = nil; table.insert(M.events, {"component_removed", "tank-w", "super.tank.tier.01"}) end)
M.at(58, function() M.devices["tank-w"] = { type="super.tank.tier.01", proxy=tw }; table.insert(M.events, {"component_added", "tank-w", "super.tank.tier.01"}) end)
M.at(60, function() rx.heat = 0; cmd("clr") end)
M.at(61, function() cmd("start") end)
M.at(63, function() check("running after water tank replug", shared.rxOn) end)
M.at(64, function() tw.stored = 0 end)   -- water runs dry
M.at(67, function() check("water loss after replug -> SCRAM", shared.scram and not rx.active) end)
M.at(75, function() shared.running = false end)

local fn = assert(loadfile(SKALA .. "/controller.lua"))
local ok, err = pcall(fn)
print("controller exit:", ok, err)
for _, r in ipairs(results) do print(r) end
print("log (newest first):")
for i = 1, math.min(#shared.log, 30) do print("  " .. shared.log[i]) end
