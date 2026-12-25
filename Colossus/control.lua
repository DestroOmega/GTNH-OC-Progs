-- ============================================================
-- control.lua  —  COLOSSUS v2.2
-- Auto control, supercap polling, alert management.
-- Runs as a detached thread. Sets shared.ready when online.
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- ============================================================

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local os        = require("os")

local LIB = "/usr/lib/colossus/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. LIB .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")

-- Bifrost (auto-updates). Inactive unless Colossus was started with
-- `bifrost run colossus`.
local hook do
  local okH, h = pcall(require, "bifrost.hook")
  hook = (okH and type(h) == "table" and h.active) and h or nil
end
local UPDATE_PORT = 1338

-- ============================================================
--  CONFIGURATION
-- ============================================================
local CFG = {
  SUPERCAP_ENABLED  = true,
  DEFAULT_CAP_ON    = 0.40,
  DEFAULT_CAP_OFF   = 0.80,
  BACKUP_CAP_EMERGENCY = 0.05,  -- immediate backup start below this
  -- Peaking's backstop (2026-12, Claude Opus 5.5): start peaking at or below
  -- this no matter what the net/baseload/delay checks say, in case a drain
  -- slips past them. Never above a node's own start line (cap_on).
  PEAK_CAP_EMERGENCY = 0.20,
  TICK_S            = 1.0,
  CMD_COOLDOWN      = 10,       -- min seconds between auto commands per node
  EMERGENCY_COOLDOWN = 3,       -- same, for emergency backup starts
  NET_WARN_EU       = -50000,   -- alert if net below this
  CAP_LOW_PCT       = 0.10,     -- alert if supercap below 10%
  -- Debounce timers (real seconds via computer.uptime())
  PEAK_START_DELAY  = 10,  -- seconds of net-neg before starting peaking (was 30; 2026-12, Claude Opus 5.5: react sooner once the cap is already under its start line)
  PEAK_STOP_DELAY   = 30,  -- seconds of net-pos/covered before stopping peaking
  PEAK_SPOOL_S      = 90,  -- spool-up grace: ignore net-neg for backup this long after peaking starts
  BACKUP_START_DELAY= 30,  -- seconds of peaking+net-neg (post-spool) before starting backup
  BACKUP_STOP_DELAY = 30,  -- seconds stable before stopping backup
}

-- ============================================================
--  UTILITIES
-- ============================================================
local function addLog(msg, level)
  local log = shared.log
  if not log then return end
  table.insert(log, 1, {t=computer.uptime(), msg=msg, level=level or "INFO"})
  while #log > (shared.maxLog or 200) do table.remove(log) end
end

-- ============================================================
--  SUPERCAP AUTO-DETECTION
-- ============================================================
local supercaps    = {}  -- list of proxies
local lastCapCount = -1  -- track changes so we don't spam the log

local function findSupercaps()
  supercaps = {}
  for addr, ctype in component.list() do
    if ctype == "gt_machine" then
      local ok, p = pcall(component.proxy, addr)
      if ok and p then
        local name = ""
        pcall(function() name = p.getName() end)
        if name == "multimachine.supercapacitor" then
          table.insert(supercaps, p)
        end
      end
    end
  end
  -- Only log when the count changes (avoids spamming on every 60s rescan)
  if #supercaps ~= lastCapCount then
    lastCapCount = #supercaps
    if #supercaps > 0 then
      addLog(("Found %d supercapacitor(s)"):format(#supercaps), "INFO")
    else
      addLog("No supercapacitors found", "WARN")
    end
  end
end

-- ============================================================
--  COLOR CODE STRIPPING
-- ============================================================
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

local function stripColor(s)
  -- "§" is two bytes in UTF-8; inside a [class] it matched one byte + the
  -- next byte, leaving the color-code char behind (digit codes like §6
  -- then merged into numbers). Match the full "§" literal instead.
  return (gtText(s):gsub("§.", ""):gsub("%$.", ""))
end

-- ============================================================
--  SUPERCAP SENSOR PARSING
-- ============================================================
local function parseSensorNumber(lines, keyword)
  local kl = keyword:lower()
  for _, line in ipairs(lines) do
    local clean = stripColor(line)
    if clean:lower():find(kl, 1, true) then
      -- Take FIRST number on the line — last would catch "last 5 seconds"
      for tok in clean:gmatch("[%d,%.]+") do
        local n = tonumber((tok:gsub(",","")))
        if n then return n end
      end
    end
  end
  return nil
end

local function parseTimeString(lines)
  for _, line in ipairs(lines) do
    local clean = stripColor(line)
    local tofull = clean:match("Time to Full:%s*(.+)")
    if tofull then return "Full: " .. tofull:gsub("%s+$","") end
    local toempty = clean:match("Time to Empty:%s*(.+)")
    if toempty then return "Empty: " .. toempty:gsub("%s+$","") end
  end
  return nil
end

-- -> true (needs maintenance), false (fine), nil (no maintenance info at all)
-- Reads every wording GregTech uses: "Maintenance Status: Working perfectly",
-- "No Maintenance issues" / "Needs Maintenance", and "Problems: N".
-- (2026-12, Claude Opus 5.5: was "Maintenance Status" only, and silently
-- said "fine" when that line was missing.)
local function parseMaintenance(lines)
  local found = nil
  for _, line in ipairs(lines) do
    local clean = stripColor(line):lower()
    local probs = clean:match("problems:%s*(%d+)")
    if probs then
      if tonumber(probs) > 0 then return true end
      found = false
    elseif clean:find("maintenance", 1, true) then
      if clean:find("working perfectly", 1, true) or clean:find("no maintenance", 1, true) then
        found = false
      else
        return true
      end
    end
  end
  return found
end

-- ============================================================
--  SUPERCAP COLLECTION
-- ============================================================
local function collectCap()
  local d = shared.cap

  if not CFG.SUPERCAP_ENABLED or #supercaps == 0 then
    d.online = false
    return
  end

  local totalStored, totalCap = 0, 0
  local totalIn, totalOut = 0, 0
  local passiveLoss = 0
  local timeStr = nil
  local needsMaint = false
  local maintKnown = false
  -- rawCap tracks capacity before the max(cap,1) floor so we can tell
  -- whether sensors actually returned useful data.
  local rawCap = 0

  for _, sc in ipairs(supercaps) do
    local stored, cap, inn, out = 0, 0, 0, 0
    local gotIn, gotOut = false, false   -- did the 5 s averages actually parse?

    -- Primary: parse sensor info for accurate current values
    local ok, info = pcall(sc.getSensorInformation)
    if ok and type(info) == "table" then
      stored = parseSensorNumber(info, "EU Stored:") or stored
      cap    = parseSensorNumber(info, "Total Capacity:") or cap
      -- Use 5-second averages — per-tick values thrash the debounce timers
      -- "Avg EU In:" first match = 5s average (appears before 5min/1h)
      local pi = parseSensorNumber(info, "Avg EU In:")
      local po = parseSensorNumber(info, "Avg EU Out:")
      if pi then inn, gotIn = pi, true end
      if po then out, gotOut = po, true end
      passiveLoss = passiveLoss +
        (parseSensorNumber(info, "Passive Loss:") or 0)
      if not timeStr then timeStr = parseTimeString(info) end
      local m = parseMaintenance(info)
      if m ~= nil then maintKnown = true end
      if m then needsMaint = true end
    end

    -- Fallback to direct API if sensor parse failed
    if stored == 0 then
      pcall(function() stored = sc.getEUStored() end)
    end
    if cap == 0 then
      pcall(function() cap = sc.getEUCapacity() end)
      if cap == 0 then
        pcall(function() cap = sc.getEUMaxStored() end)
      end
    end
    -- Only when the 5 s average couldn't be read at all: a real 0 average
    -- must stay 0, not be swapped for the jumpy near-instant API value.
    if not gotIn then
      pcall(function() inn = sc.getAverageElectricInput() end)
    end
    if not gotOut then
      pcall(function() out = sc.getAverageElectricOutput() end)
    end

    rawCap      = rawCap      + cap
    totalStored = totalStored + stored
    totalCap    = totalCap    + math.max(cap, 1)
    totalIn     = totalIn     + inn
    totalOut    = totalOut    + out
  end

  -- If every supercap returned 0 capacity, sensors have failed or the
  -- machine is offline. Mark offline and do NOT update pct — keeps the
  -- last known value so the UI shows stale-but-safe data rather than 0%.
  if rawCap == 0 then
    -- Log only on the online→offline transition; this runs every tick
    -- and would otherwise flood the entire log ring buffer.
    if d.online then
      addLog("Supercap offline — sensors returned 0 capacity", "WARN")
    end
    d.online = false
    return
  end

  d.online      = true
  d.stored      = totalStored
  d.cap         = math.max(totalCap, 1)
  d.pct         = totalStored / d.cap
  d.inn         = totalIn
  d.out         = totalOut
  d.net         = totalIn - totalOut
  d.passiveLoss = passiveLoss
  d.timeStr     = timeStr
  d.maint       = needsMaint
  d.maintKnown  = maintKnown
end

-- ============================================================
--  ALERT MANAGEMENT
-- ============================================================
local alertCooldown = {}

local function raiseAlert(atype, nodeId, msg)
  local key = atype .. ":" .. (nodeId or "global")
  local now = computer.uptime()
  -- Already showing? Refresh its text. This used to append a fresh copy
  -- every 60s for as long as the condition lasted (5 minutes of low charge
  -- = 5 alerts, each re-triggering the three-beep alarm).
  for _, a in ipairs(shared.alerts) do
    if a.atype == atype and a.node_id == nodeId then
      a.msg = msg
      return
    end
  end
  if alertCooldown[key] and (now - alertCooldown[key]) < 60 then return end
  alertCooldown[key] = now
  shared.alertSeq = (shared.alertSeq or 0) + 1
  table.insert(shared.alerts, {
    id=shared.alertSeq, atype=atype, node_id=nodeId,
    msg=msg, time=now, beepDone=false,
  })
  local logLevel = (atype == "CAP_LOW" or atype == "NET_DRAIN" or atype == "SC_OFFLINE") and "WARN" or "CRIT"
  addLog("[" .. atype .. "] " .. msg, logLevel)
end

local function clearAlerts(atype, nodeId)
  for i = #shared.alerts, 1, -1 do
    local a = shared.alerts[i]
    if a.atype == atype and (not nodeId or a.node_id == nodeId) then
      table.remove(shared.alerts, i)
    end
  end
end

local function checkAlerts()
  local d = shared.cap
  if CFG.SUPERCAP_ENABLED then
    if not d.online then
      -- Sensors offline: pct and net are stale — suppress charge/drain alerts
      -- and raise SC_OFFLINE instead so the operator knows why auto is suspended.
      raiseAlert("SC_OFFLINE", nil, "Supercap offline — auto-control suspended")
      clearAlerts("CAP_LOW")
      clearAlerts("NET_DRAIN")
      return
    end
    clearAlerts("SC_OFFLINE")
    if d.pct <= CFG.CAP_LOW_PCT then
      raiseAlert("CAP_LOW", nil,
        ("Supercap critical: %.1f%%"):format(d.pct * 100))
    else
      clearAlerts("CAP_LOW")
    end
    if d.maint then
      raiseAlert("CAP_MAINT", nil, "Supercap needs maintenance")
    else
      clearAlerts("CAP_MAINT")
    end
  end
  if d.net < CFG.NET_WARN_EU then
    raiseAlert("NET_DRAIN", nil, ("Net drain: %.0f EU/t"):format(d.net))
  else
    clearAlerts("NET_DRAIN")
  end
end

-- ============================================================
--  COMMAND DISPATCH
-- ============================================================
local function sendCmd(id, cmd, key, val, isAuto)
  local c = package.loaded["colossus_comms"]
  if c then return c.sendCmd(id, cmd, key, val, isAuto) end
  return false
end

local function processCommands()
  while #shared.commands > 0 do
    local entry = table.remove(shared.commands, 1)
    if type(entry) == "table" and entry.id and entry.cmd then
      sendCmd(entry.id, entry.cmd, entry.key, entry.val)
      local n = shared.nodes[entry.id]
      local label = (n and n.cfg and n.cfg.label) or entry.id
      local desc = entry.cmd
      if entry.cmd == "setcfg" then
        desc = ("setcfg %s=%s"):format(
          tostring(entry.key), tostring(entry.val))
      end
      addLog("CMD " .. desc .. " → " .. label, "CMD")
    end
  end
end

-- ============================================================
--  AUTO CONTROL
-- ============================================================
local lastAutoCmd = {}  -- id -> { cmd, time }

local function canAutoCmd(id, cooldown)
  local last = lastAutoCmd[id]
  if not last then return true end
  return (computer.uptime() - last.time) >= (cooldown or CFG.CMD_COOLDOWN)
end

local function recordAutoCmd(id, cmd)
  lastAutoCmd[id] = { cmd=cmd, time=computer.uptime() }
  local n = shared.nodes[id]
  local label = (n and n.cfg and n.cfg.label) or id
  addLog("AUTO " .. cmd .. " → " .. label, "AUTO")
end

-- Send an auto-control command. comms refuses it (returns false) while an
-- operator command for that node is still awaiting its ack; in that case
-- nothing is logged and the decision is simply re-made on a later tick.
local function autoCmd(id, cmd)
  if sendCmd(id, cmd, nil, nil, true) then
    recordAutoCmd(id, cmd)
    return true
  end
  return false
end

-- Debounce state — all times in computer.uptime() seconds
local DS = {
  netNegSince     = nil,  -- when net first went negative with baseload running
  netPosSince     = nil,  -- when net first went positive/covered
  peakStartedAt   = nil,  -- when peaking nodes first came online
  peakNetNegSince = nil,  -- when net went negative with peaking running (post-spool)
  peakNetPosSince = nil,  -- when net went positive with peaking running
  backupStartedAt = nil,  -- when backup came online
  bkNetPosSince   = nil,  -- when net went positive with backup running (independent of peaking)
}

-- Sum EU/t output for a given group of online nodes
local function groupOutput(group)
  local total = 0
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    if n and not n.dead and n.state and n.state.rxOn then
      if (n.cfg and n.cfg.group or "baseload") == group then
        total = total + (n.state.euOut or 0)
      end
    end
  end
  return total
end

-- Count running nodes in a group
local function groupRunning(group)
  local count = 0
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    if n and not n.dead and n.state and n.state.rxOn then
      if (n.cfg and n.cfg.group or "baseload") == group then
        count = count + 1
      end
    end
  end
  return count
end

local function runAuto()
  if not shared.autoEnabled then return end
  if not CFG.SUPERCAP_ENABLED then return end
  -- Don't make any auto decisions if the supercap sensors are offline —
  -- pct would be stale or zero, which could cause spurious start/stop commands.
  if not shared.cap.online then return end

  local now    = computer.uptime()
  local pct    = shared.cap.pct
  local net    = shared.cap.net or 0
  local capOut = shared.cap.out or 0  -- total grid consumption

  local blRunning   = groupRunning("baseload")
  local pkRunning   = groupRunning("peaking")
  local bkRunning   = groupRunning("backup")
  local blOutput    = groupOutput("baseload")
  -- Peaking nodes that could start if asked (not SCRAMed, MANUAL, lost or
  -- updating). With none, backup steps in sooner. (2026-12, Claude Opus 5.5)
  local pkAvailable = 0
  for _, pid in ipairs(shared.order) do
    local pn = shared.nodes[pid]
    local ps = pn and pn.state
    if pn and ps and (pn.cfg and pn.cfg.group) == "peaking" and not pn.dead
       and not ps.scram and ps.mode ~= "MANUAL"
       and not (pn.maintUntil and now < pn.maintUntil) then
      pkAvailable = pkAvailable + 1
    end
  end
  local blCanCover  = blOutput >= capOut  -- can baseload alone cover demand?

  -- ── Debounce timer updates ──────────────────────────────
  -- Net negative tracking
  if net < 0 and blRunning > 0 then
    if not DS.netNegSince then DS.netNegSince = now end
  else
    DS.netNegSince = nil
  end

  -- Net positive tracking (for stopping peaking)
  if net >= 0 or blCanCover then
    if not DS.netPosSince then DS.netPosSince = now end
  else
    DS.netPosSince = nil
  end

  -- Peaking net negative tracking (for starting backup).
  -- Only counts after the spool-up grace period — fission reactors take time
  -- to produce power, so net-neg immediately after peaking starts is expected.
  -- If peaking is already running but we have no start timestamp (Colossus
  -- restarted mid-run), seed it now so the spool timer can eventually pass;
  -- otherwise backup's normal start path stays dead forever.
  if pkRunning > 0 and not DS.peakStartedAt then DS.peakStartedAt = now end
  if pkRunning == 0 then DS.peakStartedAt = nil end
  local peakSpooled = DS.peakStartedAt
                   and (now - DS.peakStartedAt) >= CFG.PEAK_SPOOL_S
  if pkRunning > 0 and net < 0 and peakSpooled then
    if not DS.peakNetNegSince then DS.peakNetNegSince = now end
  else
    DS.peakNetNegSince = nil
  end

  -- Peaking net positive tracking (for stopping backup when peaking is still up)
  if pkRunning > 0 and net >= 0 then
    if not DS.peakNetPosSince then DS.peakNetPosSince = now end
  else
    DS.peakNetPosSince = nil
  end

  -- Independent backup net positive tracking — runs even if peaking already stopped.
  -- This ensures backup can shut down on its own if peaking shuts down first.
  if bkRunning > 0 and net >= 0 then
    if not DS.bkNetPosSince then DS.bkNetPosSince = now end
  else
    DS.bkNetPosSince = nil
  end

  -- ── Per-node auto commands ──────────────────────────────
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    if not n or n.dead or not n.state then goto cont end
    local st    = n.state
    local cfg   = n.cfg or {}
    local group = cfg.group or "baseload"
    n.why = nil   -- why an idle peaking node isn't starting (shown on screen)
    if st.scram then goto cont end
    -- Mid-update (Bifrost): the node is restarting itself; leave it be.
    if n.maintUntil and now < n.maintUntil then goto cont end
    -- A node in MANUAL mode belongs to its local operator. Nodes reject
    -- remote starts in MANUAL, so auto-control used to fire a "start" every
    -- 10s and log an AUTO line plus a NACK warning each time.
    if st.mode == "MANUAL" then goto cont end
    -- Emergency backup starts use a short cooldown — at <5% cap we can't
    -- wait 10s. (They used to have NO cooldown: a backup node that couldn't
    -- actually start got a "start" and a log line on every single tick.)
    local isEmergency = (group == "backup") and not st.rxOn
                        and (pct <= CFG.BACKUP_CAP_EMERGENCY)
    if not canAutoCmd(id, isEmergency and CFG.EMERGENCY_COOLDOWN or nil) then
      goto cont
    end

    local cap_on  = cfg.cap_on  or CFG.DEFAULT_CAP_ON
    local cap_off = cfg.cap_off or CFG.DEFAULT_CAP_OFF

    -- Maintenance: never auto-controlled
    if group == "maintenance" then goto cont end

    if group == "baseload" then
      if st.rxOn and pct >= cap_off then
        autoCmd(id, "stop")
      elseif not st.rxOn and pct <= cap_on then
        autoCmd(id, "start")
      end

    elseif group == "peaking" then
      if st.rxOn then
        -- Safe-to-stop check: removing this node's output must not create a deficit.
        -- This naturally prevents oscillation — peaking only stops when it's genuinely
        -- surplus, not just because net happened to be positive for 30s.
        local nodeOut      = st.euOut or 0
        local netWithout   = net - nodeOut
        local sustainedPos = DS.netPosSince
                          and (now - DS.netPosSince) >= CFG.PEAK_STOP_DELAY
        -- Not while the cap is under the backstop line: the backstop would
        -- just start it again next tick. (2026-12, Claude Opus 5.5)
        local aboveBackstop = pct > math.min(CFG.PEAK_CAP_EMERGENCY, cap_on)
        -- Backup goes first: peaking keeps running while any backup is up.
        -- (2026-12, Claude Opus 5.5)
        if sustainedPos and netWithout >= 0 and aboveBackstop and bkRunning == 0 then
          autoCmd(id, "stop")
          DS.netPosSince = nil
        elseif pct >= cap_off then
          autoCmd(id, "stop")
        end
      else
        -- Backstop: cap this low means something is draining that the
        -- normal checks missed. Start now. (2026-12, Claude Opus 5.5)
        local emerg = math.min(CFG.PEAK_CAP_EMERGENCY, cap_on)
        if pct <= emerg then
          autoCmd(id, "start")
          DS.peakStartedAt = now
          addLog(("%s: backstop start, cap %.0f%% <= %.0f%%"):format(
            id, pct * 100, emerg * 100), "WARN")
        -- Start: baseload running + net neg for PEAK_START_DELAY
        elseif pct > cap_on then
          n.why = ("cap %.0f%% > start %.0f%%"):format(pct * 100, cap_on * 100)
        elseif blRunning == 0 then
          n.why = "no baseload running"
        elseif not DS.netNegSince then
          n.why = "net not negative"
        elseif (now - DS.netNegSince) < CFG.PEAK_START_DELAY then
          n.why = ("net neg %.0fs/%ds"):format(now - DS.netNegSince, CFG.PEAK_START_DELAY)
        else
          autoCmd(id, "start")
          DS.peakStartedAt = now
        end
      end

    elseif group == "backup" then
      if st.rxOn then
        -- Stop if net has been positive for BACKUP_STOP_DELAY.
        -- bkNetPosSince runs independently of peaking state, so backup can
        -- shut down even if peaking already stopped before it.
        local bkSustained = DS.bkNetPosSince
                         and (now - DS.bkNetPosSince) >= CFG.BACKUP_STOP_DELAY
        local pkSustained = DS.peakNetPosSince
                         and (now - DS.peakNetPosSince) >= CFG.BACKUP_STOP_DELAY
        -- Only when net stays positive without this node; otherwise it
        -- cycled: start, push net positive, stop 30 s later, drain, start.
        -- (2026-12, Claude Opus 5.5)
        local netWithout = net - (st.euOut or 0)
        if (bkSustained or pkSustained) and netWithout >= 0 then
          autoCmd(id, "stop")
          DS.bkNetPosSince   = nil
          DS.peakNetPosSince = nil
        elseif pct >= cap_off then
          autoCmd(id, "stop")
        end
      -- Emergency start: cap critically low (no delay)
      elseif not st.rxOn and pct <= CFG.BACKUP_CAP_EMERGENCY then
        autoCmd(id, "start")
      -- Normal start: peaking running (post-spool) + net still neg for BACKUP_START_DELAY
      elseif not st.rxOn
          and pkRunning > 0
          and DS.peakNetNegSince
          and (now - DS.peakNetNegSince) >= CFG.BACKUP_START_DELAY then
        autoCmd(id, "start")
      -- No peaking node can run at all: don't wait for the 5% emergency.
      -- Net negative for BACKUP_START_DELAY and cap under the start line.
      -- (2026-12, Claude Opus 5.5)
      elseif not st.rxOn and pkRunning == 0 and pkAvailable == 0
          and DS.netNegSince and (now - DS.netNegSince) >= CFG.BACKUP_START_DELAY
          and pct <= cap_on then
        autoCmd(id, "start")
        addLog(("%s: backup start, no peaking node available"):format(id), "WARN")
      end
    end

    ::cont::
  end
end

-- ============================================================
--  UPDATE COORDINATION (Asgard / Bifrost)
-- ============================================================
-- "Hold": the grid might need a node soon, so no box should go down for an
-- update. Broadcast for Asgard (and signalled locally, since an Asgard on
-- this computer can't hear its own modem).
-- Timers that mean "the grid is under pressure or a start/stop decision is
-- pending". (netPosSince is NOT one: it runs whenever net is positive,
-- which is most of the time.)
local PRESSURE = { "netNegSince", "peakStartedAt", "peakNetNegSince",
                   "peakNetPosSince", "backupStartedAt", "bkNetPosSince" }
local function underPressure()
  for _, k in ipairs(PRESSURE) do if DS[k] then return true end end
  return false
end

local function lastAutoAge(now)
  local newest = -math.huge
  for _, rec in pairs(lastAutoCmd) do
    if rec.time > newest then newest = rec.time end
  end
  return now - newest
end

local function gridHold(now)
  if not shared.autoEnabled or not CFG.SUPERCAP_ENABLED then return false end
  if not shared.cap.online then return false end   -- auto is suspended anyway
  if underPressure() then return true end
  if lastAutoAge(now) < 120 then return true end
  local pct = shared.cap.pct or 0
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    local cfg = n and n.cfg or {}
    if n and not n.dead and cfg.group ~= "maintenance"
       and pct <= (cfg.cap_on or CFG.DEFAULT_CAP_ON) + 0.05 then
      return true
    end
  end
  return false
end

local lastHoldTx, lastHoldVal = -math.huge, nil
local function sendHold(now)
  local hold = gridHold(now)
  if hold == lastHoldVal and now - lastHoldTx < 30 then return end
  lastHoldTx, lastHoldVal = now, hold
  local pkt = { t = "hold", hold = hold }
  local c = package.loaded["colossus_comms"]
  if c and c.broadcast then c.broadcast(UPDATE_PORT, pkt) end
  pcall(function()
    computer.pushSignal("bifrost_req", require("serialization").serialize(pkt))
  end)
end

-- Colossus itself is "idle" (safe to restart for an update) when nothing
-- is queued, unacknowledged, or mid-decision.
local function colossusIdle(now)
  if #shared.commands > 0 then return false end
  local c = package.loaded["colossus_comms"]
  if c and c.pendingCount and c.pendingCount() > 0 then return false end
  if shared.ui and shared.ui.exitPrompt then return false end
  if underPressure() then return false end
  return lastAutoAge(now) >= 60
end

-- ============================================================
--  MAIN CONTROL LOOP
-- ============================================================
-- Cheap fingerprint of the attached GT machines (component.list costs no
-- component calls). The full scan proxies every machine and calls getName()
-- on it, so it now only runs when this changes or no supercap is known.
local function gtSignature()
  local addrs = {}
  for addr in component.list("gt_machine") do addrs[#addrs+1] = addr end
  table.sort(addrs)
  return table.concat(addrs, ",")
end

-- An older cached shared.lua may still hold the per-sample table layout.
if type(shared.stats.raw) ~= "table" or not shared.stats.raw.net then
  shared.stats.raw = { t={}, net={}, inn={}, out={} }
end

findSupercaps()
local lastSig = gtSignature()

-- Re-check for supercaps periodically (handles hot-plug)
local lastScan = computer.uptime()
local lastFullScan = computer.uptime()

shared.ready = true

while shared.running do
  local deadline = computer.uptime() + CFG.TICK_S

  -- Supercap check every 60s. A full scan proxies and queries EVERY GT
  -- machine on the network, so it only runs when the attached set changed.
  -- With no supercap found it used to run every minute regardless; now
  -- that retry is every 10 minutes. (2026-12, Claude Opus 5.5)
  if (computer.uptime() - lastScan) >= 60 then
    local sig = gtSignature()
    if sig ~= lastSig
       or (#supercaps == 0 and computer.uptime() - lastFullScan >= 600) then
      findSupercaps()
      lastSig = sig
      lastFullScan = computer.uptime()
    end
    lastScan = computer.uptime()
  end

  shared.heartbeat = computer.uptime()  -- watchdog liveness signal
  collectCap()
  checkAlerts()
  runAuto()
  processCommands()
  pcall(sendHold, computer.uptime())

  -- Update via Bifrost: stop cleanly WITHOUT the exit prompt's stop/scram
  -- to the nodes (they keep running untouched while Colossus restarts).
  if hook and hook.poll(colossusIdle(computer.uptime())) == "update" then
    addLog("Restarting for update (Bifrost)", "INFO")
    hook.beginUpdateExit(nil)
    shared.updateExit = true
    shared.running = false
  end

  -- Push stats sample. The buffer is four plain number arrays (columns)
  -- rather than one small table per sample: 900 tables cost ~220 KB of the
  -- computer's RAM, the columns ~60 KB. (2026-12, Claude Opus 5.5)
  local raw = shared.stats.raw
  local net, inn, out = shared.cap.net or 0, shared.cap.inn or 0, shared.cap.out or 0
  local n = #raw.net + 1
  raw.t[n], raw.net[n], raw.inn[n], raw.out[n] = computer.uptime(), net, inn, out
  if n > shared.stats.maxRaw then
    table.remove(raw.t, 1);   table.remove(raw.net, 1)
    table.remove(raw.inn, 1); table.remove(raw.out, 1)
  end

  -- Update peak values from the new sample only (O(1) vs scanning all 900)
  local st = shared.stats
  if inn > (st.peakIn  or 0) then st.peakIn  = inn end
  if out > (st.peakOut or 0) then st.peakOut = out end
  local absNet = math.abs(net)
  if absNet > (st.peakNet or 0) then st.peakNet = absNet end

  -- os.sleep, not event.pull: a bare event.pull(rem) returns on the first
  -- signal of ANY kind (every node reply, every touch), so this loop ran
  -- ~3x per second. The "900 samples = 15 minutes" buffer then only covered
  -- about 5 minutes, and the supercap was polled 3x as often as intended.
  local rem = deadline - computer.uptime()
  if rem > 0 then os.sleep(rem) end
end
