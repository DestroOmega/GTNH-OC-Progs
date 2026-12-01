-- Memory soak for Skala / Vulcan / Prometheus / Icarus. Written by Claude (Opus 5.5), directed by DestroOmega.
--   lua5.3 soak_nodes.lua skala|vulcan|prom|ice <file-or-dir> <hours>
local which, FILE, hours = arg[1], arg[2], tonumber(arg[3] or "6")
local M = dofile("ocmock.lua")
M.install(which == "skala" and (FILE .. "/?.lua") or nil)
M.maxT = hours*3600 + 30
local function kb() collectgarbage("collect"); collectgarbage("collect"); return collectgarbage("count") end
local shared, cmd, stop
M.addDevice("modem", "modem", M.modem())
local sigq = {}
local function net(c, id, seq) table.insert(M.events, {"modem_message","self","colossus",1337,0,
  ('{type="cmd",id=%q,cmd=%q,seq=%d,ver=1}'):format(id, c, seq)}) end
if which == "skala" then
  M.addDevice("rx", "reactor_chamber", M.ic2reactor())
  M.addDevice("t1-lp", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
  M.addDevice("t2-hp", "gt_machine", M.gtTurbine("multimachine.largehpturbine"))
  M.addDevice("hx-1",  "gt_machine", M.gtHX("multimachine.heatexchanger"))
  M.addDevice("tank-w", "super.tank.tier.01", M.tank("Distilled Water", 5000000, 8000000))
  M.addDevice("tank-c", "super.tank.tier.01", M.tank("Coolant", 3000000, 8000000))
  shared = require("shared")
  cmd = function(c) table.insert(shared.commands, c) end
  stop = function() shared.running = false end
elseif which == "vulcan" then
  local d = { work=false }
  d.getName = function() return "dehp" end
  d.isMachineActive = function() return d.work end
  d.setWorkAllowed = function(v) d.work = v end
  d.getSensorInformation = function() return { "Currently uses 32768 EU/t" } end
  M.addDevice("0d213ad7-02af-41b2-912a-d83574a7c090", "gt_machine", d)
  M.addDevice("t1", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
  M.addDevice("hx", "gt_machine", M.gtHX("extremeheatexchanger"))
  M.addDevice("da14ab5c-e07f-4843-a30c-545dd741ae58", "super.tank.tier.03", M.tank("Distilled Water", 9000000, 16000000))
  M.addDevice("3282e448-9ce1-492a-b4b9-8aa9bdb653a0", "super.tank.tier.03", M.tank("Coolant", 3000000, 16000000))
  stop = function() M.interruptAt = M.t end
else
  -- prom / ice run on raw pullSignal (EEPROM-style loop)
  M.computer.pullSignal = function(t)
    M.advance(t or 0)
    if M.interruptAt and M.t >= M.interruptAt then M.interruptAt = nil; return "interrupted", M.t end
    if #sigq > 0 then return table.unpack(table.remove(sigq, 1)) end
  end
  net = function(c, id, seq) table.insert(sigq, {"modem_message","self","colossus",1337,0,
    ('{type="cmd",id=%q,cmd=%q,seq=%d,ver=1}'):format(id, c, seq)}) end
  if which == "prom" then M.addDevice("rx", "reactor", M.ic2reactor())
  else local dev = { work=false }
    dev.getName = function() return "multimachine.largegasturbine" end
    dev.isMachineActive = function() return dev.work end
    dev.setWorkAllowed = function(v) dev.work = v end
    dev.getEUOutputAverage = function() return dev.work and 8192 or 0 end
    dev.getSensorInformation = function() return { "Fuel Remaining: 20,000 L", "Efficiency: 100%" } end
    M.addDevice("lgt", "gt_machine", dev) end
  stop = function() M.interruptAt = M.t end
end
local ids = { vulcan="vulcanus_1", prom="prometheus_1", ice="icarus_1" }
local seq = 1000
local function tick(t)
  M.sent = {}                                   -- the mock modem keeps every packet; drop them
  seq = seq + 1
  local c = ({ "clr", "start", nil, nil, nil, "stop" })[(t // 600) % 6 + 1]
  if c and t % 600 == 0 then if cmd then cmd(c) else net(c, ids[which], seq) end end
  if t % 3600 == 0 then print(("t=%dh mem=%.1f KB"):format(t // 3600, kb())) end
  if t >= hours*3600 then stop() else M.at(t + 10, function() tick(t + 10) end) end
end
M.at(10, function() print(("start mem=%.1f KB"):format(kb())); tick(10) end)
if cmd then M.at(3, function() cmd("clr") end); M.at(4, function() cmd("start") end) end
local file = which == "skala" and (FILE .. "/controller.lua") or FILE
local ok, err = pcall(dofile, file)
print("exit:", ok, err)
