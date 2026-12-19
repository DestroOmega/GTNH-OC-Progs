-- test_gtsensor.lua : GT 2.9.2 translation-key sensor lines are read right.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_gtsensor.lua
-- Lifts gtText/stripColor/parseSensor straight out of each node program,
-- then feeds them the exact lines a 2.9.2 large turbine sent in-game.
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

-- Real output from SKALA's turbine, 2026-12-19 (backslashes as sent).
local TURBINE = {
  "GT5U.infodata.turbine.output\\\\§cTurbine stopped§r\\\\§c0§r",
  "§aNo Maintenance issues§r",
  "GT5U.infodata.turbine.efficiency\\\\§e0.0§r",
  "GT5U.infodata.turbine.energy\\\\§a592§r\\\\§e67,109,376§r",
  "GT5U.infodata.turbine.flow\\\\§e14,400§r\\\\s\\\\§eTight§r",
  "GT5U.infodata.turbine.fuel\\\\§60§r",
  "GT5U.infodata.turbine.dmg\\\\§c60§r",
  "GT5U.infodata.turbine.pollution\\\\§a100§r",
  "GT5U.multiblock.recipesDone.fmt\\\\§a47,985§r",
}
local TURBINE_1BS = {}   -- same lines if the server sends single backslashes
for i, l in ipairs(TURBINE) do TURBINE_1BS[i] = l:gsub("\\\\", "\\") end
local OLD = { "Turbine Damage: 25%", "Current Speed: 100%", "§cNeeds Maintenance§r" }

local function lift(path)
  local f = assert(io.open(path)); local src = f:read("a"); f:close()
  local a = src:find("local GT_EN = {", 1, true)
  local b = src:find("local function parseSensor", a, true)
  assert(a and b, "markers missing in " .. path)
  -- parseSensor ends at the first line that is exactly "end"
  local e = select(2, src:find("\nend\n", b, true))
  local chunk = src:sub(a, e) .. "\nreturn { gtText = gtText, strip = stripColor, parse = parseSensor }"
  return assert(load(chunk, "=" .. path))()
end

for _, path in ipairs({ "../Skala/controller.lua", "../Vulcan/vulcan.lua", "../Icarus/lce.lua",
                        "../Prometheus/reactor.lua" }) do
  local name = path:match("%.%./(%w+)/")
  local okL, F = pcall(lift, path)
  check(name .. ": parse functions load", okL)
  if okL then
    check(name .. ": damage from 2.9.2 line = 60", F.parse(TURBINE, "turbine damage") == 60)
    check(name .. ": damage with single backslashes = 60", F.parse(TURBINE_1BS, "turbine damage") == 60)
    check(name .. ": old English still parses", F.parse(OLD, "turbine damage") == 25)
    check(name .. ": speed (efficiency %) = 0", F.parse(TURBINE, "current speed") == 0)
    check(name .. ": output line has eu/t = 0", F.parse(TURBINE, "eu/t") == 0)
    check(name .. ": recipes number keeps commas", F.parse(TURBINE, "recipes finished") == 47985)
    check(name .. ": translated damage reads naturally",
      F.strip(TURBINE[7]) == "Turbine Damage: 60 %")
    check(name .. ": unknown key keeps its words and values",
      F.strip("GT5U.infodata.mystery.thing\\\\§a42§r") == "mystery thing: 42")
    check(name .. ": plain lines untouched", F.strip("§aNo Maintenance issues§r") == "No Maintenance issues")
    check(name .. ": no-damage line -> nil, not 100", F.parse({ TURBINE[1], TURBINE[2] }, "turbine damage") == nil)
  end
end

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
