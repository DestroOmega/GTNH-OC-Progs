-- lce.lua  —  ICARUS NODE  v2.1
-- GT:NH · OpenComputers / OpenOS
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- Large Gas Turbine controller. Managed remotely by Colossus.
-- Reports: fuel, efficiency, maintenance, active state, EU output.
-- Accepts: start / stop / scram / clr / rescan / auto / manual
--
-- SETUP: copy to /home/lce.lua on the node computer.
-- AUTORUN: add  lce  to /home/autorun.lua for headless boot.

local component = require("component")
local computer  = require("computer")

-- Where to send hellos and log lines (2026-12, Claude Opus 5.5). Once Colossus
-- has queried or commanded us (its packets say from="colossus"), we send
-- straight to it instead of broadcasting to every box on the network. If it
-- goes quiet for 45 s (restart, new network card), we broadcast again until
-- it finds us. An older Colossus never says from=, so we just keep
-- broadcasting, which is how it always worked.
local COLOSSUS = { addr = nil, seen = -math.huge }
local function netOut(modem, port, data)
  if COLOSSUS.addr and computer.uptime() - COLOSSUS.seen <= 45 then
    return modem.send(COLOSSUS.addr, port, data)
  end
  return modem.broadcast(port, data)
end
local function netDirect()
  return COLOSSUS.addr ~= nil and computer.uptime() - COLOSSUS.seen <= 45
end
local function noteColossus(remote, pkt)
  if pkt.from == "colossus" and (pkt.type == "query" or pkt.type == "cmd") then
    COLOSSUS.addr, COLOSSUS.seen = remote, computer.uptime()
  end
end
local serial    = require("serialization")

-- ============================================================
--  CONFIG  (edit before deploying)
-- ============================================================
local NODE_ID   = "icarus_1"   -- must match Colossus node entry
local PORT      = 1337
local HELLO_S   = 15           -- hello broadcast interval (s)
local TICK_S    = 1.0          -- sensor poll interval (s)

do
  local D = { NODE_ID=NODE_ID, HELLO_S=HELLO_S, TICK_S=TICK_S }
  -- Per-box settings live in /etc/icarus/node.cfg (key=value) so updates can
  -- replace this file without losing them. Only keys that exist above are
  -- read; numbers and true/false are converted. (2026-12, Claude Opus 5.5)
  do
    local f = io.open("/etc/icarus/" .. "node.cfg", "r")
    if f then
      for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and D[k] ~= nil and not line:match("^%s*#") then
          if type(D[k]) == "number" then v = tonumber(v)
          elseif type(D[k]) == "boolean" then v = (v == "true") end
          if v ~= nil then D[k] = v end
        end
      end
      f:close()
    end
  end
  NODE_ID, HELLO_S, TICK_S = D.NODE_ID, D.HELLO_S, D.TICK_S
end

-- GT machine names to match. Add more if needed.
local ENG_TYPES = {
  ["multimachine.largedieselengine"]    = "gasturbine",
  ["multimachine.largegasturbine"]      = "gasturbine",
  ["multimachine.largenaquadahreactor"] = "gasturbine",
}

-- ============================================================
--  STATE
-- ============================================================
local eng     = nil       -- engine component proxy
local ntype   = "unknown"
local fault   = false
local fmsg    = ""
local engOn   = false
local mode    = "AUTO"

-- Bifrost (auto-updates): only active under `bifrost run icarus`.
local hook do
  local okH, h = pcall(require, "bifrost.hook")
  hook = (okH and type(h) == "table" and h.active) and h or nil
end
local PVER = hook and hook.version() or nil
local PLABEL = hook and hook.label and hook.label() or nil   -- "6.1" for screens
local updateExit = false
-- Restarted by Bifrost after an update (never after a reboot): keep the
-- same mode and SCRAM state instead of latching BOOT SCRAM. The machine
-- was off when the update began.
do
  local resume = hook and hook.takeResume()
  if resume then
    mode  = resume.mode or mode
    fault = resume.scram and true or false
    fmsg  = resume.smsg or (fault and "BOOT FAULT" or "")
  end
end
local fuel    = 0
local fuelCap = 1
local eff     = 0
local maint   = false
local euOut   = 0
local FUEL_WARN = 5000     -- L; warn (not fault) below this while running
local lastFuelWarn, lastFind = 0, -math.huge

local modem = component.isAvailable("modem") and component.modem or nil

-- ============================================================
--  LOGGING
-- Timestamps with uptime (HH:MM:SS) — unambiguous, no in-game date.
-- ============================================================
local lastNetMsg, lastNetMsgT = nil, 0

local function log(msg)
  local t = math.floor(computer.uptime())
  local h = math.floor(t / 3600)
  local m = math.floor((t % 3600) / 60)
  local s = t % 60
  print(("[%02d:%02d:%02d] %s"):format(h, m, s, msg))
  -- Stream to Colossus's LOG tab; dedup repeats to avoid network spam
  if modem then
    local now = computer.uptime()
    if msg ~= lastNetMsg or (now - lastNetMsgT) >= 10 then
      lastNetMsg, lastNetMsgT = msg, now
      pcall(netOut, modem, PORT, serial.serialize({
        type="log", id=NODE_ID, ver=1, msg=msg,
      }))
    end
  end
end

-- ============================================================
--  SERIALIZATION
-- Uses OC's serialization lib (handles nested tables, all types).
-- Colossus deser uses load("return "..s) which accepts this format.
-- ============================================================
local function ser(t)
  return serial.serialize(t)
end

local function deser(s)
  if type(s) ~= "string" then return nil end
  local ok, t = pcall(serial.unserialize, s)
  return (ok and type(t) == "table") and t or nil
end

-- ============================================================
--  ENGINE DISCOVERY
-- ============================================================
local function findEngine()
  log("Scanning for GT machine...")
  for addr, ctype in component.list() do
    if ctype == "gt_machine" then
      local ok, px = pcall(component.proxy, addr)
      if ok and px then
        local name = ""
        pcall(function() name = px.getName() end)
        log("  Found component: " .. name)
        if ENG_TYPES[name] then
          eng   = px
          ntype = ENG_TYPES[name]
          log("  Matched as: " .. ntype)
          return true
        else
          log("  Not in ENG_TYPES table, skipping.")
        end
      end
    end
  end
  log("  No matching engine found.")
  return false
end

-- "§" is two bytes in UTF-8; the old [§$] class matched one byte + the next
-- byte, leaving the color-code char behind (digit codes merged into numbers).
-- GT 2.9.2 sensor lines come as translation keys, not English:
--   "GT5U.infodata.turbine.dmg\\§c60§r"  =  "Turbine Damage: 60 %"
--   "kekztech.infodata.multi.maintenance_status.ok" (the supercap's mod)
-- gtText turns them back into GregTech's own English so every keyword match
-- below keeps working. Keys it doesn't know become "turbine flow: 14,400 s"
-- (the key's words, then the values), so nothing silently vanishes.
-- (2026-12, Claude Opus 5.5)
local GT_EN = {
  ["GT5U.infodata.turbine.dmg"]          = "Turbine Damage: %s %%",
  ["GT5U.infodata.turbine.efficiency"]   = "Current Speed: %s %%",
  ["GT5U.infodata.turbine.output"]       = "%s: %s EU/t",
  ["GT5U.infodata.turbine.fuel"]         = "Fuel Remaining: %s",
  ["GT5U.infodata.turbine.flow"]         = "Optimal Flow: %s/%s (%s)",
  ["GT5U.infodata.turbine.flow.t"]       = "Optimal Flow: %s/t (%s)",
  ["GT5U.infodata.turbine.flow.s"]       = "Optimal Flow: %s/s (%s)",
  ["GT5U.infodata.turbine.energy"]       = "Stored Energy: %s EU / %s EU",
  ["GT5U.infodata.turbine.pollution"]    = "Pollution reduced to: %s %%",
  ["GT5U.infodata.energy"]               = "Stored Energy: %s EU / %s EU",
  ["GT5U.infodata.lhe.steam"]            = "Currently uses (in steam): %s EU/t",
  ["GT5U.infodata.lhe.superheated"]      = "Superheated: %s",
  ["GT5U.infodata.lhe.threshold"]        = "Superheated threshold: %s",
  ["GT5U.infodata.engine.consumption"]   = "Fuel Consumption: %s/t",
  ["GT5U.infodata.engine.efficiency"]    = "Current Efficiency: %s %%",
  ["GT5U.infodata.engine.fuel_remaining"]= "Fuel Remaining: %s",
  ["GT5U.infodata.engine.output"]        = "Current Output: %s EU/t",
  ["GT5U.infodata.engine.value"]         = "Fuel Value: %s EU/%s",
  ["GT5U.multiblock.energy.fmt"]         = "Stored Energy: %s EU / %s EU",
  ["GT5U.multiblock.problems.efficiency.fmt"] = "Problems: %s  Efficiency: %s",
  ["GT5U.multiblock.recipesDone.fmt"]    = "Recipes Finished: %s",
  ["GT5U.multiblock.Progress.fmt.s"]     = "Progress: %ss / %ss",
  -- GoodGenerator extreme heat exchanger (2.9.2). The "threshold" is the
  -- running recipe's superheat threshold (0 when idle), NOT an overflow
  -- amount, per MTEExtremeHeatExchanger.getInfoData. (2026-12, Claude Opus 5.5)
  ["gg.infodata.xhe.steam_output"]       = "Steam Output is equal to %s EU/t",
  ["gg.infodata.xhe.threshold"]          = "Superheat threshold: %s",
  ["GT5U.multiblock.scanner.energy"]     = "Stored Energy: %s EU / %s EU",
  -- Lapotronic supercapacitor (kekztech), as sent by 2.9.2
  ["kekztech.infodata.operational_data"] = "Operational Data:",
  ["kekztech.infodata.multi.maintenance_status.ok"] = "Maintenance Status: Working perfectly",
  ["kekztech.infodata.lapotronic_super_capacitor.eu_stored"]      = "EU Stored: %s EU",
  ["kekztech.infodata.lapotronic_super_capacitor.used_capacity"]  = "Used Capacity: %s",
  ["kekztech.infodata.lapotronic_super_capacitor.total_capacity"] = "Total Capacity: %s EU",
  ["kekztech.infodata.lapotronic_super_capacitor.passive_loss"]   = "Passive Loss: %s EU/t",
  ["kekztech.infodata.lapotronic_super_capacitor.eu_in"]          = "EU IN: %s EU/t",
  ["kekztech.infodata.lapotronic_super_capacitor.eu_out"]         = "EU OUT: %s EU/t",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_in.sec"]  = "Avg EU In: %s (last %s seconds)",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_out.sec"] = "Avg EU Out: %s (last %s seconds)",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_in.min5"] = "Avg EU In: %s (last 5 minutes)",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_out.min5"]= "Avg EU Out: %s (last 5 minutes)",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_in.hour1"]= "Avg EU In: %s (last 1 hour)",
  ["kekztech.infodata.lapotronic_super_capacitor.avg_eu_out.hour1"]="Avg EU Out: %s (last 1 hour)",
  ["kekztech.infodata.lapotronic_super_capacitor.time_to.empty"]  = "Time to Empty: %s",
  ["kekztech.infodata.lapotronic_super_capacitor.time_to.full"]   = "Time to Full: %s",
  ["kekztech.infodata.lapotronic_super_capacitor.wireless_mode.disabled"] = "Wireless mode: disabled",
  ["kekztech.infodata.lapotronic_super_capacitor.wireless_mode.enabled"]  = "Wireless mode: enabled",
  ["kekztech.infodata.lapotronic_super_capacitor.capacitors"]     = "Capacitors (%s): %s",
  ["kekztech.infodata.lapotronic_super_capacitor.wireless_eu"]    = "Wireless EU: %s",
}
-- A key is a dotted name from GregTech ("GT5U.") or any mod's "infodata"
-- set; plain English lines never look like that.
local function gtKey(s)
  local k = s:match("^%s*([%w_]+%.[%w%._]+)")
  if k and (k:find("^GT5U%.") or k:find("%.infodata%.")) then return k end
end
local function gtText(s)
  if type(s) ~= "string" then return "" end
  local key = gtKey(s)
  if not key then return s end
  local rest = s:match("^%s*[%w%._]+\\+(.*)$")
  if not rest then
    if not s:match("^%s*[%w%._]+%s*$") then return s end   -- key then junk: leave it
    rest = ""
  end
  local args = {}
  if rest ~= "" then
    for a in (rest .. "\\"):gmatch("(.-)\\+") do args[#args + 1] = a end
  end
  local tpl = GT_EN[key]
  if not tpl then
    local words = key:gsub("^GT5U%.", ""):gsub("^[%w_]+%.infodata%.", ""):gsub("^infodata%.", ""):gsub("[%._]", " ")
    return #args > 0 and (words .. ": " .. table.concat(args, " ")) or words
  end
  local i = 0
  local out = tpl:gsub("%%%%", "\1"):gsub("%%(%d*)%$?s", function(n)
    i = i + 1
    return args[tonumber(n) or i] or ""
  end)
  return (out:gsub("\1", "%%"))
end

local function stripColor(s) return (gtText(s):gsub("§.", ""):gsub("%$.", "")) end

-- Parse a numeric value from getSensorInformation lines by keyword.
local function parseSensor(info, kw)
  local kl = kw:lower()
  for _, line in ipairs(info) do
    local clean = stripColor(line)
    if clean:lower():find(kl, 1, true) then
      local last
      for tok in clean:gmatch("[%d,.]+") do
        local n = tonumber((tok:gsub(",", "")))
        if n then last = n end
      end
      if last then return last end
    end
  end
end

-- ============================================================
--  ENGINE CONTROL
-- ============================================================
-- Only record the new state if the engine accepted it (a failed stop used
-- to be reported to Colossus as "off").
local function setWork(on)
  if not eng then engOn = false; return false end
  local ok = pcall(eng.setWorkAllowed, on)
  if ok then engOn = on end
  return ok
end

local function doFault(msg)
  if not fault then
    -- Log inside the dedup check — persistent conditions (low computer
    -- power etc.) call this every tick and would spam the console.
    log("FAULT: " .. msg)
    fault = true
    fmsg  = (msg or ""):sub(1, 50)
  end
  setWork(false)
end

-- ============================================================
--  SENSOR POLL  (called once per TICK_S)
-- ============================================================
local function poll()
  if not eng then
    engOn, euOut = false, 0
    if computer.uptime() - lastFind >= 10 then   -- don't rescan every tick
      lastFind = computer.uptime()
      findEngine()
    end
    return
  end

  -- If the engine can't be read it's gone (cut cable, unloaded chunk).
  -- Previously engOn/euOut just froze at their last values, so Colossus
  -- counted a vanished turbine's output as still available.
  if not pcall(function() engOn = eng.isMachineActive() end) then
    doFault("ENGINE LOST — SENSOR READ FAILED")
    eng, engOn, euOut = nil, false, 0
    return
  end
  -- Try multiple API methods — GT:NH LGTs don't always expose all of them.
  -- Guard every result with `or 0`: if a method exists but returns nil,
  -- without the guard euOut becomes nil and `if euOut == 0` skips all fallbacks.
  local newOut = 0
  pcall(function() newOut = eng.getEUOutputAverage() or 0 end)
  if newOut == 0 then pcall(function() newOut = eng.getEUOutput() or 0 end) end
  -- Amps × voltage fallback (some GT machines expose separate readings)
  if newOut == 0 then
    local amps, volts = 0, 0
    pcall(function() amps  = eng.getOutputAmperageEU() or 0 end)
    pcall(function() volts = eng.getOutputVoltageEU()  or 0 end)
    if amps > 0 and volts > 0 then newOut = amps * volts end
  end

  local ok, info = pcall(eng.getSensorInformation)
  if ok and type(info) == "table" then
    fuel    = parseSensor(info, "fuel remaining")
           or parseSensor(info, "fuel") or fuel
    fuelCap = math.max(1,
                parseSensor(info, "fuel capacity") or
                parseSensor(info, "tank capacity") or fuelCap)
    eff     = parseSensor(info, "efficiency") or eff
    -- Sensor fallback — tries broadest possible keywords so it catches
    -- GT:NH sensor lines regardless of exact phrasing.
    if newOut == 0 then
      newOut = parseSensor(info, "average eu output")
            or parseSensor(info, "current eu output")
            or parseSensor(info, "eu output")
            or parseSensor(info, "eu/t")
            or parseSensor(info, "production")
            or 0
    end

    -- Maintenance check: "needs maintenance" or "maintenance required"
    maint = false
    for _, line in ipairs(info) do
      local cl = stripColor(line):lower()
      -- 2.9.2 multiblocks report "Problems: N  Efficiency: ..."
      -- (2026-12, Claude Opus 5.5)
      local np = cl:match("problems:%s*(%d+)")
      if np then maint = tonumber(np) > 0; break end
      if cl:find("maintenance", 1, true) and
         (cl:find("needs", 1, true) or cl:find("required", 1, true)) then
        maint = true; break
      end
    end
  end

  -- Commit final EU output value back to module state
  euOut = newOut

  -- Low fuel: the engine just stops when it runs dry, which isn't
  -- dangerous, so this is a rate-limited warning rather than a fault.
  if engOn and fuel > 0 and fuel <= FUEL_WARN
     and computer.uptime() - lastFuelWarn >= 60 then
    lastFuelWarn = computer.uptime()
    log(("WARN: fuel low (%d L)"):format(math.floor(fuel)))
  end

  -- Safety: computer running low on energy
  if computer.energy() / computer.maxEnergy() < 0.10 then
    doFault("COMPUTER POWER LOW")
  end

  -- Safety: fault keeps engine off regardless
  if fault then setWork(false) end
end

-- ============================================================
--  NETWORK PACKETS
-- ============================================================
local function statePacket()
  return ser({
    type    = "state",
    id      = NODE_ID,
    ntype   = ntype,
    ver     = 1,
    pver    = PVER,
    plabel  = PLABEL,
    -- update/comms status for Colossus's NODES tab (2026-12, Claude Opus 5.5)
    pkg     = "icarus",
    box     = computer.address(),
    direct  = netDirect(),
    pnext   = (hook and hook.target and hook.target()) or nil,
    scram   = fault,
    smsg    = fmsg,
    rxOn    = engOn,
    euOut   = euOut,
    mode    = mode,
    engines = {
      { label   = "GT",
        active  = engOn,
        eu      = euOut,
        fuel    = fuel,
        fuelCap = fuelCap,
        eff     = eff,
        maint   = maint,
      }
    },
  })
end

-- Returns ok, err — reported back to Colossus in the ack packet.
local function handleCmd(cmd)
  log("CMD: " .. tostring(cmd))
  if cmd == "start" then
    if mode == "MANUAL" then
      log("  Ignored: MANUAL mode.");  return false, "MANUAL mode"
    elseif fault then
      log("  Ignored: fault active."); return false, "fault active"
    else setWork(true); return true end
  elseif cmd == "stop" then
    setWork(false); return true
  elseif cmd == "scram" or cmd == "fault" then
    doFault("REMOTE SCRAM"); return true
  elseif cmd == "clr" then
    fault = false; fmsg = ""
    log("Fault cleared."); return true
  elseif cmd == "rescan" then
    eng = nil; ntype = "unknown"
    findEngine(); return true
  elseif cmd == "auto" then
    mode = "AUTO";   log("Mode → AUTO");   return true
  elseif cmd == "manual" then
    mode = "MANUAL"; setWork(false); log("Mode → MANUAL"); return true
  else
    log("  Unknown command: " .. tostring(cmd))
    return false, "unknown command"
  end
end

-- Recently executed (sender, seq, cmd) triples; expire after 60s. A retry
-- whose original ack was lost is re-acked but not executed twice.
local seenCmds = {}
local function isDuplicate(remote, pkt)
  if pkt.seq == nil then return false end
  local now = computer.uptime()
  for k, t in pairs(seenCmds) do
    if now - t > 60 then seenCmds[k] = nil end
  end
  local key = tostring(remote) .. ":" .. tostring(pkt.seq) .. ":" .. tostring(pkt.cmd)
  if seenCmds[key] then return true end
  seenCmds[key] = now
  return false
end

local function handleModem(remote, port, data)
  if port ~= PORT then return end
  local pkt = deser(data)
  if not pkt then
    log("RX: bad packet format")
    return
  end
  if pkt.id ~= NODE_ID then return end  -- not ours, ignore silently
  noteColossus(remote, pkt)
  if pkt.type == "query" then
    -- Routine (every ~2s) — handled silently to keep the log useful
    if modem then pcall(modem.send, remote, PORT, statePacket()) end
  elseif pkt.type == "cmd" and pkt.cmd then
    local ok, err = true, nil
    if not isDuplicate(remote, pkt) then ok, err = handleCmd(pkt.cmd) end
    -- Ack receipt so Colossus can stop retrying this command
    if modem then pcall(modem.send, remote, PORT, ser({
      type="ack", id=NODE_ID, ver=1,
      cmd=pkt.cmd, seq=pkt.seq, ok=ok, err=err,
    })) end
  end
end

-- ============================================================
--  INIT
-- ============================================================
print("========================================")
print("  ICARUS LGT NODE  " .. (PVER and ("v" .. tostring(PVER)) or "dev"))
print("  Node ID : " .. NODE_ID)
print("  Port    : " .. PORT)
print("========================================")

if not modem then
  log("WARNING: No modem found — networking disabled.")
else
  modem.open(PORT)
  log("Modem ready on port " .. PORT)
end

findEngine()

-- ============================================================
--  MAIN LOOP
-- ============================================================
local nextTick  = computer.uptime()
local nextHello = 0

log("Main loop started.")

-- Wrapped: Ctrl+C or a crash stops the engine and reports it.
local okMain, errMain = xpcall(function()
while true do
  local now = computer.uptime()

  -- Hello broadcast (lets Colossus know we exist)
  if now >= nextHello then
    nextHello = now + HELLO_S
    if modem then
      pcall(netOut, modem, PORT, ser({
        type  = "hello",
        id    = NODE_ID,
        ntype = ntype,
        ver   = 1,
      }))
    end
  end

  -- Sensor poll
  if now >= nextTick then
    nextTick = now + TICK_S
    poll()
    -- Bifrost: stop for an update only while the machine is off.
    if hook and hook.poll(not engOn) == "update" then
      if modem then
        pcall(modem.broadcast, PORT, ser({
          type="maint", id=NODE_ID, ver=1, secs=300, to=hook.target() }))
      end
      hook.beginUpdateExit({ mode=mode, scram=fault, smsg=fmsg })
      updateExit = true
      error("bifrost_update", 0)
    end
  end

  -- Block until next event or next scheduled wake
  local wait = math.min(nextTick, nextHello) - computer.uptime()
  local sig  = table.pack(computer.pullSignal(math.max(0.05, wait)))

  if sig[1] == "modem_message" then
    handleModem(sig[3], sig[4], sig[6])
  elseif sig[1] == "interrupted" then
    -- Plain Ctrl+C arrives as a SIGNAL named "interrupted" (only Ctrl+Alt+C
    -- raises an error), so it used to be ignored and the node kept running.
    error("interrupted", 0)
  end
end
end, function(e)
  if tostring(e):match("^interrupted") then return "interrupted" end
  if tostring(e):match("^bifrost_update") then return "bifrost_update" end
  return tostring(e) .. "\n" .. debug.traceback()
end)
if errMain == "interrupted" then okMain = true end  -- Ctrl+C = normal stop
if errMain == "bifrost_update" then okMain = true end  -- planned update restart

-- Shutdown path
if eng then pcall(eng.setWorkAllowed, false) end
engOn = false
local planned = updateExit and okMain   -- Bifrost restart: no fault latch/alert
if not fault and not planned then fault = true; fmsg = okMain and "NODE EXITED" or "NODE CRASHED" end
if modem and not planned then pcall(modem.broadcast, PORT, statePacket()) end
if not okMain then
  io.stderr:write("\nICARUS FATAL ERROR:\n" .. tostring(errMain) .. "\n")
end
print("Engine commanded OFF.")
