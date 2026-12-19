-- test_capmaint.lua : Colossus reads supercap maintenance in every wording.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_capmaint.lua
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end
local f = assert(io.open("../Colossus/control.lua")); local src = f:read("a"); f:close()
local a = src:find("local GT_EN = {", 1, true)
local b = src:find("local function parseMaintenance", a, true)
local e = select(2, src:find("\nend\n", b, true))
local P = assert(load(src:sub(a, e) ..
  "\nreturn { maint = parseMaintenance, num = parseSensorNumber, time = parseTimeString }"))()
local F = P.maint
check("old: working perfectly -> fine", F({ "EU Stored: 5 EU", "§aMaintenance Status: §aWorking perfectly§r" }) == false)
check("old: needs maintenance -> true", F({ "Maintenance Status: §cHas Problems§r" }) == true)
check("turbine-style: no maintenance issues -> fine", F({ "§aNo Maintenance issues§r" }) == false)
check("turbine-style: needs maintenance -> true", F({ "§cNeeds Maintenance§r" }) == true)
check("2.9.2 key: problems 0 -> fine", F({ "GT5U.multiblock.problems.efficiency.fmt\\\\§a0§r\\\\§e100.0%§r" }) == false)
check("2.9.2 key: problems 2 -> true", F({ "GT5U.multiblock.problems.efficiency.fmt\\\\§c2§r\\\\§e85.0%§r" }) == true)
check("no maintenance info at all -> unknown (nil), not 'fine'", F({ "EU Stored: 5 EU", "Total Capacity: 9 EU" }) == nil)
-- Exact output of the real 2.9.2 supercap, 2026-12-19
local LSC = {
  "kekztech.infodata.operational_data",
  "kekztech.infodata.lapotronic_super_capacitor.eu_stored\\\\19,355,784,288",
  "kekztech.infodata.lapotronic_super_capacitor.eu_stored\\\\1.94x10^10",
  "kekztech.infodata.lapotronic_super_capacitor.used_capacity\\\\71.69%",
  "kekztech.infodata.lapotronic_super_capacitor.total_capacity\\\\27,000,000,000",
  "kekztech.infodata.lapotronic_super_capacitor.total_capacity\\\\2.70x10^10",
  "kekztech.infodata.lapotronic_super_capacitor.passive_loss\\\\156",
  "kekztech.infodata.lapotronic_super_capacitor.eu_in\\\\0",
  "kekztech.infodata.lapotronic_super_capacitor.eu_out\\\\0",
  "kekztech.infodata.lapotronic_super_capacitor.avg_eu_in.sec\\\\0\\\\5",
  "kekztech.infodata.lapotronic_super_capacitor.avg_eu_out.sec\\\\10,567\\\\5",
  "kekztech.infodata.lapotronic_super_capacitor.avg_eu_in.min5\\\\0",
  "kekztech.infodata.lapotronic_super_capacitor.avg_eu_out.min5\\\\9,446",
  "kekztech.infodata.lapotronic_super_capacitor.time_to.empty\\\\1.04 days",
  "kekztech.infodata.multi.maintenance_status.ok",
  "kekztech.infodata.lapotronic_super_capacitor.wireless_mode.disabled",
  "kekztech.infodata.lapotronic_super_capacitor.capacitors\\\\§4§nUHV§r\\\\0",
  "kekztech.infodata.lapotronic_super_capacitor.wireless_eu\\\\§c0",
}
check("real LSC: maintenance ok -> fine (the false alarm)", F(LSC) == false)
check("real LSC: EU stored", P.num(LSC, "EU Stored:") == 19355784288)
check("real LSC: total capacity", P.num(LSC, "Total Capacity:") == 27000000000)
check("real LSC: avg in (5 s)", P.num(LSC, "Avg EU In:") == 0)
check("real LSC: avg out (5 s), not the 5-min line", P.num(LSC, "Avg EU Out:") == 10567)
check("real LSC: passive loss", P.num(LSC, "Passive Loss:") == 156)
check("real LSC: time to empty", P.time(LSC) == "Empty: 1.04 days")
check("unknown LSC maintenance status -> needs maintenance",
  F({ "kekztech.infodata.multi.maintenance_status.has_problems" }) == true)
check("number-only line isn't mistaken for a key", P.num({ "EU Stored: 1.5x10^3 EU" }, "EU Stored:") == 1.5)

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
