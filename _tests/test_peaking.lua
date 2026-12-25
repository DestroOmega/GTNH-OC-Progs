-- test_peaking.lua : when does Colossus start a peaking node?
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_peaking.lua ../Colossus
-- Each scenario runs control.lua against a fake supercap with fixed 5-second
-- averages and records when the first auto "start" reaches the peaking node.
local DIR = arg and arg[1] or "../Colossus"
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local function mkstate(id, on)
  return { type="state", id=id, ver=1, ntype="fission", rxOn=on, scram=false, mode="AUTO",
    heat=300, maxHeat=10000, euOut=on and 89000 or 0, cool={stored=9e5,cap=8e6}, water={stored=3e6,cap=8e6},
    turb={}, thr={HEAT_WARN_F=0.02,HEAT_SCRAM_F=0.2} }
end

-- pct: supercap fill (0-1); netAt(t) -> EU/t net (in minus out); peakState overrides
local function run(name, pct, netAt, peakOverride, seconds)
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
  local cap = 1e9
  M.addDevice("sc1", "gt_machine", { getName=function() return "multimachine.supercapacitor" end,
    getSensorInformation=function()
      local net = netAt(M.t)
      local inn = 100000 + math.max(net, 0)
      local out = 100000 + math.max(-net, 0)
      return { ("EU Stored: %d EU"):format(math.floor(cap * pct)), ("Total Capacity: %d EU"):format(cap),
        ("Avg EU In: %d (last 5 seconds)"):format(inn), ("Avg EU Out: %d (last 5 seconds)"):format(out),
        "Passive Loss: 10 EU/t", "Time to Empty: 3 hours", "Maintenance Status: Working perfectly" } end })
  local starts = {}
  local nodes = { { id="vulcan_1", group="baseload", on=true }, { id="skala_1", group="peaking", on=false } }
  for i, nd in ipairs(nodes) do
    local st = mkstate(nd.id, nd.on)
    if nd.id == "skala_1" and peakOverride then for k, v in pairs(peakOverride) do st[k] = v end end
    shared.nodes[nd.id] = { id=nd.id, ntype="fission", modemAddr="a"..i, lastSeen=0, dead=false,
      cfg={priority=i, cap_on=0.4, cap_off=0.8, group=nd.group, label=nd.id}, state=st }
    shared.order[i] = nd.id
  end
  package.loaded["colossus_comms"] = { sendCmd=function(id, cmd)
    if cmd == "start" and not starts[id] then starts[id] = M.t end
    local n = shared.nodes[id]
    if cmd == "start" then n.state = mkstate(id, true) elseif cmd == "stop" then n.state = mkstate(id, false) end
    return true end }
  M.at(seconds, function() shared.running = false end)
  local realPrint = print; print = function() end
  local ok, err = pcall(dofile, DIR .. "/control.lua")
  print = realPrint
  if not ok and not tostring(err):find("SIM TIMEOUT") then realPrint(name .. " crashed: " .. tostring(err)) end
  return starts["skala_1"], shared.nodes["skala_1"]
end

-- 1. Steady drain under the start line: peaking starts after ~10 s, not before.
local t1 = run("steady", 0.30, function() return -20000 end, nil, 60)
check("steady drain at 30%: peaking starts", t1 ~= nil)
check(("starts after the 10 s delay (got %s s)"):format(tostring(t1 and math.floor(t1))),
  t1 and t1 >= 10 and t1 <= 16)

-- 2. Same drain but the cap is above the 40% start line: no start.
local t2 = run("above line", 0.55, function() return -20000 end, nil, 60)
check("cap above start line: peaking stays off", t2 == nil)

-- 3. Surplus: no start.
local t3 = run("surplus", 0.30, function() return 20000 end, nil, 60)
check("net positive: peaking stays off", t3 == nil)

-- 4. Draining in bursts (15 s down, 3 s up): starts within a burst now.
local t4 = run("bursty", 0.30, function(t) return (t % 18) < 15 and -20000 or 5000 end, nil, 90)
check("15 s/3 s bursty drain: peaking starts", t4 ~= nil)

-- 5. Latched SCRAM or MANUAL: never auto-started, whatever the grid does.
local t5 = run("scram", 0.30, function() return -20000 end, { scram=true }, 60)
check("SCRAM'd peaking node is never auto-started", t5 == nil)
local t6 = run("manual", 0.30, function() return -20000 end, { mode="MANUAL" }, 60)
check("MANUAL peaking node is never auto-started", t6 == nil)

-- 6. Backstop (2026-12, Claude Opus 5.5): at or below 20% peaking starts at
-- once, even with net showing positive (a drain the checks missed).
local t7 = run("backstop", 0.15, function() return 20000 end, nil, 30)
check(("backstop: cap 15%% starts peaking at once (got %s s)"):format(tostring(t7 and math.floor(t7))),
  t7 ~= nil and t7 <= 3)
local t8 = run("backstop scram", 0.15, function() return 20000 end, { scram=true }, 30)
check("backstop never starts a SCRAM'd node", t8 == nil)

-- 7. The on-screen reason an idle peaking node gives.
local _, n9 = run("why surplus", 0.30, function() return 20000 end, nil, 20)
check("why: net positive -> 'net not negative' (got " .. tostring(n9 and n9.why) .. ")",
  n9 and n9.why == "net not negative")
local _, n10 = run("why above", 0.55, function() return -20000 end, nil, 20)
check("why: above start line names the line (got " .. tostring(n10 and n10.why) .. ")",
  n10 and n10.why == "cap 55% > start 40%")

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
