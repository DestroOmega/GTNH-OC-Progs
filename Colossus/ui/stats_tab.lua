-- ============================================================
-- ui/stats_tab.lua  —  COLOSSUS v2.1
-- [STATS] tab — text-only power statistics display.
-- ============================================================

local os = require("os")

local M = {}
local shared, C, W, H, CONTENT_Y, CONTENT_H
local sfg, sbg, gs, rpad, lpad, fmtEU, clamp, GP

function M.init(deps)
  shared=deps.shared; C=deps.C; W=deps.W; H=deps.H
  CONTENT_Y=deps.CONTENT_Y; CONTENT_H=deps.CONTENT_H
  sfg=deps.sfg; sbg=deps.sbg; gs=deps.gs; GP=deps.GP
  rpad=deps.rpad; lpad=deps.lpad; fmtEU=deps.fmtEU; clamp=deps.clamp
end

local RANGES    = { "15M", "1H", "1D" }
local RANGE_BTN = {}

-- Graph boots ON; there's a GRAPH toggle button on the tab, and this can
-- be set false to boot with it disabled. The graph builds one string per
-- row and issues one GP.set per row (~15 GPU calls/frame) instead of
-- per-column fills — that's what made the old graph attempt lag.
local GRAPH_DEFAULT = true

-- ============================================================
--  DATA HELPERS
-- ============================================================
-- Returns (samples, netKey, inKey, outKey) for period-stats calculation.
local function getSamples()
  local range = shared.ui.statsRange or "15M"
  if range == "1H" then
    return shared.stats.hourly,  "net_avg", "in_avg", "out_avg"
  elseif range == "1D" then
    return shared.stats.daily,   "net_avg", "in_avg", "out_avg"
  else
    return shared.stats.raw,     "net",     "inn",    "out"
  end
end

-- Returns (historyRows, label) for the history table.
local function getHistSamples()
  local range = shared.ui.statsRange or "15M"
  if range == "1H" then
    local h = shared.stats.hourly
    return h, ("hourly — %d entries"):format(#h)
  elseif range == "1D" then
    local d = shared.stats.daily
    return d, ("daily — %d entries"):format(#d)
  else
    local s = shared.stats.summary
    return s, ("15-min — %d entries"):format(#s)
  end
end

-- One field as a plain array. The raw buffer is already stored as columns
-- (raw.net, raw.inn, raw.out); summary lists are small, so copying is cheap.
local function values(data, key)
  if data[key] and data[1] == nil then return data[key] end
  local v = {}
  for i = 1, #data do v[i] = data[i][key] or 0 end
  return v
end

local function calcStats(data, key)
  local arr = values(data, key)
  if #arr == 0 then return 0, 0, 0 end
  local sum, mn, mx = 0, math.huge, -math.huge
  for i = 1, #arr do
    local v = arr[i] or 0
    sum = sum + v
    if v < mn then mn = v end
    if v > mx then mx = v end
  end
  return sum / #arr, mn, mx
end

-- ============================================================
--  GRAPH  (net EU/t bar chart, zero axis in the middle)
-- ============================================================
local function drawGraph(y, maxY)
  local GH   = 12                -- graph rows (axis sits at the midpoint)
  local half = math.floor(GH / 2)  -- not '//': that's Lua 5.3-only and
                                   -- would stop this tab loading on a 5.2 CPU
  local x0   = 10
  local N    = W - x0 - 2        -- columns

  if y + GH + 3 > maxY then return y end

  local samples, nk = getSamples()
  samples = values(samples, nk)
  sfg(C.title) sbg(C.bg)
  gs(2, y, "NET POWER  (" .. (shared.ui.statsRange or "15M") .. ")")
  y = y + 1
  if #samples < 2 then
    sfg(C.dim) gs(2, y, "Not enough data for graph yet.")
    return y + 2
  end

  -- Downsample to N columns (average per bucket) and find the scale
  local n = #samples
  local cols, maxAbs = {}, 1
  for c = 1, N do
    local lo = math.floor((c-1) * n / N) + 1
    local hi = math.max(lo, math.floor(c * n / N))
    local sum = 0
    for i = lo, hi do sum = sum + (samples[i] or 0) end
    cols[c] = sum / (hi - lo + 1)
    local a = math.abs(cols[c])
    if a > maxAbs then maxAbs = a end
  end

  -- Signed bar height per column (positive up, negative down)
  local hts = {}
  for c = 1, N do
    if cols[c] == 0 then
      hts[c] = 0
    else
      hts[c] = math.ceil(math.abs(cols[c]) / maxAbs * half)
               * (cols[c] > 0 and 1 or -1)
    end
  end

  -- Top half (positive, green): one string + one GP.set per row
  sfg(C.good)
  for r = 1, half do
    local thresh = half - r + 1
    local buf = {}
    for c = 1, N do
      buf[c] = (hts[c] >= thresh) and "█" or " "
    end
    gs(x0, y + r - 1, table.concat(buf))
  end

  -- Zero axis + scale labels
  sfg(C.dim)
  gs(x0, y + half, ("─"):rep(N))
  gs(1, y,        lpad(fmtEU(maxAbs), 8))
  gs(1, y + half, lpad("0", 8))
  gs(1, y + GH,   lpad("-" .. fmtEU(maxAbs), 8))

  -- Bottom half (negative, red)
  sfg(C.crit)
  for r = 1, half do
    local buf = {}
    for c = 1, N do
      buf[c] = (hts[c] <= -r) and "█" or " "
    end
    gs(x0, y + half + r, table.concat(buf))
  end
  sbg(C.bg)

  return y + GH + 2
end

-- ============================================================
--  DRAW
-- ============================================================
function M.draw()
  RANGE_BTN = {}
  local y    = CONTENT_Y
  local maxY = CONTENT_Y + CONTENT_H

  -- Range selector
  sbg(C.hdr) sfg(C.dim) GP.fill(1, y, W, 1, " ")
  gs(2, y, "Range:")
  local bx = 10
  for _, r in ipairs(RANGES) do
    local active = (shared.ui.statsRange == r)
    sbg(active and C.btn_hi or C.btn_bg)
    sfg(active and C.sel_fg or C.btn_fg)
    local lbl = " " .. r .. " "
    gs(bx, y, lbl)
    table.insert(RANGE_BTN, { x=bx, y=y, w=#lbl, range=r })
    bx = bx + #lbl + 1
  end
  -- Graph on/off toggle
  if shared.ui.statsGraph == nil then shared.ui.statsGraph = GRAPH_DEFAULT end
  local gOn  = shared.ui.statsGraph
  local glbl = gOn and " GRAPH: ON  " or " GRAPH: OFF "
  sbg(gOn and C.btn_hi or C.btn_bg)
  sfg(gOn and C.sel_fg or C.btn_fg)
  gs(bx + 3, y, glbl)
  table.insert(RANGE_BTN, { x=bx+3, y=y, w=#glbl, range="__graph" })
  sbg(C.bg); y = y + 2

  -- Current live values
  local d   = shared.cap
  local net = d.net or 0
  local inn = d.inn or 0
  local out = d.out or 0
  local pct = d.pct or 0

  sfg(C.title) gs(2, y, "CURRENT"); y = y + 1

  sfg(C.dim)  gs(2,  y, rpad("Net EU/t:",  14))
  sfg(net>=0 and C.good or C.crit)
  gs(16, y, lpad(("%+.0f EU/t"):format(net), 16))
  sfg(C.dim)  gs(38, y, rpad("EU/t In:",  12))
  sfg(C.good) gs(50, y, lpad(("%.0f EU/t"):format(inn), 16))
  y = y + 1

  local pcol = pct<=0.10 and C.crit or pct<=0.35 and C.warn or C.good
  sfg(C.dim)  gs(2,  y, rpad("Supercap:", 14))
  sfg(pcol)   gs(16, y, ("%.1f%%"):format(pct*100))
  sfg(C.dim)  gs(23, y, fmtEU(d.stored or 0) .. " / " .. fmtEU(d.cap or 1))
  sfg(C.dim)  gs(38, y, rpad("EU/t Out:", 12))
  sfg(C.warn) gs(50, y, lpad(("%.0f EU/t"):format(out), 16))
  y = y + 2

  -- Period statistics
  local samples, nk, ik, ok = getSamples()
  sfg(C.title)
  gs(2, y, "PERIOD STATISTICS  (" .. (shared.ui.statsRange or "15M") .. ")")
  y = y + 1

  if #values(samples, nk) == 0 then
    sfg(C.dim) gs(2, y, "No data yet — collecting samples..."); y = y + 1
  else
    local navg, nmin, nmax = calcStats(samples, nk)
    local iavg, imin, imax = calcStats(samples, ik)
    local oavg, omin, omax = calcStats(samples, ok)

    local range = shared.ui.statsRange or "15M"
    local minLbl = (range == "15M") and "Min"      or "Low Avg"
    local maxLbl = (range == "15M") and "Max"      or "High Avg"
    sfg(C.dim)
    gs(2,  y, rpad("Metric",   16))
    gs(18, y, lpad("Average",  14))
    gs(32, y, lpad(minLbl,     14))
    gs(46, y, lpad(maxLbl,     14))
    y = y + 1

    local function row(lbl, avg, mn, mx, col)
      sfg(C.dim) gs(2,  y, rpad(lbl, 16))
      sfg(col)   gs(18, y, lpad(("%+.0f EU/t"):format(avg), 14))
      sfg(C.dim) gs(32, y, lpad(("%+.0f EU/t"):format(mn),  14))
                 gs(46, y, lpad(("%+.0f EU/t"):format(mx),  14))
      y = y + 1
    end

    row("Net EU/t:",  navg, nmin, nmax, navg>=0 and C.good or C.crit)
    row("EU/t In:",   iavg, imin, imax, C.good)
    row("EU/t Out:",  oavg, omin, omax, C.warn)
  end

  y = y + 1

  -- Net power graph (toggleable)
  if shared.ui.statsGraph then
    y = drawGraph(y, maxY)
  end

  -- Recent summary history table
  local histData, histLabel = getHistSamples()
  sfg(C.title)
  gs(2, y, rpad("RECENT HISTORY  (" .. histLabel .. ")", W-2)); y = y + 1
  sfg(C.dim)
  gs(2,  y, rpad("Timestamp",  20))
  gs(22, y, lpad("Net Avg",    12))
  gs(34, y, lpad("Net Min",    12))
  gs(46, y, lpad("Net Max",    12))
  gs(58, y, lpad("In Avg",     12))
  gs(70, y, lpad("Out Avg",    12))
  y = y + 1

  if #histData == 0 then
    sfg(C.dim)
    gs(2, y, rpad("No summaries yet — first write at 15 minutes.", W-2))
    y = y + 1
  else
    local maxRows = maxY - y
    local startIdx = math.max(1, #histData - maxRows)
    for i = #histData, startIdx, -1 do
      if y >= maxY then break end
      local s  = histData[i]
      local nc = (s.net_avg or 0) >= 0 and C.good or C.crit
      sfg(C.dim)
      gs(2,  y, rpad(tostring(s.t or "?"):sub(1, 20), 20))
      sfg(nc)
      gs(22, y, lpad(("%+.0f"):format(s.net_avg or 0), 12))
      sfg(C.dim)
      gs(34, y, lpad(("%+.0f"):format(s.net_min or 0), 12))
      gs(46, y, lpad(("%+.0f"):format(s.net_max or 0), 12))
      gs(58, y, lpad(("%.0f") :format(s.in_avg  or 0), 12))
      gs(70, y, lpad(("%.0f") :format(s.out_avg or 0), 12))
      y = y + 1
    end
  end

  -- Fill any remaining rows
  sbg(C.bg)
  while y < maxY do
    GP.fill(1, y, W, 1, " ")
    y = y + 1
  end
end

-- ============================================================
--  INPUT
-- ============================================================
function M.handleInput(x, y)
  for _, b in ipairs(RANGE_BTN) do
    if y == b.y and x >= b.x and x < b.x + b.w then
      if b.range == "__graph" then
        shared.ui.statsGraph = not shared.ui.statsGraph
      else
        shared.ui.statsRange = b.range
      end
      shared.ui.dirty = true
      return
    end
  end
end

return M
