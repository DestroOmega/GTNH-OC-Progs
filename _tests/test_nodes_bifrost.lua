-- Node programs under Bifrost: node.cfg, update exit, resume (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_nodes_bifrost.lua skala|vulcan|icarus <path> exit|resume
local which, PATH, mode = arg[1], arg[2], arg[3]
local M = dofile("ocmock.lua")
M.install(which == "skala" and (PATH .. "/?.lua") or nil)
M.maxT = 300
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function sentWith(s) for _, x in ipairs(M.sent) do if x:find(s, 1, true) then return x end end end

-- Stub Bifrost hook
local saved
local hook = { active = true }
function hook.version() return 4 end
function hook.target() return 5 end
function hook.poll(idle) if mode == "exit" and idle and M.t > 6 then return "update" end end
function hook.beginUpdateExit(r) saved = r end
function hook.takeResume() if mode == "resume" then return { mode = "AUTO", scram = false, smsg = "" } end end
package.loaded["bifrost.hook"] = hook
M.addDevice("modem", "modem", M.modem())

local id
if which == "skala" then
  id = "skala_cfg"
  M.files["/etc/skala/node.cfg"] = "NODE_ID=skala_cfg\nHEAT_SCRAM_F=0.07\n"
  M.addDevice("4393696c-db55-4497-8bf7-81e5b94124b3", "reactor_chamber", M.ic2reactor())
  M.addDevice("t1-lp", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
  M.addDevice("hx-1",  "gt_machine", M.gtHX("multimachine.heatexchanger"))
  M.addDevice("tank-w", "super.tank.tier.01", M.tank("Distilled Water", 5000000, 8000000))
  M.addDevice("tank-c", "super.tank.tier.01", M.tank("Coolant", 3000000, 8000000))
  local shared = require("shared")
  shared.running, shared.commands, shared.log = true, {}, {}
  M.at(3, function()
    check("node.cfg NODE_ID used", package.loaded["controller_cfg"].NODE_ID == "skala_cfg")
    check("node.cfg number converted", package.loaded["controller_cfg"].HEAT_SCRAM_F == 0.07)
    if mode == "resume" then
      check("resumed: no BOOT SCRAM, AUTO kept", shared.scram == false and shared.mode == "AUTO")
    else
      check("normal start still latches BOOT SCRAM", shared.scram == true and shared.smsg == "BOOT SCRAM")
    end
  end)
  if mode == "resume" then M.at(20, function() shared.running = false end) end
  M.at(60, function() shared.running = false end)
  local ok, err = pcall(dofile, PATH .. "/controller.lua")
  print("exit:", ok, err)
  if mode == "exit" then
    local mt = sentWith('"maint"')
    check("maint broadcast with target version", mt and mt:find('skala_cfg', 1, true) and mt:find('%["to"%]=5'))
    check("stopped for the update before the safety net", M.t < 20)
    check("resume state handed over", saved and saved.scram == true and saved.mode == "MANUAL")
  end

elseif which == "vulcan" then
  M.files["/etc/vulcan/node.cfg"] = "NODE_ID=vulc_cfg\n"
  local d = { work = false }
  d.getName = function() return "dehp" end
  d.isMachineActive = function() return d.work end
  d.setWorkAllowed = function(v) d.work = v end
  d.getSensorInformation = function() return { "Currently uses 32768 EU/t" } end
  M.addDevice("0d213ad7-02af-41b2-912a-d83574a7c090", "gt_machine", d)
  M.addDevice("t1", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
  M.addDevice("hx", "gt_machine", M.gtHX("extremeheatexchanger"))
  M.addDevice("da14ab5c-e07f-4843-a30c-545dd741ae58", "super.tank.tier.03", M.tank("Distilled Water", 9000000, 16000000))
  M.addDevice("3282e448-9ce1-492a-b4b9-8aa9bdb653a0", "super.tank.tier.03", M.tank("Coolant", 3000000, 16000000))
  if mode == "resume" then M.interruptAt = 10 end
  local ok, err = pcall(dofile, PATH)
  print("exit:", ok, err)
  local last
  for i = #M.sent, 1, -1 do if M.sent[i]:find('"state"', 1, true) then last = M.sent[i]; break end end
  if mode == "exit" then
    check("maint broadcast from node.cfg's id", sentWith('"maint"') and sentWith('"maint"'):find("vulc_cfg", 1, true))
    check("no SCRAM state broadcast on an update stop", not (last and last:find("STOPPED FOR UPDATE", 1, true))
          and not sentWith("CONTROLLER EXITED"))
    check("DEHP off", d.work == false)
  else
    -- After a resume (no BOOT SCRAM), a normal Ctrl+C still latches and reports it.
    check("normal exit still reports SCRAM", last and last:find("CONTROLLER EXITED", 1, true))
  end

else -- icarus
  M.files["/etc/icarus/node.cfg"] = "NODE_ID=ica_cfg\n"
  local sigq = {}
  M.computer.pullSignal = function(t)
    M.advance(t or 0)
    if M.interruptAt and M.t >= M.interruptAt then M.interruptAt = nil; return "interrupted", M.t end
    if #sigq > 0 then return table.unpack(table.remove(sigq, 1)) end
  end
  local dev = { work = false }
  dev.getName = function() return "multimachine.largegasturbine" end
  dev.isMachineActive = function() return dev.work end
  dev.setWorkAllowed = function(v) dev.work = v end
  dev.getEUOutputAverage = function() return dev.work and 8192 or 0 end
  dev.getSensorInformation = function() return { "Fuel Remaining: 20,000 L", "Efficiency: 100%" } end
  M.addDevice("lgt", "gt_machine", dev)
  if mode == "resume" then M.interruptAt = 10 end
  local ok, err = pcall(dofile, PATH)
  print("exit:", ok, err)
  if mode == "exit" then
    check("maint broadcast from node.cfg's id", sentWith('"maint"') and sentWith('"maint"'):find("ica_cfg", 1, true))
    check("no fault broadcast on an update stop", not sentWith("NODE EXITED"))
    check("stopped promptly", M.t < 20)
  else
    check("pver reported", sentWith('["pver"]=4') ~= nil)
    check("normal exit still reports the fault", sentWith("NODE EXITED") ~= nil)
  end
end
for _, r in ipairs(results) do print(r) end
