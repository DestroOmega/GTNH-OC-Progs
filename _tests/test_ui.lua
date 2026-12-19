local DIR = arg[1]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
local drawn = 0
local statusCol = {}   -- text drawn in the NODES status column (x=38)
local anyText = {}     -- every string drawn anywhere
local gpu = { maxResolution=function() return 160, 50 end, setResolution=function() end,
  setForeground=function() end, setBackground=function() end,
  set=function(x,y,s) assert(type(s)=="string","gs non-string"); drawn = drawn + 1; anyText[s] = true; if x == 38 then statusCol[s] = true end; if s:find("failed to load") or s:find("Unknown node") then print("UI MSG:", s) end end,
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
shared.cap = { stored=5e9, cap=1e10, pct=0.5, inn=5000, out=4000, net=1000, online=true, maint=true, maintKnown=true }
shared.alerts, shared.log, shared.commands, shared.order, shared.nodes = {}, {}, {}, {}, {}
shared.ui = { tab="NODES", scroll=0, logScroll=0, logFilter="ALL", logSrc="ALL", nodeSort="priority", statsRange="15M", dirty=true }
local function node(id, ntype, st) shared.nodes[id] = { id=id, ntype=ntype, cfg={label=id, priority=1, cap_on=0.4, cap_off=0.8, group="baseload"}, lastSeen=0, state=st }; table.insert(shared.order, id) end
node("skala_1","fission",{scram=false,rxOn=true,mode="AUTO",heat=300,maxHeat=10000,euOut=8192,cool={stored=900000,cap=8e6},water={stored=3e6,cap=8e6},turb={{label="LP1",active=true,blades=90,eu=4096,speed=100}},thr={HEAT_WARN_F=0.02,HEAT_SCRAM_F=0.2,COOL_WARN_L=1e6,COOL_SCRAM_L=2.5e5,WATER_WARN_L=2e6,WATER_SCRAM_L=1e6}})
node("vulc","dehp",{scram=true,smsg="X",rxOn=false,mode="MANUAL",turb={},cool={stored=1,cap=1},water={stored=1,cap=1}})
node("prom","eu_reactor",{rxOn=true,mode="AUTO",heat=5,maxHeat=100})
node("ica","gasturbine",{rxOn=false,mode="AUTO",engines={{label="GT",fuel=100,fuelCap=1000}}})
node("new","lftr",nil)
-- Running node whose turbine needs maintenance: the list must say MAINT
node("vmaint","dehp",{scram=false,rxOn=true,mode="AUTO",turb={{label="T1",active=true,maint=true}},cool={stored=1,cap=1},water={stored=1,cap=1}})
local seq = { {"NODES"}, {"STATUS","skala_1"}, {"STATUS","vulc"}, {"STATUS","prom"}, {"STATUS","ica"}, {"STATUS","new"}, {"CONFIG","skala_1"}, {"STATS"}, {"LOG"} }
for i, s in ipairs(seq) do M.at(i, function() shared.ui.tab = s[1]; if s[2] then shared.ui.selected = s[2] end; shared.ui.dirty = true end) end
for _, r in ipairs({"15M","1H","1D"}) do end
-- Config editing: click label field, type 'q', press Enter
M.at(12, function() shared.ui.tab = "CONFIG"; shared.ui.selected = "skala_1" end)
M.at(13, function() table.insert(M.events, {"touch","screen",25,6,0,"p"}) end)       -- label row (CONTENT_Y+2)
M.at(14, function() table.insert(M.events, {"key_down","kb",string.byte("q"),16,"p"}) end)
M.at(15, function() table.insert(M.events, {"key_down","kb",13,28,"p"}) end)
M.at(17, function() shared.running = false end)
local ok, err = pcall(dofile, DIR .. "/ui/init.lua")
print("ui exit:", ok, err, "draw calls:", drawn)
print("label after typing q:", shared.nodes["skala_1"].cfg.label)
print((blits > 0 and "PASS " or "FAIL ") .. "frames are blitted from the off-screen buffer")
print(((activeBuf == 0 and freed == 1) and "PASS " or "FAIL ") .. "GPU handed back to the screen on exit")
print((shared.nodes["skala_1"].cfg.label == "skala_1q" and "PASS " or "FAIL ") .. "typing q edits the field (no exit prompt)")

print((statusCol["MAINT   "] and "PASS " or "FAIL ") .. "node needing maintenance shows MAINT in the list")
print((statusCol["RUNNING "] and "PASS " or "FAIL ") .. "healthy running node still shows RUNNING")
print((anyText["[MAINT]"] and "PASS " or "FAIL ") .. "supercap needing maintenance shows [MAINT] on the strip")
