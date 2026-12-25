-- muninn/core.lua : send items from ME to machines, and back.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- A "spot" is a place Muninn can deliver to: a transposer touching both an
-- ME interface and the machine's input (bus, hatch or chest). The interface
-- needs an adapter with a Database Upgrade so OpenComputers can tell it
-- what to pull out of ME. This is the round trip muninn-test proved in game:
--
--   1. write the item into the database
--   2. point interface config slot 9 at it ("keep N of these here")
--   3. wait for the interface to stock it from ME
--   4. transposer: interface slot 9 -> machine
--   5. clear slot 9 again; anything left over goes back into ME
--
-- Spots live in /etc/muninn/spots.cfg, one per line:
--   <name> = <interface>, <transposer>, <interface side>, <machine side>[, <machine slot>]
-- Addresses may be shortened (first few characters). Sides: down up north
-- south west east (or 0-5). "muninn add" writes these lines for you.
--
-- Interface config slot 9 is Muninn's: keep it empty in the interface GUI.

local component = require("component")
local computer  = require("computer")

local M = {}
M.CFG_PATH = "/etc/muninn/spots.cfg"
M.SLOT     = 9           -- interface config slot Muninn uses
M.DB_ENTRY = 1           -- database entry Muninn uses
M.STOCK_WAIT = 10        -- seconds to wait for the interface to stock a batch
M.sleep = function(s) os.sleep(s) end

---------------------------------------------------------------- helpers
local SIDES = { down = 0, bottom = 0, up = 1, top = 1, north = 2, south = 3, west = 4, east = 5 }
local SIDE_NAME = { [0] = "down", "up", "north", "south", "west", "east" }
M.SIDE_NAME = SIDE_NAME

function M.side(s)
  if s == nil then return nil end
  local n = tonumber(s)
  if n and n >= 0 and n <= 5 then return math.floor(n) end
  return SIDES[tostring(s):lower()]
end

-- A full address from a prefix, among components of one type.
function M.resolve(prefix, typ)
  if not prefix or prefix == "" then return nil, "no address given" end
  local hit
  for addr in component.list(typ) do
    if addr:sub(1, #prefix) == prefix then
      if hit then return nil, ("'%s' matches more than one %s; give more characters"):format(prefix, typ) end
      hit = addr
    end
  end
  if not hit then return nil, ("no %s starting with '%s'"):format(typ, prefix) end
  return hit
end

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

function M.idOf(st)
  return ("%s@%d"):format(tostring(st.name), tonumber(st.damage) or 0)
end

---------------------------------------------------------------- spots
function M.parseSpot(name, value)
  local parts = {}
  for p in (value .. ","):gmatch("([^,]*),") do parts[#parts + 1] = trim(p) end
  local spot = { name = name, iface = parts[1], tp = parts[2],
                 ifaceSide = M.side(parts[3]), side = M.side(parts[4]),
                 slot = tonumber(parts[5]) }
  if not spot.iface or spot.iface == "" or not spot.tp or spot.tp == "" then
    return nil, name .. ": needs an interface and a transposer address"
  end
  if not spot.ifaceSide or not spot.side then
    return nil, name .. ": sides must be down/up/north/south/west/east or 0-5"
  end
  if spot.ifaceSide == spot.side then return nil, name .. ": interface and machine can't be on the same side" end
  return spot
end

function M.loadSpots(path)
  local spots, order, problems = {}, {}, {}
  local f = io.open(path or M.CFG_PATH, "r")
  if not f then return spots, order, problems end
  for line in f:lines() do
    line = trim(line)
    local name, value = line:match("^([%w_%-%.]+)%s*=%s*(.+)$")
    if name and not line:match("^#") then
      local spot, why = M.parseSpot(name, value)
      if spot then
        if not spots[name] then order[#order + 1] = name end
        spots[name] = spot
      else problems[#problems + 1] = why end
    end
  end
  f:close()
  return spots, order, problems
end

function M.spotLine(spot)
  local t = { spot.iface, spot.tp, SIDE_NAME[spot.ifaceSide], SIDE_NAME[spot.side] }
  if spot.slot then t[#t + 1] = tostring(spot.slot) end
  return spot.name .. " = " .. table.concat(t, ", ")
end

function M.addSpotLine(spot, path)
  path = path or M.CFG_PATH
  local fs = require("filesystem")
  local dir = path:match("^(.*)/[^/]*$")
  if dir and not fs.exists(dir) then fs.makeDirectory(dir) end
  local f, why = io.open(path, "a")
  if not f then return nil, why end
  f:write(M.spotLine(spot) .. "\n")
  f:close()
  return true
end

-- Proxies for a spot: -> iface, tp  (or nil, reason)
function M.open(spot)
  local ia, why = M.resolve(spot.iface, "me_interface")
  if not ia then return nil, spot.name .. ": " .. why end
  local ta, why2 = M.resolve(spot.tp, "transposer")
  if not ta then return nil, spot.name .. ": " .. why2 end
  return component.proxy(ia), component.proxy(ta)
end

---------------------------------------------------------------- items
-- Walk the network one item at a time without building one huge table.
function M.eachItem(me, fn)
  local okIt, it = pcall(me.allItems)
  if okIt and it then
    local n = 0
    while true do
      local ok, st = pcall(it)
      if not ok or st == nil then break end
      if fn(st) == false then break end
      n = n + 1
      if n % 200 == 0 then M.sleep(0) end
    end
    return
  end
  local list = me.getItemsInNetwork() or {}
  for i = 1, #list do
    if fn(list[i]) == false then break end
    if i % 200 == 0 then M.sleep(0) end
  end
end

local function isFluid(st) return st.name == "ae2fc:fluid_drop" end

-- What the player typed -> one item stack description, or nil + reason.
--   "minecraft:iron_ingot" / "gregtech:gt.metaitem.01@11305"  exact
--   "Steel Ingot"   exact label (case-insensitive), else a unique substring
function M.findItem(me, text)
  text = trim(text)
  if text == "" then return nil, "which item?" end
  local name, dmg = text:match("^([%w_%-%.]+:[%w_%-%./]+)@?(%d*)$")
  if name then
    local ok, st = pcall(me.getItemInNetwork, name, tonumber(dmg) or 0)
    if ok and st then return st end
    local c = M.craftableFor(me, { name = name, damage = tonumber(dmg) or 0 })
    if c then return c end
    return nil, "not in the network: " .. name .. "@" .. (dmg ~= "" and dmg or "0")
  end
  -- exact label, done inside AE2 (fast even on a big network)
  local ok, list = pcall(me.getItemsInNetwork, { label = text })
  if ok and type(list) == "table" and list[1] then return list[1] end
  -- none stored, but maybe there's a pattern for it
  local c = M.craftableFor(me, { label = text })
  if c then return c end
  -- otherwise a case-insensitive scan
  local needle, exact, hits = text:lower(), nil, {}
  M.eachItem(me, function(st)
    if not isFluid(st) then
      local l = tostring(st.label or ""):lower()
      if l == needle then exact = st; return false end
      if l:find(needle, 1, true) then
        hits[#hits + 1] = st
        if #hits > 8 then return false end
      end
    end
  end)
  if exact then return exact end
  if #hits == 1 then return hits[1] end
  if #hits == 0 then return nil, "nothing in ME called '" .. text .. "'" end
  local names = {}
  for i = 1, math.min(#hits, 6) do names[i] = tostring(hits[i].label) end
  return nil, "'" .. text .. "' matches several: " .. table.concat(names, ", ") ..
    (#hits > 6 and ", ..." or "") .. " (be more specific)"
end

---------------------------------------------------------------- crafting
-- AE2 autocrafting through OC: getCraftables(filter) -> objects with
-- getItemStack() and request(n) -> job with isDone() / isCanceled().

-- A stack description for something AE2 can craft (size 0, isCraftable),
-- or nil. filter: { name=, damage= } or { label= }.
function M.craftableFor(me, filter)
  local ok, list = pcall(me.getCraftables, filter)
  if not ok or type(list) ~= "table" or not list[1] then return nil end
  local okS, st = pcall(list[1].getItemStack)
  if not okS or type(st) ~= "table" then return nil end
  st.size, st.isCraftable = 0, true
  return st
end

-- Ask AE2 to craft `amount` and wait up to `wait` seconds for it.
-- -> true | false, why
function M.craft(me, st, amount, wait)
  local label = tostring(st.label or st.name)
  local ok, list = pcall(me.getCraftables, { name = st.name, damage = st.damage })
  if not ok or type(list) ~= "table" or not list[1] then
    return false, "AE2 has no pattern for " .. label
  end
  local okR, job = pcall(list[1].request, amount)
  if not okR or not job then return false, "AE2 refused the craft (" .. tostring(job) .. ")" end
  if wait == 0 then return true, nil, job end      -- don't wait; caller tracks the job
  local deadline = computer.uptime() + (wait or 300)
  while computer.uptime() < deadline do
    local okC, canceled = pcall(job.isCanceled)
    if okC and canceled then
      return false, "AE2 cancelled crafting " .. label .. " (missing ingredients or no free crafting CPU)"
    end
    local okD, done = pcall(job.isDone)
    if okD and done then return true end
    M.sleep(1)
  end
  return false, "still crafting " .. label .. " after " .. tostring(wait or 300) .. " s; try again when it's done"
end

function M.countInME(me, st)
  local ok, r = pcall(me.getItemInNetwork, st.name, st.damage or 0)
  return (ok and r and tonumber(r.size)) or 0
end

---------------------------------------------------------------- moving
local function db()
  if not component.isAvailable("database") then
    return nil, "no Database Upgrade found (put one in the adapter touching the interface)"
  end
  return component.database
end

local function stockedIn(tp, side, slot, st)
  local x = tp.getStackInSlot(side, slot)
  if x and x.name == st.name and (tonumber(x.damage) or 0) == (tonumber(st.damage) or 0) then
    return tonumber(x.size) or 0
  end
  return 0
end

-- Send `count` of item `st` to a spot. Never moves more than asked.
-- -> moved, why (why is nil when everything arrived)
function M.send(spot, st, count, progress)
  count = math.floor(tonumber(count) or 0)
  if count < 1 then return 0, "nothing to send" end
  local me, tp = M.open(spot)
  if not me then return 0, tp end
  local d, whyDb = db()
  if not d then return 0, whyDb end

  local okCfg, cur = pcall(me.getInterfaceConfiguration, M.SLOT)
  if okCfg and cur ~= nil then
    return 0, ("%s: interface config slot %d is in use; Muninn needs it empty"):format(spot.name, M.SLOT)
  end
  if M.countInME(me, st) <= 0 then
    return 0, "ME has no " .. tostring(st.label or st.name)
  end
  local stack = tonumber(st.maxSize) or 64
  if stack < 1 then stack = 64 end

  local moved, why = 0, nil
  local ok, err = pcall(function()
    if not me.store({ name = st.name, damage = st.damage }, d.address, M.DB_ENTRY, 1) then
      error("couldn't write the item into the database", 0)
    end
    while moved < count do
      local batch = math.min(count - moved, stack)
      if not me.setInterfaceConfiguration(M.SLOT, d.address, M.DB_ENTRY, batch) then
        error("the interface refused the configuration", 0)
      end
      -- Wait for it to stock. AE2 slows an idle interface's tick rate, so
      -- the first batch can take a while: if nothing has shown up but ME
      -- still has the item, keep waiting (up to 3 windows) before giving up.
      local have, tries = 0, 0
      repeat
        tries = tries + 1
        local deadline = computer.uptime() + M.STOCK_WAIT
        repeat
          have = stockedIn(tp, spot.ifaceSide, M.SLOT, st)
          if have >= batch then break end
          M.sleep(0.25)
        until computer.uptime() > deadline
      until have > 0 or tries >= 3 or M.countInME(me, st) <= 0
      if have <= 0 then
        if M.countInME(me, st) > 0 then
          why = "the interface didn't stock it (powered? channel? slot 9 free?)"
        else
          why = "ME has no more " .. tostring(st.label or st.name)
        end
        break
      end
      local n = tp.transferItem(spot.ifaceSide, spot.side, math.min(have, batch), M.SLOT, spot.slot) or 0
      moved = moved + n
      if progress then progress(moved, count) end
      if n <= 0 then why = "the machine's input is full"; break end
      if n < math.min(have, batch) then why = "the machine's input is full"; break end
      -- stocked less than asked within the wait: slow interface, or ME is
      -- short? Ask ME before giving up.
      if have < batch and moved < count and M.countInME(me, st) <= 0 then
        why = "ME ran out of " .. tostring(st.label or st.name); break
      end
    end
  end)
  pcall(me.setInterfaceConfiguration, M.SLOT)      -- always hand the slot back
  if not ok then return moved, tostring(err) end
  return moved, why
end

-- How many of an item sit in a spot (its slot, or the whole inventory).
function M.countAt(spot, st)
  local _, tp = M.open(spot)
  if not tp then return nil end
  local size = tp.getInventorySize(spot.side)
  if not size then return nil end
  local first, last = 1, size
  if spot.slot then first, last = spot.slot, spot.slot end
  local n = 0
  for s = first, last do n = n + stockedIn(tp, spot.side, s, st) end
  return n
end

-- Pull everything in a spot back into ME (e.g. leftovers in an input bus).
-- -> moved, why
function M.back(spot)
  local me, tp = M.open(spot)
  if not me then return 0, tp end
  local size = tp.getInventorySize(spot.side)
  if not size then return 0, spot.name .. ": nothing to empty on the machine side" end
  local moved, full = 0, false
  local first, last = 1, size
  if spot.slot then first, last = spot.slot, spot.slot end
  for s = first, last do
    local x = tp.getStackInSlot(spot.side, s)
    if x and (tonumber(x.size) or 0) > 0 then
      local n = tp.transferItem(spot.side, spot.ifaceSide, x.size, s) or 0
      moved = moved + n
      if n < x.size then full = true; break end
    end
  end
  return moved, full and "the interface couldn't take any more (is ME full?)" or nil
end

---------------------------------------------------------------- keep stocked
-- /etc/muninn/keep.cfg, one rule per line:
--   <spot> <count> <item ...> [+craft]
-- e.g.  ebf1 64 Steel Ingot +craft
M.KEEP_PATH = "/etc/muninn/keep.cfg"

function M.parseKeep(line)
  line = trim(line)
  if line == "" or line:match("^#") then return nil end
  local craft = false
  if line:match("%s%+craft$") then craft = true; line = line:gsub("%s+%+craft$", "") end
  local spot, count, item = line:match("^([%w_%-%.]+)%s+(%d+)%s+(.+)$")
  if not spot then return nil, "bad keep rule: " .. line end
  return { spot = spot, count = tonumber(count), item = trim(item), craft = craft }
end

function M.keepLine(r)
  return ("%s %d %s%s"):format(r.spot, r.count, r.item, r.craft and " +craft" or "")
end

function M.loadKeeps(path)
  local rules, problems = {}, {}
  local f = io.open(path or M.KEEP_PATH, "r")
  if not f then return rules, problems end
  for line in f:lines() do
    local r, why = M.parseKeep(line)
    if r then rules[#rules + 1] = r elseif why then problems[#problems + 1] = why end
  end
  f:close()
  return rules, problems
end

function M.saveKeeps(rules, path)
  path = path or M.KEEP_PATH
  local fs = require("filesystem")
  local dir = path:match("^(.*)/[^/]*$")
  if dir and not fs.exists(dir) then fs.makeDirectory(dir) end
  local f, why = io.open(path, "w")
  if not f then return nil, why end
  f:write("# <spot> <count> <item> [+craft]   (written by muninn keep)\n")
  for _, r in ipairs(rules) do f:write(M.keepLine(r) .. "\n") end
  f:close()
  return true
end

-- Top every rule's spot back up. jobs: table kept between calls (item id ->
-- AE2 craft job) so one item never has two crafts queued at once.
-- -> list of { rule=, have=, sent=, why=, crafting= }
function M.checkKeeps(spots, rules, jobs)
  jobs = jobs or {}
  local report = {}
  for _, r in ipairs(rules) do
    local line = { rule = r }
    report[#report + 1] = line
    local spot = spots[r.spot]
    if not spot then line.why = "no spot called " .. r.spot; goto continue end
    local me, tp = M.open(spot)
    if not me then line.why = tp; goto continue end
    local st, why = M.findItem(me, r.item)
    if not st then line.why = why; goto continue end
    local have = M.countAt(spot, st) or 0
    line.have = have
    if have >= r.count then goto continue end
    local need = r.count - have
    local id = M.idOf(st)
    local job = jobs[id]
    if job then                                   -- forget finished jobs (before
      local okD, done = pcall(job.isDone)         -- counting ME: a job that just
      local okC, canc = pcall(job.isCanceled)     -- finished has put its items there)
      if (okD and done) or (okC and canc) or not (okD or okC) then jobs[id] = nil; job = nil end
    end
    local inME = M.countInME(me, st)
    if inME < need and r.craft and not job then
      local ok, w, j = M.craft(me, st, need - inME, 0)
      if ok then jobs[id] = j; line.crafting = need - inME else line.why = w end
    elseif job then
      line.crafting = true
    end
    if inME > 0 then
      local sent, w2 = M.send(spot, st, math.min(need, inME))
      line.sent = sent
      if w2 then line.why = w2 end
    elseif not line.crafting and not line.why then
      line.why = "ME has none" .. (r.craft and "" or " (add +craft to let AE2 make more)")
    end
    ::continue::
  end
  return report
end

---------------------------------------------------------------- setup
-- Every transposer and what it can see on each side.
function M.probe()
  local out = {}
  for addr in component.list("transposer") do
    local tp = component.proxy(addr)
    local sides = {}
    for s = 0, 5 do
      local okN, name = pcall(tp.getInventoryName, s)
      local okS, size = pcall(tp.getInventorySize, s)
      if okS and size then
        sides[#sides + 1] = { side = s, name = okN and name or "?", size = size,
          iface = okN and tostring(name):lower():find("interface", 1, true) ~= nil }
      end
    end
    out[#out + 1] = { addr = addr, sides = sides }
  end
  local ifaces = {}
  for addr in component.list("me_interface") do ifaces[#ifaces + 1] = addr end
  return out, ifaces
end

-- Which me_interface component is the one a transposer touches? With only
-- one on the network it's obvious; otherwise stock one item through each
-- candidate's slot 9 and see where it shows up.
-- -> ifaceAddr, ifaceSide  (or nil, reason)
function M.pair(tpAddr, taken)
  local tp = component.proxy(tpAddr)
  local ifSide
  for s = 0, 5 do
    local ok, name = pcall(tp.getInventoryName, s)
    if ok and name and tostring(name):lower():find("interface", 1, true) then ifSide = s; break end
  end
  if not ifSide then return nil, "this transposer doesn't touch an ME interface" end
  local cands = {}
  for addr in component.list("me_interface") do
    if not (taken and taken[addr]) then cands[#cands + 1] = addr end
  end
  if #cands == 0 then return nil, "no free me_interface component (is the adapter on this network?)" end
  if #cands == 1 then return cands[1], ifSide end

  local d, whyDb = db()
  if not d then return nil, whyDb end
  local probe
  M.eachItem(component.proxy(cands[1]), function(st)
    if not isFluid(st) and (tonumber(st.size) or 0) >= 1 then probe = st; return false end
  end)
  if not probe then return nil, "ME is empty; need one item to test with" end
  for _, addr in ipairs(cands) do
    local me = component.proxy(addr)
    local okCfg, cur = pcall(me.getInterfaceConfiguration, M.SLOT)
    if okCfg and cur == nil then
      local found = false
      pcall(function()
        me.store({ name = probe.name, damage = probe.damage }, d.address, M.DB_ENTRY, 1)
        me.setInterfaceConfiguration(M.SLOT, d.address, M.DB_ENTRY, 1)
        local deadline = computer.uptime() + M.STOCK_WAIT
        repeat
          if stockedIn(tp, ifSide, M.SLOT, probe) > 0 then found = true; break end
          M.sleep(0.25)
        until computer.uptime() > deadline
      end)
      pcall(me.setInterfaceConfiguration, M.SLOT)
      if found then return addr, ifSide end
    end
  end
  return nil, "none of the interfaces stocked into this transposer (adapter on the right interface? slot 9 empty?)"
end

return M
