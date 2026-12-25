-- ============================================================
-- ui/nodes.lua  —  COLOSSUS v2.1
-- [NODES] tab — full-width node list with detailed columns.
-- Sort modes: priority | alpha | group
-- ============================================================

local computer = require("computer")
local os       = require("os")

local M = {}

-- Injected by ui/init.lua
local shared, C, W, H, CONTENT_Y, CONTENT_H, sfg, sbg, gs, drawBar, rpad, lpad, fmtEU, clamp, GP

function M.init(deps)
  shared=deps.shared; C=deps.C; W=deps.W; H=deps.H
  CONTENT_Y=deps.CONTENT_Y; CONTENT_H=deps.CONTENT_H
  sfg=deps.sfg; sbg=deps.sbg; gs=deps.gs; GP=deps.GP
  drawBar=deps.drawBar; rpad=deps.rpad; lpad=deps.lpad
  fmtEU=deps.fmtEU; clamp=deps.clamp
end

-- Where a node stands on updates (2026-12, Claude Opus 5.5):
--   "ready" : Bifrost has the new version downloaded, waiting for the slot
--   "newer" : Asgard serves a newer version than it runs, not fetched yet
--   nil     : up to date, or nothing known (older node/Bifrost, no Asgard)
function M.updateState(st, asgard)
  if not st or not st.pver then return nil end
  if st.pnext and st.pnext ~= st.pver then return "ready" end
  local newest = asgard and asgard.pk and st.pkg and asgard.pk[st.pkg]
  if newest and newest > st.pver and computer.uptime() - (asgard.at or 0) < 60 then
    return "newer"
  end
  return nil
end

-- True when any device a node reports says it needs maintenance:
-- turbines (Skala, Vulcan) or engines (Icarus). Lets the list show MAINT
-- instead of hiding it on the node's STATUS page. (Claude Opus 5.5, 2026-12)
local function needsMaint(st)
  for _, list in ipairs({ st.turb, st.engines }) do
    if type(list) == "table" then
      for _, d in ipairs(list) do
        if type(d) == "table" and d.maint then return true end
      end
    end
  end
  return false
end

local SORTS     = { "priority", "alpha", "group" }
local SORT_BTNS = {}

-- Returns a sorted copy of shared.order according to the current sort mode.
local function sortedOrder()
  local ids = {}
  for _, id in ipairs(shared.order) do table.insert(ids, id) end

  local mode = shared.ui.nodeSort or "priority"
  table.sort(ids, function(a, b)
    local na = shared.nodes[a]
    local nb = shared.nodes[b]
    local la = na and na.cfg and na.cfg.label or a
    local lb = nb and nb.cfg and nb.cfg.label or b
    local ga = na and na.cfg and na.cfg.group or "?"
    local gb = nb and nb.cfg and nb.cfg.group or "?"
    local pa = na and na.cfg and na.cfg.priority or 99
    local pb = nb and nb.cfg and nb.cfg.priority or 99

    if mode == "alpha" then
      return la:lower() < lb:lower()
    elseif mode == "group" then
      if ga ~= gb then return ga:lower() < gb:lower() end
      return la:lower() < lb:lower()
    else
      -- priority: numeric, then alpha tie-break
      if pa ~= pb then return pa < pb end
      return la:lower() < lb:lower()
    end
  end)
  return ids
end

-- ============================================================
--  DRAW
-- ============================================================
function M.draw()
  if not GP then return end
  SORT_BTNS = {}

  -- Sort button bar
  sbg(C.hdr) sfg(C.dim) GP.fill(1, CONTENT_Y, W, 1, " ")
  gs(2, CONTENT_Y, "Sort:")
  local bx = 9
  local curSort = shared.ui.nodeSort or "priority"
  for _, s in ipairs(SORTS) do
    local active = (curSort == s)
    sbg(active and C.btn_hi or C.hdr)
    sfg(active and C.sel_fg or C.dim)
    local lbl = " " .. s .. " "
    gs(bx, CONTENT_Y, lbl)
    table.insert(SORT_BTNS, { x=bx, y=CONTENT_Y, w=#lbl, sort=s })
    bx = bx + #lbl + 1
  end

  -- Column headers
  sbg(C.panel) sfg(C.dim)
  GP.fill(1, CONTENT_Y+1, W, 1, " ")
  gs(2,  CONTENT_Y+1, "ID/LABEL")
  gs(22, CONTENT_Y+1, "TYPE")
  gs(38, CONTENT_Y+1, "STATUS")
  gs(48, CONTENT_Y+1, "EU/t OUT")
  gs(61, CONTENT_Y+1, "SUPERCAP AUTO")
  gs(77, CONTENT_Y+1, "GROUP")
  gs(89, CONTENT_Y+1, "SEEN  NET")
  gs(102, CONTENT_Y+1, "NOTES")

  local row    = CONTENT_Y + 2
  local maxRow = CONTENT_Y + CONTENT_H - 1
  local scroll = shared.ui.scroll or 0

  local displayOrder = sortedOrder()

  for idx, id in ipairs(displayOrder) do
    if idx <= scroll then goto cont end
    if row > maxRow then break end

    local n  = shared.nodes[id]
    local st = n and n.state
    local sel = (id == shared.ui.selected)

    -- Status color and text
    local statCol, statTxt
    local now = require("computer").uptime()
    if n and n.maintUntil and now < n.maintUntil then
      statCol=C.warn;  statTxt="UPDATING"   -- Bifrost update in progress
    elseif not n or n.dead then
      statCol=C.dim;   statTxt="LOST    "
    elseif not st then
      statCol=C.muted; statTxt="WAITING "
    elseif st.scram then
      statCol=C.crit;  statTxt="SCRAM   "
    elseif needsMaint(st) then
      -- Shown over RUNNING/STANDBY/OFFLINE so it's visible at a glance;
      -- the EU/t column still shows whether it's producing.
      statCol=C.warn;  statTxt="MAINT   "
    elseif st.rxOn then
      statCol=C.good;  statTxt="RUNNING "
    elseif st.mode == "AUTO" then
      statCol=C.title; statTxt="STANDBY "
    else
      statCol=C.warn;  statTxt="OFFLINE "
    end

    sbg(sel and C.sel_bg or C.bg)

    -- Selection indicator
    sfg(sel and C.sel_fg or C.dim)
    gs(1, row, sel and ">" or " ")

    -- ID/Label
    sfg(sel and C.sel_fg or C.fg)
    local label = n and n.cfg and n.cfg.label or id
    gs(2, row, rpad(label:sub(1,18), 18))

    -- Type
    sfg(C.dim)
    -- type plus the installed version (sent by nodes run under Bifrost)
    local vs = st and (st.plabel or st.pver) and (" v" .. tostring(st.plabel or st.pver)) or ""
    -- Update marks (2026-12, Claude Opus 5.5): "+" = downloaded and waiting
    -- for the update slot; "^" = Asgard has a newer release not fetched yet.
    local upd = M.updateState(st, shared.asgard)
    if upd == "ready" then vs = vs .. "+" elseif upd == "newer" then vs = vs .. "^" end
    if upd then sfg(C.warn) end
    gs(22, row, rpad((n and n.ntype or "?"):sub(1, 15 - #vs) .. vs, 15))

    -- Status
    sfg(statCol)
    gs(38, row, statTxt)

    -- EU/t output
    sfg(C.fg)
    local eu = st and (st.euOut or 0) or 0
    gs(48, row, rpad(fmtEU(eu) .. "/t", 12))   -- fmtEU already says "EU"

    -- Auto thresholds
    sfg(C.dim)
    if n and n.cfg then
      gs(61, row, rpad(("ON<%.0f%% OFF>%.0f%%"):format(
        (n.cfg.cap_on or 0.4)*100,
        (n.cfg.cap_off or 0.8)*100), 14))
    else
      gs(61, row, rpad("---", 14))
    end

    -- Group (abbreviated so maintenance fits)
    sfg(C.dim)
    local grpDisp = (n and n.cfg and n.cfg.group or "?")
    grpDisp = grpDisp == "maintenance" and "maint" or grpDisp
    gs(77, row, rpad(grpDisp, 11))

    -- Last seen
    sfg(C.dim)
    if n and n.lastSeen and n.lastSeen > 0 then
      local age = computer.uptime() - n.lastSeen
      local ageStr
      if age < 60 then ageStr = ("%.0fs"):format(age)
      elseif age < 3600 then ageStr = ("%.0fm"):format(age/60)
      else ageStr = ("%.0fh"):format(age/3600) end
      gs(89, row, rpad(ageStr, 6))
    else
      gs(89, row, rpad("never", 6))
    end
    -- Comms (2026-12, Claude Opus 5.5): "dir" = sends straight to
    -- Colossus, "bcast" = still broadcasting (older node, or it lost us)
    if st and st.direct ~= nil then
      sfg(st.direct and C.good or C.warn)
      gs(95, row, st.direct and "dir  " or "bcast")
    else
      gs(95, row, "     ")
    end

    -- Notes. An idle peaking node shows why it isn't starting here
    -- instead (2026-12, Claude Opus 5.5).
    if n and n.dupId then
      sfg(C.crit)
      local t = "DUPLICATE ID: two boxes"
      gs(102, row, rpad(t:sub(1, W-102), W-102))
    elseif n and n.why and st and not st.rxOn then
      sfg(C.warn)
      local t = "waiting: " .. n.why
      gs(102, row, rpad(t:sub(1, W-102), W-102))
    elseif n and n.cfg and n.cfg.notes and n.cfg.notes ~= "" then
      sfg(C.dim)
      gs(102, row, rpad(n.cfg.notes:sub(1, W-102), W-102))
    end

    row = row + 1
    ::cont::
  end

  -- Fill remaining rows
  sbg(C.bg)
  while row <= maxRow do
    GP.fill(1, row, W, 1, " ")
    row = row + 1
  end
end

-- ============================================================
--  INPUT
-- ============================================================
function M.handleInput(x, y)
  -- Sort buttons (top bar)
  if y == CONTENT_Y then
    for _, b in ipairs(SORT_BTNS) do
      if x >= b.x and x < b.x + b.w then
        shared.ui.nodeSort = b.sort
        shared.ui.dirty    = true
        return
      end
    end
    return
  end

  -- Click on a node row → select and switch to STATUS tab
  local scroll = shared.ui.scroll or 0
  -- Row offset: content starts at CONTENT_Y+2 (sort bar + header)
  local idx = (y - CONTENT_Y - 2) + scroll + 1
  local displayOrder = sortedOrder()
  if idx >= 1 and idx <= #displayOrder then
    local id = displayOrder[idx]
    if id then
      shared.ui.selected = id
      shared.ui.tab = "STATUS"
      shared.ui.dirty = true
    end
  end
end

return M
