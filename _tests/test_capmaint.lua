-- test_capmaint.lua : Colossus reads supercap maintenance in every wording.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_capmaint.lua
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end
local f = assert(io.open("../Colossus/control.lua")); local src = f:read("a"); f:close()
local a = src:find("local GT_EN = {", 1, true)
local b = src:find("local function parseMaintenance", a, true)
local e = select(2, src:find("\nend\n", b, true))
local chunk = src:sub(a, b - 1)
-- keep only gtText and stripColor from the middle part, then parseMaintenance
local mid = chunk:sub(1, (select(2, chunk:find("local function stripColor.-\nend\n"))))
local F = assert(load(mid .. src:sub(b, e) .. "\nreturn parseMaintenance"))()
check("old: working perfectly -> fine", F({ "EU Stored: 5 EU", "§aMaintenance Status: §aWorking perfectly§r" }) == false)
check("old: needs maintenance -> true", F({ "Maintenance Status: §cHas Problems§r" }) == true)
check("turbine-style: no maintenance issues -> fine", F({ "§aNo Maintenance issues§r" }) == false)
check("turbine-style: needs maintenance -> true", F({ "§cNeeds Maintenance§r" }) == true)
check("2.9.2 key: problems 0 -> fine", F({ "GT5U.multiblock.problems.efficiency.fmt\\\\§a0§r\\\\§e100.0%§r" }) == false)
check("2.9.2 key: problems 2 -> true", F({ "GT5U.multiblock.problems.efficiency.fmt\\\\§c2§r\\\\§e85.0%§r" }) == true)
check("no maintenance info at all -> unknown (nil), not 'fine'", F({ "EU Stored: 5 EU", "Total Capacity: 9 EU" }) == nil)
local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
