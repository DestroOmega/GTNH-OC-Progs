local FILE = arg[1]
local M = dofile("ocmock.lua")
M.install()
local HARD = (arg[2] == "hard")   -- press Ctrl+Alt+C instead of Ctrl+C
local d = { work=false, spoolUntil=0 }
d.getName = function() return "dehp" end
-- A real DEHP takes a moment to go active after work is allowed.
d.isMachineActive = function() return d.work and M.t >= d.spoolUntil end
d.setWorkAllowed = function(v) d.work = v end
d.getSensorInformation = function() return { "Currently uses 32768 EU/t" } end
M.addDevice("0d213ad7-02af-41b2-912a-d83574a7c090", "gt_machine", d)
M.addDevice("t1", "gt_machine", M.gtTurbine("multimachine.largeturbine"))
M.addDevice("hx", "gt_machine", M.gtHX("extremeheatexchanger"))
local tw = M.addDevice("da14ab5c-e07f-4843-a30c-545dd741ae58", "super.tank.tier.03", M.tank("Distilled Water", 9000000, 16000000))
local tc = M.addDevice("3282e448-9ce1-492a-b4b9-8aa9bdb653a0", "super.tank.tier.03", M.tank("Coolant", 3000000, 16000000))
local modem = M.addDevice("modem", "modem", M.modem())
local TW = "da14ab5c-e07f-4843-a30c-545dd741ae58"

-- Drive commands through the real network path: run the comms thread's
-- body by delivering modem_message events it would receive.
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local seq = 100
local function send(cmd) seq = seq + 1
  -- Vulcan's commands arrive via its comms thread; the mock doesn't run
  -- threads, so call the captured thread fn once per delivery below.
  table.insert(M.pendingNet, ('{type="cmd",id="vulcanus_1",cmd=%q,seq=%d,ver=1}'):format(cmd, seq))
end
M.pendingNet = {}
-- Each tick, pump the comms thread manually: emulate one iteration by
-- queueing a modem_message and letting a tiny re-implementation dispatch.
local lastState
local function pump()
  local th = M.threads and M.threads[1]
  if not th or #M.pendingNet == 0 then return end
end

M.at(3,  function() check("boot latched", d.work == false) end)
M.at(5,  function() send("clr") end)
M.at(6,  function() send("start") end)
M.at(9,  function() check("DEHP running", d.work == true) end)
M.at(10, function() M.devices[TW] = nil; table.insert(M.events, {"component_removed", TW, "super.tank.tier.03"}) end)
M.at(12, function() check("tank unplug -> DEHP off", d.work == false) end)
M.at(13, function() M.devices[TW] = { type="super.tank.tier.03", proxy=tw }; table.insert(M.events, {"component_added", TW, "x"}) end)
M.at(15, function() send("clr") end)
M.at(16, function() send("start") end)
M.at(19, function() check("running after replug", d.work == true) end)
M.at(20, function() tw.stored = 0 end)
M.at(23, function() check("water dry after replug -> DEHP off", d.work == false) end)
M.at(24, function() tw.stored = 9000000 end)
M.at(25, function() send("clr") end)
M.at(26, function() send("start") end)
M.at(29, function() check("running again", d.work == true) end)
-- Stop during spool-up, then start again more than 30s later. The stale
-- "not active" timer used to SCRAM that second start on its first tick.
M.at(31, function() send("stop") end)
M.at(33, function() d.spoolUntil = 45; send("start") end)
M.at(36.5, function() check("spooling (allowed, not yet active)", d.work == true); send("stop") end)
M.at(75, function() d.spoolUntil = 78; send("start") end)
M.at(82, function() check("restart after stop-during-spool-up is not false-SCRAMed", d.work == true) end)
local pressedAt = 90.5
M.at(90, function() M.sent = {}
  if HARD then M.hardInterruptAt = pressedAt else M.interruptAt = pressedAt end
end)

-- The comms thread normally pulls modem_message; here we inject commands by
-- hooking event.pull: deliver pending network packets to the comms fn logic.
local realPull = M.event.pull
M.event.pull = function(timeout, filter)
  local r = { realPull(timeout, filter) }
  -- after every pull, run one pass of the comms thread with a queued packet
  if M.threads and M.threads[1] and #M.pendingNet > 0 and not M.inComms then
    local data = table.remove(M.pendingNet, 1)
    M.inComms = true
    local co = coroutine.create(M.threads[1])
    -- Feed the thread exactly one modem_message, then park it. (Parked with
    -- a yield, not an error: the comms thread now treats its own death as a
    -- reason to shut the node down, so killing it would end the test.)
    local fed = false
    local savedPull = M.event.pull
    M.event.pull = function(t, f)
      if f == "modem_message" then
        if fed then coroutine.yield() end
        fed = true
        return "modem_message", "self", "colossus-addr", 1337, 0, data
      end
      return realPull(t, f)
    end
    coroutine.resume(co)
    M.event.pull = savedPull
    M.inComms = false
  end
  return table.unpack(r)
end

local ok, err = pcall(dofile, FILE)
print("exit:", ok, err)
-- "exited promptly" matters: a sim timeout also ends with the DEHP off,
-- which is how a Ctrl+C that did nothing could still look like a pass.
local key = HARD and "Ctrl+Alt+C" or "Ctrl+C"
check(key .. " stops the node within 2s", M.t >= pressedAt and M.t < pressedAt + 2)
check(key .. " turns DEHP off", d.work == false)
local final = M.sent[#M.sent] or ""
check("final state broadcast shows SCRAM", final:find('"scram"%]=true') ~= nil or final:find("scram=true") ~= nil)
for _, r in ipairs(results) do print(r) end
