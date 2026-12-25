-- ============================================================
-- colossus  —  COLOSSUS v2.0  LAUNCHER
-- GT:NH  ·  OpenComputers  ·  Power Grid Master
-- ============================================================
-- INSTALL:  /usr/bin/colossus  (no extension)
-- Run:  colossus
-- Autostart:  add 'colossus' to /home/.shrc
--
-- THREAD MAP:
--   control  (detached) — auto control, supercap, alerts
--   comms    (detached) — modem, protocol, node discovery
--   stats    (detached) — disk persistence, ring buffer
--   watchdog (detached) — monitors control thread
--   ui/init  (foreground) — display and input
--
-- All threads share state via /usr/lib/colossus/shared.lua
-- ============================================================

local ARGS     = { ... }
local computer = require("computer")
local event    = require("event")
local os       = require("os")
local thread   = require("thread")

local LIB = "/usr/lib/colossus/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. LIB .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end

-- ============================================================
--  RESET SHARED STATE
-- Reset all fields on every run to clear stale module cache.
-- ============================================================
local shared = require("shared")
shared.nodes      = {}
shared.order      = {}
shared.cap        = { stored=0, cap=1, pct=0, inn=0, out=0, net=0, online=false }
shared.stats      = {
  raw={ t={}, net={}, inn={}, out={} },  maxRaw=900,  -- columns, see control.lua
  summary={}, maxSumm=96,
  hourly={},  maxHourly=168,
  daily={},   maxDaily=30,
  peakIn=1, peakOut=1, peakNet=1,
}
shared.alerts     = {}
shared.alertSeq   = 0
shared.ui         = {
  tab="NODES", selected=nil, scroll=0, logScroll=0,
  logFilter="ALL", logSrc="ALL", nodeSort="priority",
  statsRange="15M", dirty=true,
}
shared.log        = {}
shared.commands   = {}
shared.running    = true
shared.ready      = false
shared.heartbeat  = 0        -- updated each control tick; watchdog checks staleness
shared.autoEnabled = true

-- ============================================================
--  EMERGENCY SHUTDOWN
-- ============================================================
local function emergencyOff()
  -- SCRAM all known nodes on abnormal exit
  local ok, serial = pcall(require, "serialization")
  local ok2, comp  = pcall(require, "component")
  if not ok or not ok2 then return end
  local modem = comp.modem
  if not modem then return end
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    if n and n.modemAddr then
      pcall(modem.send, n.modemAddr, 1337,
        serial.serialize({ type="cmd", id=id, cmd="scram", ver=1, from="colossus" }))
    end
  end
end

-- ============================================================
--  START THREADS
-- ============================================================
local function startThread(name, file)
  local t = thread.create(function()
    local ok, err = pcall(require, file)
    if not ok then
      if tostring(err):find("interrupted", 1, true) then
        -- Ctrl+Alt+C landed in this thread: that's an exit request, not a
        -- crash. (Left alone, a dead control thread made the watchdog
        -- SCRAM every node 15-30s later.)
        shared.running = false
      else
        io.stderr:write("[COLOSSUS] Thread " .. name ..
          " failed: " .. tostring(err) .. "\n")
      end
    end
  end)
  t:detach()
  return t
end

table.insert(shared.log, 1, {t=0, msg="COLOSSUS started", level="INFO"})

startThread("control", "control")
startThread("comms",   "comms")
startThread("stats",   "stats")

-- Watchdog: detects if control thread dies after startup and SCRAMs.
-- Uses shared.heartbeat (written each tick) rather than shared.ready,
-- which is set once and never cleared, making the old flag-based check
-- unable to detect mid-run crashes.
local WATCHDOG_TIMEOUT = 15  -- seconds of silence before SCRAM
thread.create(function()
 local okW = pcall(function()
  os.sleep(5)
  -- Wait until control thread has checked in at least once
  while shared.running and not shared.ready do
    os.sleep(1)
  end
  if not shared.running then return end

  while shared.running do
    os.sleep(WATCHDOG_TIMEOUT)
    if not shared.running then return end
    local age = computer.uptime() - (shared.heartbeat or 0)
    if age > WATCHDOG_TIMEOUT then
      io.stderr:write("[COLOSSUS] Watchdog: no heartbeat for " ..
        math.floor(age) .. "s — SCRAMing\n")
      emergencyOff()
      shared.running = false
      return
    end
  end
 end)
 -- Ctrl+Alt+C landed in the watchdog itself: exit rather than run unwatched.
 if not okW then shared.running = false end
end):detach()

-- ============================================================
--  WAIT FOR CONTROL THREAD
-- ============================================================
-- Boot splash (2026-12, Claude Opus 5.5): fills the wait for the control
-- thread with a show and live status. Threads are already running, so this
-- never delays grid control. Any key skips; --nosplash turns it off.
do
  local okS, splash = pcall(require, "ui/splash")
  if okS and splash.wanted(ARGS) then
    local okR, errR = pcall(splash.run, shared)
    if not okR then io.stderr:write("[COLOSSUS] splash: " .. tostring(errR) .. "\n") end
  end
  package.loaded["ui/splash"] = nil
end

local waited = 0
while not shared.ready and waited < 10 do
  os.sleep(0.1)
  waited = waited + 0.1
end

if not shared.ready then
  io.stderr:write("[COLOSSUS] Control thread failed to start within 10s\n")
  io.stderr:write("[COLOSSUS] Continuing anyway — check /tmp/colossus.err\n")
end

-- ============================================================
--  RUN UI (foreground)
-- ============================================================
local uiOk, uiErr = pcall(require, "ui/init")

-- ============================================================
--  SHUTDOWN
-- ============================================================
shared.running = false
-- Note: node commands (stop/scram) were sent by the UI exit prompt.
-- emergencyOff() is only called if the UI crashed (uiOk = false).
if not uiOk then
  -- The UI draws into an off-screen buffer; give the GPU back to the screen
  -- so the shell (and the error below) is visible.
  pcall(function()
    local g = require("component").gpu
    if g.setActiveBuffer then g.setActiveBuffer(0) end
    if g.freeAllBuffers  then g.freeAllBuffers()   end
  end)
  emergencyOff()
  io.stderr:write("[COLOSSUS] UI error: " .. tostring(uiErr) .. "\n")
end

-- Clear module cache for clean next run
package.loaded["shared"]   = nil
package.loaded["control"]  = nil
package.loaded["comms"]    = nil
package.loaded["stats"]    = nil
package.loaded["ui/init"]  = nil
package.loaded["ui/nodes"] = nil
package.loaded["ui/status"]= nil
package.loaded["ui/config"]= nil
package.loaded["ui/stats_tab"] = nil
package.loaded["ui/log"]      = nil
package.loaded["colossus_comms"] = nil
