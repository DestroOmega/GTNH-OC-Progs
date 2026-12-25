-- Bifrost supervisor test: a live program updates itself, survives the
-- restart with its state, and a broken release rolls back (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_bifrost_run.lua <repo copy> <temp root> <key hex>
-- Uses Prometheus (no threads, so the mock can run it under the supervisor).
local REPO, ROOT, KEYHEX = arg[1], arg[2], arg[3]
local M = dofile("ocmock.lua")
M.install()
M.maxT = 2000
package.loaded.filesystem = dofile("realfs.lua")
package.path = "../Bifrost/lib/?.lua;../Asgard/lib/?.lua;" .. package.path
PYFS.remove(ROOT); PYFS.mkdir(ROOT)

local U = require("bifrost.util"); U.root = ROOT
local P = require("bifrost.proto")
local C = require("bifrost.core")
local S = require("asgard.server")
local hook = require("bifrost.hook")
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n; return c end
local function readRepo(rel) local f = io.open(REPO .. "/" .. rel, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n")) end
local function fakeGet(url) return readRepo(url:gsub("^fake://", "")), "404" end
local function resign() PYSH("cd '" .. REPO .. "' && GTNH_OC_KEY='" .. (os.getenv("GTNH_OC_KEY") or "/tmp/testkey") .. "' python3 tools/release.py >/dev/null") end
local function editRepo(rel, fn)
  local f = io.open(REPO .. "/" .. rel, "rb"); local s = f:read("*a"); f:close()
  f = io.open(REPO .. "/" .. rel, "wb"); f:write(fn(s)); f:close()
end

U.write(U.KEY_FILE, KEYHEX .. "\n")
U.write(S.CFG_FILE, "url=fake://\n")
S.setLogger(function() end)

-- Asgard reached through a direct "local" transport.
local queue = {}
local T = { addr = "local", kind = "local" }
function T.send(p) local r = S.handle(p, "box1", M.t); if r then queue[#queue+1] = r end; return true end
function T.recv() return table.remove(queue, 1), "local" end
P.localTransport = function() return T end
local function fetch(f) return P.fetchBlob(T, f.sha, f.size + 16) end

-- Release 1, installed the normal way.
assert(S.poll(fakeGet))
local state = C.loadState()
local body = C.verifyManifest(P.fetchBlob(T, "manifest", 131072), U.loadKey())
for _, n in ipairs(C.closure(body, "prometheus")) do
  assert(C.stage(n, body.packages[n], fetch)); assert(C.install(state, n, body.packages[n]))
end
state.release = body.release; C.saveState(state)
package.path = ROOT .. "/usr/lib/?.lua;" .. package.path

-- The node program: signals go through this queue (as in test_nodes.lua).
local sigq = {}
M.computer.pullSignal = function(t)
  M.advance(t or 0)
  if M.interruptAt and M.t >= M.interruptAt then M.interruptAt = nil; return "interrupted", M.t end
  if #sigq > 0 then return table.unpack(table.remove(sigq, 1)) end
end
M.addDevice("modem", "modem", M.modem())
M.addDevice("rx", "reactor", M.ic2reactor())
M.files["/etc/prometheus/node.cfg"] = "NODE_ID=prom_9\n"
local seq = 10
local function send(cmd) seq = seq + 1
  table.insert(sigq, {"modem_message","self","colossus",1337,0,('{type="cmd",id="prom_9",cmd=%q,seq=%d,ver=1}'):format(cmd, seq)}) end
local function lastState()
  for i = #M.sent, 1, -1 do if M.sent[i]:find('"state"') then return load("return " .. M.sent[i])() end end end
local function sentType(t) for _, s in ipairs(M.sent) do if s:find('"' .. t .. '"', 1, true) then return load("return " .. s)() end end end
local function query() table.insert(sigq, {"modem_message","self","colossus",1337,0,'{type="query",id="prom_9",ver=1}'}) end

hook.K.CHECK_DELAY = { 1, 2 }
local probationSeen, probationSlotHeld = false, true
local function tickAgent(t)
  pcall(hook._agentTick, M.t)
  if hook.status().probation then
    probationSeen = true
    if S.state.slot == nil then probationSlotHeld = false end
  end
  M.at(t + 1, function() tickAgent(t + 1) end)
end
M.at(1, function() tickAgent(1) end)

M.at(3,  function() send("clr"); send("auto") end)
M.at(5,  function() query() end)
M.at(6,  function()
  local s = lastState()
  check("node.cfg NODE_ID honoured", s and s.id == "prom_9")
  check("running v1 under Bifrost", s and s.pver == 1)
  check("SCRAM cleared and AUTO before the update", s and s.scram == false and s.mode == "AUTO")
  M.sent = {}
  -- Release 2: Prometheus changes.
  editRepo("Prometheus/reactor.lua", function(s) return s .. "\n-- v2 marker\n" end)
  editRepo("Bifrost/lib/bifrost/util.lua", function(s) return s .. "\n-- bifrost v2 marker\n" end)
  resign(); assert(S.poll(fakeGet))
  hook._onHorn(S.hornPacket(), "local")
end)
M.at(40, function()
  local mt = sentType("maint")
  check("maintenance announced before stopping", mt and mt.id == "prom_9" and mt.to == 2)
  check("no SCRAM broadcast for a planned update stop",
    (function() for _, s in ipairs(M.sent) do if s:find('"state"') and s:find('NODE EXITED', 1, true) then return false end end return true end)())
  check("v2 installed", C.installedVer(C.loadState(), "prometheus") == 2)
  check("Bifrost updated in the same release", C.installedVer(C.loadState(), "bifrost") == 2)
  M.sent = {}; query()
end)
M.at(42, function()
  local s = lastState()
  check("restarted on v2", s and s.pver == 2)
  check("state carried across the update (no BOOT SCRAM, still AUTO)", s and s.scram == false and s.mode == "AUTO")

end)
M.at(75, function()
  check("slot held for the whole probation", probationSeen and probationSlotHeld)
  check("probation passed, slot released", S.state.slot == nil)
  check("backup of v1 kept", C.hasBackup("prometheus"))
  -- Release 3: broken on start.
  editRepo("Prometheus/reactor.lua", function(s) return 'error("v3 is broken")\n' .. s end)
  resign(); assert(S.poll(fakeGet))
  hook._onHorn(S.hornPacket(), "local")
  M.sent = {}
end)
M.at(160, function()
  local st = C.loadState()
  check("broken v3 rolled back to v2", C.installedVer(st, "prometheus") == 2)
  check("v3 marked bad on this box", st.bad.prometheus == 3)
  check("v3 never offered again", #C.wanted(st, C.verifyManifest(S.state.text, U.loadKey()), { "prometheus" }) == 0)
  M.sent = {}; query()
end)
M.at(162, function()
  local s = lastState()
  check("node back up on v2 after the rollback", s and s.pver == 2)
  check("slot released after the rollback", S.state.slot == nil)
  M.interruptAt = 163
end)

local okRun, err = hook.supervise("prometheus", { noAgent = true, log = function() end })
check("supervisor returns to the shell on Ctrl+C", okRun == true and M.t < 170)
for _, r in ipairs(results) do print(r) end
