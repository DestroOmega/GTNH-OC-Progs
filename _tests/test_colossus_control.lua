-- Colossus control-loop regression tests (2026-11).
-- Written by Claude (Anthropic), directed by DestroOmega.
--   lua5.3 test_colossus_control.lua ../Colossus tick|alerts|emerg
local DIR, mode = arg[1], arg[2]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
M.maxT = 1000
local shared = require("shared")
shared.running = true; shared.autoEnabled = true; shared.heartbeat = 0
local sends = {}
package.loaded["colossus_comms"] = {
  sendCmd = function(id, cmd) sends[#sends+1] = cmd; return true end }
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function count(t, f) local n = 0 for _, x in ipairs(t) do if f(x) then n = n + 1 end end return n end
local function supercap(stored)
  return { getName = function() return "multimachine.supercapacitor" end,
    getSensorInformation = function() return {
      "EU Stored: " .. stored .. " EU", "Total Capacity: 1,000,000 EU",
      "Avg EU In: 100 (last 5 seconds)", "Avg EU Out: 50 (last 5 seconds)",
      "Maintenance Status: Working perfectly" } end }
end

if mode == "tick" then
  -- Three unrelated signals a second (node replies, touches) must not make
  -- the control loop tick faster than once a second.
  M.addDevice("sc1", "gt_machine", supercap("500,000"))
  for t = 1, 59 do for k = 0, 2 do
    M.at(t + k/3, function() table.insert(M.events, {"modem_message","a","b",1337,0,"x"}) end)
  end end
  M.at(60, function()
    local n = #shared.stats.raw.net
    print("samples in 60s:", n)
    check("one stats sample per second despite other signals", n >= 55 and n <= 65)
    shared.running = false
  end)
elseif mode == "alerts" then
  -- No supercap attached: SC_OFFLINE persists for 5 minutes.
  M.at(300, function()
    local n = count(shared.alerts, function(a) return a.atype == "SC_OFFLINE" end)
    print("SC_OFFLINE alerts after 300s:", n)
    check("a persistent condition holds exactly one alert", n == 1)
    shared.running = false
  end)
elseif mode == "emerg" then
  -- 2% charge and a backup node that is alive but never actually starts.
  M.addDevice("sc1", "gt_machine", supercap("20,000"))
  shared.nodes.icarus_1 = { id="icarus_1", ntype="gasturbine", modemAddr="x", lastSeen=0, dead=false,
    cfg = { priority=1, cap_on=0.4, cap_off=0.8, group="backup", label="icarus_1" },
    state = { rxOn=false, scram=false, mode="AUTO", euOut=0 } }
  shared.order = { "icarus_1" }
  M.at(3,  function() check("emergency start sent promptly", count(sends, function(c) return c == "start" end) >= 1) end)
  M.at(60, function()
    local n = count(sends, function(c) return c == "start" end)
    print("emergency starts in 60s:", n)
    check("emergency start is rate-limited (was one per tick)", n <= 21)
    shared.running = false
  end)
end
local ok, err = pcall(dofile, DIR .. "/control.lua")
print("exit:", ok, err)
for _, r in ipairs(results) do print(r) end
