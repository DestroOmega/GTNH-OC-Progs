local M = dofile("ocmock.lua")
M.install()
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local C = M.component
C.methods = function(a) local d = M.devices[a]; local t = {}
  for k, v in pairs(d.proxy) do if type(v) == "function" then t[k] = true end end; return t end
C.doc = function(a, n) return "function(...) -- " .. n end
M.computer.freeMemory = function() return 500000 end
M.computer.totalMemory = function() return 1000000 end
local crafted = false
M.addDevice("me1", "me_interface", {
  getItemsInNetwork = function() return { {label="Iron", size=64}, {label="Gold", size=3} } end,
  getAvgPowerUsage = function() return 12.5 end,
  getCpus = function() return { {name="cpu1", busy=false, storage=65536} } end,
  requestCrafting = function() crafted = true end,
  getInterfaceConfiguration = function(slot) if not slot then error("bad argument #1 (number expected)") end end,
})
M.addDevice("tp1", "transposer", {
  getInventoryName = function(s) if s == 2 then return "tile.chest" end end,
  getInventorySize = function(s) if s == 2 then return 27 end; error("no inventory") end,
  getTankCount = function(s) return 0 end,
  getStackInSlot = function(s, slot) if slot == 5 then return {label="Cobble", size=12, name="minecraft:cobblestone"} end end,
})
M.addDevice("gpu1", "gpu", { set = function() error("touched gpu") end })
local function run(...)
  local f = assert(loadfile("../Huginn/huginn.lua"))
  f(...)
end
run()
local rep = M.files and M.files["/home/huginn.txt"]
if type(rep) == "table" then rep = rep.data or table.concat(rep) end
if not rep then local h = io.open("/home/huginn.txt", "r"); rep = h and h:read("*a") end
check("report written", rep and #rep > 0)
rep = rep or ""
check("me found", rep:find("ME:      found me_interface", 1, true))
check("heavy skipped", rep:find("skipped: network%-wide"))
check("cpus read", rep:find("cpu1", 1, true))
check("arg-needing getter caught", rep:find("! ", 1, true))
check("transposer slot", rep:find("Cobble", 1, true) and rep:find("north", 1, true))
check("no crafting", not crafted)
check("gpu untouched", rep:find("system part", 1, true))
run("--deep")
local h = io.open("/home/huginn.txt", "r"); local rep2 = h and h:read("*a") or ""
if rep2 == "" then rep2 = M.files and (M.files["/home/huginn.txt"] or {}).data or "" end
check("deep lists items", tostring(rep2):find("2 entries", 1, true))
run("me"); run()
for _, r in ipairs(results) do print(r) end
