-- ============================================================
-- ui/log.lua  —  COLOSSUS v2.1
-- [LOG] tab — active alerts + scrollable system event log.
-- Alerts: CLEAR ALL button, per-alert DISMISS.
-- Log:    scrollable ring buffer, colour-coded by level.
--         Level filter buttons; real-time timestamps via utcRef.
-- ============================================================

local computer = require("computer")
local math     = require("math")

local M = {}
local shared, C, W, H, CONTENT_Y, CONTENT_H
local sfg, sbg, gs, rpad, lpad, GP

function M.init(deps)
  shared=deps.shared; C=deps.C; W=deps.W; H=deps.H
  CONTENT_Y=deps.CONTENT_Y; CONTENT_H=deps.CONTENT_H
  sfg=deps.sfg; sbg=deps.sbg; gs=deps.gs; GP=deps.GP
  rpad=deps.rpad; lpad=deps.lpad
end

-- Max alert rows shown before "…and N more" overflow
local MAX_ALERT_ROWS = 6

-- Level → colour mapping
local function levelColor(level)
  if level == "CRIT" then return C.crit
  elseif level == "WARN" then return C.warn
  elseif level == "AUTO" then return C.title
  elseif level == "CMD"  then return C.sel_fg
  else                        return C.muted end
end

-- Derive a wall-clock timestamp from utcRef + uptime offset.
-- Returns "HH:MM:SS" if we have a real-time reference, otherwise "  +Xh Ym" or "+XXm".
local function fmtTimestamp(t)
  t = math.floor(t or 0)
  local ref = shared.utcRef
  if ref and ref.hms then
    -- Parse reference HMS into seconds-since-midnight
    local rh, rm, rs = ref.hms:match("(%d+):(%d+):(%d+)")
    if rh then
      local refSec = tonumber(rh)*3600 + tonumber(rm)*60 + tonumber(rs)
      local delta  = t - (ref.at or 0)
      local absSec = (refSec + math.floor(delta)) % 86400
      local h = math.floor(absSec / 3600)
      local m = math.floor((absSec % 3600) / 60)
      local s = absSec % 60
      return ("%02d:%02d:%02d"):format(h, m, s)
    end
  end
  -- No UTC ref: show uptime as +HHhMM or +MMmSS
  local h = math.floor(t / 3600)
  local m = math.floor((t % 3600) / 60)
  local s = t % 60
  if h > 0 then
    return ("+%dh%02dm"):format(h, m)
  else
    return ("  +%02dm%02ds"):format(m, s)
  end
end

-- Filter levels for each mode
local FILTER_PASS = {
  ALL    = { INFO=true, WARN=true, CRIT=true, AUTO=true, CMD=true },
  ["WARN+"] = { WARN=true, CRIT=true, CMD=true },
  AUTO   = { AUTO=true, CMD=true },
  CRIT   = { CRIT=true },
}
local FILTERS     = { "ALL", "WARN+", "AUTO", "CRIT" }

local function passesFilter(entry)
  local f = shared.ui.logFilter or "ALL"
  local pass = FILTER_PASS[f]
  if not (pass and pass[entry.level or "INFO"]) then return false end
  -- Source filter: entries with src are node logs; nil src = master
  local src = shared.ui.logSrc or "ALL"
  if src == "ALL" then return true end
  if src == "MASTER" then return entry.src == nil end
  return entry.src == src
end

-- ============================================================
--  CLICKABLE REGIONS  (rebuilt each draw)
-- ============================================================
local logBtns = {}

-- ============================================================
--  DRAW
-- ============================================================
function M.draw()
  logBtns = {}
  local y = CONTENT_Y
  local maxY = CONTENT_Y + CONTENT_H

  -- ── Active Alerts header ────────────────────────────────────
  sbg(C.hdr) sfg(C.title) GP.fill(1, y, W, 1, " ")
  local ac = #shared.alerts
  gs(2, y, ("ACTIVE ALERTS (%d)"):format(ac))

  if ac > 0 then
    sbg(0x3a0000) sfg(C.scf)
    gs(W-16, y, " [ CLEAR ALL ] ")
    table.insert(logBtns, { x=W-16, y=y, w=15, key="clearall" })
  end
  sbg(C.bg); y = y + 1

  -- ── Per-alert rows ──────────────────────────────────────────
  if ac == 0 then
    sfg(C.dim) gs(2, y, rpad("No active alerts.", W-2)); y = y + 1
  else
    local shown = math.min(ac, MAX_ALERT_ROWS)
    for i = 1, shown do
      local a = shared.alerts[i]
      if y >= maxY then break end
      local acol = (a.atype == "SCRAM" or a.atype == "LOST") and C.crit or C.warn
      sbg(a.atype == "SCRAM" and 0x1a0505 or C.bg)
      sfg(acol)
      gs(2, y, rpad(("[%s]"):format(a.atype or "?"), 14))
      sfg(C.fg)
      gs(16, y, rpad(a.msg or "", W-30))
      sbg(C.btn_bg) sfg(C.dim)
      gs(W-14, y, " [DISMISS] ")
      table.insert(logBtns, { x=W-14, y=y, w=11, key="dismiss", alertId=a.id })
      sbg(C.bg); y = y + 1
    end

    if ac > MAX_ALERT_ROWS then
      sfg(C.dim)
      gs(2, y, rpad(("  …and %d more"):format(ac - MAX_ALERT_ROWS), W-2))
      y = y + 1
    end
  end

  -- ── Separator ───────────────────────────────────────────────
  if y < maxY then
    sfg(C.border) sbg(C.bg) gs(1, y, ("─"):rep(W)); y = y + 1
  end

  -- ── System Log header + filter buttons ──────────────────────
  if y < maxY then
    sbg(C.hdr) sfg(C.title) GP.fill(1, y, W, 1, " ")
    local logCount = #shared.log
    gs(2, y, ("SYSTEM LOG  (%d)"):format(logCount))

    -- Filter buttons
    local bx = 22
    local curFilter = shared.ui.logFilter or "ALL"
    for _, f in ipairs(FILTERS) do
      local active = (curFilter == f)
      sbg(active and C.btn_hi or C.hdr)
      sfg(active and C.sel_fg or C.dim)
      local lbl = " " .. f .. " "
      gs(bx, y, lbl)
      table.insert(logBtns, { x=bx, y=y, w=#lbl, key="filter", filter=f })
      bx = bx + #lbl + 1
    end

    -- Timestamp mode hint
    sbg(C.hdr) sfg(C.dim)
    local hint = shared.utcRef and "UTC" or "uptime"
    gs(W-8, y, hint)
    sbg(C.bg); y = y + 1
  end

  -- ── Source filter row (master + per-node) ───────────────────
  if y < maxY then
    sbg(C.hdr) sfg(C.dim) GP.fill(1, y, W, 1, " ")
    gs(2, y, "SRC:")
    local bx = 7
    local curSrc = shared.ui.logSrc or "ALL"
    local function srcBtn(key, lbl)
      if bx > W - 14 then return end
      local active = (curSrc == key)
      sbg(active and C.btn_hi or C.hdr)
      sfg(active and C.sel_fg or C.dim)
      local l = " " .. lbl .. " "
      gs(bx, y, l)
      table.insert(logBtns, { x=bx, y=y, w=#l, key="src", src=key })
      bx = bx + #l + 1
    end
    srcBtn("ALL", "ALL")
    srcBtn("MASTER", "MASTER")
    for _, id in ipairs(shared.order) do
      local n = shared.nodes[id]
      srcBtn(id, (n and n.cfg and n.cfg.label or id):sub(1, 10))
    end
    sbg(C.bg); y = y + 1
  end

  -- ── Log entries (scrollable, filtered) ─────────────────────
  -- Build filtered view
  local log = shared.log
  local filtered = {}
  for i = 1, #log do
    if passesFilter(log[i]) then
      table.insert(filtered, log[i])
    end
  end

  local fCount  = #filtered
  local scroll  = math.max(0, shared.ui.logScroll or 0)
  local maxScroll = math.max(0, fCount - (maxY - y))
  scroll = math.min(scroll, maxScroll)
  shared.ui.logScroll = scroll

  local idx = 1 + scroll
  while y < maxY and idx <= fCount do
    local entry = filtered[idx]
    sbg(C.bg)
    sfg(C.dim)
    gs(2, y, fmtTimestamp(entry.t))
    sfg(levelColor(entry.level))
    gs(11, y, ("[%-4s]"):format(entry.level or "INFO"))
    sfg(C.fg)
    gs(18, y, rpad(entry.msg or "", W-18))
    idx = idx + 1
    y   = y + 1
  end

  -- Fill remaining rows
  sbg(C.bg) sfg(C.dim)
  while y < maxY do
    GP.fill(1, y, W, 1, " ")
    y = y + 1
  end
end

-- ============================================================
--  INPUT
-- ============================================================
function M.handleInput(x, y)
  for _, b in ipairs(logBtns) do
    if y == b.y and x >= b.x and x < b.x + b.w then
      if b.key == "clearall" then
        shared.alerts = {}
        shared.ui.dirty = true
      elseif b.key == "dismiss" then
        for i = #shared.alerts, 1, -1 do
          if shared.alerts[i].id == b.alertId then
            table.remove(shared.alerts, i)
            break
          end
        end
        shared.ui.dirty = true
      elseif b.key == "filter" then
        shared.ui.logFilter  = b.filter
        shared.ui.logScroll  = 0
        shared.ui.dirty      = true
      elseif b.key == "src" then
        shared.ui.logSrc     = b.src
        shared.ui.logScroll  = 0
        shared.ui.dirty      = true
      end
      return
    end
  end
end

function M.handleKey(char, code)
  -- Arrow key scroll: up=200, down=208
  if code == 200 then
    shared.ui.logScroll = math.max(0, (shared.ui.logScroll or 0) - 1)
    shared.ui.dirty = true
  elseif code == 208 then
    local maxScroll = math.max(0, #shared.log - CONTENT_H + 8)
    shared.ui.logScroll = math.min(maxScroll, (shared.ui.logScroll or 0) + 1)
    shared.ui.dirty = true
  end
end

return M
