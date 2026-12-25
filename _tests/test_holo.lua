-- test_holo.lua : base map survey + hologram rendering, against a fake
-- geolyzer that adds noise the way OpenComputers does.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_holo.lua [dump-file]
local M = dofile("ocmock.lua")
M.install("../Holo/lib/?.lua")
M.maxT = 1e7
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end
local core = require("holo.core")
core.MAP_PATH = os.tmpname()

---------------------------------------------------------------- fake world (coords relative to the geolyzer)
local function hardness(x, y, z)
  if y <= -8 then return -1 end                                -- bedrock
  if x >= 20 and x <= 26 and z >= -26 and z <= -20 and y == -1 then return 100 end   -- pond
  if y == -1 then return 0.6 end                                -- grass
  if y < -1 then return 1.5 end                                 -- stone
  -- house: stone-brick walls x 5..15, z 5..15, y 0..5, hollow, open door
  if x >= 5 and x <= 15 and z >= 5 and z <= 15 and y >= 0 and y <= 5 then
    local wall = x == 5 or x == 15 or z == 5 or z == 15 or y == 5
    if wall and not (x == 10 and z == 5 and y <= 1) then return 2.0 end
    return 0
  end
  if x >= -12 and x <= -5 and z == 0 and y >= 0 and y <= 1 then return 6 end   -- machine row
  return 0
end
math.randomseed(7)
local calls, maxVol = 0, 0
local geo = { scan = function(x, z, y, w, d, h)
  calls = calls + 1
  maxVol = math.max(maxVol, w * d * h)
  assert(w * d * h <= 64, "volume too large")
  local data = {}
  for ry = y, y + h - 1 do for rz = z, z + d - 1 do for rx = x, x + w - 1 do
    local i = (rx - x) + ((rz - z) + (ry - y) * d) * w + 1
    local hv = hardness(rx, ry, rz)
    if hv == 0 then data[i] = 0
    else
      local dist = math.sqrt(rx * rx + ry * ry + rz * rz)
      data[i] = hv + (math.random() * 2 - 1) / 33 * dist * 2       -- OC: noise * distance * geolyzerNoise
    end
  end end end
  return data
end }

---------------------------------------------------------------- classify
check("classify: air, soil, stone, machine, fluid, noisy-negative = soft",
  core.classify(0) == 0 and core.classify(0.6) == 1 and core.classify(1.5) == 2 and core.classify(6) == 3
  and core.classify(100) == 1 and core.classify(-1) == 1)

---------------------------------------------------------------- survey
local map = core.survey(geo, { floor = -8 })
check(("survey: 2048 scans of at most 64 blocks (%d, max %d)"):format(calls, maxVol), calls == 2048 and maxVol == 64)
-- map cell (x,z,y) 0-based: block = x-32, z-32, y-8
local function at(bx, by, bz) return core.classQ(core.cell(map, bx + 32, bz + 32, by + 8)) end
check("survey: near house wall is stone-class", at(5, 2, 8) == 2)
check("survey: house interior and doorway are air", at(10, 2, 10) == 0 and at(10, 0, 5) == 0)
check("survey: machine row is machine-class", at(-8, 0, 0) == 3)
check("survey: grass is soil-class near the centre", at(0, -1, 2) == 1)
check("survey: pond counts as soft (not a machine)", at(23, -1, -23) == 1)
check("survey: bedrock layer reads as a block (not a hole)", at(0, -8, 0) ~= 0)

-- Far away the raw readings speckle; the median filter should fix most of it.
local cls = core.classes(map)
local rawOK, filtOK, n = 0, 0, 0
for x = 5, 15 do for z = 5, 15 do for y = 0, 5 do
  if hardness(x, y, z) == 2.0 and math.sqrt(x * x + y * y + z * z) > core.TRUST then
    local filtered = core.cell(cls, x + 32, z + 32, y + 8)
    if filtered > 0 then                              -- (exposed surface blocks only)
      n = n + 1
      if at(x, y, z) == 2 then rawOK = rawOK + 1 end
      if filtered == 2 then filtOK = filtOK + 1 end
    end
  end
end end end
check(("median filter: far wall colour right %d/%d raw -> %d/%d filtered"):format(rawOK, n, filtOK, n),
  n > 100 and filtOK >= rawOK and filtOK / n >= 0.97)

-- and the ground: far-away grass should stay grass (soil colour)
local gRaw, gF, gn = 0, 0, 0
for x = -32, 31 do for z = -32, 31 do
  local inHouse = x >= 4 and x <= 16 and z >= 4 and z <= 16
  local nearThing = (x >= -13 and x <= -4 and z >= -1 and z <= 1) or (x >= 19 and x <= 27 and z >= -27 and z <= -19)
  if not inHouse and not nearThing and math.sqrt(x * x + 1 + z * z) > core.TRUST then
    gn = gn + 1
    if at(x, -1, z) == 1 then gRaw = gRaw + 1 end
    if core.cell(cls, x + 32, z + 32, -1 + 8) == 1 then gF = gF + 1 end
  end
end end
check(("filter, 1 pass: far grass right %d/%d raw -> %d/%d filtered"):format(gRaw, gn, gF, gn), gF / gn >= 0.92 and gF > gRaw)
check("box sides not drawn (outside the scan counts as solid)", core.cell(cls, 0, 10, -5 + 8) == 0 and core.cell(cls, 63, 40, -3 + 8) == 0)

-- two passes (the default for holo map): near-perfect colours
do
  local map2 = core.survey(geo, { floor = -8, passes = 2 })
  local cls2 = core.classes(map2)
  local ok2, n2 = 0, 0
  for x = -32, 31 do for z = -32, 31 do
    local inHouse = x >= 4 and x <= 16 and z >= 4 and z <= 16
    local nearThing = (x >= -13 and x <= -4 and z >= -1 and z <= 1) or (x >= 19 and x <= 27 and z >= -27 and z <= -19)
    if not inHouse and not nearThing then
      n2 = n2 + 1
      if core.cell(cls2, x + 32, z + 32, -1 + 8) == 1 then ok2 = ok2 + 1 end
    end
  end end
  check(("filter, 2 passes: ground colour right %d/%d"):format(ok2, n2), ok2 / n2 >= 0.98)
end

---------------------------------------------------------------- save / load
core.save(map)
local back = core.load()
local same = back and back.size == 64 and back.height == 32
for x = 0, 63 do if not same or back.rows[x] ~= map.rows[x] then same = false end end
check("save/load round trip", same)

---------------------------------------------------------------- render
local fn = core.mapVoxels(map)
local raw = core.raw(fn)
check(("render: setRaw buffer is 48*48*32 bytes (%d)"):format(#raw), #raw == 48 * 48 * 32)
local function voxel(hx, hz, hy) return raw:byte(hx * 48 * 32 + hz * 32 + hy + 1) end   -- nesting x, z, y
local function hxOf(bx)          -- the hologram column whose blocks include bx
  local b = bx + 32
  for hx = 0, 47 do
    if math.floor(hx * 64 / 48) <= b and b <= math.max(math.floor(hx * 64 / 48), math.floor((hx + 1) * 64 / 48) - 1) then return hx end
  end
end
check("render: house wall voxel", voxel(hxOf(5), hxOf(10), 2 + 8) == 2)
check("render: machine voxel wins its column", voxel(hxOf(-8), hxOf(0), 0 + 8) == 3)
check("render: hollow: deep stone gone, ground skin kept", voxel(hxOf(-20), hxOf(-20), -5 + 8) == 0
  and voxel(hxOf(-20), hxOf(-20), -1 + 8) == 1)
local solid = core.raw(core.mapVoxels(map, { solid = true }))
check("render --solid keeps the ground", solid:byte(hxOf(-20) * 1536 + hxOf(-20) * 32 + (-5 + 8) + 1) == 2)
local mono = core.raw(core.mono(fn))
local only01 = true
for i = 1, #mono, 97 do if mono:byte(i) > 1 then only01 = false end end
check("tier 1: one colour only", only01)

-- show() on a fake projector
local got = {}
local holo = { maxDepth = function() return 2 end, setRaw = function(s) got.raw = s end,
  setPaletteColor = function(i, c) got["p" .. i] = c end, setRotationSpeed = function() end, setRotation = function() end }
core.show(holo, fn)
check("show: palette set and buffer sent", got.raw == raw and got.p3 == core.PALETTE[3])
got = {}
holo.maxDepth = function() return 1 end
local t1 = core.show(holo, fn)
check("show: tier 1 detected, no palette, mono buffer", t1 == true and got.p1 == nil and got.raw == mono)

---------------------------------------------------------------- decorations
local function count(s) local n = { 0, 0, 0, 0 } for i = 1, #s do local b = s:byte(i); n[b + 1] = n[b + 1] + 1 end return n end
local cog = core.raw(core.cog(12))
local nc = count(cog)
check(("cog: rim, spokes, hub and ring all drawn (%d/%d/%d voxels)"):format(nc[2], nc[3], nc[4]), nc[2] > 50 and nc[3] > 500 and nc[4] > 50)
local atom = core.raw(core.atom())
local na = count(atom)
check(("atom: nucleus and rings (%d/%d/%d)"):format(na[2], na[3], na[4]), na[2] > 50 and na[3] > 50 and na[4] > 100)

-- optional: dump buffers for a picture
if arg and arg[1] then
  local f = io.open(arg[1], "wb"); f:write(raw, cog, atom); f:close()
end
os.remove(core.MAP_PATH)
local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
