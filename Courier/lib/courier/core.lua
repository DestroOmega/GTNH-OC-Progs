-- courier/core.lua : drone hauling: talking to the drone, routing, trips.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- The drone (drone.lua on its EEPROM) only flies straight lines and moves
-- items. Everything else happens here:
--   * stops are OC waypoint blocks, found by label; positions are cached in
--     /etc/courier/waypoints.cfg so a stop still works once out of range
--   * routes climb to a cruise height above both ends, cross, descend; when
--     the drone reports it's stuck, climb higher and retry, then try
--     sidestepping around the obstacle; the height that worked is remembered
--   * haul: fill up at one stop, empty at another, repeat until the source
--     is empty (or N trips), charging when the battery runs low
--
-- Stop layout (default): the chest sits ON the waypoint block and the drone
-- hovers just above the chest, pulling/dropping downwards. Override per stop
-- in /etc/courier/stops.cfg:   <name> = <waypoint label>, <dx> <dy> <dz>, <side>
-- (dx dy dz = hover position relative to the waypoint, side 0-5)

local M = {}
M.PORT      = 1340
M.WP_PATH   = "/etc/courier/waypoints.cfg"
M.STOP_PATH = "/etc/courier/stops.cfg"
M.CLEAR     = 3       -- cruise this far above the higher of the two ends
M.MAX_CLIMB = 24      -- give up climbing past this much extra height
M.LOW_POWER = 0.30    -- go charge below this
M.FULL_POWER = 0.90   -- ...until this
M.sleep = function(s) os.sleep(s) end
M.log = function() end

---------------------------------------------------------------- link to a drone
-- A link is { call = function(op, ...) -> results... }. The real one talks
-- over the wireless card; tests pass a simulated drone instead.
function M.radio(droneAddr, timeout)
  local component, computer, event = require("component"), require("computer"), require("event")
  local modem = component.modem
  modem.open(M.PORT)
  local seq = 0
  local L = { addr = droneAddr }
  function L.call(op, ...)
    seq = seq + 1
    local id = seq
    modem.send(droneAddr, M.PORT, id, op, ...)
    local deadline = computer.uptime() + (timeout or (op == "move" and 120 or 10))
    while computer.uptime() < deadline do
      local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
      if ev[1] and ev[3] == droneAddr and ev[4] == M.PORT and ev[6] == "r" and ev[7] == id then
        return table.unpack(ev, 8, ev.n)
      end
    end
    error("drone " .. droneAddr:sub(1, 8) .. " didn't answer '" .. op .. "' (out of range or out of power?)", 0)
  end
  return L
end

-- Every courier drone in wireless range. -> { { addr=, energy=, slots= }, ... }
function M.findDrones(wait)
  local component, computer, event = require("component"), require("computer"), require("event")
  local modem = component.modem
  modem.open(M.PORT)
  modem.broadcast(M.PORT, 0, "ping")
  local found, seen = {}, {}
  local deadline = computer.uptime() + (wait or 2)
  while computer.uptime() < deadline do
    local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
    if ev[1] and ev[4] == M.PORT and ev[6] == "r" and ev[8] == "pong" and not seen[ev[3]] then
      seen[ev[3]] = true
      found[#found + 1] = { addr = ev[3], energy = ev[9], slots = ev[10] }
    end
  end
  return found
end

---------------------------------------------------------------- positions
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

function M.pos(link)
  local ok, x, y, z = link.call("pos")
  if not ok then error("drone has no position (navigation upgrade? out of its map?): " .. tostring(x), 0) end
  return { x = x, y = y, z = z }
end

-- Waypoints the drone can see right now, as absolute block positions.
function M.scan(link, range)
  local p = M.pos(link)
  local raw = link.call("wp", range or 64) or ""
  local out = {}
  for entry in raw:gmatch("[^;]+") do
    local label, rx, ry, rz = entry:match("^(.*)|(%-?%d+)|(%-?%d+)|(%-?%d+)$")
    if label and label ~= "" then
      out[label] = { x = math.floor(p.x) + tonumber(rx), y = math.floor(p.y) + tonumber(ry),
                     z = math.floor(p.z) + tonumber(rz) }
    end
  end
  return out
end

function M.loadWaypoints(path)
  local wps = {}
  local f = io.open(path or M.WP_PATH, "r")
  if not f then return wps end
  for line in f:lines() do
    local label, x, y, z = line:match("^(.-)%s*=%s*(%-?%d+)%s+(%-?%d+)%s+(%-?%d+)%s*$")
    if label and label ~= "" then wps[label] = { x = tonumber(x), y = tonumber(y), z = tonumber(z) } end
  end
  f:close()
  return wps
end

function M.saveWaypoints(wps, path)
  path = path or M.WP_PATH
  local okFs, fs = pcall(require, "filesystem")
  local dir = path:match("^(.*)/[^/]*$")
  if okFs and dir and not fs.exists(dir) then fs.makeDirectory(dir) end
  local f, why = io.open(path, "w")
  if not f then return nil, why end
  local names = {}
  for k in pairs(wps) do names[#names + 1] = k end
  table.sort(names)
  for _, k in ipairs(names) do local w = wps[k]; f:write(("%s = %d %d %d\n"):format(k, w.x, w.y, w.z)) end
  f:close()
  return true
end

-- Stops: every known waypoint is a stop with the default layout; stops.cfg
-- can rename or re-offset them.
function M.loadStops(wps, path)
  local stops = {}
  for label, w in pairs(wps) do
    stops[label] = { name = label, wp = label, off = { 0, 2, 0 }, side = 0 }
  end
  local f = io.open(path or M.STOP_PATH, "r")
  if f then
    for line in f:lines() do
      local name, rest = line:match("^%s*([%w_%-%.]+)%s*=%s*(.-)%s*$")
      if name and not line:match("^%s*#") then
        local parts = {}
        for p in (rest .. ","):gmatch("([^,]*),") do parts[#parts + 1] = trim(p) end
        local s = { name = name, wp = parts[1] ~= "" and parts[1] or name, off = { 0, 2, 0 }, side = 0 }
        local ox, oy, oz = (parts[2] or ""):match("^(%-?%d+)%s+(%-?%d+)%s+(%-?%d+)$")
        if ox then s.off = { tonumber(ox), tonumber(oy), tonumber(oz) } end
        if tonumber(parts[3]) then s.side = tonumber(parts[3]) end
        stops[name] = s
      end
    end
    f:close()
  end
  return stops
end

-- Hover point (block centre) for a stop. -> {x,y,z} | nil, why
function M.hover(stop, wps)
  local w = wps[stop.wp]
  if not w then return nil, "waypoint '" .. stop.wp .. "' not known yet (run courier scan near it)" end
  return { x = w.x + stop.off[1] + 0.5, y = w.y + stop.off[2] + 0.5, z = w.z + stop.off[3] + 0.5 }
end

---------------------------------------------------------------- flying
local function move(link, dx, dy, dz)
  local ok, why, x, y, z = link.call("move", dx, dy, dz)
  if ok then return true end
  return false, why, x and { x = x, y = y, z = z } or nil
end

local function key(a, b) return ("%.0f,%.0f,%.0f>%.0f,%.0f,%.0f"):format(a.x, a.y, a.z, b.x, b.y, b.z) end
M.learned = {}   -- route key -> extra climb that worked

-- Fly to a target. -> true | false, why, where
function M.fly(link, target)
  local p = M.pos(link)
  local rk = key({ x = math.floor(p.x), y = math.floor(p.y), z = math.floor(p.z) },
                 { x = math.floor(target.x), y = math.floor(target.y), z = math.floor(target.z) })
  local extra = M.learned[rk] or 0
  local horizontal = math.abs(target.x - p.x) + math.abs(target.z - p.z) > 0.6

  if horizontal then
    -- Cruise height is measured from where this trip started, not from
    -- wherever a retry left us (that made the remembered height wrong).
    local base = math.max(p.y, target.y)
    while true do
      local cruise = base + M.CLEAR + extra
      -- 1. climb
      if cruise - p.y > 0.4 then
        local ok, why, at = move(link, 0, cruise - p.y, 0)
        if not ok then
          return false, "can't climb to cruise height (" .. tostring(why) .. ")", at
        end
        p = M.pos(link)
      end
      -- 2. across
      local ok, why, at = move(link, target.x - p.x, 0, target.z - p.z)
      if ok then M.learned[rk] = extra; p = M.pos(link); break end
      p = at or M.pos(link)
      M.log(("blocked at %d %d %d: climbing"):format(math.floor(p.x), math.floor(p.y), math.floor(p.z)))
      extra = extra + 4
      if extra > M.MAX_CLIMB then
        -- 3. last resort: sidestep around it, then try straight again
        local dx, dz = target.x - p.x, target.z - p.z
        local len = math.sqrt(dx * dx + dz * dz)
        local sx, sz = -dz / len * 5, dx / len * 5      -- 5 blocks to one side
        local done = false
        for _, sgn in ipairs({ 1, -1 }) do
          if move(link, sx * sgn, 0, sz * sgn) then
            local q = M.pos(link)
            if move(link, target.x - q.x, 0, target.z - q.z) then done = true; break end
          end
          p = M.pos(link)
        end
        if not done then
          return false, ("route blocked near %d %d %d (no way over or around)"):format(
            math.floor(p.x), math.floor(p.y), math.floor(p.z)), p
        end
        p = M.pos(link)
        break
      end
    end
  end
  -- 4. down (or up) onto the hover point, then a final nudge
  if math.abs(target.y - p.y) > 0.4 then
    local ok, why, at = move(link, 0, target.y - p.y, 0)
    if not ok then return false, "can't reach the stop: something is in the way below/above it", at end
    p = M.pos(link)
  end
  local ex, ey, ez = target.x - p.x, target.y - p.y, target.z - p.z
  if math.abs(ex) + math.abs(ey) + math.abs(ez) > 0.3 then
    local ok, why, at = move(link, ex, ey, ez)
    if not ok then return false, "couldn't settle on the stop", at end
  end
  return true
end

---------------------------------------------------------------- hauling
local function energy(link)
  local _, e = link.call("ping")
  return tonumber(e) or 1
end

-- Charge if low (needs a stop called "charger" with a drone charger next to
-- the hover point). -> true | false, why
function M.charge(link, stops, wps)
  if energy(link) >= M.LOW_POWER then return true end
  local s = stops.charger
  if not s then return false, "battery low and no 'charger' stop" end
  local h, why = M.hover(s, wps)
  if not h then return false, why end
  M.log("battery low: going to charge")
  local ok, w2 = M.fly(link, h)
  if not ok then return false, "couldn't reach the charger: " .. tostring(w2) end
  local waited = 0
  while energy(link) < M.FULL_POWER do
    M.sleep(5); waited = waited + 5
    if waited > 600 then return false, "still not charged after 10 min (is the charger powered?)" end
  end
  return true
end

-- Move everything from one stop to another.
-- opts: { trips = n (max), home = stopName, progress = function(trip, carried, total) }
-- -> { trips=, moved=, why= }
function M.haul(link, fromName, toName, opts)
  opts = opts or {}
  local wps = M.loadWaypoints()
  local stops = M.loadStops(wps)
  local from, to = stops[fromName], stops[toName]
  if not from then return { trips = 0, moved = 0, why = "no stop called " .. tostring(fromName) } end
  if not to then return { trips = 0, moved = 0, why = "no stop called " .. tostring(toName) } end
  local hf, w1 = M.hover(from, wps); if not hf then return { trips = 0, moved = 0, why = w1 } end
  local ht, w2 = M.hover(to, wps);   if not ht then return { trips = 0, moved = 0, why = w2 } end
  local res = { trips = 0, moved = 0 }
  -- anything already aboard goes to the destination first
  local aboard = tonumber(link.call("inv")) or 0
  while not opts.trips or res.trips < opts.trips do
    local okC, whyC = M.charge(link, stops, wps)
    if not okC then res.why = whyC; break end
    if aboard == 0 then
      local ok, why = M.fly(link, hf)
      if not ok then res.why = "going to " .. fromName .. ": " .. why; break end
      aboard = tonumber(link.call("suck", from.side)) or 0
      if aboard == 0 then break end                    -- source empty: done
    end
    local ok, why = M.fly(link, ht)
    if not ok then res.why = "going to " .. toName .. ": " .. why; break end
    local left = tonumber(link.call("drop", to.side)) or 0
    res.moved = res.moved + (aboard - left)
    res.trips = res.trips + 1
    if opts.progress then opts.progress(res.trips, aboard - left, res.moved) end
    if left > 0 then res.why = toName .. " is full (" .. left .. " items still aboard)"; break end
    aboard = 0
  end
  if opts.home and stops[opts.home] then
    local hh = M.hover(stops[opts.home], wps)
    if hh then M.fly(link, hh) end
  end
  return res
end

return M
