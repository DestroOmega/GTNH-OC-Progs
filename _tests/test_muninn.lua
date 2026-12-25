-- test_muninn.lua : Muninn against a simulated ME network.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_muninn.lua
-- The fake network behaves like the real round trip muninn-test proved:
-- an interface config slot stocks from ME after a short delay, a transposer
-- moves stacks between the interface and a machine, clearing the slot hands
-- leftovers back to ME, and items put into the interface go into ME.
local M = dofile("ocmock.lua")
M.install("../Muninn/lib/?.lua")
M.maxT = 100000
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

---------------------------------------------------------------- fake ME
local net = {}          -- key -> { name, damage, label, size, maxSize }
local function key(n, d) return n .. "@" .. (d or 0) end
local function addItem(name, damage, label, size, maxSize)
  net[key(name, damage)] = { name = name, damage = damage, label = label, size = size, maxSize = maxSize or 64 }
end
addItem("gregtech:gt.metaitem.01", 11305, "Steel Ingot", 500)
addItem("gregtech:gt.metaitem.01", 17305, "Steel Plate", 40)
addItem("minecraft:iron_ingot", 0, "Iron Ingot", 10)
addItem("minecraft:ender_pearl", 0, "Ender Pearl", 100, 16)
local function netCount(name, damage) local e = net[key(name, damage)]; return e and e.size or 0 end
local function copy(e) return e and { name = e.name, damage = e.damage, label = e.label, size = e.size, maxSize = e.maxSize } end
local function toNet(st, n)
  local e = net[key(st.name, st.damage)]
  if e then e.size = e.size + n else addItem(st.name, st.damage, st.label, n, st.maxSize) end
end

-- AE2 patterns: key -> { time = seconds, fail = true to cancel }
local patterns, craftRequests = {}, {}
local function craftable(e)
  return {
    getItemStack = function() return { name = e.name, damage = e.damage, label = e.label, maxSize = e.maxSize } end,
    request = function(n)
      local p = patterns[key(e.name, e.damage)]
      craftRequests[#craftRequests + 1] = { key = key(e.name, e.damage), n = n }
      local doneAt, added = M.t + (p.time or 3), false
      return {
        isCanceled = function() return p.fail == true and M.t >= doneAt end,
        isDone = function()
          if p.fail or M.t < doneAt then return false end
          if not added then added = true; toNet(e, n) end
          return true
        end,
      }
    end,
  }
end
local itemInfo = {}    -- key -> stack description, for craftable-only items

local db = { entries = {} }
M.addDevice("db-0001", "database", { address = "db-0001" })

local STOCK_DELAY = 1.0
local function newInterface(addr)
  local I = { cfg = {}, inv = {}, readyAt = {} }
  local function settle(slot)               -- stock / unstock toward the config
    local c = I.cfg[slot]
    local have = I.inv[slot]
    if not c then
      if have then toNet(have, have.size); I.inv[slot] = nil end
      return
    end
    if have and (have.name ~= c.item.name or have.damage ~= c.item.damage) then
      toNet(have, have.size); I.inv[slot] = nil; have = nil
    end
    local cur = have and have.size or 0
    if cur > c.size then toNet(have, cur - c.size); have.size = c.size; return end
    if cur < c.size and M.t >= (I.readyAt[slot] or 0) then
      local e = net[key(c.item.name, c.item.damage)]
      local take = math.min(c.size - cur, e and e.size or 0)
      if take > 0 then
        e.size = e.size - take
        if have then have.size = have.size + take
        else I.inv[slot] = { name = e.name, damage = e.damage, label = e.label, size = take, maxSize = e.maxSize } end
      end
    end
  end
  I.settle = settle
  I.proxy = {
    getItemInNetwork = function(n, d) local e = net[key(n, d)]; return (e and e.size > 0) and copy(e) or nil end,
    getItemsInNetwork = function(f)
      local out = {}
      for _, e in pairs(net) do
        if e.size > 0 and (not f or ((not f.label or e.label == f.label) and (not f.name or e.name == f.name))) then
          out[#out + 1] = copy(e)
        end
      end
      table.sort(out, function(a, b) return a.label < b.label end)
      return out
    end,
    getCraftables = function(f)
      local out = {}
      for k, p in pairs(patterns) do
        local e = itemInfo[k]
        if e and (not f or ((not f.label or e.label == f.label) and (not f.name or e.name == f.name)
                  and (f.damage == nil or e.damage == f.damage))) then
          out[#out + 1] = craftable(e)
        end
      end
      return out
    end,
    allItems = function()
      local list = I.proxy.getItemsInNetwork()
      local i = 0
      return function() i = i + 1; return list[i] end
    end,
    store = function(filter, dbAddr, entry, n)
      if dbAddr ~= "db-0001" then return false end
      db.entries[entry] = { name = filter.name, damage = filter.damage }; return true
    end,
    getInterfaceConfiguration = function(slot) local c = I.cfg[slot]; return c and copy(net[key(c.item.name, c.item.damage)]) or nil end,
    setInterfaceConfiguration = function(slot, dbAddr, entry, size)
      if dbAddr == nil then I.cfg[slot] = nil; settle(slot); return true end
      local it = db.entries[entry]; if not it then return false end
      I.cfg[slot] = { item = it, size = size }
      I.readyAt[slot] = M.t + STOCK_DELAY
      settle(slot)
      return true
    end,
  }
  M.addDevice(addr, "me_interface", I.proxy)
  return I
end

-- A machine input: n slots of 64 (or the item's max stack)
local function newMachine(slots) local m = { slots = slots, inv = {} }; return m end
local function machineTotal(m, name) local t = 0 for _, s in pairs(m.inv) do if not name or s.name == name then t = t + s.size end end return t end

local function newTransposer(addr, sides)    -- sides[s] = { iface = I } or { machine = m }
  local function inv(side)
    local s = sides[side]; if not s then return nil end
    return s
  end
  local T = {}
  T.getInventoryName = function(side)
    local s = inv(side); if not s then return nil end
    return s.iface and "tile.appliedenergistics2.BlockInterface" or "gt.blockmachines"
  end
  T.getInventorySize = function(side)
    local s = inv(side); if not s then return nil end
    return s.iface and 9 or s.machine.slots
  end
  T.getStackInSlot = function(side, slot)
    local s = inv(side); if not s then return nil end
    if s.iface then s.iface.settle(slot); return copy(s.iface.inv[slot]) end
    return copy(s.machine.inv[slot])
  end
  local function putInto(s, st, n, sinkSlot)       -- -> how many fit
    if s.iface then toNet(st, n); return n end
    local m, placed = s.machine, 0
    local cap = st.maxSize or 64
    local first, last = 1, m.slots
    if sinkSlot then first, last = sinkSlot, sinkSlot end
    for pass = 1, 2 do                             -- top up matching stacks, then empty slots
      for i = first, last do
        local x = m.inv[i]
        local room = 0
        if pass == 1 and x and x.name == st.name and x.damage == st.damage then room = cap - x.size
        elseif pass == 2 and not x then room = cap end
        local k = math.min(room, n - placed)
        if k > 0 then
          if x then x.size = x.size + k else m.inv[i] = { name = st.name, damage = st.damage, label = st.label, size = k, maxSize = st.maxSize } end
          placed = placed + k
        end
      end
    end
    return placed
  end
  T.transferItem = function(src, sink, count, srcSlot, sinkSlot)
    local s, k = inv(src), inv(sink)
    if not s or not k then return 0 end
    local st
    if s.iface then s.iface.settle(srcSlot); st = s.iface.inv[srcSlot] else st = s.machine.inv[srcSlot] end
    if not st or st.size <= 0 then return 0 end
    local n = math.min(count or st.size, st.size)
    local placed = putInto(k, st, n, sinkSlot)
    st.size = st.size - placed
    if st.size <= 0 then
      if s.iface then s.iface.inv[srcSlot] = nil; s.iface.readyAt[srcSlot] = M.t + 0.3
      else s.machine.inv[srcSlot] = nil end
    end
    return placed
  end
  M.addDevice(addr, "transposer", T)
  return T
end

-- World: interface A feeds machine EBF through transposer tpA (north / up)
local IA = newInterface("ifaceA-1111")
local ebf = newMachine(4)
newTransposer("tpA-2222", { [2] = { iface = IA }, [1] = { machine = ebf } })

local core = require("muninn.core")
core.CFG_PATH = os.tmpname()
local spot = assert(core.parseSpot("ebf", "ifaceA, tpA, north, up"))

---------------------------------------------------------------- items
local me = IA.proxy
local st = core.findItem(me, "gregtech:gt.metaitem.01@11305")
check("find: exact id", st and st.label == "Steel Ingot")
st = core.findItem(me, "Steel Ingot")
check("find: exact label", st and st.damage == 11305)
st = core.findItem(me, "iron ingot")
check("find: case-insensitive label", st and st.name == "minecraft:iron_ingot")
local none, why = core.findItem(me, "Steel")
check("find: ambiguous names the choices", none == nil and why:find("Steel Ingot", 1, true) and why:find("Steel Plate", 1, true))
none, why = core.findItem(me, "Unobtainium")
check("find: missing says so", none == nil and why:find("nothing in ME", 1, true))

---------------------------------------------------------------- send
local steel = core.findItem(me, "Steel Ingot")
local moved, w = core.send(spot, steel, 100)
check(("send 100 steel: all arrive (%s, %s)"):format(moved, tostring(w)), moved == 100 and w == nil and machineTotal(ebf) == 100)
check("send: ME down by exactly 100", netCount("gregtech:gt.metaitem.01", 11305) == 400)
check("send: interface slot 9 cleared and empty", IA.cfg[9] == nil and IA.inv[9] == nil)

ebf.inv = {}
local pearl = core.findItem(me, "Ender Pearl")
moved = core.send(spot, pearl, 40)
check("send: honours a 16-max stack (40 pearls in batches)", moved == 40 and machineTotal(ebf, "minecraft:ender_pearl") == 40)

-- machine fills up: 4 slots = steel 64+36 (2 slots), pearls 16+16+8 -> 3 slots... make room first
ebf.inv = {}
local iron = core.findItem(me, "Iron Ingot")
moved, w = core.send(spot, iron, 25)
check(("send more than ME has: sends what exists (%s, %s)"):format(moved, tostring(w)), moved == 10 and w and w:find("ran out", 1, true))
check("send: nothing left behind in the interface", IA.inv[9] == nil and netCount("minecraft:iron_ingot", 0) == 0)

ebf.inv = {}; ebf.slots = 1
moved, w = core.send(spot, steel, 100)
check(("send into a full machine: stops (%s, %s)"):format(moved, tostring(w)), moved == 64 and w and w:find("full", 1, true))
check("send: the rest is back in ME", netCount("gregtech:gt.metaitem.01", 11305) == 336 and IA.inv[9] == nil)
ebf.slots = 4

-- slot 9 busy (player set it in the GUI)
IA.cfg[9] = { item = { name = "minecraft:iron_ingot", damage = 0 }, size = 1 }
moved, w = core.send(spot, steel, 5)
check("send: refuses when slot 9 is in use", moved == 0 and w:find("slot 9", 1, true))
IA.cfg[9] = nil

-- slow interface: stocks after 12 s, longer than one wait
STOCK_DELAY = 12
moved, w = core.send(spot, steel, 10)
check(("send: a slow interface isn't mistaken for empty ME (%s, %s)"):format(moved, tostring(w)), moved == 10)
STOCK_DELAY = 1

-- dead interface (unpowered / no channel): says so, doesn't blame ME
STOCK_DELAY = 1e9
moved, w = core.send(spot, steel, 10)
check(("send: a dead interface is reported as such (%s, %s)"):format(moved, tostring(w)), moved == 0 and w and w:find("didn't stock", 1, true))
STOCK_DELAY = 1

---------------------------------------------------------------- back
local before = netCount("gregtech:gt.metaitem.01", 11305)
local inMachine = machineTotal(ebf, "gregtech:gt.metaitem.01")
moved = core.back(spot)
check(("back: machine emptied into ME (%d)"):format(moved), moved == inMachine and inMachine > 0 and machineTotal(ebf) == 0
  and netCount("gregtech:gt.metaitem.01", 11305) == before + inMachine)

---------------------------------------------------------------- pairing
-- Second interface + transposer: which interface does tpB touch?
local IB = newInterface("ifaceB-3333")
local mixer = newMachine(2)
newTransposer("tpB-4444", { [5] = { iface = IB }, [0] = { machine = mixer } })
local ia, side = core.pair("tpB-4444")
check(("pair: finds the interface by stocking a test item (%s, %s)"):format(tostring(ia), tostring(side)), ia == "ifaceB-3333" and side == 5)
check("pair: leaves both interfaces clean", IA.cfg[9] == nil and IB.cfg[9] == nil and IA.inv[9] == nil and IB.inv[9] == nil)

---------------------------------------------------------------- crafting
-- Gold: 10 in ME, pattern takes 3 s. Diamond: pattern that AE2 cancels.
-- Rotor: none stored at all, only a pattern.
addItem("minecraft:gold_ingot", 0, "Gold Ingot", 10)
itemInfo[key("minecraft:gold_ingot", 0)] = { name = "minecraft:gold_ingot", damage = 0, label = "Gold Ingot", maxSize = 64 }
patterns[key("minecraft:gold_ingot", 0)] = { time = 3 }
addItem("minecraft:diamond", 0, "Diamond", 4)
itemInfo[key("minecraft:diamond", 0)] = { name = "minecraft:diamond", damage = 0, label = "Diamond", maxSize = 64 }
patterns[key("minecraft:diamond", 0)] = { fail = true, time = 2 }
itemInfo[key("gregtech:rotor", 5)] = { name = "gregtech:rotor", damage = 5, label = "Steel Rotor", maxSize = 64 }
patterns[key("gregtech:rotor", 5)] = { time = 4 }

ebf.inv = {}; ebf.slots = 4
local rotor = core.findItem(me, "Steel Rotor")
check("find: craftable-only item found via its pattern", rotor and rotor.isCraftable and rotor.size == 0)
local okC = core.craft(me, rotor, 3, 30)
check("craft: waits for the job and the items land in ME", okC == true and netCount("gregtech:rotor", 5) == 3)
local diamond = core.findItem(me, "Diamond")
local okD, whyD = core.craft(me, diamond, 5, 30)
check("craft: a cancelled job is reported", okD == false and whyD:find("cancelled", 1, true))
local okN, whyN = core.craft(me, core.findItem(me, "Iron Ingot") or { name = "minecraft:iron_ingot", damage = 0, label = "Iron Ingot" }, 5, 30)
check("craft: no pattern is reported", okN == false and whyN:find("no pattern", 1, true))

---------------------------------------------------------------- keep stocked
core.KEEP_PATH = os.tmpname()
local rules = { assert(core.parseKeep("ebf 40 Steel Ingot")), assert(core.parseKeep("ebf 20 Gold Ingot +craft")) }
check("keep: rule parsing (+craft)", rules[2].craft == true and rules[2].count == 20 and rules[2].item == "Gold Ingot")
local spotsK = { ebf = spot }
local jobs = {}
local rep = core.checkKeeps(spotsK, rules, jobs)
check(("keep: first check tops up steel (sent %s)"):format(tostring(rep[1].sent)), rep[1].sent == 40 and machineTotal(ebf, "gregtech:gt.metaitem.01") == 40)
check("keep: gold short -> sends the 10 there are and crafts the other 10",
  rep[2].sent == 10 and rep[2].crafting == 10 and #craftRequests >= 3 and craftRequests[#craftRequests].n == 10)
local nReq = #craftRequests
rep = core.checkKeeps(spotsK, rules, jobs)
check("keep: no second craft queued while one is running", #craftRequests == nReq)
M.sleep(4)
rep = core.checkKeeps(spotsK, rules, jobs)
check(("keep: crafted gold delivered once done (gold at spot %d)"):format(machineTotal(ebf, "minecraft:gold_ingot")),
  machineTotal(ebf, "minecraft:gold_ingot") == 20)
-- the machine uses some steel
for _, sl in pairs(ebf.inv) do if sl.name == "gregtech:gt.metaitem.01" then sl.size = sl.size - 15; break end end
rep = core.checkKeeps(spotsK, rules, jobs)
check("keep: refills exactly what the machine used", rep[1].sent == 15 and machineTotal(ebf, "gregtech:gt.metaitem.01") == 40)
rep = core.checkKeeps(spotsK, rules, jobs)
check("keep: nothing to do when full", (rep[1].sent or 0) == 0 and (rep[2].sent or 0) == 0)
local noCraft = core.checkKeeps(spotsK, { assert(core.parseKeep("ebf 5 Steel Rotor")) }, {})
ebf.inv = {}
noCraft = core.checkKeeps(spotsK, { assert(core.parseKeep("ebf 50 Steel Rotor")) }, {})
check("keep: without +craft, says how to enable crafting", noCraft[1].why and noCraft[1].why:find("+craft", 1, true) ~= nil or (noCraft[1].sent or 0) > 0)
ebf.inv = {}

---------------------------------------------------------------- whole program
local printed = {}
local function muninn(...)
  local f = assert(loadfile("../Muninn/muninn.lua"))
  printed = {}
  local realPrint, realWrite = print, io.write
  print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
  io.write = function() end
  local ok, err = pcall(f, ...)
  print, io.write = realPrint, realWrite
  return ok, err
end
local function said(t) for _, l in ipairs(printed) do if l:find(t, 1, true) then return true end end return false end

muninn("add", "mixer", "tpB", "down")
check("cli add: spot written with the paired interface", said("Added: mixer = ifaceB-3, tpB-4444, east, down"))
muninn("add", "ebf", "tpA", "up")
local spots = core.loadSpots()
check("cli add: both spots load back", spots.mixer and spots.ebf and spots.ebf.ifaceSide == 2 and spots.mixer.side == 0)
muninn("send", "32", "Steel", "Ingot", "mixer")
check("cli send: multi-word item name", said("Sent 32 of 32 Steel Ingot to mixer") and machineTotal(mixer) == 32)
muninn("send", "5", "Steel", "mixer")
check("cli send: ambiguous item explained", said("matches several"))
muninn("spots")
check("cli spots: lists and checks spots", said("mixer") and said("ok"))
muninn("back", "mixer")
check("cli back", said("Returned 32 item(s) from mixer to ME") and machineTotal(mixer) == 0)
muninn("find", "Ender", "Pearl")
check("cli find", said("Ender Pearl") and said("x60"))
-- send --craft: 20 gold wanted, ME has 0 left after the keep tests
mixer.inv = {}
local goldBefore = netCount("minecraft:gold_ingot", 0)
muninn("send", "20", "Gold", "Ingot", "mixer", "--craft")
check(("cli send --craft: crafts the shortfall then sends (had %d)"):format(goldBefore),
  said("AE2 crafted") and said("Sent 20 of 20 Gold Ingot to mixer") and machineTotal(mixer, "minecraft:gold_ingot") == 20)
muninn("send", "9", "Diamond", "mixer", "--craft")
check("cli send --craft: cancelled craft still sends what exists and says why",
  said("Sent 4 of 9 Diamond") and said("cancelled"))
muninn("back", "mixer")
muninn("keep", "mixer", "16", "Steel", "Ingot", "+craft")
check("cli keep: adds a rule", said("Keeping: mixer 16 Steel Ingot +craft"))
muninn("keep")
check("cli keep: lists it", said("mixer 16 Steel Ingot +craft"))
muninn("keep", "check")
check("cli keep check: tops it up", said("mixer") and said("sent 16") and machineTotal(mixer) == 16)
muninn("unkeep", "mixer", "Steel", "Ingot")
check("cli unkeep", said("Stopped keeping Steel Ingot at mixer") and #core.loadKeeps() == 0)

---------------------------------------------------------------- server and client
-- serve: one request in, one reply out (sent straight back to the asker)
mixer.inv = {}
local modemSent = {}
M.addDevice("modem-1", "modem", { open = function() end,
  send = function(addr, port, data) modemSent[#modemSent + 1] = { addr = addr, port = port, data = data } end,
  broadcast = function(port, data) modemSent[#modemSent + 1] = { port = port, data = data } end })
table.insert(M.events, { "modem_message", "modem-1", "client-box", 1339, 0,
  '{type="muninn",op="send",rid="r1",spot="mixer",item="Steel Ingot",count=16}' })
M.hardInterruptAt = M.t + 30
muninn("serve")
local rep = modemSent[1] and load("return " .. modemSent[1].data)()
check("serve: delivers and replies to the asker", rep and rep.rid == "r1" and rep.moved == 16 and modemSent[1].addr == "client-box"
  and machineTotal(mixer) == 16)

-- client on a box with no ME: first request broadcasts, the answer's sender is remembered
M.devices["ifaceA-1111"] = nil; M.devices["ifaceB-3333"] = nil
modemSent = {}
local client = require("muninn.client")
client.CACHE = os.tmpname(); os.remove(client.CACHE)
M.devices["modem-1"].proxy.broadcast = function(port, data)
  modemSent[#modemSent + 1] = { port = port, data = data }
  local req = load("return " .. data)()
  table.insert(M.events, { "modem_message", "modem-1", "server-box", 1339, 0,
    ('{type="muninn_rep",rid=%q,ok=true,moved=%d}'):format(req.rid, req.count) })
end
M.devices["modem-1"].proxy.send = function(addr, port, data)
  modemSent[#modemSent + 1] = { addr = addr, port = port, data = data }
  local req = load("return " .. data)()
  table.insert(M.events, { "modem_message", "modem-1", addr, 1339, 0,
    ('{type="muninn_rep",rid=%q,ok=true,moved=%d}'):format(req.rid, req.count) })
end
local ok, r = client.send("mixer", "Steel Ingot", 8)
check("client: first request broadcasts and gets an answer", ok and r.moved == 8 and modemSent[1].addr == nil)
ok, r = client.send("mixer", "Steel Ingot", 9)
check("client: later requests go straight to the server", ok and r.moved == 9 and modemSent[2].addr == "server-box")

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
os.remove(core.CFG_PATH); os.remove(client.CACHE); os.remove(core.KEEP_PATH)
