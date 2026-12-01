local which, FILE = arg[1], arg[2]
local M = dofile("ocmock.lua")
M.install()
local sigq = {}
M.computer.pullSignal = function(t)
  M.advance(t or 0)
  -- Plain Ctrl+C = an "interrupted" signal (OpenOS pushes an event; it does
  -- not raise). The old mock raised an error here, which hid the fact that
  -- the nodes ignored Ctrl+C.
  if M.interruptAt and M.t >= M.interruptAt then M.interruptAt = nil; return "interrupted", M.t end
  if #sigq > 0 then return table.unpack(table.remove(sigq, 1)) end
end
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local id = which == "prom" and "prometheus_1" or "icarus_1"
local function send(cmd, seq) table.insert(sigq, {"modem_message","self","colossus",1337,0,
  ('{type="cmd",id=%q,cmd=%q,seq=%d,ver=1}'):format(id, cmd, seq)}) end
local function query() table.insert(sigq, {"modem_message","self","colossus",1337,0,('{type="query",id=%q,ver=1}'):format(id)}) end
local function lastState() for i = #M.sent, 1, -1 do if M.sent[i]:find('"state"') then return load("return "..M.sent[i])() end end end
M.addDevice("modem", "modem", M.modem())
local dev
if which == "prom" then
  dev = M.addDevice("rx", "reactor", M.ic2reactor())
else
  dev = { work=false }
  dev.getName = function() return "multimachine.largegasturbine" end
  dev.isMachineActive = function() return dev.work end
  dev.setWorkAllowed = function(v) dev.work = v end
  dev.getEUOutputAverage = function() return dev.work and 8192 or 0 end
  dev.getSensorInformation = function() return { "Fuel Remaining: 20,000 L", "Efficiency: 100%" } end
  dev = M.addDevice("gt", "gt_machine", dev)
end
local function on() if which == "prom" then return dev.active else return dev.work end end
M.at(2, function() send("clr", 1); send("auto", 2); send("start", 3) end)
M.at(5, function() check("started via network", on()) end)
-- duplicate retry of an old "clr" after a new SCRAM must NOT clear it
M.at(6, function() send("scram", 4) end)
M.at(8, function() send("clr", 1) end)   -- retry of seq 1 (ack lost)
M.at(10, function() query() end)
M.at(11, function() local s = lastState(); check("duplicate clr ignored (still SCRAM)", s and s.scram == true) end)
M.at(12, function() send("clr", 5); send("start", 6) end)
M.at(15, function() check("running again", on()) end)
-- device vanishes
M.at(16, function() M.devices[dev.address] = nil end)
M.at(19, function() query() end)
M.at(20, function() local s = lastState(); check("device loss reported as SCRAM + not running", s and s.scram == true and s.rxOn == false) end)
M.at(21, function() M.devices[dev.address] = { type = which=="prom" and "reactor" or "gt_machine", proxy = dev } end)
M.at(33, function() send("clr", 7); send("start", 8) end)
M.at(36, function() check("re-found device and running", on()) end)
M.at(40, function() M.sent = {}; M.interruptAt = 40.5 end)
M.files["/etc/prometheus/overrides.cfg"] = "HEAT_SCRAM_F=0.9\nHEAT_WARN_F=0.03\n"
local ok, err = pcall(dofile, FILE)
print("exit:", ok, err)
check("Ctrl+C stops the node within 2s", M.t >= 40.5 and M.t < 42.5)
check("Ctrl+C turns it off", not on())
local s = lastState(); check("final broadcast shows SCRAM", s and s.scram == true)
for _, r in ipairs(results) do print(r) end
