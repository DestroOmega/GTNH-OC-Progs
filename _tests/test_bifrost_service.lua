-- Bifrost updating Asgard (a service) on the Asgard box (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_bifrost_service.lua <repo copy> <temp root> <key hex>
local REPO, ROOT, KEYHEX = arg[1], arg[2], arg[3]
local M = dofile("ocmock.lua")
M.install()
M.maxT = 3000
package.loaded.filesystem = dofile("realfs.lua")
package.path = "../Bifrost/lib/?.lua;../Asgard/lib/?.lua;" .. package.path
PYFS.remove(ROOT); PYFS.mkdir(ROOT)
local U = require("bifrost.util"); U.root = ROOT
local P = require("bifrost.proto")
local C = require("bifrost.core")
local S = require("asgard.server")
local hook = require("bifrost.hook")
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function readRepo(rel) local f = io.open(REPO .. "/" .. rel, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n")) end
local function fakeGet(url) return readRepo(url:gsub("^fake://", "")), "404" end
local function resign() PYSH("cd '" .. REPO .. "' && GTNH_OC_KEY='" .. (os.getenv("GTNH_OC_KEY") or "/tmp/testkey") .. "' python3 tools/release.py >/dev/null") end
local function edit(rel, tail) local f = io.open(REPO .. "/" .. rel, "ab"); f:write(tail); f:close() end
U.write(U.KEY_FILE, KEYHEX .. "\n"); U.write(S.CFG_FILE, "url=fake://\n"); S.setLogger(function() end)

local asgardUp = true
local queue = {}
local T = { addr = "local" }
function T.send(p) if not asgardUp then return true end
  local r = S.handle(p, "colossus-box", M.t); if r then queue[#queue+1] = r end; return true end
-- Like the real transports: waiting for a reply takes time.
function T.recv(timeout)
  if #queue == 0 then M.advance(math.min(timeout or 1, 1)); return nil end
  return table.remove(queue, 1), "local"
end
P.localTransport = function() return T end
local function fetch(f) return P.fetchBlob(T, f.sha, f.size + 16) end

assert(S.poll(fakeGet))
local st = C.loadState()
local body = C.verifyManifest(S.state.text, U.loadKey())
for _, top in ipairs({ "asgard", "colossus" }) do
  for _, n in ipairs(C.closure(body, top)) do
    if C.installedVer(st, n) ~= body.packages[n].ver then
      assert(C.stage(n, body.packages[n], fetch)); assert(C.install(st, n, body.packages[n]))
    end
  end
end
st.release = body.release; C.saveState(st)

-- Supervisor state as it would be under `bifrost run colossus`.
local HS = hook._S
HS.pkg, HS.names, HS.server = "colossus", { "colossus", "asgard" }, "local"
hook.K.CHECK_DELAY = { 1, 1 }
-- Asgard "stops" on the ctl signal and "starts" when rc is run.
local realPush = M.computer.pushSignal
M.computer.pushSignal = function(name, ...)
  if name == "asgard_ctl" then asgardUp = false; return true end
  return realPush(name, ...)
end
local startWorks = true
package.loaded.shell = { execute = function(cmd) if cmd:find("rc asgard start", 1, true) and startWorks then asgardUp = true end end }

local function runAgent(seconds) for _ = 1, seconds do M.advance(1); pcall(hook._agentTick, M.t) end end

-- Release 2: Asgard changes only.
edit("Asgard/lib/asgard/server.lua", "\n-- v2\n"); resign(); assert(S.poll(fakeGet))
hook._onHorn(S.hornPacket(), "local")
runAgent(40)
st = C.loadState()
check("Asgard updated to v2 without restarting Colossus", C.installedVer(st, "asgard") == 2 and HS.exitReason == nil)
check("Colossus untouched", C.installedVer(st, "colossus") == 1)
check("Asgard running again", asgardUp)
check("slot released after the service update", S.state.slot == nil)
check("nothing left pending", HS.staged == nil)

-- Release 3: new Asgard never comes back up.
edit("Asgard/lib/asgard/server.lua", "\n-- v3\n"); resign(); assert(S.poll(fakeGet))
hook._onHorn(S.hornPacket(), "local")
startWorks = false
M.at(M.t + 15, function() startWorks = true end)   -- only the rollback's start works
runAgent(120)
st = C.loadState()
check("failed Asgard update rolled back to v2", C.installedVer(st, "asgard") == 2 and st.bad.asgard == 3)
check("old Asgard restarted after the rollback", asgardUp)
check("rolled-back files are v2's", U.read("/usr/lib/asgard/server.lua"):find("-- v2", 1, true)
      and not U.read("/usr/lib/asgard/server.lua"):find("-- v3", 1, true))
for _, r in ipairs(results) do print(r) end
