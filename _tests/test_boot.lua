-- First-time install with dist/bifrost-boot.lua straight from "GitHub" (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   lua5.3 test_boot.lua <repo copy with dist/> <key hex>
-- WRITES TO THE REAL /etc /usr /var /home of the machine it runs on: run it
-- only in a throwaway container.
local REPO, KEYHEX = arg[1], arg[2]
local realOpen = io.open
local M = dofile("ocmock.lua")
M.install()
io.open = realOpen
package.loaded.filesystem = dofile("realfs.lua")
for _, d in ipairs({ "/etc/bifrost", "/usr/lib/bifrost", "/usr/lib/asgard", "/var/bifrost", "/etc/asgard", "/etc/rc.d/asgard.lua", "/usr/bin/bifrost.lua" }) do PYFS.remove(d) end
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local function readRepo(rel) local f = io.open(REPO .. "/" .. rel, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s end

-- Fake internet card serving the repo at the real GitHub URL.
local BASE = "https://raw.githubusercontent.com/DestroOmega/GTNH-OC-Progs/main/"
local requests = 0
M.addDevice("inet", "internet", { request = function(url)
  requests = requests + 1
  local body = readRepo(url:sub(#BASE + 1)) or "404: Not Found"
  local sent = false
  return { read = function() if sent then return nil end; sent = true; return body end, close = function() end }
end })
-- The boot bundle asks for the key when there isn't one.
io.read = function() return KEYHEX end
local printed = {}
local realWrite = io.write
io.write = function(...) for _, s in ipairs({ ... }) do printed[#printed+1] = s end end
print = function(...) local t = {} for i = 1, select("#", ...) do t[#t+1] = tostring(select(i, ...)) end printed[#printed+1] = table.concat(t, " ") end

local fn = assert(loadfile(REPO .. "/dist/bifrost-boot.lua"))
local ok, err = pcall(fn, "asgard", "--github")
io.write = realWrite
local all = table.concat(printed, "\n")
check("boot bundle ran", ok)
check("key prompted and saved", (realOpen("/etc/bifrost/key") or {read=function() end}):read("*a") ~= nil)
check("signature verified from GitHub", all:find("signature OK", 1, true) ~= nil)
check("Asgard and Bifrost installed", realOpen("/usr/lib/asgard/server.lua") ~= nil and realOpen("/usr/lib/bifrost/hook.lua") ~= nil
      and realOpen("/etc/rc.d/asgard.lua") ~= nil and realOpen("/usr/bin/bifrost.lua") ~= nil)
check("asgard.cfg written with the repo URL", (function() local f = realOpen("/etc/asgard/asgard.cfg"); local s = f and f:read("*a") or ""
      return s:find(BASE, 1, true) ~= nil end)())
local f = realOpen("/usr/lib/bifrost/core.lua"); local inst = f:read("*a"); f:close()
check("installed copy matches the repo", inst == readRepo("Bifrost/lib/bifrost/core.lua"))
if not ok then print("ERR", err) end
for _, r in ipairs(results) do print(r) end
realWrite(table.concat(results, "\n") .. "\n")
realWrite("--- boot output ---\n" .. all .. "\n")
