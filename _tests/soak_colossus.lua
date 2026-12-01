-- Memory soak for Colossus modules. Written by Claude (Opus 5.5), directed by DestroOmega.
--   lua5.3 soak_colossus.lua ../Colossus control|comms|ui <hours>
local DIR, mode, hours = arg[1], arg[2], tonumber(arg[3] or "6")
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
M.maxT = hours * 3600 + 10
local shared = require("shared")
shared.running, shared.ready, shared.autoEnabled, shared.heartbeat = true, true, true, 0
local function kb() collectgarbage("collect"); collectgarbage("collect"); return collectgarbage("count") end
local function report() for h = 1, hours do M.at(h*3600, function()
  print(("t=%2dh  mem=%7.1f KB  log=%d raw=%d alerts=%d nodes=%d"):format(h, kb(), #shared.log,
    #(shared.stats.raw.net or shared.stats.raw), #shared.alerts, #shared.order)) end) end
  M.at(hours*3600 + 1, function() shared.running = false end) end

local NODES = { "skala_1", "skala_2", "vulcan_1", "icarus_1" }
local GROUP = { skala_1="baseload", skala_2="peaking", vulcan_1="peaking", icarus_1="backup" }
local function mkstate(id, on)
  return { type="state", id=id, ver=1, ntype="fission", rxOn=on, scram=false, mode="AUTO",
    heat=300, maxHeat=10000, euOut=on and 8192 or 0, cool={stored=9e5,cap=8e6}, water={stored=3e6,cap=8e6},
    turb={{label="LP1",active=on,blades=90,eu=4096,speed=100},{label="LP2",active=on,blades=88,eu=4096,speed=100}},
    thr={HEAT_WARN_F=0.02,HEAT_SCRAM_F=0.2} }
end

if mode == "control" then
  local stored = 5e8
  M.addDevice("sc1", "gt_machine", { getName=function() return "multimachine.supercapacitor" end,
    getSensorInformation=function()
      stored = 5e8 + 4.5e8 * math.sin(M.t / 1800)   -- 1h-ish charge cycle
      return { ("EU Stored: %d EU"):format(math.floor(stored)), "Total Capacity: 1,000,000,000 EU",
        ("Avg EU In: %d (last 5 seconds)"):format(math.floor(100000 + 50000*math.cos(M.t/1800))),
        "Avg EU Out: 100000 (last 5 seconds)", "Passive Loss: 10 EU/t",
        "Time to Empty: 3 hours", "Maintenance Status: Working perfectly" } end })
  for i, id in ipairs(NODES) do
    shared.nodes[id] = { id=id, ntype="fission", modemAddr="a"..i, lastSeen=0, dead=false,
      cfg={priority=i, cap_on=0.4, cap_off=0.8, group=GROUP[id], label=id}, state=mkstate(id, i==1) }
    shared.order[i] = id
  end
  package.loaded["colossus_comms"] = { sendCmd=function(id, cmd)
    local n = shared.nodes[id]
    if cmd == "start" then n.state = mkstate(id, true) elseif cmd == "stop" then n.state = mkstate(id, false) end
    return true end }
  -- the UI would queue an operator command now and then
  for t = 600, hours*3600, 600 do M.at(t, function() table.insert(shared.commands, {id="skala_2", cmd="setcfg", key="x", val=t}) end) end
  report()
  print("start mem", kb())
  local ok, err = pcall(dofile, DIR .. "/control.lua"); print("exit:", ok, err)

elseif mode == "comms" then
  M.addDevice("modem", "modem", M.modem())
  local ser = package.loaded.serialization.serialize
  local cmdlog = 0
  -- every node: state every 2s, hello every 15s, a log line every 10s; acks every command
  local function tick(t)
    for i, id in ipairs(NODES) do
      table.insert(M.events, {"modem_message","self","a"..i,1337,0,ser(mkstate(id, (t//600)%2==0))})
      if t % 16 == 0 then table.insert(M.events, {"modem_message","self","a"..i,1337,0,ser({type="hello",id=id,ntype="fission",ver=1})}) end
      if t % 10 == 0 then table.insert(M.events, {"modem_message","self","a"..i,1337,0,ser({type="log",id=id,ver=1,msg="turbine LP1 spool "..t})}) end
    end
    -- ack whatever was sent
    for _, s in ipairs(M.sent) do local seq = s:match('%["seq"%]=(%d+)'); local id = s:match('%["id"%]="([^"]+)"')
      if seq then table.insert(M.events, {"modem_message","self","x",1337,0,ser({type="ack",id=id,seq=tonumber(seq),ok=true,ver=1})}) end end
    M.sent = {}
    if t % 60 == 0 then local c = package.loaded["colossus_comms"]; if c then c.sendCmd("skala_2", (t//60)%2==0 and "start" or "stop", nil, nil, true) end end
    if t + 2 <= hours*3600 then M.at(t + 2, function() tick(t + 2) end) end
  end
  M.at(2, function() tick(2) end)
  report()
  print("start mem", kb())
  local ok, err = pcall(dofile, DIR .. "/comms.lua"); print("exit:", ok, err)
end
