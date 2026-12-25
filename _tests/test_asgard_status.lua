-- test_asgard_status.lua : Asgard's local status signal, and Colossus
-- picking it up for its header and NODES tab.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_asgard_status.lua
local M = dofile("ocmock.lua")
M.install()
package.path = "../Bifrost/lib/?.lua;../Asgard/lib/?.lua;" .. package.path
local S = require("asgard.server")
S.setLogger(function() end)
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

-- A release is loaded (normally from the cached manifest)
S.state.body = { release = 12, packages = {
  skala = { ver = 9, label = "4.2" }, colossus = { ver = 14, label = "9.0" } } }

local p = S.statusPacket(100)
check("status: release and versions", p.t == "status" and p.release == 12 and p.pk.skala == 9 and p.pl.colossus == "9.0")
check("status: slot free, no hold", p.slot == nil and p.hold == false)

S.handle({ t = "slot", op = "acquire", box = "box-skala" }, "x", 100)
p = S.statusPacket(160)
check("status: slot holder and time left", p.slot == "box-skala" and p.slotLeft == S.LEASE_S - 60)
p = S.statusPacket(100 + S.LEASE_S + 1)
check("status: expired lease shows free", p.slot == nil)

S.handle({ t = "slot", op = "release", box = "box-skala" }, "x", 200)
S.handle({ t = "hold", hold = true }, "x", 200)
p = S.statusPacket(210)
check("status: hold flag", p.hold == true and p.slot == nil)
p = S.statusPacket(200 + S.HOLD_FRESH + 1)
check("status: stale hold drops off", p.hold == false)

local h = S.hornPacket()
check("horn now carries labels (older Bifrost ignores them)", h.pl and h.pl.skala == "4.2" and h.pk.skala == 9)

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
