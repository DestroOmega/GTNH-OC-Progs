-- holo/core.lua : base maps and decorations for the hologram projector.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Hologram projector: 48 x 48 x 32 voxels (x, z, y). Tier 1 shows one
-- colour, tier 2 three (palette slots 1-3, any RGB). setRaw() takes the
-- whole volume in one call: one byte per voxel, nested x, z, y.
--
-- Geolyzer: scan() reads up to 64 blocks per call within 32 blocks of it.
-- Air reads exactly 0; anything else reads its hardness plus noise that
-- grows with distance (about +-2 at the edge). So shapes are exact and
-- only the colour classes blur far away; --passes N averages scans.

local M = {}
M.HW, M.HH = 48, 32               -- hologram width (x and z) and height
M.R = 32                          -- geolyzer range
M.MAP_PATH = "/home/holo/map.dat"
M.sleep = function(s) os.sleep(s) end

-- Default colours: soil/soft, stone/brick/wood, metal/machines
M.PALETTE = { 0x3A9D2C, 0x8C8C8C, 0x33B5FF }

---------------------------------------------------------------- survey
-- Hardness -> colour class: 0 air, 1 soft (dirt, sand, grass, glass,
-- leaves, wool; and fluids), 2 stone/brick/wood/cobble, 3 metal/machines.
-- The soft/stone cut sits midway between grass (0.6) and stone (1.5).
-- Negative readings are just noise on soft blocks (bedrock is -1, but a
-- reading that low far away is far more often noisy dirt).
function M.classify(h)
  if h == 0 then return 0 end
  if h < 1.05 then return 1 end
  if h < 4 then return 2 end
  if h < 75 then return 3 end
  return 1                                  -- fluids report 100
end

-- What the survey stores per block: hardness quantised to a byte, so the
-- colour can be decided later with neighbours' help (see mapVoxels).
--   0 air (a reading of exactly 0), 1-250 (hardness+4)*16 so noisy
--   negative readings survive, 251 fluid, 252 very hard (>11.6)
function M.quant(h)
  if h == 0 then return 0 end
  if h >= 75 then return 251 end
  if h >= 11.6 then return 252 end
  return math.max(1, math.min(250, math.floor((h + 4) * 16 + 0.5)))
end
function M.classQ(q)
  if q == 0 then return 0 end
  if q == 251 then return 1 end
  if q == 252 then return 3 end
  return M.classify(q / 16 - 4)
end

-- Scan the area around the geolyzer.
--   opts.size  footprint edge (<= 64, centred on the geolyzer; default 64)
--   opts.floor lowest Y relative to the geolyzer (default -8)
--   opts.height how many blocks tall (<= 32; default 32)
--   opts.passes scans to average per block (default 1)
--   opts.progress function(done, total)
-- -> map = { size=, height=, floor=, rows = { [x] = string of size*height quantised hardness } }
function M.survey(geo, opts)
  opts = opts or {}
  local size = math.min(64, opts.size or 64)
  local height = math.min(M.HH, opts.height or M.HH)
  local floor = opts.floor or -8
  local passes = math.max(1, opts.passes or 1)
  local x0, z0 = -(size // 2), -(size // 2)
  if floor < -M.R or floor + height - 1 > M.R - 1 then error("height window out of the geolyzer's range", 0) end
  local w = math.max(1, 64 // height)          -- columns per scan call
  local total, done = size * size // w * passes, 0
  local rows = {}
  for x = 0, size - 1, w do
    local cols = {}                              -- [dx][z] -> class string
    for dx = 0, w - 1 do cols[dx] = {} end
    for z = 0, size - 1 do
      local sum = {}
      for _ = 1, passes do
        local data, why = geo.scan(x0 + x, z0 + z, floor, w, 1, height)
        if type(data) ~= "table" then error("geolyzer: " .. tostring(why or data), 0) end
        for i = 1, w * height do sum[i] = (sum[i] or 0) + (data[i] or 0) end
        done = done + 1
        if opts.progress and done % 32 == 0 then opts.progress(done, total) end
      end
      -- data index (1-based) = dx + ry * w + 1   (d = 1)
      for dx = 0, w - 1 do
        local t = {}
        for ry = 0, height - 1 do
          local v = sum[dx + ry * w + 1] / passes
          t[ry + 1] = string.char(M.quant(v))
        end
        cols[dx][z] = table.concat(t)
      end
    end
    for dx = 0, w - 1 do
      if x + dx < size then rows[x + dx] = table.concat(cols[dx], "", 0, size - 1) end
    end
    M.sleep(0)
  end
  if opts.progress then opts.progress(total, total) end
  return { size = size, height = height, floor = floor, rows = rows }
end

function M.cell(map, x, z, y, outside)   -- 0-based; out of bounds = `outside` (default air)
  if x < 0 or z < 0 or y < 0 or x >= map.size or z >= map.size or y >= map.height then return outside or 0 end
  local r = map.rows[x]
  local i = z * map.height + y + 1
  return r and r:byte(i) or 0
end

---------------------------------------------------------------- save / load
function M.save(map, path)
  path = path or M.MAP_PATH
  local okFs, fs = pcall(require, "filesystem")
  local dir = path:match("^(.*)/[^/]*$")
  if okFs and dir and not fs.exists(dir) then fs.makeDirectory(dir) end
  local f, why = io.open(path, "wb")
  if not f then return nil, why end
  f:write(("HOLO2 %d %d %d\n"):format(map.size, map.height, map.floor or -8))
  for x = 0, map.size - 1 do f:write(map.rows[x]) end
  f:close()
  return true
end

function M.load(path)
  local f = io.open(path or M.MAP_PATH, "rb")
  if not f then return nil, "no saved map (run holo map first)" end
  local size, height, floor = (f:read("l") or ""):match("^HOLO2 (%d+) (%d+) (%-?%d+)$")
  size, height, floor = tonumber(size), tonumber(height), tonumber(floor)
  if not size then f:close(); return nil, "saved map is damaged; run holo map again" end
  local rows = {}
  for x = 0, size - 1 do rows[x] = f:read(size * height) end
  f:close()
  return { size = size, height = height, floor = floor, rows = rows }
end

---------------------------------------------------------------- render
-- A voxel source fn(hx, hz, hy) -> 0..3 becomes a setRaw string.
function M.raw(fn)
  local slices = {}
  for hx = 0, M.HW - 1 do
    local t = {}
    for hz = 0, M.HW - 1 do
      for hy = 0, M.HH - 1 do t[#t + 1] = string.char(fn(hx, hz, hy)) end
    end
    slices[hx + 1] = table.concat(t)
    M.sleep(0)    -- OC kills a program that runs ~5 s without yielding
  end
  return table.concat(slices)
end

-- Colour per block. Near the geolyzer a reading is trusted as is; further
-- out the noise grows (about +-2 at the edge) and turns into speckle, so a
-- block takes the median hardness of itself and its solid neighbours, which
-- removes speckle without smearing shapes. Hollow (default): only blocks
-- touching air get a colour, so the ground is a skin, not a slab.
M.TRUST = 6       -- blocks from the geolyzer within which readings are used as is
function M.classes(map, opts)
  opts = opts or {}
  local hollow = opts.solid ~= true
  local s, h = map.size, map.height
  local x0, f0 = -(s // 2), map.floor or -8
  -- pass 1: which blocks are surface (touch air). Outside the scanned box
  -- counts as solid (unknown), so the box's sides aren't drawn as walls.
  local surf = {}
  for x = 0, s - 1 do
    local t = {}
    for z = 0, s - 1 do
      for y = 0, h - 1 do
        local e = M.cell(map, x, z, y) > 0 and (
             M.cell(map, x + 1, z, y, 1) == 0 or M.cell(map, x - 1, z, y, 1) == 0
          or M.cell(map, x, z + 1, y, 1) == 0 or M.cell(map, x, z - 1, y, 1) == 0
          or M.cell(map, x, z, y + 1, 0) == 0 or M.cell(map, x, z, y - 1, 1) == 0)
        t[#t + 1] = e and "\1" or "\0"
      end
    end
    surf[x] = table.concat(t)
    M.sleep(0)
  end
  local function isSurf(x, z, y)
    if x < 0 or z < 0 or y < 0 or x >= s or z >= s or y >= h then return false end
    return surf[x]:byte(z * h + y + 1) == 1
  end
  -- pass 2: colour. Near the geolyzer a reading is used as is; further out
  -- the noise grows, so a surface block is averaged with nearby *surface*
  -- blocks in whichever plane through it (wall, other wall, floor) holds
  -- the most of them. Buried blocks never vote, so the stone under the
  -- grass can't turn the grass grey.
  local rows = {}
  for x = 0, s - 1 do
    local t = {}
    for z = 0, s - 1 do
      for y = 0, h - 1 do
        local q = M.cell(map, x, z, y)
        local c = 0
        if q > 0 and (not hollow or isSurf(x, z, y)) then
          local rx, ry, rz = x + x0, y + f0, z + x0
          local d2 = rx * rx + ry * ry + rz * rz
          if q > 250 or d2 <= M.TRUST * M.TRUST then
            c = M.classQ(q)
          else
            local R = d2 <= 12 * 12 and 1 or (d2 <= 32 * 32 and 2 or 3)   -- wider further out
            local best
            for p = 1, 3 do
              local v = {}
              for a = -R, R do for b = -R, R do
                local nx, nz, ny
                if p == 1 then nx, nz, ny = x + a, z, y + b
                elseif p == 2 then nx, nz, ny = x, z + a, y + b
                else nx, nz, ny = x + a, z + b, y end
                local n = M.cell(map, nx, nz, ny)
                if n > 0 and n <= 250 and (not hollow or isSurf(nx, nz, ny)) then v[#v + 1] = n end
              end end
              if not best or #v > #best then best = v end
            end
            -- trimmed mean (middle half): steadier than a median against
            -- this evenly spread noise, still ignores outliers
            table.sort(best)
            local lo, hi = math.floor(#best / 4) + 1, #best - math.floor(#best / 4)
            local sum, cnt = 0, 0
            for i = lo, hi do sum = sum + best[i]; cnt = cnt + 1 end
            c = cnt > 0 and M.classQ(math.floor(sum / cnt + 0.5)) or M.classQ(q)
          end
        end
        t[#t + 1] = string.char(c)
      end
    end
    rows[x] = table.concat(t)
    M.sleep(0)
  end
  return { size = s, height = h, floor = map.floor, rows = rows }
end

-- The map squeezed into 48 x 48: each hologram column covers 1-2 blocks;
-- the "strongest" class wins (machines over stone over soil) so thin
-- structures don't vanish.
function M.mapVoxels(map, opts)
  local cls = M.classes(map, opts)
  local s, h = cls.size, cls.height
  local yoff = math.max(0, (M.HH - h) // 2)
  return function(hx, hz, hy)
    local y = hy - yoff
    if y < 0 or y >= h then return 0 end
    local bx1, bx2 = math.floor(hx * s / M.HW), math.floor((hx + 1) * s / M.HW) - 1
    local bz1, bz2 = math.floor(hz * s / M.HW), math.floor((hz + 1) * s / M.HW) - 1
    if bx2 < bx1 then bx2 = bx1 end
    if bz2 < bz1 then bz2 = bz1 end
    local best = 0
    for bx = bx1, bx2 do
      for bz = bz1, bz2 do
        local c = M.cell(cls, bx, bz, y)
        if c > best then best = c end
      end
    end
    return best
  end
end

-- Tier 1 projectors have one colour: everything becomes 1.
function M.mono(fn) return function(...) local v = fn(...); return v > 0 and 1 or 0 end end

function M.show(holo, fn, opts)
  opts = opts or {}
  local tier1 = false
  pcall(function() tier1 = holo.maxDepth() == 1 end)
  if tier1 then fn = M.mono(fn) end
  pcall(holo.setRotationSpeed, 0, 0, 1, 0)
  pcall(holo.setRotation, 0, 0, 1, 0)
  if not tier1 then
    local pal = opts.palette or M.PALETTE
    for i = 1, 3 do pcall(holo.setPaletteColor, i, pal[i]) end
  end
  holo.setRaw(M.raw(fn))
  return tier1
end

---------------------------------------------------------------- decorations
-- A gear: ring with square teeth and spokes, standing upright, extruded.
function M.cog(teeth)
  teeth = teeth or 12
  local cx, cy, cz = 23.5, 15.5, 23.5
  return function(hx, hz, hy)
    local dz = hz - cz
    if math.abs(dz) > 2.5 then return 0 end               -- 6 voxels thick
    local dx, dy = (hx - cx) * 0.66, hy - cy              -- squash x so it fits 48 x 32
    local r = math.sqrt(dx * dx + dy * dy)
    local a = math.atan(dy, dx)
    local toothPhase = ((a / (2 * math.pi)) * teeth) % 1
    local outer = (toothPhase < 0.5) and 15.5 or 12.5
    if r > outer then return 0 end
    if r >= 10 then return 2 end                          -- rim and teeth: grey
    if r <= 3.2 then return 3 end                         -- hub: cyan
    for k = 0, 5 do                                       -- six spokes
      local sa = k * math.pi / 3
      local px, py = math.cos(sa), math.sin(sa)
      local along = dx * px + dy * py
      local across = math.abs(-dx * py + dy * px)
      if along > 0 and across < 1.3 then return 2 end
    end
    if r >= 5.5 and r <= 6.6 then return 1 end            -- inner ring: green
    return 0
  end
end

-- A nucleus with three tilted electron rings.
function M.atom()
  local c = { 23.5, 15.5, 23.5 }
  local rings = {
    { 1, 0, 0 },
    { -0.5, 0.866, 0 },
    { -0.5, -0.866, 0 },
  }
  return function(hx, hz, hy)
    local x, y, z = hx - c[1], (hy - c[2]) * 1.45, hz - c[3]   -- stretch y: the box is only 32 tall
    local r = math.sqrt(x * x + y * y + z * z)
    if r <= 4.2 then return 3 end
    for i, a in ipairs(rings) do
      -- ring i lies in the plane through the centre containing axis a and
      -- the hologram's z axis; tilt it by rotating around z
      local nx, ny = -a[2], a[1]                          -- plane normal
      local dist = math.abs(x * nx + y * ny)              -- distance from the plane
      local inPlane = math.sqrt(math.max(0, r * r - dist * dist))
      if dist < 1.1 and math.abs(inPlane - 19) < 1.1 then return i == 1 and 1 or 2 end
    end
    return 0
  end
end

return M
