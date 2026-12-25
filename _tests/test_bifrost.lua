-- Bifrost/Asgard release, install, update and rollback tests (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_bifrost.lua <repo copy> <temp root> <key hex>
-- The repo copy needs a signed manifest.lua (tools/release.py). The test
-- edits files in that copy and re-signs via `python3 tools/release.py`.
local REPO, ROOT, KEYHEX = arg[1], arg[2], arg[3]
local M = dofile("ocmock.lua")
M.install()
io.open = M.realOpen or io.open
package.loaded.filesystem = dofile("realfs.lua")
package.path = "../Bifrost/lib/?.lua;../Asgard/lib/?.lua;" .. package.path
PYFS.remove(ROOT); PYFS.mkdir(ROOT)

local U = require("bifrost.util"); U.root = ROOT
local H = require("bifrost.sha256")
local P = require("bifrost.proto")
local C = require("bifrost.core")
local S = require("asgard.server")
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n; return c end
local function readRepo(rel) local f = io.open(REPO .. "/" .. rel, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n")) end
local function fakeGet(url) return readRepo(url:gsub("^fake://", "")), "404" end
local function resign() PYSH("cd '" .. REPO .. "' && GTNH_OC_KEY='" .. (os.getenv("GTNH_OC_KEY") or "/tmp/testkey") .. "' python3 tools/release.py >/dev/null") end

U.write(U.KEY_FILE, KEYHEX .. "\n")
U.write(S.CFG_FILE, "url=fake://\n")
local key = U.loadKey()

-- Direct transport: requests go straight into Asgard's handler.
local queue = {}
local T = { addr = "asgard", kind = "direct" }
function T.send(p) local r = S.handle(p, "boxA", M.t); if r then queue[#queue+1] = r end; return true end
function T.recv() return table.remove(queue, 1), "asgard" end
local function fetch(f) return P.fetchBlob(T, f.sha, f.size + 16) end

-- ---------------------------------------------------------------- release 1
local okP, why = S.poll(fakeGet)
check("Asgard accepts signed release 1", okP == true)
check("Asgard cached every file", #U.list(S.BLOBS) >= 20)
local horn = S.hornPacket()
check("horn lists per-package versions", horn.pk.skala == 1 and horn.pk.vulcan == 1 and horn.release == 1)

-- An old Skala already on the box, with its own settings in the code.
U.write("/usr/lib/skala/controller.lua",
  "local CFG = {\n  REACTOR   = \"aaaa-bbbb\",  -- pinned\n  NODE_ID     = \"skala_7\",\n  HEAT_SCRAM_F  = 0.12,\n  NET_ENABLED = true,\n}\n")
U.write("/home/.shrc", "cd /home\nskala\n")

local state = C.loadState()
local text = P.fetchBlob(T, "manifest", 131072)
local body = C.verifyManifest(text, key, state.release)
check("manifest fetched in chunks and signature verified", body and body.release == 1)
local def = body.packages.skala
local okM, from, vals = C.migrateSettings(def)
check("old settings carried into node.cfg", okM and vals.NODE_ID == "skala_7" and vals.REACTOR == "aaaa-bbbb"
      and vals.HEAT_SCRAM_F == 0.12 and vals.NET_ENABLED == true)
local nc = U.loadKV("/etc/skala/node.cfg")
check("node.cfg readable as key=value", nc.NODE_ID == "skala_7" and nc.HEAT_SCRAM_F == 0.12)
for _, n in ipairs(C.closure(body, "skala")) do
  assert(C.stage(n, body.packages[n], fetch)); assert(C.install(state, n, body.packages[n]))
end
state.release = 1; C.saveState(state)
check("no second copy staged on the Asgard box (uses its cache)", #U.list("/var/bifrost/stage/skala") == 0)
check("skala and its dependency bifrost installed", C.installedVer(state, "skala") == 1 and C.installedVer(state, "bifrost") == 1)
check("installed files match the repo byte for byte",
  U.read("/usr/lib/skala/controller.lua") == readRepo("Skala/controller.lua")
  and U.read("/usr/lib/bifrost/hook.lua") == readRepo("Bifrost/lib/bifrost/hook.lua"))
local changes = C.fixAutostart("skala", def)
local shrc = U.read("/home/.shrc")
check("autostart switched to 'bifrost run skala'", shrc:find("bifrost run skala", 1, true) and not shrc:find("\nskala\n", 1, true)
      and U.read("/home/.shrc.bak") ~= nil)
check("node.cfg is kept on a second migration", select(1, C.migrateSettings(def)) == false)

-- ---------------------------------------------------------------- release 2: only Skala changes
local f = io.open(REPO .. "/Skala/ui.lua", "a"); f:write("\n-- release 2 test edit\n"); f:close()
resign()
check("Asgard picks up release 2", S.poll(fakeGet) == true)
horn = S.hornPacket()
check("only skala's version moved", horn.pk.skala == 2 and horn.pk.vulcan == 1 and horn.pk.bifrost == 1)
text = P.fetchBlob(T, "manifest", 131072)
body = C.verifyManifest(text, key, state.release)
local want = C.wanted(state, body, { "skala" })
check("a Skala box wants exactly skala", #want == 1 and want[1] == "skala")
check("a Vulcan box wants nothing", #C.wanted({ packages = { vulcan = { ver = 1 }, bifrost = { ver = 1 } }, bad = {} }, body, { "vulcan" }) == 0)
assert(C.stage("skala", body.packages.skala, fetch))
check("update installs", C.install(state, "skala", body.packages.skala) and C.installedVer(state, "skala") == 2)
check("new ui.lua on disk", U.read("/usr/lib/skala/ui.lua"):find("release 2 test edit", 1, true) ~= nil)
check("rollback restores v1", C.rollback(state, "skala", "test") and C.installedVer(state, "skala") == 1
      and not U.read("/usr/lib/skala/ui.lua"):find("release 2 test edit", 1, true))
check("rolled-back version is not offered again", #C.wanted(state, body, { "skala" }) == 0)

-- ---------------------------------------------------------------- Heimdall
local sig, b2 = P.splitManifest(text)
local forged = "--HMAC " .. sig .. "\n" .. b2:gsub("release = 2", "release = 9")
check("forged manifest rejected", C.verifyManifest(forged, key) == nil)
check("wrong key rejected", C.verifyManifest(text, H.fromHex(("ab"):rep(32))) == nil)
local old1 = U.read("/var/asgard/manifest.lua")  -- (that's release 2 now)
check("older signed release refused (replay)", C.verifyManifest(text, key, 3) == nil)
-- corrupt a cached blob: the box must refuse the download
local victim = body.packages.vulcan.files[1].sha
U.write(S.BLOBS .. victim, "print('evil')\n")
local okV, whyV = C.stage("vulcan", body.packages.vulcan, fetch)
check("tampered file rejected by hash", okV == nil and tostring(whyV):find("hash mismatch", 1, true) ~= nil)
check("server refuses unsigned manifest from GitHub", (function()
  local fm = io.open(REPO .. "/manifest.lua", "rb"); local real = fm:read("*a"); fm:close()
  local function evilGet(url) if url:find("manifest") then return real:gsub("release = 2", "release = 5") end return fakeGet(url) end
  local r, w = S.poll(evilGet); return r == false and w == "bad signature" end)())

-- ---------------------------------------------------------------- update slot
local function slot(box, op, now) return S.handle({ t = "slot", op = op or "acquire", box = box, rid = 1 }, box, now) end
M.t = 1000
check("first box gets the slot", slot("A").ok == true)
check("second box is refused while A holds it", slot("B").ok == false)
check("A can renew", slot("A").ok == true)
slot("A", "release")
check("slot free after release", slot("B").ok == true); slot("B", "release")
S.handle({ t = "hold", hold = true }, "colossus", 1000)
check("Colossus hold blocks a new slot", slot("C", nil, 1001).ok == false)
check("a stale hold stops counting", slot("C", nil, 1000 + S.HOLD_FRESH + 1).ok == true)
check("lease expires if never released", slot("D", nil, 1000 + S.HOLD_FRESH + 1 + S.LEASE_S + 1).ok == true)

-- Version labels (2026-12, Claude Opus 5.5): "major.minor" for people,
-- falling back to the plain counter for installs from before labels.
do
  local st = { packages = { a = { ver = 9, label = "7.2" }, b = { ver = 4 } } }
  check("label: shown when the release had one", C.installedLabel(st, "a") == "7.2")
  check("label: old install falls back to the number", C.installedLabel(st, "b") == "4")
  check("label: missing package is nil", C.installedLabel(st, "zz") == nil)
  check("label: Bifrost still compares the counter", C.installedVer(st, "a") == 9)
end

for _, r in ipairs(results) do print(r) end
