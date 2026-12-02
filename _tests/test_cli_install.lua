-- `bifrost install` never leaves a box on the default node ID (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_cli_install.lua <repo copy> <temp root> <key hex>
local REPO, ROOT, KEYHEX = arg[1], arg[2], arg[3]
local M = dofile("ocmock.lua")
M.install()
package.loaded.filesystem = dofile("realfs.lua")
package.path = "../Bifrost/lib/?.lua;../Asgard/lib/?.lua;" .. package.path
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function readRepo(rel) local f = io.open(REPO .. "/" .. rel, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n")) end
local U = require("bifrost.util")
local S = require("asgard.server")
local cli = require("bifrost.cli")
S.setLogger(function() end)
local said = {}
cli.out(function(s) said[#said+1] = s end)
local queue = {}
local T = { addr = "local" }
function T.send(p) local r = S.handle(p, "box", M.t); if r then queue[#queue+1] = r end; return true end
function T.recv(t) if #queue == 0 then M.advance(math.min(t or 1, 1)); return nil end return table.remove(queue, 1), "local" end
cli.findAsgard = function() return T, S.hornPacket() end

local function freshBox()
  PYFS.remove(ROOT); PYFS.mkdir(ROOT); U.root = ROOT
  U.write(U.KEY_FILE, KEYHEX .. "\n"); U.write(S.CFG_FILE, "url=fake://\n")
  S.state.text, S.state.body = nil, nil
  assert(S.poll(function(url) return readRepo(url:gsub("^fake://", "")), "404" end))
  said = {}
end

-- 1. Old copy found: carried over, nothing asked.
freshBox()
U.write("/home/lce.lua", 'local NODE_ID   = "icarus_2"   -- must match Colossus node entry\n')
local asked = false
cli.ask = function() asked = true; return "x" end
check("old ID carried over", cli.install("icarus") and U.loadKV("/etc/icarus/node.cfg").NODE_ID == "icarus_2")
check("nothing asked when the ID was found", not asked)

-- 2. Old copy somewhere else: asks, and the answer is used.
freshBox()
cli.ask = function(prompt) asked = prompt; return "icarus_7\n" end
check("installs with the ID typed in", cli.install("icarus") and U.loadKV("/etc/icarus/node.cfg").NODE_ID == "icarus_7")
check("it asked for the ID", type(asked) == "string" and asked:find("Node ID", 1, true) ~= nil)

-- 3. No answer: nothing installed.
freshBox()
cli.ask = function() return "" end
check("refuses without a node ID", cli.install("icarus") == false and not U.exists("/usr/bin/icarus.lua"))

-- 4. Explicit path to the old file works.
freshBox()
U.write("/opt/old/myturbine.lua", 'local NODE_ID   = "icarus_3"\n')
asked = false; cli.ask = function() asked = true; return "x" end
check("old file at a custom path", cli.install("icarus", "/opt/old/myturbine.lua")
      and U.loadKV("/etc/icarus/node.cfg").NODE_ID == "icarus_3" and not asked)
for _, r in ipairs(results) do print(r) end
