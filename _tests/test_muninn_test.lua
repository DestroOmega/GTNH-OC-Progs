-- Bench test for Muninn/muninn-test.lua against a simulated ME network.
local M = dofile("ocmock.lua")
M.install()
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
M.computer.freeMemory = function() return 500000 end
M.computer.totalMemory = function() return 1000000 end

local net = { ["minecraft:redstone@0"] = { name="minecraft:redstone", damage=0, label="Redstone", size=1000 },
              ["gregtech:gt.metaitem.01@2535"] = { name="gregtech:gt.metaitem.01", damage=2535, label="Coal Dust", size=50000, isCraftable=true } }
for i = 1, 500 do net["junk:x@"..i] = { name="junk:x", damage=i, label="Junk "..i, size=i } end
local chest = { [1] = { name="minecraft:redstone", damage=0, label="Redstone", size=64 } }
local ifaceSlots, cfgs, dbEntries = {}, {}, {}
local function key(n, d) return n .. "@" .. (d or 0) end

M.addDevice("me", "me_interface", {
  allItems = function()
    local list = {}; for _, v in pairs(net) do list[#list+1] = v end
    local i = 0
    return function() i = i + 1; local v = list[i]; if v then return { name=v.name, damage=v.damage, label=v.label, size=v.size, isCraftable=v.isCraftable } end end
  end,
  getItemInNetwork = function(n, d) local v = net[key(n, d)]; if v and v.size > 0 then return { name=v.name, damage=v.damage, label=v.label, size=v.size } end end,
  getInterfaceConfiguration = function(s) return cfgs[s] end,
  store = function(f, db, slot, count) local v = net[key(f.name, f.damage)]; if not v then return false end; dbEntries[slot] = v; return true end,
  setInterfaceConfiguration = function(s, db, entry, size)
    if not db then cfgs[s] = nil
      if ifaceSlots[s] then local v = net[key(ifaceSlots[s].name, ifaceSlots[s].damage)]; v.size = v.size + ifaceSlots[s].size; ifaceSlots[s] = nil end
      return true end
    local v = dbEntries[entry]; cfgs[s] = { name=v.name, damage=v.damage, size=size }
    M.at(M.t + 1, function() if cfgs[s] and not ifaceSlots[s] then v.size = v.size - 1; ifaceSlots[s] = { name=v.name, damage=v.damage, label=v.label, size=1 } end end)
    return true
  end,
})
M.addDevice("tp", "transposer", {
  getInventorySize = function(side) if side == 2 then return 27 elseif side == 3 then return 9 end end,
  getStackInSlot = function(side, s) if side == 2 then return chest[s] elseif side == 3 then return ifaceSlots[s] end end,
  transferItem = function(from, to, n, slot)
    if from == 2 and to == 3 then local st = chest[slot]; st.size = st.size - 1
      M.at(M.t + 0.5, function() local v = net[key(st.name, st.damage)]; v.size = v.size + 1 end); return 1 end
    if from == 3 and to == 2 then local st = ifaceSlots[slot]; if not st then return 0 end; ifaceSlots[slot] = nil; chest[1].size = chest[1].size + 1; return 1 end
    return 0
  end,
})
M.addDevice("db", "database", {})

local out = {}
local realPrint = print
print = function(...) local t = {} for i = 1, select("#", ...) do t[#t+1] = tostring(select(i, ...)) end; out[#out+1] = table.concat(t, "\t") end
io.write = function(...) for i = 1, select("#", ...) do out[#out+1] = tostring(select(i, ...)) end end
local answers = {}
io.read = function() return table.remove(answers, 1) end
local function run(...) out = {}; local f = assert(loadfile("../Muninn/muninn-test.lua")); f(...); return table.concat(out, "\n") end

local r = run("list", "5")
check("list counts types", r:find("502 types listed", 1, true))
check("list top is coal dust", r:find("1%. Coal Dust") ~= nil)
check("list keeps only N", not r:find("  6%. "))
net["ae2fc:fluid_drop@0"] = { name="ae2fc:fluid_drop", damage=0, label="drop of Chlorine", size=40000000 }
r = run("list", "3", "items")
check("items skips fluids", not r:find("Chlorine", 1, true) and r:find("1%. Coal Dust") and r:find("502 item types, 1 fluid types", 1, true))
r = run("list", "fluids")
check("fluids only", r:find("1%. drop of Chlorine") and r:find("1 types listed", 1, true))
net["ae2fc:fluid_drop@0"] = nil
r = run("find", "coal")
check("find by label", r:find("gregtech:gt.metaitem.01@2535", 1, true))
r = run("find", "gregtech:gt.metaitem.01", "2535")
check("find exact", r:find("x50.0k", 1, true))
answers = { "y", "y" }
r = run("move")
check("chest -> ME", r:find("OK: chest -> ME works", 1, true) and net["minecraft:redstone@0"].size == 1000)
check("ME -> chest", r:find("OK: ME -> chest works", 1, true))
check("config slot cleared", cfgs[9] == nil and r:find("slot 9 cleared", 1, true))
check("chest back to 64", chest[1].size == 64)
check("network back to 1000", net["minecraft:redstone@0"].size == 1000)
-- no database: stops cleanly after chest -> ME
M.devices.db = nil
answers = { "y" }
r = run("move")
check("no database stops cleanly", r:find("needs a Database Upgrade", 1, true))
print = realPrint
for _, x in ipairs(results) do print(x) end
