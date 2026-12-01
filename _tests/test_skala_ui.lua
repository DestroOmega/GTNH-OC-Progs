local DIR = arg[1]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
local n = 0
M.addDevice("gpu","gpu",{ maxResolution=function() return 80,25 end, setResolution=function() end, setForeground=function() end, setBackground=function() end,
  set=function(x,y,s) assert(type(s)=="string"); n=n+1 end, fill=function(x,y,w,h) assert(w>=0 and h>=0) end,
  allocateBuffer=function() return 1 end, setActiveBuffer=function() end, bitblt=function() end, freeBuffer=function() end })
M.addDevice("screen","screen",{})
package.loaded["controller_cfg"] = { HEAT_WARN_F=0.05, HEAT_SCRAM_F=0.10, BLADE_WARN=75, BLADE_CRIT=40, COOL_WARN_L=1e6, COOL_SCRAM_L=2.5e5, WATER_WARN_L=2e6, WATER_SCRAM_L=1e6 }
local shared = require("shared")
shared.running, shared.ready, shared.turbD, shared.log = true, true, {{active=true,eu=4096,blades=30,steam=100,maint=true}}, {"a SCRAM", "b"}
shared.devices = { turbines={{label="LP1"}}, heatexes={{label="HX1",active=true}} }
shared.rxD = { heat=700, maxHeat=10000, huOut=5 }
for i, code in ipairs({59,60,61,62,63}) do M.at(i, function() table.insert(M.events, {"key_down","kb",0,code}) end) end
M.at(7, function() table.insert(M.events, {"touch","s",60,24,0}) end)  -- strip row over SCRAM button x
M.at(8, function() shared.running = false end)
local ok, err = pcall(dofile, DIR .. "/ui.lua")
print("skala ui exit:", ok, err, "sets:", n, "cmds from strip tap:", #shared.commands)
