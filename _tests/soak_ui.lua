local DIR = arg[1]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
local drawn = 0
local gpu = { maxResolution=function() return 160, 50 end, setResolution=function() end,
  setForeground=function() end, setBackground=function() end,
  set=function(x,y,s) assert(type(s)=="string","gs non-string"); drawn = drawn + 1; if s:find("failed to load") or s:find("Unknown node") then print("UI MSG:", s) end end,
  fill=function(x,y,w,h,c) assert(w>=0 and h>=0, ("fill neg %d %d"):format(w,h)) end }
-- VRAM buffer API (T3 GPU): the UI draws off-screen and blits once per frame.
local activeBuf, blits, freed = 0, 0, 0
gpu.allocateBuffer  = function(w, h) return 1 end
gpu.setActiveBuffer = function(i) activeBuf = i end
gpu.bitblt          = function() blits = blits + 1 end
gpu.freeBuffer      = function() freed = freed + 1 end
M.addDevice("gpu", "gpu", gpu); M.addDevice("screen", "screen", {})
local shared = require("shared")
shared.running, shared.ready = true, true
shared.stats = { raw={ t={}, net={}, inn={}, out={} }, maxRaw=900, summary={}, hourly={}, daily={}, maxSumm=96, maxHourly=168, maxDaily=30, peakIn=1, peakOut=1, peakNet=1 }
local R = shared.stats.raw
for i=1,50 do R.t[i], R.net[i], R.inn[i], R.out[i] = i, (i%7-3)*1000, 5000, 4000 end
shared.cap = { stored=5e9, cap=1e10, pct=0.5, inn=5000, out=4000, net=1000, online=true }
shared.alerts, shared.log, shared.commands, shared.order, shared.nodes = {}, {}, {}, {}, {}
shared.ui = { tab="NODES", scroll=0, logScroll=0, logFilter="ALL", logSrc="ALL", nodeSort="priority", statsRange="15M", dirty=true }
local function node(id, ntype, st) shared.nodes[id] = { id=id, ntype=ntype, cfg={label=id, priority=1, cap_on=0.4, cap_off=0.8, group="baseload"}, lastSeen=0, state=st }; table.insert(shared.order, id) end
node("skala_1","fission",{scram=false,rxOn=true,mode="AUTO",heat=300,maxHeat=10000,euOut=8192,cool={stored=900000,cap=8e6},water={stored=3e6,cap=8e6},turb={{label="LP1",active=true,blades=90,eu=4096,speed=100}},thr={HEAT_WARN_F=0.02,HEAT_SCRAM_F=0.2,COOL_WARN_L=1e6,COOL_SCRAM_L=2.5e5,WATER_WARN_L=2e6,WATER_SCRAM_L=1e6}})
node("vulc","dehp",{scram=true,smsg="X",rxOn=false,mode="MANUAL",turb={},cool={stored=1,cap=1},water={stored=1,cap=1}})
node("prom","eu_reactor",{rxOn=true,mode="AUTO",heat=5,maxHeat=100})
node("ica","gasturbine",{rxOn=false,mode="AUTO",engines={{label="GT",fuel=100,fuelCap=1000}}})
node("new","lftr",nil)
local seq = { {"NODES"}, {"STATUS","skala_1"}, {"STATUS","vulc"}, {"STATUS","prom"}, {"STATUS","ica"}, {"STATUS","new"}, {"CONFIG","skala_1"}, {"STATS"}, {"LOG"} }
for i, s in ipairs(seq) do M.at(i, function() shared.ui.tab = s[1]; if s[2] then shared.ui.selected = s[2] end; shared.ui.dirty = true end) end
for _, r in ipairs({"15M","1H","1D"}) do end
-- Config editing: click label field, type 'q', press Enter
-- Soak additions (Claude Opus 5.5): full buffers, churn, tab cycling, hours of frames.
local hours = tonumber(arg[2] or "2")
M.maxT = hours*3600 + 10
for i=1,900 do R.t[i], R.net[i], R.inn[i], R.out[i] = i, (i%7-3)*1000, 5000, 4000 end
for i=1,500 do shared.log[i] = { t=i, msg="skala_1: turbine LP1 spool "..i, level="INFO", src=(i%2==0) and "skala_1" or nil } end
for i=1,96 do shared.stats.summary[i] = { t="2026-12-01 10:00:00", net_avg=1, net_min=0, net_max=2, in_avg=3, out_avg=2 } end
local tabsC = { "NODES","STATUS","CONFIG","STATS","LOG" }
local function kb() collectgarbage("collect"); collectgarbage("collect"); return collectgarbage("count") end
local function tick(t)
  table.insert(shared.log, 1, { t=t, msg="tick "..t, level="AUTO" }); table.remove(shared.log)
  for k, v in pairs({ t=t, net=math.sin(t)*1e5, inn=5000, out=4000 }) do table.insert(R[k], v); table.remove(R[k], 1) end
  if t % 30 == 0 then shared.ui.tab = tabsC[(t//30) % 5 + 1]; shared.ui.selected = "skala_1" end
  if t % 3600 == 0 then print(("t=%dh mem=%.1f KB draws=%d blits=%d"):format(t//3600, kb(), drawn, blits)) end
  if t >= hours*3600 then shared.running = false else M.at(t+1, function() tick(t+1) end) end
end
M.at(20, function() print(("start mem=%.1f KB"):format(kb())); tick(20) end)
local ok, err = pcall(dofile, DIR .. "/ui/init.lua")
print("ui exit:", ok, err)
