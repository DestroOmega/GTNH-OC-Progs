-- ============================================================
-- controller.lua  —  SKALA v3.2
-- Safety loop, sensor collection, component detection, comms.
-- Runs detached — never touches the GPU.
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- ============================================================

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

do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";/usr/lib/skala/?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")

-- Reset lifecycle state — clears module cache from previous run
shared.running  = true
shared.ready    = false
shared.scram    = true
shared.smsg     = "BOOT SCRAM"
shared.rxOn     = false
shared.mode     = "MANUAL"
shared.log      = {}
shared.commands = {}
shared.turbD    = {}
shared.devices  = {
  reactor    = nil,
  reactorAddr= nil,
  heatexes   = {},    -- array: { proxy, addr, label, active, maint }
  turbines   = {},
  tankWater  = nil,
  tankCool   = nil,
  tankWaterAddr = nil,
  tankCoolAddr  = nil,
}

-- ============================================================
--  CONFIGURATION
-- ============================================================
local CFG = {
  -- Reactor address — leave as-is or set "" to force auto-detect
  REACTOR   = "4393696c-db55-4497-8bf7-81e5b94124b3",

  -- Tank type for auto-detection (replaces hardcoded TANK_ADDRS)
  TANK_TYPE = "super.tank.tier.01",

  NET_ENABLED = true,
  NODE_ID     = "skala_1",
  MODEM_PORT  = 1337,
  HELLO_S     = 15,

  HEAT_WARN_F   = 0.05,
  HEAT_SCRAM_F  = 0.10,
  COOL_WARN_L   = 1000000,
  COOL_SCRAM_L  =  250000,
  WATER_WARN_L  = 2000000,
  WATER_SCRAM_L = 1000000,
  BLADE_WARN    = 75,
  BLADE_CRIT    = 40,

  TICK_S        = 1.0,
  CFG_DIR       = "/etc/skala/",
  WARN_COOLDOWN = 30,
}

-- Per-box settings live in /etc/skala/node.cfg (key=value) so updates can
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

-- Bifrost (auto-updates): only active under `bifrost run skala`.
local hook do
  local okH, h = pcall(require, "bifrost.hook")
  hook = (okH and type(h) == "table" and h.active) and h or nil
end
local PVER = hook and hook.version() or nil
local PLABEL = hook and hook.label and hook.label() or nil   -- "6.1" for screens
-- Restarted by Bifrost after an update (never after a reboot): carry on in
-- the same mode and SCRAM state instead of latching BOOT SCRAM. The reactor
-- was off when the update began, so this can't leave it running unwatched.
local resume = hook and hook.takeResume()
if resume then
  shared.mode  = resume.mode or shared.mode
  shared.scram = resume.scram and true or false
  shared.smsg  = resume.smsg or (shared.scram and "BOOT SCRAM" or "")
end

-- Export for launcher emergency use
package.loaded["controller_cfg"] = CFG

-- ============================================================
--  UTILITIES
-- ============================================================
-- Set by startComms — streams log lines to Colossus's LOG tab. Dedups
-- repeats so a stuck condition can't flood the network one line per tick.
local netLogTx = nil
local lastNetMsg, lastNetMsgT = nil, 0

local function addLog(m)
  table.insert(shared.log, 1, os.date("%H:%M:%S ") .. m)
  while #shared.log > 30 do table.remove(shared.log) end
  if netLogTx then
    local now = computer.uptime()
    if m ~= lastNetMsg or (now - lastNetMsgT) >= 10 then
      lastNetMsg, lastNetMsgT = m, now
      pcall(netLogTx, m)
    end
  end
end

-- Append important events to disk for post-mortem analysis.
-- Creates /etc/skala/ if needed. Silent on failure.
local LOG_FILE = CFG.CFG_DIR .. "skala.log"
local function fileLog(msg)
  if not fs.exists(CFG.CFG_DIR) then
    pcall(fs.makeDirectory, CFG.CFG_DIR)
  end
  local f = io.open(LOG_FILE, "a")
  if f then
    f:write(os.date("%Y-%m-%d %H:%M:%S ") .. msg .. "\n")
    f:close()
  end
end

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
  -- "§" is two bytes in UTF-8; the old [§$] class matched one byte + the
  -- next byte, leaving the color-code char behind (digit codes like §6
  -- then merged into numbers). Match the full "§" literal instead.
  return (gtText(s):gsub("§.", ""):gsub("%$.", ""))
end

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

-- Rate-limited warning log — suppresses repeats within WARN_COOLDOWN seconds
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
-- Heat fractions are capped at 0.40: IC2 reactors start setting nearby
-- blocks on fire at 40% hull heat (then boil water at 50%, irradiate at 70%,
-- melt to lava at 85%). An unauthenticated network packet must never be
-- able to push the SCRAM point past that. Overrides saved on disk by older
-- versions above the cap are rejected on load and fall back to defaults.
local SETTABLE = {
  HEAT_WARN_F   = { min=0.001, max=0.40 },
  HEAT_SCRAM_F  = { min=0.001, max=0.40 },
  COOL_WARN_L   = { min=0,     max=1e12 },
  COOL_SCRAM_L  = { min=0,     max=1e12 },
  WATER_WARN_L  = { min=0,     max=1e12 },
  WATER_SCRAM_L = { min=0,     max=1e12 },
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
-- Keeps a rolling window of timestamped samples and computes
-- rate of change. If a value is heading toward its SCRAM threshold
-- within TREND_WARN_S seconds, a warning is logged.
--
-- Useful for catching: slow coolant leaks, heat creep from a
-- partially blocked cooling loop, gradual water depletion.

local TREND_SAMPLES = 12   -- samples to average over (~12 ticks = ~12s)
local TREND_WARN_S  = 120  -- warn if SCRAM threshold reached within 2 min

local trends = {
  heat  = {},
  cool  = {},
  water = {},
}

local function trendPush(buf, val)
  table.insert(buf, { t = computer.uptime(), v = val })
  while #buf > TREND_SAMPLES do table.remove(buf, 1) end
end

-- Returns rate of change per second. Positive = increasing.
-- Returns 0 if insufficient data.
local function trendRate(buf)
  if #buf < 3 then return 0 end
  local first = buf[1]
  local last  = buf[#buf]
  local dt    = last.t - first.t
  if dt < 1 then return 0 end
  return (last.v - first.v) / dt
end

-- Time in seconds until val + rate*t reaches threshold.
-- Returns nil if not trending toward threshold.
local function timeToThreshold(val, rate, threshold, dirHi)
  if dirHi then
    -- Bad when high: threshold is upper limit
    if rate <= 0 then return nil end   -- trending away, fine
    if val >= threshold then return 0 end
    return (threshold - val) / rate
  else
    -- Bad when low: threshold is lower limit
    if rate >= 0 then return nil end   -- trending away, fine
    if val <= threshold then return 0 end
    return (val - threshold) / (-rate)
  end
end

-- True if the reactor is commanded on OR actually producing. The second
-- half matters: if something outside Skala turns the reactor on (redstone,
-- a stray lever), shared.rxOn stays false and every heat/coolant check used
-- to be skipped while the reactor ran unmonitored.
local function rxRunning()
  return shared.rxOn or (shared.rxD and shared.rxD.active) or false
end

local function checkTrends()
  if not rxRunning() then
    shared.trends = { heat={rate=0,scramIn=nil}, cool={rate=0,scramIn=nil}, water={rate=0,scramIn=nil} }
    return
  end

  -- Heat trend (high = bad)
  local hRate = trendRate(trends.heat)
  local ht    = timeToThreshold(
    shared.rxD.heat, hRate,
    shared.rxD.maxHeat * CFG.HEAT_SCRAM_F, true)
  shared.trends.heat = { rate=hRate, scramIn=ht }
  if ht and ht < TREND_WARN_S then
    if warnLog("heat_trend",
      ("TREND heat→SCRAM in ~%.0fs (%.1f/s)"):format(ht, hRate)) then
      fileLog(("TREND heat→SCRAM in ~%.0fs"):format(ht))
    end
  end

  -- Coolant trend (low = bad)
  local cRate = trendRate(trends.cool)
  local ct    = timeToThreshold(
    shared.cooD.stored, cRate, CFG.COOL_SCRAM_L, false)
  shared.trends.cool = { rate=cRate, scramIn=ct }
  if ct and ct < TREND_WARN_S then
    if warnLog("cool_trend",
      ("TREND coolant→SCRAM in ~%.0fs (%s/s)"):format(
        ct, fmtL(math.abs(cRate)))) then
      fileLog(("TREND coolant→SCRAM in ~%.0fs"):format(ct))
    end
  end

  -- Water trend (low = bad)
  local wRate = trendRate(trends.water)
  local wt    = timeToThreshold(
    shared.watD.stored, wRate, CFG.WATER_SCRAM_L, false)
  shared.trends.water = { rate=wRate, scramIn=wt }
  if wt and wt < TREND_WARN_S then
    if warnLog("water_trend",
      ("TREND water→SCRAM in ~%.0fs (%s/s)"):format(
        wt, fmtL(math.abs(wRate)))) then
      fileLog(("TREND water→SCRAM in ~%.0fs"):format(wt))
    end
  end
end

-- ============================================================
--  REACTOR CONTROL
-- ============================================================
local function rxSet(on)
  local r = shared.devices.reactor
  if r then
    local ok, err = pcall(r.setActive, on)
    if ok then
      shared.rxOn = on
    else
      warnLog("setActive", "ERR setActive: " .. tostring(err):sub(1,22))
      -- If shutdown failed, force SCRAM state directly.
      -- Do NOT call doSCRAM() here — doSCRAM() calls rxSet(false),
      -- which would recurse. Set the flags inline instead.
      if not on and not shared.scram then
        shared.scram = true
        shared.smsg  = "REACTOR SHUTDOWN FAILED"
        addLog("SCRAM: " .. shared.smsg)
        fileLog("SCRAM: " .. shared.smsg)
      end
    end
  else
    shared.rxOn = false
  end
end

local function doSCRAM(reason)
  if not shared.scram then
    shared.scram = true
    shared.smsg  = reason:sub(1, 50)
    addLog("SCRAM: " .. shared.smsg)
    fileLog("SCRAM: " .. shared.smsg)
  end
  rxSet(false)
end

local function clearSCRAM()
  shared.scram = false
  shared.smsg  = ""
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

-- component.list() returns "gt_machine" for all GT machines.
-- getName() returns the actual subtype e.g. "multimachine.largeturbine".
local function getSubtype(proxy)
  local subtype = ""
  pcall(function() subtype = proxy.getName() end)
  return subtype
end

-- Reactor detection: pinned address first, then scan. NOTE: the CFG
-- comment always promised auto-detect, but it was never implemented —
-- the old boot code proxied CFG.REACTOR and gave up silently on failure.
local function findReactor()
  if CFG.REACTOR ~= "" then
    local p = component.proxy(CFG.REACTOR)
    if p then
      shared.devices.reactor     = p
      shared.devices.reactorAddr = CFG.REACTOR
      addLog("Reactor found at pinned address")
      return true
    end
    addLog("WARN: pinned reactor addr not found — scanning")
  end
  -- IC2 reactor parts list with "reactor" in the component type; verify
  -- the proxy actually has the reactor API before adopting it.
  for addr, ctype in component.list() do
    if ctype:find("reactor", 1, true) then
      local p = component.proxy(addr)
      if p and p.getHeat and p.getMaxHeat and p.setActive then
        shared.devices.reactor     = p
        shared.devices.reactorAddr = addr
        addLog("Found reactor: " .. addr:sub(1,8) .. " (" .. ctype .. ")")
        return true
      end
    end
  end
  addLog("WARN: no reactor found — check CFG.REACTOR")
  return false
end

local function scanComponents()
  shared.devices.turbines   = {}
  shared.devices.heatexes   = {}
  shared.devices.heatexAddr = nil

  for addr, ctype in component.list() do
    if ctype == "gt_machine" then
      local ok, p = pcall(component.proxy, addr)
      if ok and p then
        local subtype = getSubtype(p)
        local label   = TURB_TYPES[subtype]
        if label then
          table.insert(shared.devices.turbines, {
            label = label, addr = addr, proxy = p,
          })
          addLog("Found turbine " .. label .. ": " .. addr:sub(1,8))
        elseif subtype == "multimachine.heatexchanger" or
               subtype == "extremeheatexchanger" then
          local hxLabel = subtype:find("extreme") and "EHX" or "HX"
          table.insert(shared.devices.heatexes, {
            label = hxLabel .. #shared.devices.heatexes + 1,
            addr  = addr,
            proxy = p,
            active= false,
            maint = false,
          })
          addLog("Found " .. hxLabel .. ": " .. addr:sub(1,8))
        end
      end
    end
  end

  -- Sort LP before HP, then number same-type turbines: LP→LP1/LP2, HP→HP1/HP2
  table.sort(shared.devices.turbines, function(a, b)
    local order = { LP=1, HP=2 }
    return (order[a.label] or 9) < (order[b.label] or 9)
  end)
  local typeCount = {}
  for i, t in ipairs(shared.devices.turbines) do
    local base = t.label
    typeCount[base] = (typeCount[base] or 0) + 1
    shared.devices.turbines[i].label = base .. typeCount[base]
  end
end

-- ── Tank fluid probing ────────────────────────────────────────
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
  -- Scan all tanks by component type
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
    addLog("WARN: tank probe incomplete — check tank contents/connections")
  end
  return waterAddr, coolAddr
end

local function initTanks()
  local wa, ca = loadTankCfg()
  if wa and ca then
    -- component.proxy returns nil (not an error) for unknown addresses,
    -- so pcall alone always "succeeded" — check the proxy itself.
    local pW = component.proxy(wa)
    local pC = component.proxy(ca)
    if pW and pC then
      addLog("Tank config loaded from disk")
      shared.devices.tankWater = pW
      shared.devices.tankCool  = pC
      shared.devices.tankWaterAddr = wa
      shared.devices.tankCoolAddr  = ca
      return
    end
    addLog("Saved tank addresses invalid — reprobing")
  end
  local wa2, ca2 = probeTanks()
  -- Remember the addresses even after a disconnect so a returning tank can
  -- be re-adopted (previously a reconnected tank was never picked back up).
  shared.devices.tankWaterAddr = wa2
  shared.devices.tankCoolAddr  = ca2
  if wa2 then shared.devices.tankWater = component.proxy(wa2) end
  if ca2 then shared.devices.tankCool  = component.proxy(ca2) end
end

-- ── Component events ──────────────────────────────────────────
local CRITICAL_ADDRS = {}

local function buildCriticalSet()
  CRITICAL_ADDRS = {}
  -- Use the discovered address — it may differ from CFG.REACTOR when the
  -- reactor was auto-detected.
  if shared.devices.reactorAddr then
    CRITICAL_ADDRS[shared.devices.reactorAddr] = "REACTOR"
  end
  for _, hx in ipairs(shared.devices.heatexes) do
    if hx.addr then
      CRITICAL_ADDRS[hx.addr] = "HEAT EXCHANGER " .. (hx.label or "?")
    end
  end
  for _, t in ipairs(shared.devices.turbines) do
    CRITICAL_ADDRS[t.addr] = "TURBINE " .. t.label
  end
  if shared.devices.tankWaterAddr then
    CRITICAL_ADDRS[shared.devices.tankWaterAddr] = "WATER TANK"
  end
  if shared.devices.tankCoolAddr then
    CRITICAL_ADDRS[shared.devices.tankCoolAddr] = "COOLANT TANK"
  end
end

-- Addresses currently known to be gone. Shared by the event handlers and
-- reconcileComponents() so each disconnect/reconnect is handled once.
local missing = {}

local function handleComponentRemoved(addr)
  local name = CRITICAL_ADDRS[addr]
  if not name then return end
  missing[addr] = true
  doSCRAM(name .. " DISCONNECTED")
  if addr == shared.devices.reactorAddr then
    shared.devices.reactor = nil   -- drop the stale proxy
  end
  for i, hx in ipairs(shared.devices.heatexes) do
    if hx.addr == addr then shared.devices.heatexes[i].proxy = nil end
  end
  for i, t in ipairs(shared.devices.turbines) do
    if t.addr == addr then shared.devices.turbines[i].proxy = nil end
  end
  if shared.devices.tankWater and shared.devices.tankWater.address == addr then
    shared.devices.tankWater = nil
  end
  if shared.devices.tankCool and shared.devices.tankCool.address == addr then
    shared.devices.tankCool = nil
  end
end

local function handleComponentAdded(addr)
  -- Must proxy to get GT subtype via getName()
  local ok, p = pcall(component.proxy, addr)
  if not ok or not p then return end
  missing[addr] = nil

  -- Tank returning — re-adopt it. The SCRAM from the disconnect stays
  -- latched; the operator still has to clear it.
  if addr == shared.devices.tankWaterAddr then
    shared.devices.tankWater = p
    addLog("Water tank reconnected")
    return
  elseif addr == shared.devices.tankCoolAddr then
    shared.devices.tankCool = p
    addLog("Coolant tank reconnected")
    return
  end

  -- Reactor returning (or appearing for the first time) — adopt it
  if addr == shared.devices.reactorAddr
     or (not shared.devices.reactor
         and p.getHeat and p.getMaxHeat and p.setActive) then
    shared.devices.reactor     = p
    shared.devices.reactorAddr = addr
    buildCriticalSet()
    addLog("Reactor connected: " .. addr:sub(1,8))
    return
  end

  local subtype = getSubtype(p)
  local label   = TURB_TYPES[subtype]

  if label then
    local found = false
    for i, t in ipairs(shared.devices.turbines) do
      if t.addr == addr then
        shared.devices.turbines[i].proxy = p
        addLog("Turbine " .. label .. " reconnected")
        found = true; break
      end
    end
    if not found then
      table.insert(shared.devices.turbines, {
        label=label, addr=addr, proxy=p
      })
      addLog("New turbine detected: " .. label)
      buildCriticalSet()
    end
  elseif subtype == "multimachine.heatexchanger" or
         subtype == "extremeheatexchanger" then
    local hxLabel = subtype:find("extreme") and "EHX" or "HX"
    local found = false
    for i, hx in ipairs(shared.devices.heatexes) do
      if hx.addr == addr then
        shared.devices.heatexes[i].proxy = p
        addLog((hxLabel) .. " reconnected")
        found = true; break
      end
    end
    if not found then
      table.insert(shared.devices.heatexes, {
        label=hxLabel .. #shared.devices.heatexes + 1,
        addr=addr, proxy=p, active=false, maint=false
      })
      CRITICAL_ADDRS[addr] = "HEAT EXCHANGER " .. hxLabel
      addLog("New HX detected: " .. hxLabel)
    end
  end
end

-- Poll-based backstop for the component_added/removed events. OpenOS's
-- os.sleep() pulls and discards events, so any disconnect that happened
-- during the os.sleep(0) yields inside collectAll() never reached the main
-- loop's event.pull. This checks every critical address once per tick.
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
  local r = shared.devices.reactor
  local d = shared.rxD
  if not r then d.readOk = false; return end
  -- Heat is the one reading the safety loop can't live without. If it
  -- fails, d.heat would otherwise keep its last (plausible) value and the
  -- heat SCRAM would be checking a frozen number.
  d.readOk = pcall(function() d.heat = r.getHeat() end)
  pcall(function() d.maxHeat = r.getMaxHeat()         end)
  pcall(function() d.euOut   = r.getReactorEUOutput() end)
  pcall(function() d.huOut   = r.getEmitHeat()        end)
  pcall(function() d.active  = r.producesEnergy()     end)
  if (d.maxHeat or 0) == 0 then d.maxHeat = 1 end
end

local function collectTank(proxy, dest)
  -- No tank = no reading. Report empty so the SCRAM thresholds fire
  -- instead of leaving the last value in place (which is what happened
  -- after a tank disconnect, since the handler nils the proxy).
  if not proxy then dest.stored = 0; return end
  local anyOk = false
  local function tryRead(fn)
    if pcall(fn) then anyOk = true end
  end
  tryRead(function() dest.stored = proxy.getSteamStored()   end)
  tryRead(function() dest.cap    = proxy.getSteamCapacity() end)
  if (dest.cap or 0) <= 0 then
    tryRead(function() dest.cap = proxy.getSteamMaxStored() end)
  end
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
  -- If every read failed the proxy is dead — fail safe to empty so the
  -- coolant/water SCRAM thresholds fire rather than using stale data.
  if not anyOk then dest.stored = 0 end
  if (dest.cap or 0) <= 0 then dest.cap = 1 end
end

local function collectHX()
  local anyActive = false
  local anyMaint  = false
  for _, hx in ipairs(shared.devices.heatexes) do
    if hx.proxy then
      pcall(function() hx.active = hx.proxy.isMachineActive() end)
      -- Check maintenance via sensor info
      local ok, info = pcall(hx.proxy.getSensorInformation)
      if ok and type(info) == "table" then
        for _, line in ipairs(info) do
          local cl = stripColor(line):lower()
          -- 2.9.2 heat exchangers say "Problems: N  Efficiency: ..." and
          -- never use the word maintenance. (2026-12, Claude Opus 5.5)
          local np = cl:match("problems:%s*(%d+)")
          if np then hx.maint = tonumber(np) > 0; break end
          if cl:find("maintenance", 1, true) then
            hx.maint = cl:find("needs", 1, true) ~= nil
            break
          end
        end
      end
      if hx.active then anyActive = true end
      if hx.maint  then anyMaint  = true end
    end
  end
  shared.hxD.active = anyActive
  shared.hxD.maint  = anyMaint
end

local function collectTurbines()
  -- Build into a local table, then swap atomically. The comms thread can
  -- answer a Colossus query between the os.sleep(0) yields below; if it
  -- serialized shared.turbD mid-rebuild, the packet carried a partial
  -- turbine list and the Colossus STATUS layout jumped by a row.
  -- (Vulcan already had this fix — Skala never got it.)
  local newTurbD = {}
  for _, t in ipairs(shared.devices.turbines) do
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
    os.sleep(0)  -- yield between turbines
  end
  shared.turbD = newTurbD  -- atomic swap
end

local function collectAll()
  -- Bail immediately if we're shutting down — avoids blocking the exit
  -- on GT machine calls that may be slow during server lag.
  if not shared.running then return end
  collectRx()
  if not shared.running then return end
  os.sleep(0)   -- yield between sensor reads to avoid "too long without yielding"
  collectTank(shared.devices.tankWater, shared.watD)
  if not shared.running then return end
  os.sleep(0)
  collectTank(shared.devices.tankCool,  shared.cooD)
  if not shared.running then return end
  os.sleep(0)
  collectHX()
  if not shared.running then return end
  os.sleep(0)
  collectTurbines()
  -- Push samples for trend analysis
  trendPush(trends.heat,  shared.rxD.heat    or 0)
  trendPush(trends.cool,  shared.cooD.stored or 0)
  trendPush(trends.water, shared.watD.stored or 0)
end

-- ============================================================
--  SAFETY
-- ============================================================

-- Pre-flight check: returns true if conditions allow reactor start.
-- Used by both processCommands and runAuto.
local function canStart()
  if not shared.devices.reactor then
    addLog("Cannot start — no reactor detected")
    return false
  end
  if #shared.devices.turbines == 0 then
    addLog("Cannot start — no turbines detected")
    return false
  end
  if #shared.devices.heatexes == 0 then
    addLog("Cannot start — HX not detected")
    return false
  end
  if not shared.devices.tankWater or not shared.devices.tankCool then
    addLog("Cannot start — coolant/water tank missing")
    return false
  end
  -- Pre-flight: refuse a start that the safety loop would SCRAM on the very
  -- next tick anyway (start → SCRAM flapping, and a pointless log entry).
  local d = shared.rxD
  if (d.heat or 0) / math.max(d.maxHeat or 1, 1) >= CFG.HEAT_SCRAM_F then
    addLog("Cannot start — reactor heat above SCRAM limit")
    return false
  end
  if (shared.cooD.stored or 0) <= CFG.COOL_SCRAM_L then
    addLog("Cannot start — coolant below SCRAM limit")
    return false
  end
  if (shared.watD.stored or 0) <= CFG.WATER_SCRAM_L then
    addLog("Cannot start — water below SCRAM limit")
    return false
  end
  return true
end

local function runSafety()
  -- Idle housekeeping. Both of these used to be reset only *inside* the
  -- "reactor running" branch, so they kept whatever value they had when the
  -- reactor stopped: a stale no-output timer false-SCRAMed the next start,
  -- and the UI showed the last "SCRAM in ~Ns" trend forever.
  if not rxRunning() then
    shared._noOutputSince = nil
    checkTrends()   -- not running -> resets shared.trends
  end

  -- 1. Computer power (always, first priority)
  local pwr = computer.energy() / computer.maxEnergy()
  if pwr < 0.80 then
    doSCRAM(("COMPUTER POWER LOW: %.0f%%"):format(pwr * 100))
    return
  end

  -- 2. Critical device presence (always — prevents blind operation)
  if not shared.devices.reactor then
    doSCRAM("NO REACTOR DETECTED")
    return
  end
  if #shared.devices.turbines == 0 then
    doSCRAM("NO TURBINES DETECTED")
    return
  end
  if #shared.devices.heatexes == 0 then
    doSCRAM("NO HEAT EXCHANGER DETECTED")
    return
  end

  -- Always keep reactor commanded off while SCRAMed
  if shared.scram then rxSet(false); return end

  -- 3-7: Only while reactor is on (commanded OR actually producing)
  if rxRunning() then
    -- 2b. Sensor loss. Stale readings look healthy, so treat "can't read"
    -- as a fault rather than trusting the last value.
    if not shared.rxD.readOk then
      doSCRAM("REACTOR SENSOR READ FAILED"); return
    end
    if not shared.devices.tankWater or not shared.devices.tankCool then
      doSCRAM("COOLANT/WATER TANK MISSING"); return
    end

    -- 3. Turbine operational status
    for _, t in ipairs(shared.devices.turbines) do
      if not t.proxy then
        doSCRAM("TURBINE " .. t.label .. " PROXY LOST"); return
      end
      local allowed = false
      pcall(function() allowed = t.proxy.isWorkAllowed() end)
      if not allowed then
        doSCRAM("TURBINE " .. t.label .. " FAULT"); return
      end
    end

    -- 4. HX operational status
    for _, hx in ipairs(shared.devices.heatexes) do
      if not hx.proxy then
        doSCRAM("HEATEX " .. (hx.label or "?") .. " PROXY LOST"); return
      end
      local hxOk = false
      pcall(function() hxOk = hx.proxy.isWorkAllowed() end)
      if not hxOk then
        doSCRAM("HEATEX " .. (hx.label or "?") .. " FAULT"); return
      end
    end

    -- 5. Heat
    local d  = shared.rxD
    local hf = d.heat / d.maxHeat
    if hf >= CFG.HEAT_SCRAM_F then
      doSCRAM(("HEAT %.0f/%.0f (%.0f%%)"):format(d.heat, d.maxHeat, hf*100))
      return
    end

    -- 5b. Reactor on but no heat/output — server restart artefact.
    -- Grace period 30s. huOut is included because a well-cooled fluid
    -- reactor can legitimately sit at 0 hull heat with 0 EU output (fluid
    -- mode emits heat, not EU) — checking only heat+EU could false-SCRAM it.
    if (d.heat or 0) == 0 and (d.euOut or 0) == 0 and (d.huOut or 0) == 0 then
      if not shared._noOutputSince then
        shared._noOutputSince = computer.uptime()
      elseif (computer.uptime() - shared._noOutputSince) > 30 then
        doSCRAM("NO OUTPUT — POSSIBLE RESTART ARTEFACT")
        shared._noOutputSince = nil
        return
      end
    else
      shared._noOutputSince = nil
    end

    -- 6. Coolant
    if shared.cooD.stored <= CFG.COOL_SCRAM_L then
      doSCRAM(("COOLANT LOW: %s"):format(fmtL(shared.cooD.stored)))
      return
    end

    -- 7. Water
    if shared.watD.stored <= CFG.WATER_SCRAM_L then
      doSCRAM(("D.WATER LOW: %s"):format(fmtL(shared.watD.stored)))
      return
    end

    -- Soft warnings (rate-limited to avoid log spam)
    local hf2 = shared.rxD.heat / shared.rxD.maxHeat
    if hf2 >= CFG.HEAT_WARN_F then
      warnLog("heat", ("WARN heat %.1f%%"):format(hf2 * 100))
    end
    if shared.cooD.stored <= CFG.COOL_WARN_L then
      warnLog("cool", "WARN coolant low: " .. fmtL(shared.cooD.stored))
    end
    if shared.watD.stored <= CFG.WATER_WARN_L then
      warnLog("water", "WARN water low: " .. fmtL(shared.watD.stored))
    end
    for i, t in ipairs(shared.turbD) do
      local lbl = shared.devices.turbines[i] and
        shared.devices.turbines[i].label or tostring(i)
      if t.maint then
        warnLog("maint"..i, "WARN turbine " .. lbl .. " needs maintenance")
      end
      -- BLADE_WARN/BLADE_CRIT were defined but only coloured the UI.
      if (t.blades or 100) < CFG.BLADE_CRIT then
        warnLog("blade"..i, ("WARN turbine %s rotor at %.0f%%"):format(
          lbl, t.blades))
      end
    end

    -- Trend analysis — catches slow degradation before hard limits
    checkTrends()
  end
end

-- ============================================================
--  COMMAND PROCESSING
-- ============================================================
local function processCommands()
  while #shared.commands > 0 do
    local entry = table.remove(shared.commands, 1)
    -- Entries are plain strings, except setcfg which carries key/val
    local cmd = type(entry) == "table" and entry.cmd or entry
    if cmd == "start" then
      if shared.scram then
        addLog("Cannot start — SCRAM active")
      elseif canStart() then
        shared._noOutputSince = nil   -- fresh grace period for this start
        rxSet(true); addLog("MANUAL: START")
      end
      -- canStart() logs its own reason if false
    elseif cmd == "stop"   then rxSet(false); addLog("MANUAL: STOP")
    elseif cmd == "scram"  then doSCRAM("MANUAL SCRAM")
    elseif cmd == "clr"    then clearSCRAM()
    elseif cmd == "setcfg" and type(entry) == "table" then
      applySetcfg(entry.key, entry.val)
    elseif cmd == "auto"   then
      shared.mode = "AUTO"
      addLog("Mode → AUTO")
      fileLog("Mode → AUTO")
    elseif cmd == "manual" then
      shared.mode = "MANUAL"; rxSet(false)
      addLog("Mode → MANUAL")
      fileLog("Mode → MANUAL")
    end
  end
end

-- ============================================================
--  NETWORK COMMS (only when CFG.NET_ENABLED)
-- ============================================================
local function buildStatePacket()
  local s = shared
  -- euOut for a fluid reactor is the sum of turbine electrical outputs,
  -- NOT s.rxD.euOut (which is the reactor's internal heat→EU equivalent
  -- and is near-zero / irrelevant from Colossus's perspective).
  local euOut = 0
  for _, td in ipairs(s.turbD) do
    euOut = euOut + (td.eu or 0)
  end
  local pkt = {
    type="state", id=CFG.NODE_ID, ntype="fission", ver=1, pver=PVER, plabel=PLABEL,
    -- update/comms status for Colossus's NODES tab (2026-12, Claude Opus 5.5)
    pkg="skala", box=computer.address(), direct=netDirect(), pnext=(hook and hook.target and hook.target()) or nil,
    scram=s.scram, smsg=s.smsg, mode=s.mode, rxOn=s.rxOn,
    heat=s.rxD.heat, maxHeat=s.rxD.maxHeat,
    euOut=euOut, huOut=s.rxD.huOut,
    hxOn=s.hxD.active,
    cool  = { stored=s.cooD.stored, cap=s.cooD.cap },
    water = { stored=s.watD.stored, cap=s.watD.cap },
    turb  = {},
    thr   = {},
  }
  -- Report remotely-tunable thresholds so Colossus can display/edit them
  for k in pairs(SETTABLE) do pkt.thr[k] = CFG[k] end
  for i, td in ipairs(s.turbD) do
    local def = s.devices.turbines[i]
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

-- Recently executed command sequence numbers, per sender. Entries expire
-- after 60s so a restarted Colossus (whose counter starts over) isn't
-- mistaken for a retry; the command name is part of the key for the same
-- reason.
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
  local modem = component.modem
  if not modem then addLog("NET: no modem"); return end
  modem.open(CFG.MODEM_PORT)
  -- Stream log lines to Colossus (rendered in its LOG tab)
  netLogTx = function(m)
    netOut(modem, CFG.MODEM_PORT, serial.serialize({
      type="log", id=CFG.NODE_ID, ver=1, msg=m,
    }))
  end
  local th = require("thread")
  th.create(function()
   -- Guarded: Ctrl+Alt+C raises "interrupted" in whichever thread happens to
   -- be waiting. If that was this one, comms used to die silently while the
   -- reactor kept running unreachable. Any death here now shuts Skala down.
   local okC, errC = pcall(function()
    local lastHello = 0
    while shared.running do
      local now = computer.uptime()
      if now - lastHello >= CFG.HELLO_S then
        lastHello = now
        pcall(netOut, modem, CFG.MODEM_PORT, serial.serialize({
          type="hello", id=CFG.NODE_ID, ntype="fission", ver=1
        }))
      end
      local ev, _, remote, port, _, data = event.pull(0.5, "modem_message")
      if ev and port == CFG.MODEM_PORT and data then
        local ok, pkt = pcall(serial.unserialize, data)
        if ok and type(pkt) == "table" and pkt.id == CFG.NODE_ID then
          noteColossus(remote, pkt)
          if pkt.type == "query" then
            pcall(modem.send, remote, CFG.MODEM_PORT,
              serial.serialize(buildStatePacket()))
          elseif pkt.type == "cmd" and pkt.cmd then
            -- Block remote start while in MANUAL mode — local operator
            -- has taken control. All other commands (stop, scram, mode
            -- changes, clr) are still honored remotely.
            local ok, err = true, nil
            if isDuplicate(remote, pkt) then
              -- Colossus retried because our ack was lost. Re-ack but don't
              -- run it twice (a repeated "clr" could clear a fresh SCRAM).
            elseif pkt.cmd == "start" and shared.mode == "MANUAL" then
              ok, err = false, "MANUAL mode"
              addLog("NET: remote start rejected — MANUAL mode")
            elseif pkt.cmd == "setcfg" then
              table.insert(shared.commands,
                { cmd="setcfg", key=pkt.key, val=pkt.val })
            else
              table.insert(shared.commands, pkt.cmd)
            end
            -- Ack receipt so Colossus can stop retrying this command
            pcall(modem.send, remote, CFG.MODEM_PORT, serial.serialize({
              type="ack", id=CFG.NODE_ID, ver=1,
              cmd=pkt.cmd, seq=pkt.seq, ok=ok, err=err,
            }))
          end
        end
      end
    end
   end)
   if not okC and shared.running then
     fileLog("COMMS THREAD DIED: " .. tostring(errC))
     shared.running = false
   end
  end):detach()
  addLog("NET: comms online on port " .. CFG.MODEM_PORT)
end

-- ============================================================
--  MAIN CONTROLLER LOOP
-- ============================================================

findReactor()

if shared.devices.reactor then
  pcall(function() shared.rxOn = shared.devices.reactor.producesEnergy() end)
  if shared.rxOn then addLog("WARN: reactor already ON at startup") end
end

loadOverrides()   -- apply any remotely-set thresholds saved on disk
scanComponents()
initTanks()
buildCriticalSet()
startComms()

shared.ready = true
addLog("Controller online")
fileLog("=== SKALA controller started ===")

while shared.running do
  local deadline = computer.uptime() + CFG.TICK_S

  reconcileComponents()
  collectAll()
  runSafety()
  -- Shutdown may have begun while collectAll() was yielding. The launcher
  -- has already commanded the reactor off by then, so a queued "start"
  -- (a late Colossus auto-start, a START tap just before EXIT) must not
  -- run: it used to switch the reactor back on with nobody left watching.
  if not shared.running then break end
  processCommands()

  -- Bifrost: stop for an update only while the reactor is off and nothing
  -- is queued. Tell Colossus first so it doesn't raise LOST or auto-start.
  if hook then
    local rxActive = shared.rxD and shared.rxD.active
    local idle = not shared.rxOn and not rxActive and #shared.commands == 0
    if hook.poll(idle) == "update" then
      if component.isAvailable("modem") then
        pcall(component.modem.broadcast, CFG.MODEM_PORT, serial.serialize({
          type="maint", id=CFG.NODE_ID, ver=1, secs=300, to=hook.target() }))
      end
      addLog("Stopping for update (Bifrost)")
      fileLog("Stopping for update to v" .. tostring(hook.target()))
      hook.beginUpdateExit({ mode=shared.mode, scram=shared.scram, smsg=shared.smsg })
      shared.running = false
      break
    end
  end

  local rem = deadline - computer.uptime()
  if rem > 0 then
    -- NOTE: event.pull takes ONE event-name pattern; extra strings filter
    -- the event's *arguments*, so pull(rem, "component_removed",
    -- "component_added") never matched anything. "component_" is a Lua
    -- pattern prefix that matches both added and removed events.
    local ev, addr = event.pull(rem, "component_")
    if ev == "component_removed" then
      handleComponentRemoved(addr)
    elseif ev == "component_added" then
      handleComponentAdded(addr)
    end
  end
end

-- Last word belongs to the controller: drop anything still queued and
-- command the reactor off ourselves rather than relying on the launcher.
shared.commands = {}
rxSet(false)

addLog("Controller shutdown")
fileLog("=== SKALA controller stopped ===")
