-- test_backup.lua : when does Colossus start and stop backup (Icarus), and
-- does it keep peaking ahead of backup?
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_backup.lua ../Colossus
-- Each scenario runs control.lua against a fake supercap whose net follows
-- which nodes are running, and records every auto start/stop.
local DIR = arg and arg[1] or "../Colossus"
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local OUT = 89000
local function mkstate(id, on, extra)
  local st = { type="state", id=id, ver=1, ntype="x", rxOn=on, scram=false, mode="AUTO",
    euOut=on and OUT or 0, turb={}, engines={} }
  for k, v in pairs(extra or {}) do st[k] = v end
  return st
end

-- nodes: { {id=, group=, on=, extra=} }; netFor(running) -> EU/t net
local function run(pct, nodes, netFor, seconds)
  for k in pairs(package.loaded) do
    if k == "shared" or k:match("^colossus") or k == "component" or k == "computer" or k == "event" then
      package.loaded[k] = nil
    end
  end
  local M = dofile("ocmock.lua")
  M.install(DIR .. "/?.lua")
  M.maxT = seconds + 30
  local shared = require("shared")
  shared.running, shared.ready, shared.autoEnabled, shared.heartbeat = true, true, true, 0
  local function running()
    local r = {}
    for id, n in pairs(shared.nodes) do r[id] = n.state and n.state.rxOn end
    return r
  end
  local cap = 1e9
  M.addDevice("sc1", "gt_machine", { getName=function() return "multimachine.supercapacitor" end,
    getSensorInformation=function()
      local net = netFor(running())
      local inn = 100000 + math.max(net, 0)
      local out = 100000 + math.max(-net, 0)
      return { ("EU Stored: %d EU"):format(math.floor(cap * pct)), ("Total Capacity: %d EU"):format(cap),
        ("Avg EU In: %d (last 5 seconds)"):format(inn), ("Avg EU Out: %d (last 5 seconds)"):format(out),
        "Passive Loss: 10 EU/t", "Time to Empty: 3 hours", "Maintenance Status: Working perfectly" } end })
  local log = {}
  for i, nd in ipairs(nodes) do
    shared.nodes[nd.id] = { id=nd.id, ntype="x", modemAddr="a"..i, lastSeen=0, dead=false,
      cfg={priority=i, cap_on=0.4, cap_off=0.8, group=nd.group, label=nd.id}, state=mkstate(nd.id, nd.on, nd.extra) }
    shared.order[i] = nd.id
  end
  package.loaded["colossus_comms"] = { sendCmd=function(id, cmd)
    log[#log + 1] = { t = M.t, id = id, cmd = cmd }
    local n = shared.nodes[id]
    if cmd == "start" then n.state = mkstate(id, true) elseif cmd == "stop" then n.state = mkstate(id, false) end
    return true end }
  M.at(seconds, function() shared.running = false end)
  local realPrint = print; print = function() end
  local ok, err = pcall(dofile, DIR .. "/control.lua")
  print = realPrint
  if not ok and not tostring(err):find("SIM TIMEOUT") then realPrint("crashed: " .. tostring(err)) end
  local function first(id, cmd) for _, e in ipairs(log) do if e.id == id and e.cmd == cmd then return e.t end end return nil end
  return first, log
end

local BASE, PEAK, BACK = { id="vulcan_1", group="baseload", on=true }, "skala_1", "icarus_1"

-- 1. A real shortfall: only peaking + backup together cover it. Backup must
--    hold, not stop after 30 s and cycle.
local first = run(0.30, { BASE, { id=PEAK, group="peaking", on=true }, { id=BACK, group="backup", on=true } },
  function(r) return -150000 + (r[PEAK] and OUT or 0) + (r[BACK] and OUT or 0) end, 150)
check("shortfall: backup holds instead of cycling (stopped at " .. tostring(first(BACK, "stop")) .. ")",
  first(BACK, "stop") == nil)
check("shortfall: peaking holds too", first(PEAK, "stop") == nil)

-- 2. Genuine surplus: backup stops first, peaking only after backup is off.
first = run(0.50, { BASE, { id=PEAK, group="peaking", on=true }, { id=BACK, group="backup", on=true } },
  function(r) return 150000 + (r[PEAK] and OUT or 0) + (r[BACK] and OUT or 0) end, 150)
local bStop, pStop = first(BACK, "stop"), first(PEAK, "stop")
check(("surplus: backup stops (%s s)"):format(tostring(bStop)), bStop ~= nil and bStop <= 45)
check(("surplus: peaking stops only after backup (%s s vs %s s)"):format(tostring(pStop), tostring(bStop)),
  pStop ~= nil and bStop ~= nil and pStop > bStop)

-- 3. Drain with peaking available: peaking starts, backup doesn't jump in.
first = run(0.30, { BASE, { id=PEAK, group="peaking", on=false }, { id=BACK, group="backup", on=false } },
  function(r) return -20000 end, 60)
check("peaking available: peaking starts first", first(PEAK, "start") ~= nil)
check("peaking available: backup stays off", first(BACK, "start") == nil)

-- 4. Drain with the only peaking node SCRAMed: backup steps in after ~30 s
--    instead of waiting for the 5% emergency.
first = run(0.30, { BASE, { id=PEAK, group="peaking", on=false, extra={ scram=true } },
                     { id=BACK, group="backup", on=false } },
  function(r) return -20000 end, 60)
local b4 = first(BACK, "start")
check(("no peaking available: backup starts (%s s)"):format(tostring(b4)), b4 ~= nil and b4 >= 29 and b4 <= 40)
check("no peaking available: SCRAMed peaking left alone", first(PEAK, "start") == nil)

-- 5. Same, but peaking in MANUAL: also counts as unavailable.
first = run(0.30, { BASE, { id=PEAK, group="peaking", on=false, extra={ mode="MANUAL" } },
                     { id=BACK, group="backup", on=false } },
  function(r) return -20000 end, 60)
check("peaking in MANUAL: backup starts", first(BACK, "start") ~= nil)

-- 6. No peaking available but the cap is above backup's start line: wait.
first = run(0.60, { BASE, { id=PEAK, group="peaking", on=false, extra={ scram=true } },
                     { id=BACK, group="backup", on=false } },
  function(r) return -20000 end, 60)
check("no peaking, cap above start line: backup waits", first(BACK, "start") == nil)

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
