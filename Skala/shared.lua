-- ============================================================
-- shared.lua  —  SKALA v3.0
-- Shared IPC table between controller and UI threads.
-- Reset on every run by skala.lua to clear module cache.
-- ============================================================

local S = {
  -- ── Control state ────────────────────────────────────────
  mode    = "MANUAL",
  scram   = true,
  smsg    = "BOOT SCRAM",
  rxOn    = false,
  alarmHi = false,

  -- ── Sensor data (controller writes) ──────────────────────
  rxD  = { heat=0, maxHeat=1, euOut=0, huOut=0, active=false },
  watD = { stored=0, cap=1 },
  cooD = { stored=0, cap=1 },
  hxD  = { active=false, maint=false },

  -- ── Component registry (controller writes) ────────────────
  devices = {
    reactor    = nil,
    heatexes   = {},    -- { proxy, addr, label, active, maint }
    turbines   = {},    -- { proxy, addr, label, eu, blades, speed, maint, active }
    tankWater  = nil,
    tankCool   = nil,
  },

  -- ── Commands (UI writes, controller reads) ─────────────────
  commands = {},

  -- ── Log (controller writes, max 30 entries) ───────────────
  log = {},

  -- ── Trend data (controller writes) ────────────────────────
  trends = {
    heat  = { rate=0, scramIn=nil },
    cool  = { rate=0, scramIn=nil },
    water = { rate=0, scramIn=nil },
  },

  -- ── Lifecycle ─────────────────────────────────────────────
  running = true,
  ready   = false,

  -- ── Internal (controller uses) ────────────────────────────
  _noOutputSince = nil,
}

return S
