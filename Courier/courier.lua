-- courier : drone hauling between waypoint stops.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
--   courier drones                 find courier drones in wireless range
--   courier use <drone>            pick which drone (if you have several)
--   courier scan [range]           learn the waypoints near the drone (default 64)
--   courier stops                  list stops
--   courier go <stop>              fly there
--   courier haul <from> <to> [trips]
--                                  empty <from> into <to>, trip after trip
--   courier flash                  write the drone firmware to the EEPROM in this computer
--
-- Setup:
--   1. Waypoint block per stop (label it in its GUI), chest on top of it.
--      Optional: a stop called "home" (where it parks) and "charger"
--      (hover point next to a drone charger).
--   2. Drone: wireless card, navigation upgrade (crafted with a map that
--      covers the area), inventory upgrade(s); EEPROM from "courier flash".
--   3. This computer: wireless card. Fly the drone near your waypoints and
--      run "courier scan" from each area; positions are remembered.

local component = require("component")
local core      = require("courier.core")
local VERSION   = "1"
local CFG       = "/etc/courier/courier.cfg"

local args = { ... }
local function out(...) print(...) end

local function readCfg()
  local c = {}
  local f = io.open(CFG, "r")
  if f then for l in f:lines() do local k, v = l:match("^(%w+)%s*=%s*(.-)%s*$"); if k then c[k] = v end end; f:close() end
  return c
end
local function writeCfg(c)
  local fs = require("filesystem")
  if not fs.exists("/etc/courier") then fs.makeDirectory("/etc/courier") end
  local f = io.open(CFG, "w")
  for k, v in pairs(c) do f:write(k .. "=" .. v .. "\n") end
  f:close()
end

local function needModem()
  if not component.isAvailable("modem") then error("this computer needs a wireless network card", 0) end
end

-- The drone to command: the configured one, else the only one in range.
local function link()
  needModem()
  local cfg = readCfg()
  if cfg.drone then return core.radio(cfg.drone) end
  local found = core.findDrones(2)
  if #found == 0 then error("no courier drone answered (in range? powered? flashed?)", 0) end
  if #found > 1 then error("several drones answered; pick one with: courier use <address>", 0) end
  return core.radio(found[1].addr)
end

core.log = function(msg) out("  " .. msg) end

local cmd = args[1]
local ok, err = pcall(function()
  if cmd == "drones" then
    needModem()
    local found = core.findDrones(3)
    if #found == 0 then out("No courier drones answered.") end
    for _, d in ipairs(found) do
      out(("%s  battery %3.0f%%  %d slots"):format(d.addr:sub(1, 8), (d.energy or 0) * 100, d.slots or 0))
    end
  elseif cmd == "use" then
    local found = core.findDrones(3)
    local hit
    for _, d in ipairs(found) do if d.addr:sub(1, #(args[2] or "x")) == args[2] then hit = d.addr end end
    if not hit then error("no drone starting with '" .. tostring(args[2]) .. "' answered", 0) end
    local c = readCfg(); c.drone = hit; writeCfg(c)
    out("Using drone " .. hit:sub(1, 8))
  elseif cmd == "scan" then
    local L = link()
    local seen = core.scan(L, tonumber(args[2]) or 64)
    local wps = core.loadWaypoints()
    local n = 0
    for label, w in pairs(seen) do
      local was = wps[label]
      wps[label] = w; n = n + 1
      out(("%-16s %d %d %d%s"):format(label, w.x, w.y, w.z,
        was and (was.x ~= w.x or was.y ~= w.y or was.z ~= w.z) and "  (moved)" or (was and "" or "  (new)")))
    end
    core.saveWaypoints(wps)
    out(n == 0 and "No waypoints in range (labelled waypoint blocks, within the navigation range?)"
      or ("%d waypoint(s) saved"):format(n))
  elseif cmd == "stops" then
    local wps = core.loadWaypoints()
    local stops = core.loadStops(wps)
    local names = {}
    for k in pairs(stops) do names[#names + 1] = k end
    table.sort(names)
    if #names == 0 then out("No stops yet: place labelled waypoints and run courier scan") end
    for _, k in ipairs(names) do
      local s = stops[k]
      local h = core.hover(s, wps)
      out(("%-16s %s"):format(k, h and ("hover %d %d %d, side %d"):format(math.floor(h.x), math.floor(h.y), math.floor(h.z), s.side)
        or "(waypoint not scanned yet)"))
    end
  elseif cmd == "go" then
    local wps = core.loadWaypoints()
    local s = core.loadStops(wps)[args[2] or ""]
    if not s then error("no stop called '" .. tostring(args[2]) .. "' (courier stops)", 0) end
    local h, why = core.hover(s, wps)
    if not h then error(why, 0) end
    local L = link()
    local okF, whyF = core.fly(L, h)
    out(okF and ("Arrived at " .. args[2]) or ("Didn't make it: " .. tostring(whyF)))
  elseif cmd == "haul" then
    if not (args[2] and args[3]) then error("usage: courier haul <from> <to> [trips]", 0) end
    local L = link()
    local stops = core.loadStops(core.loadWaypoints())
    out(("Hauling %s -> %s%s"):format(args[2], args[3], args[4] and (" (" .. args[4] .. " trips max)") or ""))
    local res = core.haul(L, args[2], args[3], {
      trips = tonumber(args[4]),
      home = stops.home and "home" or nil,
      progress = function(trip, carried, total) out(("  trip %d: %d items (%d so far)"):format(trip, carried, total)) end,
    })
    out(("Done: %d item(s) in %d trip(s)%s"):format(res.moved, res.trips, res.why and (" - stopped: " .. res.why) or ""))
  elseif cmd == "flash" then
    if not component.isAvailable("eeprom") then error("no EEPROM in this computer", 0) end
    local f = io.open("/usr/share/courier/drone.lua", "r") or io.open("drone.lua", "r")
    if not f then error("can't find the firmware (/usr/share/courier/drone.lua)", 0) end
    local code = f:read("*a"); f:close()
    io.write("This replaces the EEPROM in this computer (" .. #code .. " bytes). Put in a blank one. Continue? [y/N] ")
    if (io.read() or ""):lower():sub(1, 1) ~= "y" then out("Cancelled."); return end
    component.eeprom.set(code)
    component.eeprom.setLabel("Courier Drone")
    out("Flashed. Take this EEPROM out and put it in the drone at assembly.")
  else
    out("Courier v" .. VERSION .. " - drone hauling")
    out("  courier drones | use <drone> | scan [range] | stops")
    out("  courier go <stop> | haul <from> <to> [trips] | flash")
  end
end)
if not ok then out("courier: " .. tostring(err)) end
