-- Colossus side of Bifrost updates (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_colossus_bifrost.lua ../Colossus comms|control|exit
local DIR, mode = arg[1], arg[2]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
M.maxT = 1000
local shared = require("shared")
shared.running = true; shared.autoEnabled = true; shared.heartbeat = 0
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function count(t, f) local n = 0 for _, x in ipairs(t) do if f(x) then n = n + 1 end end return n end
local function rx(pkt, from) table.insert(M.events, {"modem_message", "self", from or "node-addr", 1337, 0, pkt}) end
local function logHas(s) for _, e in ipairs(shared.log) do if e.msg:find(s, 1, true) then return true end end return false end

if mode == "comms" then
  M.addDevice("modem", "modem", M.modem())
  M.at(1, function()
    rx('{type="hello",id="skala_1",ntype="fission",ver=1}')
    rx('{type="hello",id="vulc_1",ntype="dehp",ver=1}')
    rx('{type="state",id="skala_1",ver=1,pver=1,scram=false,rxOn=false,mode="AUTO"}')
  end)
  M.at(2, function()
    shared.nodes["vulc_1"].cfg.group = "maintenance"     -- operator is rebuilding it
    rx('{type="maint",id="skala_1",ver=1,secs=60,to=2}')
    rx('{type="state",id="skala_1",ver=1,pver=1,scram=false,rxOn=false,mode="AUTO"}')  -- last packet before restart
  end)
  M.at(3, function() check("maint window opened", shared.nodes["skala_1"].maintUntil ~= nil) end)
  -- Duplicate ID (2026-12, Claude Opus 5.5): a second box sending as vulc_1
  -- from another address is flagged; one address alone never is.
  M.at(4, function() check("one address per ID: not flagged", not shared.nodes["vulc_1"].dupId) end)
  M.at(5, function()
    rx('{type="hello",id="vulc_1",ntype="dehp",ver=1}', "other-box")
  end)
  M.at(6, function()
    check("same ID from two addresses: flagged", shared.nodes["vulc_1"].dupId == true and logHas("DUPLICATE ID vulc_1"))
  end)
  -- Asgard's local status signal lands in shared.asgard (2026-12, Claude Opus 5.5)
  M.at(7, function()
    table.insert(M.events, { "asgard_status", '{t="status",release=12,pk={skala=9},slot="box-x",slotLeft=99,hold=false}' })
    table.insert(M.events, { "asgard_status", "not a table at all" })
  end)
  M.at(8, function()
    local a = shared.asgard
    check("Asgard status picked up (and junk ignored)", a and a.release == 12 and a.pk.skala == 9 and a.slot == "box-x" and a.at)
  end)
  M.at(45, function()
    check("no LOST while updating", count(shared.alerts, function(a) return a.atype == "LOST" and a.node_id == "skala_1" end) == 0)
    check("no LOST alert for a node in the maintenance group", count(shared.alerts, function(a) return a.atype == "LOST" and a.node_id == "vulc_1" end) == 0)
    check("...but it is still shown as LOST", shared.nodes["vulc_1"].dead == true)
    check("window still open", shared.nodes["skala_1"].maintUntil ~= nil)
  end)
  M.at(70, function()
    check("window expired without a report", shared.nodes["skala_1"].maintUntil == nil and logHas("update window expired"))
  end)
  M.at(72, function()
    check("LOST raised once the window ran out", count(shared.alerts, function(a) return a.atype == "LOST" and a.node_id == "skala_1" end) == 1)
    -- comes back on v2 after all
    rx('{type="hello",id="skala_1",ntype="fission",ver=1}')
    rx('{type="state",id="skala_1",ver=1,pver=2,scram=false,rxOn=false,mode="AUTO"}')
  end)
  M.at(74, function()
    check("version change logged", logHas("v1 → v2"))
    check("LOST cleared on return", count(shared.alerts, function(a) return a.atype == "LOST" end) == 0)
    -- A normal update: maint, then back within the window.
    rx('{type="maint",id="skala_1",ver=1,secs=300,to=3}')
  end)
  M.at(84, function() rx('{type="state",id="skala_1",ver=1,pver=3,scram=false,rxOn=false,mode="AUTO"}') end)
  M.at(85, function()
    check("maint cleared when the node reports back", shared.nodes["skala_1"].maintUntil == nil and logHas("v2 → v3"))
    check("no SCRAM alert from an update", count(shared.alerts, function(a) return a.atype == "SCRAM" end) == 0)
    shared.running = false
  end)
  local ok, err = pcall(dofile, DIR .. "/comms.lua")
  print("exit:", ok, err)

else
  -- control.lua with a stub comms and (for "exit") a stub Bifrost hook.
  local sends, holds, pushed = {}, {}, {}
  local realPush = M.computer.pushSignal
  M.computer.pushSignal = function(...) pushed[#pushed+1] = table.pack(...); return realPush(...) end
  package.loaded["colossus_comms"] = {
    sendCmd = function(id, cmd) sends[#sends+1] = id .. ":" .. cmd; return true end,
    broadcast = function(port, pkt) holds[#holds+1] = { port = port, hold = pkt.hold } end,
    pendingCount = function() return 0 end,
  }
  local polls = 0
  if mode == "exit" then
    package.loaded["bifrost.hook"] = { active = true,
      poll = function(idle) polls = polls + 1; if idle and M.t > 10 then return "update" end end,
      beginUpdateExit = function() end }
  end
  local stored = mode == "control" and "500,000" or "600,000"
  local function setCap(s) stored = s end
  M.addDevice("sc1", "gt_machine", { getName = function() return "multimachine.supercapacitor" end,
    getSensorInformation = function() return { "EU Stored: " .. stored .. " EU", "Total Capacity: 1,000,000 EU",
      "Avg EU In: 100 (last 5 seconds)", "Avg EU Out: 50 (last 5 seconds)", "Maintenance Status: Working perfectly" } end })
  local function node(id, group, st)
    shared.nodes[id] = { id = id, ntype = "x", modemAddr = "a", lastSeen = 0, dead = false,
      cfg = { priority = 1, cap_on = 0.4, cap_off = 0.8, group = group, label = id }, state = st }
    table.insert(shared.order, id)
  end
  if mode == "control" then
    node("bk_1", "backup", { rxOn = false, scram = false, mode = "AUTO", euOut = 0 })
    M.at(5, function()
      check("no hold at a healthy 50% charge", #holds > 0 and holds[#holds].hold == false and holds[#holds].port == 1338)
      local sig = false
      for _, e in ipairs(pushed) do if e[1] == "bifrost_req" and tostring(e[2]):find("hold") then sig = true end end
      check("hold also signalled locally (for an Asgard on this box)", sig)
      setCap("400,000")
    end)
    M.at(8, function() check("hold raised near a start threshold", holds[#holds].hold == true) end)
    M.at(9, function()
      setCap("20,000")                                  -- emergency
      shared.nodes.bk_1.maintAt, shared.nodes.bk_1.maintUntil = M.t, M.t + 300
      sends = {}
    end)
    M.at(20, function()
      check("node mid-update is not auto-started, even in an emergency", #sends == 0)
      shared.nodes.bk_1.maintUntil = nil
    end)
    M.at(25, function()
      check("auto-control resumes once it's back", count(sends, function(s) return s == "bk_1:start" end) >= 1)
      shared.running = false
    end)
  else  -- exit
    node("sk_1", "baseload", { rxOn = true, scram = false, mode = "AUTO", euOut = 9000 })
    M.at(30, function() end)
  end
  local ok, err = pcall(dofile, DIR .. "/control.lua")
  print("exit:", ok, err)
  if mode == "exit" then
    check("idle Colossus stops for its update", shared.running == false and shared.updateExit == true)
    check("no stop/scram sent to the nodes on an update restart", #sends == 0)
    check("hook polled every tick", polls >= 10)
  end
end
for _, r in ipairs(results) do print(r) end
