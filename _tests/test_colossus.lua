local DIR = arg[1]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
M.addDevice("modem", "modem", M.modem())
local shared = require("shared")
shared.running = true
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function rx(pkt) table.insert(M.events, {"modem_message", "self", "node-addr", 1337, 0, pkt}) end
local function sentCmds(cmd) local n = 0 for _, s in ipairs(M.sent) do if s:find('"cmd"') and s:find('"'..cmd..'"', 1, true) and s:find('"type"%]="cmd"') then n = n + 1 end end return n end
M.at(1, function() rx('{type="hello",id="skala_1",ntype="fission",ver=1}') end)
M.at(2, function() rx('{type="hello",id="../../boot/evil",ntype="x",ver=1}') end)
M.at(3, function()
  check("node registered", shared.nodes["skala_1"] ~= nil)
  check("path-traversal id rejected", shared.nodes["../../boot/evil"] == nil)
  local c = package.loaded["colossus_comms"]
  M.sent = {}
  c.sendCmd("skala_1", "start")      -- ack never arrives
end)
M.at(3.5, function() package.loaded["colossus_comms"].sendCmd("skala_1", "stop") end)
M.at(12, function()
  check("stale 'start' not re-sent after newer 'stop'", sentCmds("start") == 1)
  check("'stop' retried (no ack)", sentCmds("stop") >= 2)
end)
-- Operator SCRAM whose packet is "lost" (never acked), then auto-control
-- tries to start the same node. The auto start must not erase the SCRAM.
M.at(20, function()
  local c = package.loaded["colossus_comms"]
  M.sent = {}
  c.sendCmd("skala_1", "scram")
end)
M.at(21, function()
  local c = package.loaded["colossus_comms"]
  local sent = c.sendCmd("skala_1", "start", nil, nil, true)   -- isAuto
  check("auto 'start' refused while operator SCRAM is unacknowledged", sent == false)
end)
M.at(31, function()
  check("operator SCRAM still retried", sentCmds("scram") >= 2)
  check("no auto 'start' went out", sentCmds("start") == 0)
  local c = package.loaded["colossus_comms"]
  check("auto command accepted once nothing is pending", c.sendCmd("skala_1", "stop", nil, nil, true) == true)
  shared.running = false
end)
local ok, err = pcall(dofile, DIR .. "/comms.lua")
print("exit:", ok, err)
for _, r in ipairs(results) do print(r) end
local bad = false for k in pairs(M.files) do if k:find("evil") then bad = true end end
print((bad and "FAIL " or "PASS ") .. "no file written for evil id")
