-- ============================================================
-- skala.lua  —  SKALA v3.0  launcher
-- Run from OpenOS shell: skala
-- For autostart add to /home/.shrc:  skala
-- ============================================================

local src = "/usr/lib/skala/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. src .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end

local component = require("component")
local computer  = require("computer")
local thread    = require("thread")
local event     = require("event")
local os        = require("os")

local shared = require("shared")

-- Reset shared state on every run.
-- Without this, the Lua module cache keeps stale state from the
-- previous run, causing the program to exit immediately on relaunch
-- without rebooting the computer.
shared.running  = true
shared.ready    = false
shared.scram    = true
shared.smsg     = "BOOT SCRAM"
shared.rxOn     = false
shared.mode     = "MANUAL"
shared.log      = {}
shared.commands = {}
shared.turbD    = {}
shared.trends   = {
  heat  = { rate=0, scramIn=nil },
  cool  = { rate=0, scramIn=nil },
  water = { rate=0, scramIn=nil },
}
shared.devices  = {
  reactor     = nil,
  reactorAddr = nil,
  heatexes    = {},
  turbines    = {},
  tankWater   = nil,
  tankCool    = nil,
}
shared.rxD  = { heat=0, maxHeat=1, euOut=0, huOut=0, active=false }
shared.watD = { stored=0, cap=1 }
shared.cooD = { stored=0, cap=1 }
shared.hxD  = { active=false, maint=false }
shared._noOutputSince = nil

local WATCHDOG_INTERVAL = 2.0

-- ── Emergency reactor off ─────────────────────────────────────
-- Called on any fatal exit path regardless of controller state.
local function emergencyOff()
  local r = shared.devices and shared.devices.reactor
  if r then pcall(r.setActive, false) end
  -- Also try via CFG address in case shared devices aren't populated
  local ok, cfg = pcall(require, "controller_cfg")
  if ok and cfg and cfg.REACTOR then
    local ok2, p = pcall(component.proxy, cfg.REACTOR)
    if ok2 and p then pcall(p.setActive, false) end
  end
end

-- ── Main ──────────────────────────────────────────────────────
local ok, err = xpcall(function()

  -- 1. Load and start controller thread
  local ctrlFn, ctrlErr = loadfile(src .. "controller.lua")
  if not ctrlFn then
    error("Cannot load controller.lua: " .. tostring(ctrlErr))
  end

  local ctrlThread = thread.create(ctrlFn)
  ctrlThread:detach()

  -- 2. Wait for controller to signal ready (up to 5s)
  local deadline = computer.uptime() + 5.0
  while not shared.ready and computer.uptime() < deadline do
    os.sleep(0.1)
  end
  if not shared.ready then
    error("Controller did not become ready — check controller.lua")
  end

  -- 3. Watchdog thread — SCRAMs and halts if controller dies
  thread.create(function()
    -- pcall: a Ctrl+Alt+C can land in this thread; without the guard the
    -- watchdog itself would vanish silently.
    local okW = pcall(function()
      while shared.running do
        os.sleep(WATCHDOG_INTERVAL)
        if ctrlThread:status() == "dead" and shared.running then
          shared.scram   = true
          shared.smsg    = "WATCHDOG: CONTROLLER DIED"
          shared.running = false
          emergencyOff()
          io.stderr:write("WATCHDOG: controller thread died — halting\n")
        end
      end
    end)
    if not okW and shared.running then
      shared.running = false
      emergencyOff()
    end
  end):detach()

  -- 4. UI or headless wait
  -- If no GPU/screen is attached, skip the UI and just keep the controller
  -- running. Colossus handles display and alerts remotely; the local screen
  -- is redundant once NET_ENABLED = true.
  if component.isAvailable("gpu") and component.isAvailable("screen") then
    local uiFn, uiErr = loadfile(src .. "ui.lua")
    if not uiFn then
      error("Cannot load ui.lua: " .. tostring(uiErr))
    end
    local uiOk, uiErr = xpcall(uiFn, function(e)
      return tostring(e) .. "\n" .. debug.traceback()
    end)
    if not uiOk then
      -- The UI draws into an off-screen buffer. If it crashes, hand the
      -- GPU back to the screen or the shell (and this error) is invisible.
      pcall(function()
        local g = component.gpu
        if g.setActiveBuffer then g.setActiveBuffer(0) end
        if g.freeAllBuffers  then g.freeAllBuffers()   end
      end)
      error(uiErr, 0)
    end
  else
    io.write("No GPU/screen detected — running headless.\n")
    io.write("Managed remotely via Colossus. Ctrl+C to exit.\n")
    -- Ctrl+C arrives as an "interrupted" *event*, and os.sleep() throws
    -- events away, so the promise above was never kept. Listen for it.
    local function onInterrupt() shared.running = false end
    event.listen("interrupted", onInterrupt)
    local okW, errW = pcall(function()
      while shared.running do os.sleep(1) end
    end)
    event.ignore("interrupted", onInterrupt)   -- even after Ctrl+Alt+C
    if not okW then error(errW, 0) end
  end

  -- 5. Clean shutdown
  shared.running = false
  emergencyOff()

end, function(e)
  -- tostring(): error objects aren't always strings; concat would throw
  -- inside the handler and mask the original error.
  return tostring(e) .. "\n" .. debug.traceback()
end)

-- ── Fallback to OpenOS shell ──────────────────────────────────
-- shared.running and emergencyOff already handled inside xpcall block on
-- clean exit; only call again here if xpcall itself threw.
shared.running = false
if not ok then
  emergencyOff()
end

if not ok then
  io.stderr:write("\nSKALA FATAL ERROR:\n" .. tostring(err) .. "\n")
  io.stderr:write("Reactor commanded OFF. Returning to shell.\n\n")
end
-- Falls through to OpenOS shell naturally.
