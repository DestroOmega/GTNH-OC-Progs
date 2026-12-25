-- holo : 3D map of your base (or a decoration) on a hologram projector.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
--   holo map [--passes N] [--floor Y] [--height H] [--size S] [--solid]
--                    survey around the geolyzer, save it, show it
--                    (default 2 passes, about 4 min, colours ~99% right;
--                     --passes 1 = about 2 min, a little speckle far out;
--                     --floor = lowest Y relative to the geolyzer, default -8)
--   holo show [--solid]   show the saved map again (no new survey)
--   holo cog | atom       decorations
--   holo spin [speed]     spin around the vertical axis (degrees/s; 0 stops)
--   holo scale <0.33-4>   size of the projection
--   holo colors <c1> <c2> <c3>   palette, e.g. holo colors 3A9D2C 8C8C8C 33B5FF
--                                (soil/soft, stone/brick/wood, metal/machines)
--   holo clear
--
-- Needs a hologram projector (tier 2 for colour) and, for maps, a geolyzer,
-- both connected to this computer. The map covers 64 x 64 blocks centred on
-- the geolyzer, 32 tall: put the geolyzer in the middle of the base.

local component = require("component")
local core      = require("holo.core")
local CFG       = "/etc/holo.cfg"

local args = { ... }
local function out(...) print(...) end

local function flags(list)
  local o, rest = {}, {}
  local i = 1
  while i <= #list do
    local a = list[i]
    if a == "--solid" then o.solid = true
    elseif a:match("^%-%-") and list[i + 1] then o[a:sub(3)] = tonumber(list[i + 1]); i = i + 1
    else rest[#rest + 1] = a end
    i = i + 1
  end
  return o, rest
end

local function palette()
  local f = io.open(CFG, "r")
  if not f then return nil end
  local c1, c2, c3 = (f:read("l") or ""):match("^(%x+)%s+(%x+)%s+(%x+)$")
  f:close()
  if c1 then return { tonumber(c1, 16), tonumber(c2, 16), tonumber(c3, 16) } end
end

local function need(t, why)
  if not component.isAvailable(t) then error("no " .. t .. " connected" .. (why or ""), 0) end
  return component[t]
end

local function render(fn, label)
  local holo = need("hologram")
  io.write("Rendering " .. label .. "... ")
  local tier1 = core.show(holo, fn, { palette = palette() })
  out(tier1 and "done (tier 1 projector: one colour)" or "done")
end

local cmd = args[1]
local ok, err = pcall(function()
  if cmd == "map" then
    local o = flags({ table.unpack(args, 2) })
    local geo = need("geolyzer", " (needed to survey)")
    need("hologram")
    out(("Surveying %dx%d blocks, %d tall, %d pass(es). Ctrl+C to stop."):format(o.size or 64, o.size or 64,
      o.height or 32, o.passes or 2))
    local t0 = require("computer").uptime()
    local map = core.survey(geo, { passes = o.passes or 2, floor = o.floor, height = o.height, size = o.size,
      progress = function(d, t)
        io.write(("\r  %3d%%  (%d/%d scans)"):format(math.floor(d * 100 / t), d, t))
      end })
    out(("\n  took %.0f s"):format(require("computer").uptime() - t0))
    local okS, whyS = core.save(map)
    if not okS then out("couldn't save the map: " .. tostring(whyS)) end
    render(core.mapVoxels(map, { solid = o.solid }), "map")
  elseif cmd == "show" then
    local o = flags({ table.unpack(args, 2) })
    local map, why = core.load()
    if not map then error(why, 0) end
    render(core.mapVoxels(map, { solid = o.solid }), "saved map")
  elseif cmd == "cog" then
    render(core.cog(12), "cog")
    pcall(need("hologram").setRotationSpeed, 20, 0, 1, 0)
  elseif cmd == "atom" then
    render(core.atom(), "atom")
    pcall(need("hologram").setRotationSpeed, 30, 0, 1, 0)
  elseif cmd == "spin" then
    local sp = tonumber(args[2]) or 15
    need("hologram").setRotationSpeed(sp, 0, 1, 0)
    out(sp == 0 and "Stopped." or ("Spinning at " .. sp .. " degrees/s."))
  elseif cmd == "scale" then
    local s = tonumber(args[2])
    if not s then error("usage: holo scale <0.33-4>", 0) end
    need("hologram").setScale(s)
    out("Scale " .. s)
  elseif cmd == "colors" or cmd == "colours" then
    local c = { tonumber(args[2] or "", 16), tonumber(args[3] or "", 16), tonumber(args[4] or "", 16) }
    if not (c[1] and c[2] and c[3]) then error("usage: holo colors <hex1> <hex2> <hex3>", 0) end
    local f = io.open(CFG, "w"); f:write(("%06X %06X %06X\n"):format(c[1], c[2], c[3])); f:close()
    local holo = need("hologram")
    for i = 1, 3 do pcall(holo.setPaletteColor, i, c[i]) end
    out("Palette saved.")
  elseif cmd == "clear" then
    need("hologram").clear()
  else
    out("holo map [--passes N] [--floor Y] [--height H] [--solid] | show | cog | atom")
    out("holo spin [speed] | scale <s> | colors <hex1> <hex2> <hex3> | clear")
  end
end)
if not ok then out("holo: " .. tostring(err)) end
