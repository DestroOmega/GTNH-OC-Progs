-- muninn-test.lua : first hands-on test of ME access for Muninn
-- Written by Claude (Opus 5.5), directed by DestroOmega.
--
-- Muninn is Odin's raven of memory; this is the bench test before the real
-- storage library. Three commands:
--
--   muninn-test list [N] [items|fluids]
--                                 stock summary: item types, total items, the N
--                                 biggest stacks (default 15), time and memory;
--                                 "items" skips fluid drops, "fluids" shows only them
--   muninn-test find <text>       items whose label contains <text>
--   muninn-test find <mod:name> [damage]
--                                 exact lookup with getItemInNetwork
--   muninn-test move              round trip, ONE item, with prompts:
--                                 chest -> ME, then ME -> chest
--
-- Layout it expects (change SIDES below if you move things):
--   transposer: chest on its NORTH, ME interface on its SOUTH
--   the adapter touching the ME interface holds a DATABASE UPGRADE
--   (needed only for "move": it tells the interface what to pull out)
--
-- "move" only ever uses one EMPTY config slot on the interface and clears
-- it again afterwards, even if something goes wrong.

local component = require("component")
local computer  = require("computer")

local SIDES = { chest = 2, iface = 3 }     -- 0 down 1 up 2 north 3 south 4 west 5 east
local args = { ... }

local function need(t)
  if not component.isAvailable(t) then
    error("muninn-test: no " .. t .. " component found", 0)
  end
  return component[t]
end

local function fmt(n)
  n = tonumber(n) or 0
  if n >= 1e9 then return string.format("%.2fG", n / 1e9) end
  if n >= 1e6 then return string.format("%.2fM", n / 1e6) end
  if n >= 1e4 then return string.format("%.1fk", n / 1e3) end
  return tostring(math.floor(n))
end

local function ask(q)
  io.write(q .. " [y/N] ")
  local a = io.read() or ""
  return a:lower():sub(1, 1) == "y"
end

local function idOf(st)
  return string.format("%s@%d", tostring(st.name), tonumber(st.damage) or 0)
end

-- Walk the network one item at a time. Prefers the allItems() iterator
-- (streams); falls back to getItemsInNetwork() (one big table) if needed.
local function eachItem(me, fn)
  local okIt, it = pcall(me.allItems)
  if okIt and it then
    local n = 0
    while true do
      local ok, st = pcall(it)
      if not ok then return false, "iterator: " .. tostring(st) end
      if st == nil then break end
      fn(st)
      n = n + 1
      if n % 200 == 0 then os.sleep(0) end
    end
    return true, "allItems"
  end
  local list = me.getItemsInNetwork()
  for i = 1, #list do fn(list[i]); if i % 200 == 0 then os.sleep(0) end end
  return true, "getItemsInNetwork (fallback: " .. tostring(it) .. ")"
end

---------------------------------------------------------------- list
local function isFluid(st) return st.name == "ae2fc:fluid_drop" end

local function cmdList(topN, kind)
  local me = need("me_interface")
  if topN and not tonumber(topN) then topN, kind = nil, topN end
  topN = tonumber(topN) or 15
  local t0, m0 = computer.uptime(), computer.freeMemory()
  local types, total, top = 0, 0, {}
  local nItems, nFluids = 0, 0
  local ok, how = eachItem(me, function(st)
    local fl = isFluid(st)
    if fl then nFluids = nFluids + 1 else nItems = nItems + 1 end
    if (kind == "items" and fl) or (kind == "fluids" and not fl) then return end
    types = types + 1
    local size = tonumber(st.size) or 0
    total = total + size
    -- keep only the N biggest, so memory stays flat however big the network is
    if #top < topN or size > top[#top].size then
      top[#top + 1] = { label = st.label or st.name, size = size, id = idOf(st), craft = st.isCraftable }
      table.sort(top, function(a, b) return a.size > b.size end)
      if #top > topN then top[#top] = nil end
    end
  end)
  if not ok then print("Listing failed: " .. how); return end
  local dt, dm = computer.uptime() - t0, m0 - computer.freeMemory()
  print(string.format("%d types listed, %s total  (via %s)", types, fmt(total), how))
  print(string.format("network: %d item types, %d fluid types", nItems, nFluids))
  print(string.format("took %.1fs, memory change %d bytes", dt, dm))
  print("Biggest stacks:")
  for i, e in ipairs(top) do
    print(string.format("%3d. %-30s %8s  %s%s", i, tostring(e.label):sub(1, 30), fmt(e.size), e.id,
      e.craft and "  (craftable)" or ""))
  end
end

---------------------------------------------------------------- find
local function cmdFind(text, damage)
  local me = need("me_interface")
  if not text then print("find what?"); return end
  if text:find(":", 1, true) then
    local ok, st = pcall(me.getItemInNetwork, text, tonumber(damage) or 0)
    if not ok then print("getItemInNetwork failed: " .. tostring(st)); return end
    if not st then print("not in the network: " .. text .. "@" .. (damage or 0)); return end
    print(string.format("%s  %s  x%s%s", tostring(st.label), idOf(st), fmt(st.size),
      st.isCraftable and "  (craftable)" or ""))
    return
  end
  local needle, hits = text:lower(), 0
  local ok, how = eachItem(me, function(st)
    if hits < 25 and tostring(st.label or ""):lower():find(needle, 1, true) then
      hits = hits + 1
      print(string.format("%-32s %-28s x%s", tostring(st.label):sub(1, 32), idOf(st), fmt(st.size)))
    end
  end)
  if not ok then print("search failed: " .. how) end
  print(hits == 0 and "no matches" or (hits >= 25 and "(first 25 shown)" or (hits .. " match(es)")))
end

---------------------------------------------------------------- move
local function countIn(me, st)
  local ok, r = pcall(me.getItemInNetwork, st.name, st.damage or 0)
  return (ok and r and tonumber(r.size)) or 0
end

local function waitFor(fn, secs)
  local deadline = computer.uptime() + secs
  repeat
    local v = fn(); if v then return v end
    os.sleep(0.25)
  until computer.uptime() > deadline
end

local function cmdMove()
  local me = need("me_interface")
  local tp = need("transposer")
  local hasDb = component.isAvailable("database")

  -- 1) pick an item from the chest
  local size = tp.getInventorySize(SIDES.chest)
  if not size then print("No chest on the transposer's north side."); return end
  local slot, st
  for s = 1, size do
    local x = tp.getStackInSlot(SIDES.chest, s)
    if x then slot, st = s, x; break end
  end
  if not st then print("Chest is empty; put an item in it first."); return end
  print(string.format("Test item: %s (%s), chest slot %d", tostring(st.label), idOf(st), slot))

  -- 2) chest -> ME
  local before = countIn(me, st)
  print("In ME now: " .. fmt(before))
  if not ask("Move 1 from the chest into ME?") then return end
  local moved = tp.transferItem(SIDES.chest, SIDES.iface, 1, slot)
  print("transposer moved: " .. tostring(moved))
  local after = waitFor(function() local c = countIn(me, st); if c > before then return c end end, 5)
  if after then print("ME count " .. fmt(before) .. " -> " .. fmt(after) .. "  OK: chest -> ME works")
  else print("ME count didn't go up within 5s (it may still be in the interface's own slots)") end

  -- 3) ME -> chest
  if not hasDb then
    print("")
    print("Stopping here: ME -> chest needs a Database Upgrade in the adapter")
    print("touching the interface (no 'database' component found).")
    return
  end
  local db = component.database
  if not ask("Now pull 1 back out of ME into the chest?") then return end

  -- find an empty interface config slot, preferring the last one
  local cfg
  for s = 9, 1, -1 do
    local ok, c = pcall(me.getInterfaceConfiguration, s)
    if ok and c == nil then cfg = s; break end
  end
  if not cfg then print("No empty config slot on the interface; leaving it alone."); return end

  local function clear() pcall(me.setInterfaceConfiguration, cfg) end
  local ok, err = pcall(function()
    -- write the item's description into database entry 1, then tell the
    -- interface to keep 1 of it stocked in config slot cfg
    assert(me.store({ name = st.name, damage = st.damage }, db.address, 1, 1), "store() into database failed")
    assert(me.setInterfaceConfiguration(cfg, db.address, 1, 1), "setInterfaceConfiguration failed")
    print("Interface slot " .. cfg .. " set to stock 1 " .. tostring(st.label) .. "; waiting...")
    local got = waitFor(function()
      local x = tp.getStackInSlot(SIDES.iface, cfg)
      return x and x.size and x.size > 0
    end, 8)
    assert(got, "interface didn't stock the item within 8s")
    local back = tp.transferItem(SIDES.iface, SIDES.chest, 1, cfg)
    assert(back and back > 0, "transposer couldn't move it out of the interface")
    print("transposer moved: " .. tostring(back) .. "  OK: ME -> chest works")
  end)
  clear()                                  -- always hand the slot back
  print("Interface slot " .. cfg .. " cleared.")
  if not ok then print("Pull test failed: " .. tostring(err)) end
end

---------------------------------------------------------------- main
local cmd = args[1]
if cmd == "list" then cmdList(args[2], args[3])
elseif cmd == "find" then cmdFind(args[2], args[3])
elseif cmd == "move" then cmdMove()
else
  print("muninn-test list [N] [items|fluids] | find <text> | find <mod:name> [damage] | move")
end
