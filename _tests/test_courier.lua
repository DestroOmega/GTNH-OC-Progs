-- test_courier.lua : drone routing and hauling in a simulated world, plus
-- the drone firmware on a fake EEPROM.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_courier.lua
local M = dofile("ocmock.lua")
M.install("../Courier/lib/?.lua")
M.maxT = 1e7
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local core = require("courier.core")
core.WP_PATH, core.STOP_PATH = os.tmpname(), os.tmpname()
os.remove(core.STOP_PATH)
core.sleep = function(s) M.sleep(s) end

---------------------------------------------------------------- simulated world
local function newWorld()
  local W = { solid = {}, chests = {}, wps = {}, pos = { x = -3.5, y = 64.5, z = -3.5 },  -- open air, beside the stops
              carried = 0, cap = 64, energy = 1, stuck = 0, moves = 0 }
  local function k(x, y, z) return x .. "," .. y .. "," .. z end
  function W.block(x, y, z) W.solid[k(x, y, z)] = true end
  function W.box(x1, y1, z1, x2, y2, z2) for x = x1, x2 do for y = y1, y2 do for z = z1, z2 do W.block(x, y, z) end end end end
  function W.chest(x, y, z, count, cap) local c = { count = count or 0, cap = cap or 100000 }; W.chests[k(x, y, z)] = c; W.block(x, y, z); return c end
  function W.waypoint(label, x, y, z) W.wps[#W.wps + 1] = { label = label, x = x, y = y, z = z }; W.block(x, y, z) end
  local DIR = { [0] = { 0, -1, 0 }, { 0, 1, 0 }, { 0, 0, -1 }, { 0, 0, 1 }, { -1, 0, 0 }, { 1, 0, 0 } }
  local function at(side)
    local d = DIR[side or 0]
    return W.chests[k(math.floor(W.pos.x) + d[1], math.floor(W.pos.y) + d[2], math.floor(W.pos.z) + d[3])]
  end
  W.chargerAt = nil
  local link = {}
  function link.call(op, a, b, c)
    if op == "pos" then return true, W.pos.x, W.pos.y, W.pos.z
    elseif op == "ping" then
      if W.chargerAt and math.abs(W.pos.x - W.chargerAt.x) < 1 and math.abs(W.pos.y - W.chargerAt.y) < 1
         and math.abs(W.pos.z - W.chargerAt.z) < 1 then W.energy = math.min(1, W.energy + 0.2) end
      return "pong", W.energy, 4
    elseif op == "inv" then return W.carried
    elseif op == "wp" then
      local o = {}
      for _, w in ipairs(W.wps) do
        o[#o + 1] = ("%s|%d|%d|%d"):format(w.label, w.x - math.floor(W.pos.x), w.y - math.floor(W.pos.y), w.z - math.floor(W.pos.z))
      end
      return table.concat(o, ";")
    elseif op == "move" then
      W.moves = W.moves + 1
      local sx, sy, sz = W.pos.x, W.pos.y, W.pos.z
      local dist = math.sqrt(a * a + b * b + c * c)
      local steps = math.max(1, math.ceil(dist / 0.1))
      for i = 1, steps do
        local nx, ny, nz = sx + a * i / steps, sy + b * i / steps, sz + c * i / steps
        if W.solid[k(math.floor(nx), math.floor(ny), math.floor(nz))] then
          W.stuck = W.stuck + 1
          W.energy = W.energy - dist * i / steps * 0.0005
          return false, "stuck", W.pos.x, W.pos.y, W.pos.z
        end
        W.pos = { x = nx, y = ny, z = nz }
      end
      W.energy = W.energy - dist * 0.0005
      return true
    elseif op == "suck" then
      local ch = at(a); if not ch then return W.carried end
      local n = math.min(W.cap - W.carried, ch.count)
      ch.count = ch.count - n; W.carried = W.carried + n
      return W.carried
    elseif op == "drop" then
      local ch = at(a); if not ch then return W.carried end
      local n = math.min(ch.cap - ch.count, W.carried)
      ch.count = ch.count + n; W.carried = W.carried - n
      return W.carried
    end
  end
  W.link = link
  return W
end

local function learn(W) core.saveWaypoints(core.scan(W.link, 64)) end

---------------------------------------------------------------- 1. open field
local W = newWorld()
W.waypoint("ore_out", 0, 63, 0);  local src = W.chest(0, 64, 0, 200)
W.waypoint("smelter", 20, 63, 10); local dst = W.chest(20, 64, 10, 0)
learn(W)
local stops = core.loadStops(core.loadWaypoints())
check("scan: waypoints become stops", stops.ore_out and stops.smelter)
local h = core.hover(stops.smelter, core.loadWaypoints())
check("hover point is just above the chest", h and h.x == 20.5 and h.y == 65.5 and h.z == 10.5)
local res = core.haul(W.link, "ore_out", "smelter")
check(("open field: 200 items in 4 trips (%d in %d)"):format(res.moved, res.trips), res.moved == 200 and res.trips == 4 and not res.why)
check("open field: source empty, destination has everything", src.count == 0 and dst.count == 200 and W.carried == 0)
check("open field: never got stuck", W.stuck == 0)

---------------------------------------------------------------- 2. wall: climb over, remember the height
W = newWorld()
W.waypoint("a", 0, 63, 0); src = W.chest(0, 64, 0, 64)
W.waypoint("b", 20, 63, 0); dst = W.chest(20, 64, 0, 0)
W.box(10, 60, -20, 10, 72, 20)                   -- wall up to y=72, 41 wide
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b", { trips = 1 })
check(("wall: climbs over it (%d moved, stuck %d times)"):format(res.moved, W.stuck), res.moved == 64 and W.stuck >= 1)
local stuckBefore = W.stuck
src.count = 64
W.carried = 0
W.pos = { x = 0.5, y = 65.5, z = 0.5 }
res = core.haul(W.link, "a", "b", { trips = 1 })
check("wall: second trip uses the remembered height (no new stuck)", res.moved == 64 and W.stuck == stuckBefore)

---------------------------------------------------------------- 3. tower too tall to climb: go around it
W = newWorld()
W.waypoint("a", 0, 63, 0); src = W.chest(0, 64, 0, 10)
W.waypoint("b", 20, 63, 0); dst = W.chest(20, 64, 0, 0)
W.box(10, 50, -2, 11, 200, 2)                    -- narrow, very tall pillar
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b", { trips = 1 })
check(("tall pillar: sidesteps around it (%s)"):format(tostring(res.why)), res.moved == 10)

---------------------------------------------------------------- 4. fully walled in: says so
W = newWorld()
W.waypoint("a", 0, 63, 0); W.chest(0, 64, 0, 10)
W.waypoint("b", 20, 63, 0); W.chest(20, 64, 0, 0)
W.box(10, 0, -100, 10, 255, 100)                 -- a wall to the sky
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b", { trips = 1 })
check(("walled off: reports where it got stuck (%s)"):format(tostring(res.why)), res.moved == 0 and res.why and res.why:find("blocked near", 1, true))

---------------------------------------------------------------- 5. something on top of the stop
W = newWorld()
W.waypoint("a", 0, 63, 0); W.chest(0, 64, 0, 10)
W.waypoint("b", 20, 63, 0); W.chest(20, 64, 0, 0)
W.block(20, 67, 0)                               -- roof right over the drop-off
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b", { trips = 1 })
check("blocked landing: explained", res.moved == 0 and res.why and res.why:find("in the way", 1, true))

---------------------------------------------------------------- 6. low battery: charge first
W = newWorld()
W.waypoint("a", 0, 63, 0); src = W.chest(0, 64, 0, 20)
W.waypoint("b", 20, 63, 0); dst = W.chest(20, 64, 0, 0)
W.waypoint("charger", -10, 63, -10); W.chargerAt = { x = -9.5, y = 65.5, z = -9.5 }
W.energy = 0.2
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b")
check(("low battery: charges, then finishes (energy %.2f)"):format(W.energy), res.moved == 20 and W.energy > 0.8)
W.chargerAt = nil
W.energy = 0.1; src.count = 5
local s2 = core.loadStops(core.loadWaypoints())
-- no charger stop configured at all
os.remove(core.WP_PATH)
core.saveWaypoints({ a = { x = 0, y = 63, z = 0 }, b = { x = 20, y = 63, z = 0 } })
res = core.haul(W.link, "a", "b")
check("low battery, no charger: says so instead of flying", res.moved == 0 and res.why and res.why:find("charger", 1, true))

---------------------------------------------------------------- 7. destination fills up
W = newWorld()
W.waypoint("a", 0, 63, 0); src = W.chest(0, 64, 0, 200)
W.waypoint("b", 20, 63, 0); dst = W.chest(20, 64, 0, 0, 100)
core.learned = {}
learn(W)
res = core.haul(W.link, "a", "b")
check(("full destination: stops and keeps the rest aboard (%s)"):format(tostring(res.why)),
  res.moved == 100 and res.why and res.why:find("full", 1, true) and W.carried == 28)
res = core.haul(W.link, "b", "a", { trips = 1 })
check("unknown or reversed stops still work", res.moved >= 28)

---------------------------------------------------------------- 8. stops.cfg overrides
local f = io.open(core.STOP_PATH, "w")
f:write("furnace = smelter, 1 0 0, 4\n")
f:close()
local st = core.loadStops({ smelter = { x = 5, y = 60, z = 5 } })
check("stops.cfg: renamed stop with custom hover and side", st.furnace and st.furnace.side == 4
  and core.hover(st.furnace, { smelter = { x = 5, y = 60, z = 5 } }).x == 6.5)
os.remove(core.STOP_PATH)

---------------------------------------------------------------- firmware on a fake EEPROM
do
  local fh = io.open("../Courier/drone.lua"); local code = fh:read("a"); fh:close()
  check(("firmware fits a 4 KB EEPROM (%d bytes)"):format(#code), #code < 4096)
  local sent, queue = {}, {}
  local inv = { 10, 0, 5, 0 }
  local sel, pos, offset = 1, { 1.5, 70.5, -3.5 }, 0
  local dev = {
    drone = { setStatusText = function() end, setLightColor = function() end,
      inventorySize = function() return 4 end, select = function(s) sel = s end,
      count = function(s) return inv[s] or 0 end, space = function(s) return 64 - (inv[s] or 0) end,
      suck = function() if inv[sel] < 64 then inv[sel] = inv[sel] + 1; return true end return false end,
      drop = function(_, n) inv[sel] = inv[sel] - (n or 1); return true end,
      move = function(dx, dy, dz) pos[1] = pos[1] + dx; pos[2] = pos[2] + dy; pos[3] = pos[3] + dz end,
      getOffset = function() return offset end, getVelocity = function() return 0 end },
    modem = { open = function() end, send = function(_, _, ...) sent[#sent + 1] = table.pack(...) end },
    navigation = { getPosition = function() return pos[1], pos[2], pos[3] end,
      findWaypoints = function() return { { label = "dock", position = { 2, -1, 0 } } } end },
  }
  local env = setmetatable({
    component = {
      list = function(t) local done = false; return function() if not done and dev[t] then done = true; return t end end end,
      proxy = function(a) return dev[a] end },
    computer = { energy = function() return 500 end, maxEnergy = function() return 1000 end,
      pullSignal = function(t)
        local e = table.remove(queue, 1)
        if not e then
          if t then return nil end            -- a timed wait just times out
          error("END", 0)                     -- the main loop waiting forever: test over
        end
        return table.unpack(e)
      end },
  }, { __index = _G })
  local function msg(...) queue[#queue + 1] = { "modem_message", "self", "ctl", 1340, 0, ... } end
  msg(1, "ping"); msg(2, "pos"); msg(3, "wp", 32); msg(4, "suck", 0); msg(5, "drop", 0); msg(6, "move", 2, 0, 0); msg(7, "nosuch")
  local fn = assert(load(code, "=drone", "t", env))
  local okRun, errRun = pcall(fn)
  local function rep(id) for _, s in ipairs(sent) do if s[2] == id then return s end end end
  check("firmware: ran until the test ran out of messages", not okRun and errRun == "END")
  local r1 = rep(1)
  check("firmware: ping -> pong, battery, slots", r1 and r1[3] == "pong" and r1[4] == 0.5 and r1[5] == 4)
  local r2 = rep(2)
  check("firmware: pos", r2 and r2[3] == true and r2[4] == 1.5 and r2[5] == 70.5)
  local r3 = rep(3)
  check("firmware: waypoints as label|x|y|z", r3 and r3[3] == "dock|2|-1|0")
  local r4 = rep(4)
  check("firmware: suck fills every slot", r4 and r4[3] == 256)
  local r5 = rep(5)
  check("firmware: drop empties it", r5 and r5[3] == 0)
  local r6 = rep(6)
  check("firmware: move arrives", r6 and r6[3] == true and pos[1] == 3.5)
  check("firmware: unknown command ignored", rep(7) == nil)
  -- stuck: offset never shrinks, velocity 0 -> cancels and reports where it is
  sent, offset = {}, 5
  msg(8, "move", 10, 0, 0)
  pcall(fn)
  local r8 = rep(8)
  check("firmware: stuck move reported with position", r8 and r8[3] == false and r8[4] == "stuck" and type(r8[5]) == "number")
end

os.remove(core.WP_PATH)
local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
