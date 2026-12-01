-- ============================================================
-- shared.lua  —  COLOSSUS v2.0
-- Namespaced shared state between all threads and UI modules.
-- All modules require() this — Lua module cache gives same table.
-- ============================================================

local S = {

  -- ── Node registry ─────────────────────────────────────────
  -- Keyed by node id. Each entry:
  -- { id, ntype, modemAddr, lastSeen, state, cfg, dead, group }
  nodes = {},
  order = {},   -- ordered list of ids sorted by priority

  -- ── Supercap data (control thread writes) ─────────────────
  cap = {
    stored=0, cap=1, pct=0, inn=0, out=0, net=0, online=false,
  },

  -- ── Power stats (stats thread writes) ─────────────────────
  stats = {
    -- Raw buffer: last 15 minutes at 1 sample/tick, stored as columns
    -- (raw.net[i], raw.inn[i], ...) to save RAM — see control.lua
    raw      = { t={}, net={}, inn={}, out={} },
    maxRaw   = 900,       -- 15min * 60s
    -- Pre-computed summaries, partitioned by bucket type.
    -- All written to disk with a 'bucket' column; loaded back on boot.
    summary  = {},        -- 15M  { t, net_avg, net_min, net_max, in_avg, out_avg }
    hourly   = {},        -- 1H   same shape
    daily    = {},        -- 1D   same shape
    maxSumm  = 96,        -- 24h of 15-min blocks
    maxHourly = 168,      -- 7 days of hourly blocks
    maxDaily  = 30,       -- 30 daily blocks
    -- Peak values for graph scaling
    peakIn  = 1,
    peakOut = 1,
    peakNet = 1,
  },

  -- ── Active alerts (control thread writes) ─────────────────
  -- Each entry: { id, type, node_id, msg, time, beepDone }
  -- Auto-cleared when condition resolves at source.
  alerts = {},
  alertSeq = 0,   -- incrementing ID for dedup

  -- ── UI state (ui thread writes) ───────────────────────────
  ui = {
    tab        = "NODES",   -- "NODES"|"STATUS"|"CONFIG"|"STATS"|"LOG"
    selected   = nil,       -- selected node id
    scroll     = 0,         -- node list scroll offset
    logScroll  = 0,         -- log tab scroll offset
    logFilter  = "ALL",     -- "ALL"|"WARN+"|"AUTO"|"CRIT"
    statsRange = "15M",     -- "15M"|"1H"|"1D"
    nodeSort   = "priority", -- "priority"|"alpha"|"group"
    dirty      = true,      -- force full redraw on next frame
  },

  -- ── System event log (all threads write, ring buffer) ─────
  -- Each entry: { t=uptime, msg="...", level="INFO|WARN|CRIT|AUTO|CMD" }
  log    = {},
  maxLog = 500,

  -- ── Real-time reference (stats thread writes after UTC fetch) ─
  -- { date="2026-06-06", hms="14:23:45", at=uptime }
  -- UI derives current time as hms + (uptime - at).
  utcRef = nil,

  -- ── Lifecycle ─────────────────────────────────────────────
  running = true,
  ready   = false,   -- set by control thread after first poll

  -- ── Command queue (ui writes, control reads) ───────────────
  commands = {},     -- { id, cmd } pairs
}

return S
