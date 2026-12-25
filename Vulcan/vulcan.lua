-- vulcan.lua  —  VULCANUS NODE  v1.2
-- GT:NH · OpenComputers / OpenOS
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- Deep Earth Heat Pump controller. Scalable turbine fleet (LP + HP, auto-detected).
-- Reports to Colossus via network. Headless by default. todo:gui
-- Accepts: start / stop / scram / clr / rescan / auto / manual
--
-- SETUP: copy to /usr/bin/vulcan.lua on the node computer (OC server).
-- AUTORUN: add  vulcan  to /home/.shrc for headless boot.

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
local event     = require("event")
local os        = require("os")
local fs        = require("filesystem")
local serial    = require("serialization")

-- ============================================================
--  CONFIG  (edit before deploying)
-- ============================================================
local CFG = {
  -- Pin the DEHP component address to avoid mis-detecting another GT machine.
  -- Leave as "" to auto-detect using DEHP_NAME below.
  REACTOR   = "0d213ad7-02af-41b2-912a-d83574a7c090",
  -- GT machine getName() for the Deep Earth Heat Pump (verified in-game).
  DEHP_NAME = "dehp",

  -- Tank component type — Vulcanus uses Tier 3 super tanks.
  TANK_TYPE  = "super.tank.tier.03",
  -- Pin tank addresses directly (leave "" to fall back to probe-by-fluid-name).
  TANK_WATER = "da14ab5c-e07f-4843-a30c-545dd741ae58",
  TANK_COOL  = "3282e448-9ce1-492a-b4b9-8aa9bdb653a0",

  -- Networking — always enabled; Colossus is the only display.
  NET_ENABLED = true,
  NODE_ID     = "vulcanus_1",
  MODEM_PORT  = 1337,
  HELLO_S     = 15,

  -- Set HEADLESS = false to enable a basic status display on a locally
  -- attached GPU + screen. Has no effect if no GPU/screen is present.
  HEADLESS = true,

  -- Safety thresholds
  -- NOTE: the DEHP produces constant geothermal heat — there is no variable
  -- heat level to monitor. Safety is based entirely on fluid levels.
  -- EHX overheat: RETIRED (2026-12, Claude Opus 5.5). The number this read
  -- ("Overheated Threshold") is the recipe's superheat threshold, not an
  -- overflow, so it never measured overheating. Off by default; kept only
  -- so old node.cfg files with this key still load.
  OVERHEAT_SCRAM_L = 0,  -- L/s; 0 = off
  -- Coolant: top up to ~1.2M L before deployment; thresholds match Skala.
  COOL_WARN_L   = 1000000,
  COOL_SCRAM_L  =  250000,
  -- Water: DEHP holds ~13M L; ~100kL in-transit when running.
  WATER_WARN_L  = 5000000,
  WATER_SCRAM_L = 2000000,

  TICK_S        = 1.0,
  CFG_DIR       = "/etc/vulcan/",
  WARN_COOLDOWN = 30,
}

-- Per-box settings live in /etc/vulcan/node.cfg (key=value) so updates can
-- replace this file without losing them. Only keys that exist above are
-- read; numbers and true/false are converted. (2026-12, Claude Opus 5.5)
do
  local f = io.open(CFG.CFG_DIR .. "node.cfg", "r")
  if f then
    for line in f:lines() do
      local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
      if k and CFG[k] ~= nil and not line:match("^%s*#") then
        if type(CFG[k]) == "number" then v = tonumber(v)
        elseif type(CFG[k]) == "boolean" then v = (v == "true") end
        if v ~= nil then CFG[k] = v end
      end
    end
    f:close()
  end
end

-- ============================================================
--  STATE
-- ============================================================
local running  = true     -- cleared on exit/crash; stops the comms thread
local scram    = true
local smsg     = "BOOT SCRAM"
local rxOn     = false
local mode     = "AUTO"   -- headless node: always managed remotely

-- Bifrost (auto-updates): only active under `bifrost run vulcan`.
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
local log      = {}
local commands = {}
local turbD    = {}

local devices = {
  reactor     = nil,
  reactorAddr = nil,
  heatexes    = {},
  turbines    = {},
  tankWater   = nil,
  tankCool    = nil,
  tankWaterAddr = nil,
  tankCoolAddr  = nil,
}

local rxD  = { active=false, euIn=0 }   -- DEHP: no heat API, just on/off + EU draw
local hxD  = { active=false, maint=false, steamOut=0, overheat=0 }
local cooD = { stored=0, cap=1 }
local watD = { stored=0, cap=1 }
local trendState = {
  cool  = { rate=0, scramIn=nil },
  water = { rate=0, scramIn=nil },
}

-- ============================================================
--  UTILITIES
-- ============================================================
-- Set by startComms — streams log lines to Colossus's LOG tab. Dedups
-- repeats so a stuck condition can't flood the network one line per tick.
local netLogTx = nil
local lastNetMsg, lastNetMsgT = nil, 0

local function addLog(m)
  table.insert(log, 1, os.date("%H:%M:%S ") .. m)
  while #log > 30 do table.remove(log) end
  if netLogTx then
    local now = computer.uptime()
    if m ~= lastNetMsg or (now - lastNetMsgT) >= 10 then
      lastNetMsg, lastNetMsgT = m, now
      pcall(netLogTx, m)
    end
  end
end

local LOG_FILE = CFG.CFG_DIR .. "vulcan.log"
local function fileLog(msg)
  if not fs.exists(CFG.CFG_DIR) then pcall(fs.makeDirectory, CFG.CFG_DIR) end
  local f = io.open(LOG_FILE, "a")
  if f then
    f:write(os.date("%Y-%m-%d %H:%M:%S ") .. msg .. "\n")
    f:close()
  end
end

local function ser(t)  return serial.serialize(t) end
local function deser(s)
  if type(s) ~= "string" then return nil end
  local ok, t = pcall(serial.unserialize, s)
  return (ok and type(t) == "table") and t or nil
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

local function parseSensor(tbl, kw)
  if type(tbl) ~= "table" then return nil end
  local kl = kw:lower()
  for _, line in ipairs(tbl) do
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
  return nil
end

local function fmtL(n)
  n = n or 0
  if     n >= 1e9 then return ("%.0fGL"):format(n/1e9)
  elseif n >= 1e6 then return ("%.0fML"):format(n/1e6)
  elseif n >= 1e3 then return ("%.0fkL"):format(n/1e3)
  else                 return ("%dL"   ):format(n) end
end

local lastWarn = {}
local function warnLog(key, msg)
  local now = computer.uptime()
  if not lastWarn[key] or (now - lastWarn[key]) >= CFG.WARN_COOLDOWN then
    lastWarn[key] = now
    addLog(msg)
    return true
  end
  return false
end

-- ============================================================
--  REMOTE CONFIG (Colossus 'setcfg')
-- Whitelisted thresholds with sane ranges; applied values persist
-- to disk and are re-loaded on boot.
-- ============================================================
local SETTABLE = {
  OVERHEAT_SCRAM_L = { min=0, max=1e9  },
  COOL_WARN_L      = { min=0, max=1e12 },
  COOL_SCRAM_L     = { min=0, max=1e12 },
  WATER_WARN_L     = { min=0, max=1e12 },
  WATER_SCRAM_L    = { min=0, max=1e12 },
}

local OVERRIDE_FILE = CFG.CFG_DIR .. "overrides.cfg"

local function saveOverrides()
  if not fs.exists(CFG.CFG_DIR) then pcall(fs.makeDirectory, CFG.CFG_DIR) end
  local f = io.open(OVERRIDE_FILE, "w")
  if not f then return end
  for k in pairs(SETTABLE) do
    f:write(k .. "=" .. tostring(CFG[k]) .. "\n")
  end
  f:close()
end

local function loadOverrides()
  local f = io.open(OVERRIDE_FILE, "r")
  if not f then return end
  for line in f:lines() do
    local k, v = line:match("^(%w+)=([%d%.eE+-]+)$")
    local n = tonumber(v)
    if k and n and SETTABLE[k]
       and n >= SETTABLE[k].min and n <= SETTABLE[k].max then
      CFG[k] = n
    end
  end
  f:close()
  addLog("Threshold overrides loaded from disk")
end

local function applySetcfg(key, val)
  local rule = SETTABLE[key]
  local n = tonumber(val)
  if not rule or not n or n < rule.min or n > rule.max then
    addLog("REJECT setcfg " .. tostring(key) .. "=" .. tostring(val))
    return false
  end
  CFG[key] = n
  saveOverrides()
  addLog(("CFG %s = %s (remote)"):format(key, tostring(n)))
  fileLog(("CFG %s = %s (remote)"):format(key, tostring(n)))
  return true
end

-- ============================================================
--  TREND DETECTION
-- ============================================================
local TREND_SAMPLES = 12   -- rolling window size (~12s at 1s tick)
local TREND_WARN_S  = 120  -- warn if SCRAM threshold reachable within 2 min

local trendBufs = { cool={}, water={} }

local function trendPush(buf, val)
  table.insert(buf, { t=computer.uptime(), v=val })
  while #buf > TREND_SAMPLES do table.remove(buf, 1) end
end

local function trendRate(buf)
  if #buf < 3 then return 0 end
  local first, last = buf[1], buf[#buf]
  local dt = last.t - first.t
  if dt < 1 then return 0 end
  return (last.v - first.v) / dt
end

local function timeToThreshold(val, rate, threshold, dirHi)
  if dirHi then
    if rate <= 0 then return nil end
    if val >= threshold then return 0 end
    return (threshold - val) / rate
  else
    if rate >= 0 then return nil end
    if val <= threshold then return 0 end
    return (val - threshold) / (-rate)
  end
end

-- Commanded on OR actually running (catches an externally-enabled DEHP).
local function rxRunning() return rxOn or rxD.active or false end

local function checkTrends()
  if not rxRunning() then
    trendState = {
      cool  = { rate=0, scramIn=nil },
      water = { rate=0, scramIn=nil },
    }
    return
  end

  -- DEHP has no variable heat to trend — only fluid levels matter.
  local cRate = trendRate(trendBufs.cool)
  local ct    = timeToThreshold(cooD.stored, cRate, CFG.COOL_SCRAM_L, false)
  trendState.cool = { rate=cRate, scramIn=ct }
  if ct and ct < TREND_WARN_S then
    if warnLog("cool_trend",
      ("TREND coolant→SCRAM in ~%.0fs (%s/s)"):format(ct, fmtL(math.abs(cRate)))) then
      fileLog(("TREND coolant→SCRAM in ~%.0fs"):format(ct))
    end
  end

  local wRate = trendRate(trendBufs.water)
  local wt    = timeToThreshold(watD.stored, wRate, CFG.WATER_SCRAM_L, false)
  trendState.water = { rate=wRate, scramIn=wt }
  if wt and wt < TREND_WARN_S then
    if warnLog("water_trend",
      ("TREND water→SCRAM in ~%.0fs (%s/s)"):format(wt, fmtL(math.abs(wRate)))) then
      fileLog(("TREND water→SCRAM in ~%.0fs"):format(wt))
    end
  end
end

-- ============================================================
--  PUMP CONTROL
-- ============================================================
local function rxSet(on)
  local r = devices.reactor
  if r then
    -- DEHP uses setWorkAllowed, not setActive.
    local ok, err = pcall(r.setWorkAllowed, on)
    if ok then
      rxOn = on
    else
      -- rate-limited: while SCRAMed this runs every tick, and an
      -- unreachable DEHP used to flush the whole 30-line log in 30s.
      warnLog("setWork", "ERR setWorkAllowed: " .. tostring(err):sub(1,22))
      if not on and not scram then
        scram = true
        smsg  = "PUMP SHUTDOWN FAILED"
        addLog("SCRAM: " .. smsg)
        fileLog("SCRAM: " .. smsg)
      end
    end
  else
    rxOn = false
  end
end

local function doSCRAM(reason)
  if not scram then
    scram = true
    smsg  = reason:sub(1, 50)
    addLog("SCRAM: " .. smsg)
    fileLog("SCRAM: " .. smsg)
  end
  rxSet(false)
end

local function clearSCRAM()
  scram = false
  smsg  = ""
  addLog("SCRAM cleared — manual restart required")
  fileLog("SCRAM cleared")
end

-- ============================================================
--  COMPONENT DETECTION
-- ============================================================
local TURB_TYPES = {
  ["multimachine.largeturbine"]   = "LP",
  ["multimachine.largehpturbine"] = "HP",
}

local function getSubtype(proxy)
  local subtype = ""
  pcall(function() subtype = proxy.getName() end)
  return subtype
end

local function findReactor()
  if CFG.REACTOR ~= "" then
    local ok, p = pcall(component.proxy, CFG.REACTOR)
    if ok and p then
      devices.reactor     = p
      devices.reactorAddr = CFG.REACTOR
      addLog("DEHP found at pinned address")
      return true
    end
    addLog("WARN: pinned DEHP address not found — falling back to scan")
  end
  addLog("Scanning for DEHP...")
  for addr, ctype in component.list() do
    if ctype == "gt_machine" then
      local ok, p = pcall(component.proxy, addr)
      if ok and p then
        local name = ""
        pcall(function() name = p.getName() end)
        if name == CFG.DEHP_NAME then
          devices.reactor     = p
          devices.reactorAddr = addr
          addLog("  Found DEHP: " .. addr:sub(1,8))
          return true
        end
      end
    end
  end
  addLog("  No DEHP found — set REACTOR address or verify DEHP_NAME in config")
  return false
end

local function scanComponents()
  devices.turbines = {}
  devices.heatexes = {}

  for addr, ctype in component.list() do
    if ctype == "gt_machine" then
      local ok, p = pcall(component.proxy, addr)
      if ok and p then
        local subtype = getSubtype(p)
        local label   = TURB_TYPES[subtype]
        if label then
          table.insert(devices.turbines, { label=label, addr=addr, proxy=p })
          addLog("Found turbine " .. label .. ": " .. addr:sub(1,8))
        elseif subtype == "multimachine.heatexchanger" or
               subtype == "extremeheatexchanger" then
          local hxLabel = subtype:find("extreme") and "EHX" or "HX"
          table.insert(devices.heatexes, {
            label  = hxLabel .. (#devices.heatexes + 1),
            addr   = addr,
            proxy  = p,
            active = false,
            maint  = false,
          })
          addLog("Found " .. hxLabel .. ": " .. addr:sub(1,8))
        end
      end
    end
  end

  -- Sort LP before HP, then number same-type turbines: LP1/LP2/LP3, HP1/HP2/HP3
  table.sort(devices.turbines, function(a, b)
    local order = { LP=1, HP=2 }
    return (order[a.label] or 9) < (order[b.label] or 9)
  end)
  local typeCount = {}
  for i, t in ipairs(devices.turbines) do
    local base = t.label
    typeCount[base] = (typeCount[base] or 0) + 1
    devices.turbines[i].label = base .. typeCount[base]
  end

  addLog(("Scan: %d turbine(s), %d HX"):format(
    #devices.turbines, #devices.heatexes))
end

-- ── Tank detection ────────────────────────────────────────────
-- The DEHP has four tanks: water, coolant, and two steam buffer tanks.
-- probeTanks() matches by fluid content ("Distilled Water" / "Coolant")
-- and ignores steam buffers automatically.

local TANK_CFG_FILE = CFG.CFG_DIR .. "tanks.cfg"

local function saveTankCfg(waterAddr, coolAddr)
  if not fs.exists(CFG.CFG_DIR) then fs.makeDirectory(CFG.CFG_DIR) end
  local f = io.open(TANK_CFG_FILE, "w")
  if f then
    f:write("water="   .. (waterAddr or "") .. "\n")
    f:write("coolant=" .. (coolAddr  or "") .. "\n")
    f:close()
  end
end

local function loadTankCfg()
  local f = io.open(TANK_CFG_FILE, "r")
  if not f then return nil, nil end
  local cfg = {}
  for line in f:lines() do
    local k, v = line:match("^(%w+)=(.+)$")
    if k and v and #v > 3 then cfg[k] = v end
  end
  f:close()
  return cfg.water, cfg.coolant
end

local function probeTanks()
  addLog("Probing tanks...")
  local waterAddr, coolAddr
  for addr, ctype in component.list() do
    if ctype == CFG.TANK_TYPE then
      local ok, p = pcall(component.proxy, addr)
      if not ok then goto cont end
      local ok2, info = pcall(p.getSensorInformation)
      if not ok2 or type(info) ~= "table" then goto cont end
      for _, line in ipairs(info) do
        local clean = stripColor(line)
        if clean:find("Distilled Water", 1, true) and not waterAddr then
          waterAddr = addr
          addLog("Tank water: " .. addr:sub(1,8))
        elseif clean:find("Coolant", 1, true) and not coolAddr then
          coolAddr = addr
          addLog("Tank coolant: " .. addr:sub(1,8))
        end
      end
      ::cont::
    end
  end
  if waterAddr and coolAddr then
    saveTankCfg(waterAddr, coolAddr)
  else
    addLog("WARN: tank probe incomplete — check tank connections")
  end
  return waterAddr, coolAddr
end

local function initTanks()
  -- component.proxy returns nil (not an error) for unknown addresses,
  -- so pcall alone always "succeeded" — check the proxy itself.
  -- 1. Pinned addresses in CFG take priority
  if CFG.TANK_WATER ~= "" and CFG.TANK_COOL ~= "" then
    local pW = component.proxy(CFG.TANK_WATER)
    local pC = component.proxy(CFG.TANK_COOL)
    if pW and pC then
      devices.tankWater = pW
      devices.tankCool  = pC
      devices.tankWaterAddr = CFG.TANK_WATER
      devices.tankCoolAddr  = CFG.TANK_COOL
      addLog("Tanks loaded from pinned CFG addresses")
      return
    end
    addLog("WARN: pinned tank addresses invalid — falling back")
  end
  -- 2. Try saved cfg on disk
  local wa, ca = loadTankCfg()
  if wa and ca then
    local pW = component.proxy(wa)
    local pC = component.proxy(ca)
    if pW and pC then
      addLog("Tank config loaded from disk")
      devices.tankWater = pW
      devices.tankCool  = pC
      devices.tankWaterAddr = wa
      devices.tankCoolAddr  = ca
      return
    end
    addLog("Saved tank addresses invalid — reprobing")
  end
  -- 3. Probe by fluid content
  local wa2, ca2 = probeTanks()
  devices.tankWaterAddr = wa2
  devices.tankCoolAddr  = ca2
  if wa2 then devices.tankWater = component.proxy(wa2) end
  if ca2 then devices.tankCool  = component.proxy(ca2) end
end

-- ── Component hot-plug ────────────────────────────────────────
local CRITICAL_ADDRS = {}

local function buildCriticalSet()
  CRITICAL_ADDRS = {}
  if devices.reactorAddr then
    CRITICAL_ADDRS[devices.reactorAddr] = "DEHP"
  end
  for _, hx in ipairs(devices.heatexes) do
    if hx.addr then
      CRITICAL_ADDRS[hx.addr] = "HEAT EXCHANGER " .. (hx.label or "?")
    end
  end
  for _, t in ipairs(devices.turbines) do
    CRITICAL_ADDRS[t.addr] = "TURBINE " .. t.label
  end
  if devices.tankWaterAddr then
    CRITICAL_ADDRS[devices.tankWaterAddr] = "WATER TANK"
  end
  if devices.tankCoolAddr then
    CRITICAL_ADDRS[devices.tankCoolAddr] = "COOLANT TANK"
  end
end

local missing = {}   -- addresses known to be gone (see reconcileComponents)

local function handleComponentRemoved(addr)
  local name = CRITICAL_ADDRS[addr]
  if not name then return end
  missing[addr] = true
  doSCRAM(name .. " DISCONNECTED")
  if addr == devices.reactorAddr then
    -- Drop the dead proxy (Skala always did). Keeping it left rxD.active
    -- frozen at its last value and let canStart() pass with no DEHP.
    devices.reactor = nil
    rxD.active = false
  end
  for i, hx in ipairs(devices.heatexes) do
    if hx.addr == addr then devices.heatexes[i].proxy = nil end
  end
  for i, t in ipairs(devices.turbines) do
    if t.addr == addr then devices.turbines[i].proxy = nil end
  end
  if devices.tankWater and devices.tankWater.address == addr then
    devices.tankWater = nil
  end
  if devices.tankCool and devices.tankCool.address == addr then
    devices.tankCool = nil
  end
end

local function handleComponentAdded(addr)
  local ok, p = pcall(component.proxy, addr)
  if not ok or not p then return end
  missing[addr] = nil
  -- Returning tanks were never re-adopted, leaving the safety loop on a
  -- frozen reading. The disconnect SCRAM stays latched until cleared.
  if addr == devices.tankWaterAddr then
    devices.tankWater = p; addLog("Water tank reconnected"); return
  elseif addr == devices.tankCoolAddr then
    devices.tankCool = p; addLog("Coolant tank reconnected"); return
  elseif addr == devices.reactorAddr then
    devices.reactor = p; addLog("DEHP reconnected"); return
  end
  local subtype = getSubtype(p)
  local label   = TURB_TYPES[subtype]

  if label then
    local found = false
    for i, t in ipairs(devices.turbines) do
      if t.addr == addr then
        devices.turbines[i].proxy = p
        addLog("Turbine " .. t.label .. " reconnected")
        found = true; break
      end
    end
    if not found then
      -- New turbine hot-plugged: gets base label; run 'rescan' to renumber.
      table.insert(devices.turbines, { label=label, addr=addr, proxy=p })
      addLog("New turbine detected: " .. label .. " (run rescan to renumber)")
      buildCriticalSet()
    end
  elseif subtype == "multimachine.heatexchanger" or
         subtype == "extremeheatexchanger" then
    local hxLabel = subtype:find("extreme") and "EHX" or "HX"
    local found = false
    for i, hx in ipairs(devices.heatexes) do
      if hx.addr == addr then
        devices.heatexes[i].proxy = p
        addLog(hxLabel .. " reconnected")
        found = true; break
      end
    end
    if not found then
      table.insert(devices.heatexes, {
        label  = hxLabel .. (#devices.heatexes + 1),
        addr   = addr, proxy=p, active=false, maint=false,
      })
      CRITICAL_ADDRS[addr] = "HEAT EXCHANGER " .. hxLabel
      addLog("New HX detected: " .. hxLabel)
    end
  end
end

-- Poll-based backstop for component events: os.sleep() discards events,
-- so a disconnect during collectAll()'s yields was never seen.
local function reconcileComponents()
  for addr in pairs(CRITICAL_ADDRS) do
    local ok, ctype = pcall(component.type, addr)
    local present = ok and ctype ~= nil
    if not present and not missing[addr] then
      handleComponentRemoved(addr)
    elseif present and missing[addr] then
      handleComponentAdded(addr)
    end
  end
end

-- ============================================================
--  DATA COLLECTION
-- ============================================================
local function collectRx()
  local r = devices.reactor
  if not r then rxD.active = false; return end
  -- DEHP exposes no heat API — it produces constant geothermal heat.
  -- We track active state and EU consumption (from sensor info).
  pcall(function() rxD.active = r.isMachineActive() end)
  local ok, info = pcall(r.getSensorInformation)
  if ok and type(info) == "table" then
    rxD.euIn = parseSensor(info, "currently uses") or rxD.euIn
  end
end

local function collectTank(proxy, dest)
  if not proxy then dest.stored = 0; return end  -- no tank = no reading
  local anyOk = false
  local function tryRead(fn) if pcall(fn) then anyOk = true end end
  tryRead(function() dest.stored = proxy.getSteamStored()   end)
  tryRead(function() dest.cap    = proxy.getSteamCapacity() end)
  if (dest.cap or 0) <= 0 then
    tryRead(function() dest.cap = proxy.getSteamMaxStored() end)
  end
  -- Sensor parse fallback — reliable for all super tank types
  if (dest.stored or 0) == 0 or (dest.cap or 1) <= 1 then
    local ok, info = pcall(proxy.getSensorInformation)
    if ok and type(info) == "table" then
      anyOk = true
      for _, line in ipairs(info) do
        local clean = stripColor(line)
        local n1, n2 = clean:match("([%d,]+)%s+L[^%d]*([%d,]+)%s+L")
        if n1 and n2 then
          dest.stored = tonumber((n1:gsub(",",""))) or 0
          dest.cap    = tonumber((n2:gsub(",",""))) or 1
          break
        end
      end
    end
  end
  if not anyOk then dest.stored = 0 end
  if (dest.cap or 0) <= 0 then dest.cap = 1 end
end

local function collectHX()
  local anyActive, anyMaint = false, false
  local totalSteamOut, maxOverheat = 0, 0
  for _, hx in ipairs(devices.heatexes) do
    if hx.proxy then
      pcall(function() hx.active = hx.proxy.isMachineActive() end)
      local ok, info = pcall(hx.proxy.getSensorInformation)
      if ok and type(info) == "table" then
        for _, line in ipairs(info) do
          local clean = stripColor(line)
          local cl = clean:lower()
          -- 2.9.2 heat exchangers say "Problems: N  Efficiency: ..." and
          -- never use the word maintenance. (2026-12, Claude Opus 5.5)
          local np = cl:match("problems:%s*(%d+)")
          if np then
            hx.maint = tonumber(np) > 0
          elseif cl:find("maintenance", 1, true) then
            hx.maint = cl:find("needs", 1, true) ~= nil
          end
          -- "Steam Output is equal to X EU/t" (old) / "Currently uses (in
          -- steam): X EU/t" (2.9.2). An idle exchanger reports a negative
          -- number, and parseSensor drops the sign, so count that as 0.
          local s = parseSensor({line}, "steam output") or parseSensor({line}, "(in steam)")
          if s and cl:find("[:%s]%-%d") then s = 0 end
          if s then totalSteamOut = totalSteamOut + s end
          -- "Overheated Threshold: X L/s"  (> 0 = heat overflow)
          local o = parseSensor({line}, "overheated threshold")
          if o and o > maxOverheat then maxOverheat = o end
        end
      end
      if hx.active then anyActive = true end
      if hx.maint  then anyMaint  = true end
    end
  end
  hxD.active   = anyActive
  hxD.maint    = anyMaint
  -- EHX reports its rated capacity as "Steam Output" even when idle.
  -- Only pass the value through when the system is actually running.
  hxD.steamOut = rxOn and totalSteamOut or 0
  hxD.overheat = maxOverheat
end

local function collectTurbines()
  -- Build into a local table, then swap atomically so the network thread
  -- never sees a half-rebuilt list between os.sleep(0) yields.
  local newTurbD = {}
  for _, t in ipairs(devices.turbines) do
    local d = { active=false, eu=0, blades=nil, steam=0, maint=false }  -- blades stays nil if unreadable: never fake 100%
    local p = t.proxy
    if p then
      pcall(function() d.active = p.isMachineActive()    end)
      pcall(function() d.eu     = p.getEUOutputAverage() end)
      local ok, info = pcall(p.getSensorInformation)
      if ok and type(info) == "table" then
        local euS = parseSensor(info, "eu/t")
        if euS and d.eu == 0 then d.eu = euS end
        local dmg = parseSensor(info, "turbine damage")
        if dmg then d.blades = 100 - dmg end
        d.steam = parseSensor(info, "current speed") or d.steam
        for _, line in ipairs(info) do
          local cl = stripColor(line):lower()
          -- 2.9.2 multiblocks report "Problems: N  Efficiency: ..."; older
          -- ones say "needs maintenance". (2026-12, Claude Opus 5.5)
          local np = cl:match("problems:%s*(%d+)")
          if np then d.maint = tonumber(np) > 0; break end
          if cl:find("maintenance", 1, true) then
            d.maint = cl:find("needs", 1, true) ~= nil
            break
          end
        end
      end
    end
    table.insert(newTurbD, d)
    os.sleep(0)  -- yield between turbines (6 sensor reads = significant time)
  end
  turbD = newTurbD  -- atomic swap
end

local function collectAll()
  collectRx();     os.sleep(0)
  collectTank(devices.tankWater, watD); os.sleep(0)
  collectTank(devices.tankCool,  cooD); os.sleep(0)
  collectHX();     os.sleep(0)
  collectTurbines()
  trendPush(trendBufs.cool,  cooD.stored or 0)
  trendPush(trendBufs.water, watD.stored or 0)
end

-- ============================================================
--  SAFETY
-- ============================================================
local function canStart()
  if not devices.reactor then
    addLog("Cannot start — no DEHP detected"); return false
  end
  if not devices.tankWater or not devices.tankCool then
    addLog("Cannot start — coolant/water tank missing"); return false
  end
  if (cooD.stored or 0) <= CFG.COOL_SCRAM_L then
    addLog("Cannot start — coolant below SCRAM limit"); return false
  end
  if (watD.stored or 0) <= CFG.WATER_SCRAM_L then
    addLog("Cannot start — water below SCRAM limit"); return false
  end
  if #devices.turbines == 0 then
    addLog("Cannot start — no turbines detected"); return false
  end
  if #devices.heatexes == 0 then
    addLog("Cannot start — HX not detected"); return false
  end
  return true
end

local _noOutputSince = nil

local function runSafety()
  -- Idle housekeeping: these were only reset inside the "running" branch,
  -- so a stop during spool-up left the not-active timer armed and the next
  -- start was SCRAMed on its first tick.
  if not rxRunning() then
    _noOutputSince = nil
    checkTrends()   -- not running -> resets trendState
  end

  -- 1. Computer power
  local pwr = computer.energy() / computer.maxEnergy()
  if pwr < 0.80 then
    doSCRAM(("COMPUTER POWER LOW: %.0f%%"):format(pwr * 100)); return
  end

  -- 2. Critical device presence
  if not devices.reactor then doSCRAM("NO DEHP DETECTED"); return end
  if #devices.turbines == 0 then doSCRAM("NO TURBINES DETECTED"); return end
  if #devices.heatexes == 0 then doSCRAM("NO HEAT EXCHANGER DETECTED"); return end

  if scram then rxSet(false); return end

  if rxRunning() then
    if not devices.tankWater or not devices.tankCool then
      doSCRAM("COOLANT/WATER TANK MISSING"); return
    end
    -- 3. Turbine status
    for _, t in ipairs(devices.turbines) do
      if not t.proxy then
        doSCRAM("TURBINE " .. t.label .. " PROXY LOST"); return
      end
      local allowed = false
      pcall(function() allowed = t.proxy.isWorkAllowed() end)
      if not allowed then
        doSCRAM("TURBINE " .. t.label .. " FAULT"); return
      end
    end

    -- 4. HX status
    for _, hx in ipairs(devices.heatexes) do
      if not hx.proxy then
        doSCRAM("HEATEX " .. (hx.label or "?") .. " PROXY LOST"); return
      end
      local hxOk = false
      pcall(function() hxOk = hx.proxy.isWorkAllowed() end)
      if not hxOk then
        doSCRAM("HEATEX " .. (hx.label or "?") .. " FAULT"); return
      end
    end

    -- 5. DEHP active check — if we commanded it on but it's not running,
    --    something is wrong (no EU input, structural issue, etc.)
    if not rxD.active then
      if not _noOutputSince then
        _noOutputSince = computer.uptime()
      elseif (computer.uptime() - _noOutputSince) > 30 then
        doSCRAM("DEHP NOT ACTIVE — CHECK EU INPUT OR STRUCTURE")
        _noOutputSince = nil; return
      end
    else
      _noOutputSince = nil
    end

    -- 6. Coolant
    if cooD.stored <= CFG.COOL_SCRAM_L then
      doSCRAM(("COOLANT LOW: %s"):format(fmtL(cooD.stored))); return
    end

    -- 7. Water
    if watD.stored <= CFG.WATER_SCRAM_L then
      doSCRAM(("D.WATER LOW: %s"):format(fmtL(watD.stored))); return
    end

    -- EHX overheat — some overflow is normal at full capacity (~8kL/s).
    -- Only scram if it exceeds the configured threshold.
    if CFG.OVERHEAT_SCRAM_L > 0 and (hxD.overheat or 0) > CFG.OVERHEAT_SCRAM_L then
      doSCRAM(("EHX OVERHEATED: %.0f L/s overflow"):format(hxD.overheat)); return
    end

    -- Soft warnings (rate-limited)
    if cooD.stored <= CFG.COOL_WARN_L then
      warnLog("cool", "WARN coolant low: " .. fmtL(cooD.stored))
    end
    if watD.stored <= CFG.WATER_WARN_L then
      warnLog("water", "WARN water low: " .. fmtL(watD.stored))
    end
    for i, t in ipairs(turbD) do
      if t.maint then
        local lbl = devices.turbines[i] and devices.turbines[i].label or tostring(i)
        warnLog("maint"..i, "WARN turbine " .. lbl .. " needs maintenance")
      end
    end

    checkTrends()
  end
end

-- ============================================================
--  COMMAND PROCESSING
-- ============================================================
local function processCommands()
  while #commands > 0 do
    local entry = table.remove(commands, 1)
    -- Entries are plain strings, except setcfg which carries key/val
    local cmd = type(entry) == "table" and entry.cmd or entry
    if cmd == "start" then
      if scram then
        addLog("Cannot start — SCRAM active")
      elseif canStart() then
        _noOutputSince = nil   -- fresh grace period for this start
        rxSet(true); addLog("MANUAL: START")
      end
    elseif cmd == "stop"   then rxSet(false); addLog("MANUAL: STOP")
    elseif cmd == "scram"  then doSCRAM("MANUAL SCRAM")
    elseif cmd == "clr"    then clearSCRAM()
    elseif cmd == "rescan" then
      scanComponents(); initTanks(); buildCriticalSet()
      addLog("Rescan complete")
    elseif cmd == "setcfg" and type(entry) == "table" then
      applySetcfg(entry.key, entry.val)
    elseif cmd == "auto"   then
      mode = "AUTO";   addLog("Mode → AUTO");   fileLog("Mode → AUTO")
    elseif cmd == "manual" then
      mode = "MANUAL"; rxSet(false)
      addLog("Mode → MANUAL"); fileLog("Mode → MANUAL")
    end
  end
end

-- ============================================================
--  NETWORK COMMS
-- ============================================================
local function buildStatePacket()
  -- EU output is the sum of turbine outputs — the DEHP itself produces heat,
  -- not EU directly. This matches how Skala reports its fluid reactor.
  local euOut = 0
  for _, td in ipairs(turbD) do euOut = euOut + (td.eu or 0) end

  local pkt = {
    type="state", id=CFG.NODE_ID, ntype="dehp", ver=1, pver=PVER, plabel=PLABEL,
    -- update/comms status for Colossus's NODES tab (2026-12, Claude Opus 5.5)
    pkg="vulcan", box=computer.address(), direct=netDirect(), pnext=(hook and hook.target and hook.target()) or nil,
    scram=scram, smsg=smsg, mode=mode, rxOn=rxOn,
    euOut=euOut, euIn=rxD.euIn,
    hxOn=hxD.active, hxSteam=hxD.steamOut, hxOverheat=hxD.overheat,
    hxAlarm = CFG.OVERHEAT_SCRAM_L > 0
              and (hxD.overheat or 0) > CFG.OVERHEAT_SCRAM_L,
    cool  = { stored=cooD.stored, cap=cooD.cap },
    water = { stored=watD.stored, cap=watD.cap },
    turb  = {},
    thr   = {},
  }
  -- Report remotely-tunable thresholds so Colossus can display/edit them
  for k in pairs(SETTABLE) do pkt.thr[k] = CFG[k] end
  for i, td in ipairs(turbD) do
    local def = devices.turbines[i]
    table.insert(pkt.turb, {
      label  = def and def.label or tostring(i),
      active = td.active,
      blades = td.blades,
      eu     = td.eu,
      speed  = td.steam,
      maint  = td.maint,
    })
  end
  return pkt
end

-- Recently executed (sender, seq, cmd) triples; expire after 60s.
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

local function startComms()
  if not CFG.NET_ENABLED then return end
  local modem = component.isAvailable("modem") and component.modem or nil
  if not modem then addLog("NET: no modem found"); return end
  modem.open(CFG.MODEM_PORT)
  -- Stream log lines to Colossus (rendered in its LOG tab)
  netLogTx = function(m)
    netOut(modem, CFG.MODEM_PORT, ser({
      type="log", id=CFG.NODE_ID, ver=1, msg=m,
    }))
  end

  local th = require("thread")
  th.create(function()
   -- Guarded: Ctrl+Alt+C raises "interrupted" in whichever thread is
   -- waiting. If it lands here, stop the node cleanly instead of leaving
   -- the DEHP running with no comms.
   local okC, errC = pcall(function()
    local lastHello = 0
    -- Stops with the main loop. It used to be 'while true', so if the main
    -- loop crashed this thread kept answering queries with the last state
    -- ("running, all fine") and Colossus never noticed.
    while running do
      local now = computer.uptime()
      if now - lastHello >= CFG.HELLO_S then
        lastHello = now
        pcall(netOut, modem, CFG.MODEM_PORT, ser({
          type="hello", id=CFG.NODE_ID, ntype="dehp", ver=1,
        }))
      end
      local ev, _, remote, port, _, data = event.pull(0.5, "modem_message")
      if ev and port == CFG.MODEM_PORT and data then
        local pkt = deser(data)
        if pkt and pkt.id == CFG.NODE_ID then
          noteColossus(remote, pkt)
          if pkt.type == "query" then
            pcall(modem.send, remote, CFG.MODEM_PORT, ser(buildStatePacket()))
          elseif pkt.type == "cmd" and pkt.cmd then
            local ok, err = true, nil
            if isDuplicate(remote, pkt) then
              -- Retry of a command we already ran (our ack was lost): re-ack only.
            elseif pkt.cmd == "start" and mode == "MANUAL" then
              ok, err = false, "MANUAL mode"
              addLog("NET: remote start rejected — MANUAL mode")
            elseif pkt.cmd == "setcfg" then
              table.insert(commands,
                { cmd="setcfg", key=pkt.key, val=pkt.val })
            else
              table.insert(commands, pkt.cmd)
            end
            -- Ack receipt so Colossus can stop retrying this command
            pcall(modem.send, remote, CFG.MODEM_PORT, ser({
              type="ack", id=CFG.NODE_ID, ver=1,
              cmd=pkt.cmd, seq=pkt.seq, ok=ok, err=err,
            }))
          end
        end
      end
    end
   end)
   if not okC and running then
     fileLog("COMMS THREAD DIED: " .. tostring(errC))
     running = false
   end
  end):detach()
  addLog("NET: comms online on port " .. CFG.MODEM_PORT)
end

-- ============================================================
--  OPTIONAL LOCAL DISPLAY
-- ============================================================
local function startDisplay()
  if CFG.HEADLESS then return end
  if not component.isAvailable("gpu") or
     not component.isAvailable("screen") then
    addLog("DISPLAY: no GPU/screen found — running headless anyway")
    return
  end
  local gpu = component.gpu
  local ok, th = pcall(require, "thread")
  if not ok then return end

  th.create(function()
   local okD, errD = pcall(function()
    local W, H = gpu.maxResolution()
    W = math.min(W, 80); H = math.min(H, 25)
    gpu.setResolution(W, H)
    while running do
      gpu.fill(1, 1, W, H, " ")
      local status = scram and "[SCRAM]" or rxOn and "[RUNNING]" or "[IDLE]"
      gpu.set(1, 1, ("=== VULCANUS %s === %s  Mode: %s"):format((PVER and ("v" .. tostring(PVER)) or "dev"), status, mode))
      gpu.set(1, 2, ("DEHP: %s  EU in: %.0f EU/t  EHX: %s  Steam: %.0f EU/t"):format(
        rxD.active and "ACTIVE" or "IDLE",
        rxD.euIn or 0,
        hxD.active and "ACTIVE" or "IDLE",
        hxD.steamOut or 0))
      gpu.set(1, 3, ("Water: %s  Coolant: %s"):format(
        fmtL(watD.stored), fmtL(cooD.stored)))
      local euOut = 0
      for _, td in ipairs(turbD) do euOut = euOut + (td.eu or 0) end
      gpu.set(1, 4, ("Output: %.0f EU/t  Turbines: %d"):format(
        euOut, #devices.turbines))
      if scram then
        gpu.set(1, 5, "SCRAM: " .. (smsg or ""))
      end
      for i, line in ipairs(log) do
        if i > H - 6 then break end
        gpu.set(1, 5 + i, line:sub(1, W))
      end
      os.sleep(1)
    end
   end)
   if not okD and tostring(errD):find("interrupted", 1, true) then
     running = false
   end
  end):detach()
  addLog("DISPLAY: local display active")
end

-- ============================================================
--  INIT
-- ============================================================
print("========================================")
print("  VULCANUS DEHP NODE  " .. (PVER and ("v" .. tostring(PVER)) or "dev"))
print("  Node ID  : " .. CFG.NODE_ID)
print("  Port     : " .. CFG.MODEM_PORT)
print("  Headless : " .. tostring(CFG.HEADLESS))
print("========================================")

findReactor()
loadOverrides()   -- apply any remotely-set thresholds saved on disk
scanComponents()
initTanks()
buildCriticalSet()
startComms()
startDisplay()

-- Detect if the DEHP was already running before this controller started
if devices.reactor then
  local alreadyOn = false
  pcall(function() alreadyOn = devices.reactor.isMachineActive() end)
  if alreadyOn then
    rxOn = true
    addLog("WARN: DEHP already active at startup")
  end
end

addLog("Controller online")
fileLog("=== VULCANUS controller started ===")

-- ============================================================
--  MAIN LOOP
-- ============================================================
-- Wrapped so that Ctrl+C or an unexpected error turns the DEHP off and
-- tells Colossus, instead of leaving it running with nobody watching.
local function mainLoop()
  while running do
    local deadline = computer.uptime() + CFG.TICK_S

    reconcileComponents()
    collectAll()
    runSafety()
    if not running then break end   -- exit requested mid-tick: no new commands
    processCommands()

    -- Bifrost: stop for an update only while the DEHP is off and idle.
    if hook and hook.poll(not rxRunning() and #commands == 0) == "update" then
      if component.isAvailable("modem") then
        pcall(component.modem.broadcast, CFG.MODEM_PORT, ser({
          type="maint", id=CFG.NODE_ID, ver=1, secs=300, to=hook.target() }))
      end
      addLog("Stopping for update (Bifrost)")
      hook.beginUpdateExit({ mode=mode, scram=scram, smsg=smsg })
      updateExit = true
      running = false
      break
    end

    local rem = deadline - computer.uptime()
    if rem > 0 then
      -- NOTE: event.pull takes ONE event-name pattern; extra strings filter
      -- the event's *arguments*, so the old two-name form never matched.
      -- "component_" is a pattern prefix matching both added and removed.
      local ev, addr = event.pull(rem, "component_")
      if ev == "component_removed" then
        handleComponentRemoved(addr)
      elseif ev == "component_added" then
        handleComponentAdded(addr)
      end
    end
  end
end

-- Plain Ctrl+C is delivered as an "interrupted" EVENT, not an error, and
-- every pull in this program filters or discards it, so Ctrl+C did nothing.
-- (Only Ctrl+Alt+C raises an error; the xpcall below still handles that.)
local function onInterrupt() running = false end
event.listen("interrupted", onInterrupt)

local okMain, errMain = xpcall(mainLoop, function(e)
  if tostring(e):match("^interrupted") then return "interrupted" end
  return tostring(e) .. "\n" .. debug.traceback()
end)
event.ignore("interrupted", onInterrupt)
-- Ctrl+C is a normal way to stop the node, not a crash.
if errMain == "interrupted" then okMain = true end

-- Shutdown path (normal exit, Ctrl+C, or crash)
local why = okMain and "CONTROLLER EXITED" or "CONTROLLER CRASHED"
if updateExit and okMain then why = "STOPPED FOR UPDATE" end
-- An update restart is planned: no SCRAM latch, and no SCRAM alert on
-- Colossus (the maint notice already went out).
if not scram and not (updateExit and okMain) then scram = true; smsg = why end
if devices.reactor then pcall(devices.reactor.setWorkAllowed, false) end
rxOn = false
fileLog("=== VULCANUS controller stopped: " .. why .. " ===")
if not okMain then fileLog(tostring(errMain)) end
-- One last state packet so Colossus shows the SCRAM right away rather than
-- waiting 30s for the LOST timeout.
if component.isAvailable("modem") and not (updateExit and okMain) then
  pcall(component.modem.broadcast, CFG.MODEM_PORT, ser(buildStatePacket()))
end
running = false
if not okMain then
  io.stderr:write("\nVULCANUS FATAL ERROR:\n" .. tostring(errMain) .. "\n")
  io.stderr:write("DEHP commanded OFF.\n")
end
