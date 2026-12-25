-- reactor.lua  —  PROMETHEUS NODE  v1.1
-- GT:NH · OpenComputers / OpenOS
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- Standard (non-fluid) EU reactor monitor. Managed remotely by Colossus.
-- Reports: heat, EU output, active state.
-- Accepts: start / stop / scram / clr / auto / manual
--
-- SETUP: copy to /home/reactor.lua on the node computer.
-- AUTORUN: add  reactor  to /home/autorun.lua for headless boot.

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
local fs        = require("filesystem")

-- ============================================================
--  CONFIG  (edit before deploying)
-- ============================================================
local NODE_ID      = "prometheus_1"  -- must match Colossus node entry
local PORT         = 1337
local HELLO_S      = 15              -- hello broadcast interval (s)
local TICK_S       = 1.0             -- poll interval (s)
local HEAT_SCRAM_F = 0.10            -- scram at 10% of max heat
local HEAT_WARN_F  = 0.05            -- warn at 5% of max heat
local REACTOR_ADDR = ""              -- set to UUID to pin; leave "" to auto-detect

do
  local D = { NODE_ID=NODE_ID, HELLO_S=HELLO_S, TICK_S=TICK_S, HEAT_SCRAM_F=HEAT_SCRAM_F, HEAT_WARN_F=HEAT_WARN_F, REACTOR_ADDR=REACTOR_ADDR }
  -- Per-box settings live in /etc/prometheus/node.cfg (key=value) so updates can
  -- replace this file without losing them. Only keys that exist above are
  -- read; numbers and true/false are converted. (2026-12, Claude Opus 5.5)
  do
    local f = io.open("/etc/prometheus/" .. "node.cfg", "r")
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
  NODE_ID, HELLO_S, TICK_S, HEAT_SCRAM_F, HEAT_WARN_F, REACTOR_ADDR = D.NODE_ID, D.HELLO_S, D.TICK_S, D.HEAT_SCRAM_F, D.HEAT_WARN_F, D.REACTOR_ADDR
end

-- ============================================================
--  STATE
-- ============================================================
local reactor = nil
local reactorAddr = nil
local scram   = true
local smsg    = "BOOT SCRAM"
local rxOn    = false
local mode    = "MANUAL"

-- Bifrost (auto-updates): only active under `bifrost run prometheus`.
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
    scram = resume.scram and true or false
    smsg  = resume.smsg or (scram and "BOOT SCRAM" or "")
  end
end
local heat    = 0
local maxHeat = 1
local euOut   = 0

local modem = component.isAvailable("modem") and component.modem or nil

-- ============================================================
--  LOGGING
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
-- ============================================================
local function ser(t)  return serial.serialize(t)   end
local function deser(s)
  if type(s) ~= "string" then return nil end
  local ok, t = pcall(serial.unserialize, s)
  return (ok and type(t) == "table") and t or nil
end

-- ============================================================
--  SENSOR PARSING HELPER
-- ============================================================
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

-- Returns the last number on the first line that contains kw (case-insensitive).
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
--  REMOTE CONFIG (Colossus 'setcfg')
-- Heat thresholds are tunable remotely; persisted to disk.
-- ============================================================
local CFG_DIR       = "/etc/prometheus/"
-- Capped at 0.40: IC2 reactors start burning nearby blocks at 40% hull heat.
local HEAT_F_MAX    = 0.40
local OVERRIDE_FILE = CFG_DIR .. "overrides.cfg"

local function saveOverrides()
  if not fs.exists(CFG_DIR) then pcall(fs.makeDirectory, CFG_DIR) end
  local f = io.open(OVERRIDE_FILE, "w")
  if not f then return end
  f:write("HEAT_SCRAM_F=" .. tostring(HEAT_SCRAM_F) .. "\n")
  f:write("HEAT_WARN_F="  .. tostring(HEAT_WARN_F)  .. "\n")
  f:close()
end

local function loadOverrides()
  local f = io.open(OVERRIDE_FILE, "r")
  if not f then return end
  for line in f:lines() do
    local k, v = line:match("^(%w+)=([%d%.eE+-]+)$")
    local n = tonumber(v)
    if n and n > 0 and n <= HEAT_F_MAX then
      if     k == "HEAT_SCRAM_F" then HEAT_SCRAM_F = n
      elseif k == "HEAT_WARN_F"  then HEAT_WARN_F  = n end
    end
  end
  f:close()
  log("Threshold overrides loaded from disk")
end

local function applySetcfg(key, val)
  local n = tonumber(val)
  if not n or n <= 0 or n > HEAT_F_MAX then return false, "bad value" end
  if     key == "HEAT_SCRAM_F" then HEAT_SCRAM_F = n
  elseif key == "HEAT_WARN_F"  then HEAT_WARN_F  = n
  else return false, "unknown key" end
  saveOverrides()
  log(("CFG %s = %s (remote)"):format(key, tostring(n)))
  return true
end

-- ============================================================
--  REACTOR DISCOVERY
-- ============================================================
local function findReactor()
  -- Try pinned address first
  if REACTOR_ADDR ~= "" then
    local ok, p = pcall(component.proxy, REACTOR_ADDR)
    if ok and p then
      reactor = p
      reactorAddr = REACTOR_ADDR
      log("Reactor found at pinned address.")
      return true
    end
    log("WARNING: Pinned address not found, falling back to auto-detect.")
  end
  log("Scanning for reactor...")
  for addr, ctype in component.list() do
    if ctype == "reactor" or ctype == "gt_machine" then
      local ok, p = pcall(component.proxy, addr)
      if ok and p then
        -- Verify it has reactor-like methods
        if p.getHeat and p.getMaxHeat then
          reactor = p
          reactorAddr = addr
          log("  Found reactor: " .. addr:sub(1, 8))
          return true
        end
      end
    end
  end
  log("  No reactor found.")
  return false
end

-- ============================================================
--  REACTOR CONTROL
-- ============================================================
-- Only record the new state if the reactor actually accepted it. The old
-- version set rxOn unconditionally, so a failed shutdown was reported to
-- Colossus as "off", and a start with no reactor attached as "on".
local function rxSet(on)
  if not reactor then rxOn = false; return false end
  local ok = pcall(reactor.setActive, on)
  if ok then rxOn = on end
  return ok
end

local function doScram(reason)
  if not scram then
    -- Log inside the dedup check — persistent conditions (low computer
    -- power etc.) call this every tick and would spam the console.
    log("SCRAM: " .. reason)
    scram = true
    smsg  = reason:sub(1, 50)
  end
  if reactor and not rxSet(false) then
    smsg = "SHUTDOWN FAILED: " .. smsg:sub(1, 33)
  end
end

-- ============================================================
--  POLL  (every TICK_S)
-- ============================================================
local lastHeatWarn = 0
local lastFind     = -math.huge

local function poll()
  if not reactor then
    -- Nothing to control, so nothing can be "on". Rescan every 10s rather
    -- than every tick (each scan logs and broadcasts two lines).
    rxOn = false
    if computer.uptime() - lastFind >= 10 then
      lastFind = computer.uptime()
      findReactor()
    end
    return
  end

  -- If heat can't be read, the reactor is gone (unloaded chunk, cut cable).
  -- Before, the last heat value and rxOn=true just stayed in place, so
  -- Colossus kept seeing a healthy running reactor.
  if not pcall(function() heat = reactor.getHeat() or heat end) then
    doScram("REACTOR LOST — SENSOR READ FAILED")
    reactor, rxOn = nil, false
    return
  end
  pcall(function() maxHeat = reactor.getMaxHeat() or maxHeat end)
  -- Try multiple API methods; EU reactors vary in which they expose.
  -- Guard with `or 0`: if a method exists but returns nil, euOut would
  -- become nil and `if euOut == 0` would skip all fallbacks.
  pcall(function() euOut   = reactor.getReactorEUOutput() or 0 end)
  if euOut == 0 then pcall(function() euOut = reactor.getEUOutputAverage() or 0 end) end
  if euOut == 0 then pcall(function() euOut = reactor.getEUOutput()        or 0 end) end
  -- Sensor fallback
  if euOut == 0 then
    local ok, info = pcall(reactor.getSensorInformation)
    if ok and type(info) == "table" then
      euOut = parseSensor(info, "eu output")
           or parseSensor(info, "eu/t")
           or euOut
    end
  end
  pcall(function() rxOn    = reactor.producesEnergy()     end)

  if (maxHeat or 0) <= 0 then maxHeat = 1 end

  local hf = heat / maxHeat

  -- Heat scram
  if rxOn and hf >= HEAT_SCRAM_F then
    doScram(("HEAT %.0f/%.0f (%.1f%%)"):format(heat, maxHeat, hf * 100))
    return
  end

  -- Warn (logged but no scram; rate-limited — poll runs every tick)
  if rxOn and hf >= HEAT_WARN_F then
    if (computer.uptime() - lastHeatWarn) >= 30 then
      lastHeatWarn = computer.uptime()
      log(("WARN: heat %.1f%%"):format(hf * 100))
    end
  end

  -- Computer power. Raised from 10% to 80% to match Skala: at 10% the
  -- computer can brown out before the SCRAM lands, and a dead controller
  -- can't stop a reactor.
  if computer.energy() / computer.maxEnergy() < 0.80 then
    doScram("COMPUTER POWER LOW")
  end

  -- Keep reactor off while scrammed
  if scram then rxSet(false) end
end

-- ============================================================
--  NETWORK PACKETS
-- ============================================================
local function statePacket()
  local hf = heat / math.max(maxHeat, 1)
  return ser({
    type    = "state",
    id      = NODE_ID,
    ntype   = "eu_reactor",
    ver     = 1,
    pver    = PVER,
    plabel  = PLABEL,
    -- update/comms status for Colossus's NODES tab (2026-12, Claude Opus 5.5)
    pkg     = "prometheus",
    box     = computer.address(),
    direct  = netDirect(),
    pnext   = (hook and hook.target and hook.target()) or nil,
    scram   = scram,
    smsg    = smsg,
    rxOn    = rxOn,
    mode    = mode,
    euOut   = euOut,
    huOut   = 0,
    heat    = heat,
    maxHeat = maxHeat,
    hxOn    = false,
    cool    = { stored = 0, cap = 1 },
    water   = { stored = 0, cap = 1 },
    turb    = {},
    -- Remotely-tunable thresholds (edited via Colossus CONFIG tab)
    thr     = { HEAT_SCRAM_F = HEAT_SCRAM_F, HEAT_WARN_F = HEAT_WARN_F },
  })
end

-- Returns ok, err — reported back to Colossus in the ack packet.
local function handleCmd(cmd, pkt)
  log("CMD: " .. tostring(cmd))
  if cmd == "start" then
    if mode == "MANUAL" then
      log("  Ignored: MANUAL mode.");  return false, "MANUAL mode"
    elseif scram then
      log("  Ignored: SCRAM active."); return false, "SCRAM active"
    else rxSet(true); return true end
  elseif cmd == "stop" then
    rxSet(false); return true
  elseif cmd == "scram" or cmd == "fault" then
    doScram("REMOTE SCRAM"); return true
  elseif cmd == "clr" then
    scram = false; smsg = ""
    log("SCRAM cleared."); return true
  elseif cmd == "setcfg" then
    return applySetcfg(pkt and pkt.key, pkt and pkt.val)
  elseif cmd == "auto" then
    mode = "AUTO";   log("Mode → AUTO");   return true
  elseif cmd == "manual" then
    mode = "MANUAL"; rxSet(false); log("Mode → MANUAL"); return true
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
  if not pkt then log("RX: bad packet"); return end
  if pkt.id ~= NODE_ID then return end
  noteColossus(remote, pkt)
  if pkt.type == "query" then
    -- Routine (every ~2s) — handled silently to keep the log useful
    if modem then pcall(modem.send, remote, PORT, statePacket()) end
  elseif pkt.type == "cmd" and pkt.cmd then
    local ok, err = true, nil
    if not isDuplicate(remote, pkt) then ok, err = handleCmd(pkt.cmd, pkt) end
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
print("  PROMETHEUS REACTOR NODE  " .. (PVER and ("v" .. tostring(PVER)) or "dev"))
print("  Node ID : " .. NODE_ID)
print("  Port    : " .. PORT)
print("========================================")

if not modem then
  log("WARNING: No modem found — networking disabled.")
else
  modem.open(PORT)
  log("Modem ready on port " .. PORT)
end

findReactor()
loadOverrides()   -- apply any remotely-set thresholds saved on disk
log("Starting in MANUAL/SCRAM — send 'clr' then 'auto' to enable.")

-- ============================================================
--  MAIN LOOP
-- ============================================================
local nextTick  = computer.uptime()
local nextHello = 0

-- Wrapped: Ctrl+C or a crash now turns the reactor off and reports it,
-- instead of leaving it running unmonitored.
local okMain, errMain = xpcall(function()
while true do
  local now = computer.uptime()

  if now >= nextHello then
    nextHello = now + HELLO_S
    if modem then
      pcall(netOut, modem, PORT, ser({
        type  = "hello",
        id    = NODE_ID,
        ntype = "eu_reactor",
        ver   = 1,
      }))
    end
  end

  if now >= nextTick then
    nextTick = now + TICK_S
    poll()
    -- Bifrost: stop for an update only while the machine is off.
    if hook and hook.poll(not rxOn) == "update" then
      if modem then
        pcall(modem.broadcast, PORT, ser({
          type="maint", id=NODE_ID, ver=1, secs=300, to=hook.target() }))
      end
      hook.beginUpdateExit({ mode=mode, scram=scram, smsg=smsg })
      updateExit = true
      error("bifrost_update", 0)
    end
  end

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
if reactor then pcall(reactor.setActive, false) end
rxOn = false
local planned = updateExit and okMain   -- Bifrost restart: no SCRAM latch/alert
if not scram and not planned then scram = true; smsg = okMain and "NODE EXITED" or "NODE CRASHED" end
if modem and not planned then pcall(modem.broadcast, PORT, statePacket()) end
if not okMain then
  io.stderr:write("\nPROMETHEUS FATAL ERROR:\n" .. tostring(errMain) .. "\n")
end
print("Reactor commanded OFF.")
