-- ============================================================
-- ui.lua  —  SKALA v3.0
-- Five-tab display with always-visible safety strip.
-- Screensaver after inactivity. Runs in foreground.
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- ============================================================

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local os        = require("os")
local thread    = require("thread")

-- Version in the title: the package version Bifrost installed, or "dev"
-- when run without Bifrost. (2026-12, Claude Opus 5.5)
local VERSION do
  VERSION = "dev"
  local okH, hook = pcall(require, "bifrost.hook")
  if okH and type(hook) == "table" and hook.active then
    local okV, v = pcall(hook.version)
    if okV and v then VERSION = "v" .. tostring(v) end
  end
end

do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";/usr/lib/skala/?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")
local CCFG   = require("controller_cfg")

-- ============================================================
--  SCREEN SETUP
-- ============================================================
local GP = nil
for addr, ctype in component.list() do
  if ctype == "gpu" then GP = component.proxy(addr); break end
end

local W, H
if GP then
  W, H = GP.maxResolution()
  GP.setResolution(W, H)
else
  W, H = 80, 25
end

-- Double-buffering: draw to an off-screen buffer, then bitblt to screen.
-- Eliminates the blank-flash caused by full-screen GP.fill() before each redraw.
-- T3 GPU required (already enforced by the hardware setup).
local BUF = nil
if GP and GP.allocateBuffer then
  local ok, b = pcall(GP.allocateBuffer, W, H)
  if ok and b then
    BUF = b
    GP.setActiveBuffer(BUF)  -- all GP calls now write to the off-screen buffer
  end
end

local function flushBuffer()
  if BUF then GP.bitblt(0, 1, 1, W, H, BUF, 1, 1) end
end

-- ============================================================
--  LAYOUT
-- ============================================================
local HDR_Y     = 1
local TAB_Y     = 2
local BDR_TOP   = 3
local CONTENT_Y = 4
local BDR_BOT   = H - 2
local STRIP_Y   = H - 1
local BTN_Y     = H
local CONTENT_H = BDR_BOT - CONTENT_Y

-- ============================================================
--  COLOURS
-- ============================================================
local C = {
  bg    = 0x050510,  fg    = 0xc8c8d8,  border = 0x1e2d4a,
  hdr   = 0x080818,  title = 0x5588ee,
  good  = 0x33cc44,  warn  = 0xddbb00,  crit   = 0xff3322,
  dim   = 0x445566,  muted = 0x778899,
  btn_bg= 0x0f1e34,  btn_fg= 0x7799cc,  btn_hi = 0x1e3e6a,
  scb   = 0x3a0000,  scf   = 0xff5544,
  bar_m = 0x0a0f18,  tab_ac= 0x1e3e6a,  tab_in = 0x080818,
  sel_bg= 0x0a1a30,  sel_fg= 0xaaccff,
}

-- ============================================================
--  HELPERS
-- ============================================================
local function sfg(c) if GP then GP.setForeground(c) end end
local function sbg(c) if GP then GP.setBackground(c) end end
local function gs(x,y,s) if GP then GP.set(x,y,s) end end
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end

local function rpad(s,w) s=tostring(s); return s..(" "):rep(math.max(0,w-#s)) end

local function fmtL(n)
  n=n or 0
  if     n>=1e9 then return ("%.0fGL"):format(n/1e9)
  elseif n>=1e6 then return ("%.0fML"):format(n/1e6)
  elseif n>=1e3 then return ("%.0fkL"):format(n/1e3)
  else               return ("%dL")   :format(n) end
end

-- Heat colour/tag thresholds follow the controller's live CFG, which
-- Colossus can change at runtime via setcfg. These used to be hardcoded
-- 0.05/0.10, so the display disagreed with the actual SCRAM point.
local function heatCol(hf)
  return hf >= CCFG.HEAT_SCRAM_F and C.crit
      or hf >= CCFG.HEAT_WARN_F  and C.warn or C.good
end
local function heatTag(hf)
  return hf >= CCFG.HEAT_SCRAM_F and " CRIT"
      or hf >= CCFG.HEAT_WARN_F  and " WARN" or "  OK "
end

local function hline(y)
  sfg(C.border) sbg(C.bg) gs(1, y, ("─"):rep(W))
end

local function drawBar(x,y,w,ratio,wf,cf,dirHi)
  if not GP then return end
  ratio=clamp(ratio,0,1)
  local fill=math.floor(ratio*w)
  local col
  if dirHi then col=ratio>=cf and C.crit or ratio>=wf and C.warn or C.good
  else          col=ratio<=cf and C.crit or ratio<=wf and C.warn or C.good end
  sbg(col)     GP.fill(x,y,math.max(0,fill),1," ")
  sbg(C.bar_m) GP.fill(x+fill,y,w-fill,1," ")
  sbg(C.bg)
end

-- ============================================================
--  TAB STATE
-- ============================================================
local tabs     = { "OVER", "REACT", "TURB", "COOL", "LOG" }
local curTab   = "OVER"
local logScroll= 0
local TAB_BTNS = {}

-- Screensaver
local SCREEN_TIMEOUT = 300   -- 5 minutes
local lastInput      = computer.uptime()
local screenSaving   = false

-- ============================================================
--  BUTTONS
-- ============================================================
local BTNS = {
  { x=2,  w=8,  label=" START  ", key="start"  },
  { x=11, w=7,  label=" STOP  ",  key="stop"   },
  { x=19, w=11, label=" CLR SCRAM ", key="clr" },
  { x=31, w=7,  label=" AUTO  ",  key="auto"   },
  { x=39, w=8,  label=" MANUAL ", key="manual" },
  { x=48, w=7,  label=" EXIT  ",  key="exit"   },
  { x=56, w=8,  label=" SCRAM  ", key="mscram" },
}

-- ============================================================
--  TAB BAR
-- ============================================================
local function drawTabBar()
  TAB_BTNS = {}
  sbg(C.bg) sfg(C.dim) GP.fill(1, TAB_Y, W, 1, " ")
  local x = 2
  for _, name in ipairs(tabs) do
    local active = (curTab == name)
    sbg(active and C.tab_ac or C.tab_in)
    sfg(active and C.sel_fg or C.btn_fg)
    local lbl = " ["..name.."] "
    gs(x, TAB_Y, lbl)
    table.insert(TAB_BTNS, { x=x, w=#lbl, name=name })
    x = x + #lbl + 1
  end
  sbg(C.bg)
end

-- ============================================================
--  BOTTOM STRIP  (always visible)
-- ============================================================
local function drawStrip()
  local rx  = shared.rxD
  local rOn = shared.rxOn and not shared.scram
  local hf  = (rx.heat or 0) / math.max(rx.maxHeat or 1, 1)
  local cf  = clamp((shared.cooD.stored or 0) /
                math.max(shared.cooD.cap or 1, 1), 0, 1)
  local wf  = clamp((shared.watD.stored or 0) /
                math.max(shared.watD.cap or 1, 1), 0, 1)

  sbg(C.hdr) GP.fill(1, STRIP_Y, W, 1, " ")
  -- Reactor status
  sfg(shared.scram and C.scf or rOn and C.good or C.warn)
  gs(1, STRIP_Y, rpad(
    shared.scram and "SCRAM" or rOn and "ONLINE" or "OFFL.", 7))
  -- Heat
  sfg(C.dim) gs(8, STRIP_Y, "│Heat:")
  sfg(heatCol(hf))
  gs(14, STRIP_Y, ("%5.1f%%"):format(hf*100))
  -- Coolant
  sfg(C.dim) gs(21, STRIP_Y, "│Cool:")
  sfg(cf<=0.20 and C.crit or cf<=0.35 and C.warn or C.good)
  gs(27, STRIP_Y, rpad(fmtL(shared.cooD.stored or 0), 7))
  -- Water
  sfg(C.dim) gs(35, STRIP_Y, "│H2O:")
  sfg(wf<=0.30 and C.crit or wf<=0.50 and C.warn or C.good)
  gs(40, STRIP_Y, rpad(fmtL(shared.watD.stored or 0), 7))
  -- Mode
  sfg(C.dim) gs(48, STRIP_Y, "│")
  sfg(shared.mode=="AUTO" and C.good or C.warn)
  gs(49, STRIP_Y, shared.mode)
  sbg(C.bg)
end

-- ============================================================
--  MASTER BUTTONS
-- ============================================================
local function drawBtns()
  sbg(C.bg) sfg(C.dim) GP.fill(1, BTN_Y, W, 1, " ")
  for _, b in ipairs(BTNS) do
    if b.key == "mscram" then sbg(0x3a0000) sfg(C.scf)
    else
      local hi=(b.key=="auto" and shared.mode=="AUTO") or
               (b.key=="manual" and shared.mode=="MANUAL")
      sbg(hi and C.btn_hi or C.btn_bg) sfg(C.btn_fg)
    end
    gs(b.x, BTN_Y, b.label)
  end
  sbg(C.bg)
end

-- ============================================================
--  TAB: OVERVIEW
-- ============================================================
local function drawOverview()
  local row = CONTENT_Y
  local rx  = shared.rxD
  local rOn = shared.rxOn and not shared.scram
  local hf  = (rx.heat or 0) / math.max(rx.maxHeat or 1, 1)
  local hcol= heatCol(hf)
  -- EU output is the sum of turbine outputs, not the reactor's internal value
  local euOut = 0
  for _, td in ipairs(shared.turbD) do euOut = euOut + (td.eu or 0) end

  -- Reactor status block
  sbg(C.bg)
  sfg(C.title) gs(1, row, "REACTOR")
  sfg(shared.scram and C.scf or rOn and C.good or C.warn)
  gs(9, row, rpad(
    shared.scram and ("SCRAM: "..(shared.smsg or ""):sub(1,28)) or
    rOn and ("ONLINE  %.0f EU/t  %.0f Hu/t"):format(euOut, rx.huOut or 0) or
    (shared.mode=="AUTO" and "AUTO — STANDBY" or "OFFLINE — MANUAL"),
    W-9))
  row = row + 1

  -- Heat bar
  sfg(C.fg) gs(1, row, "Heat:")
  sfg(hcol) gs(7, row, ("%6.0f/%-6.0f %5.1f%%"):format(
    rx.heat or 0, rx.maxHeat or 1, hf*100))
  drawBar(28, row, W-35, hf, CCFG.HEAT_WARN_F, CCFG.HEAT_SCRAM_F, true)
  sbg(C.bg) sfg(hcol)
  gs(W-5, row, heatTag(hf))
  row = row + 2

  -- Subsystem summary
  sfg(C.title) gs(1, row, "SUBSYSTEMS"); row = row + 1

  -- Group turbines by label prefix. Labels are already numbered (LP1,
  -- LP2, HP1...), so strip the number or every turbine is its own group.
  local function grpOf(label) return ((label or "?"):gsub("%d+$", "")) end
  local turbGroups = {}
  local turbWorst  = {}
  for _, t in ipairs(shared.devices.turbines) do
    local grp = grpOf(t.label)
    turbGroups[grp] = (turbGroups[grp] or 0) + 1
    if not turbWorst[grp] then turbWorst[grp] = "OK" end
  end
  for i, td in ipairs(shared.turbD) do
    local t = shared.devices.turbines[i]
    if t then
      local grp = grpOf(t.label)
      if td.maint then turbWorst[grp] = "MAINT"
      elseif not td.active and turbWorst[grp] ~= "MAINT" then
        turbWorst[grp] = "OFF"
      end
    end
  end

  -- Sort groups for display
  local grpOrder = {}
  for g in pairs(turbGroups) do table.insert(grpOrder, g) end
  table.sort(grpOrder)

  for _, grp in ipairs(grpOrder) do
    local cnt  = turbGroups[grp]
    local wst  = turbWorst[grp] or "OK"
    local col  = wst=="MAINT" and C.warn or wst=="OFF" and C.warn or C.good
    local stat = wst=="MAINT" and "[MAINT]" or wst=="OFF" and "[OFF  ]" or "[OK   ]"
    sfg(C.fg) gs(3, row, rpad(grp .. " Turbine", 16))
    sfg(C.dim) gs(20, row, ("x%d"):format(cnt))
    sfg(col)   gs(24, row, stat)
    row = row + 1
    if row >= BDR_BOT - 2 then break end
  end

  -- HX summary
  local hxCnt  = #shared.devices.heatexes
  local hxWst  = (shared.hxD.maint and "[MAINT]") or
                 (not shared.hxD.active and "[INACT]") or "[OK   ]"
  local hxCol  = shared.hxD.maint and C.warn or
                 not shared.hxD.active and C.warn or C.good
  if hxCnt > 0 then
    sfg(C.fg) gs(3, row, rpad("Heat Exchanger", 16))
    sfg(C.dim) gs(20, row, ("x%d"):format(hxCnt))
    sfg(hxCol) gs(24, row, hxWst)
    row = row + 1
  end

  -- Alerts / warnings from log
  if #shared.log > 0 then
    row = row + 1
    sfg(C.title) gs(1, row, "RECENT"); row = row + 1
    for i = 1, math.min(3, #shared.log) do
      if row >= BDR_BOT then break end
      sfg(C.dim) gs(1, row, rpad(shared.log[i], W))
      row = row + 1
    end
  end
end

-- ============================================================
--  TAB: REACTOR DETAIL
-- ============================================================
local function drawReactor()
  local row = CONTENT_Y
  local rx  = shared.rxD
  local rOn = shared.rxOn and not shared.scram
  local hf  = (rx.heat or 0) / math.max(rx.maxHeat or 1, 1)
  local hcol= heatCol(hf)
  local euOut = 0
  for _, td in ipairs(shared.turbD) do euOut = euOut + (td.eu or 0) end

  sfg(C.title) gs(1, row, "REACTOR DETAIL"); row = row + 1

  sfg(C.dim)  gs(1, row, rpad("Status:",  12))
  sfg(shared.scram and C.scf or rOn and C.good or C.warn)
  gs(13, row, rpad(
    shared.scram and "SCRAM" or rOn and "ONLINE" or
    (shared.mode=="AUTO" and "AUTO STANDBY" or "OFFLINE"), 15))
  sfg(C.dim)  gs(29, row, "Mode:")
  sfg(shared.mode=="AUTO" and C.good or C.warn)
  gs(35, row, shared.mode)
  row = row + 1

  sfg(C.dim)  gs(1, row, rpad("Output:", 12))
  sfg(rOn and C.good or C.dim)
  gs(13, row, rpad(("%.0f EU/t"):format(euOut), 15))
  sfg(C.dim)  gs(29, row, "Hu/t:")
  sfg(rOn and C.title or C.dim)
  gs(35, row, ("%.0f"):format(rx.huOut or 0))
  row = row + 1

  sfg(C.dim)  gs(1, row, rpad("Heat:", 12))
  sfg(hcol)   gs(13, row,
    ("%6.0f / %-6.0f  %5.1f%%"):format(
      rx.heat or 0, rx.maxHeat or 1, hf*100))
  row = row + 1

  -- Heat bar (full width)
  drawBar(1, row, W, hf, CCFG.HEAT_WARN_F, CCFG.HEAT_SCRAM_F, true)
  sbg(C.bg); row = row + 2

  -- Trend info
  local ht = shared.trends and shared.trends.heat
  if ht and ht.scramIn then
    sfg(C.warn) gs(1, row,
      ("Heat trend → SCRAM in ~%.0fs"):format(ht.scramIn))
    row = row + 1
  elseif ht and (ht.rate or 0) ~= 0 then
    sfg(C.dim) gs(1, row,
      ("Heat rate: %+.2f/s"):format(ht.rate))
    row = row + 1
  end
  row = row + 1

end

-- ============================================================
--  TAB: TURBINES
-- ============================================================
local function drawTurbines()
  local row = CONTENT_Y
  local cnt = #shared.devices.turbines
  sfg(C.title)
  gs(1, row, ("TURBINES  (%d detected)"):format(cnt))
  row = row + 1

  -- Header
  sfg(C.dim)
  gs(1, row, rpad("NAME", 8))
  gs(9, row, rpad("STAT", 7))
  gs(16, row, rpad("BLADES", 8))
  gs(24, row, rpad("OUTPUT", 14))
  gs(38, row, rpad("SPEED", 9))
  gs(47, row, "MAINT")
  row = row + 1

  local maxRows = BDR_BOT - row - 1
  for i = 1, math.max(cnt, 1) do
    if i - 1 >= maxRows then break end
    local t  = shared.devices.turbines[i]
    local td = shared.turbD[i]
    if t and td then
      local bc = td.blades == nil and C.warn or
                 td.blades>=CCFG.BLADE_WARN and C.good or
                 td.blades>=CCFG.BLADE_CRIT and C.warn or C.crit
      sfg(C.fg) gs(1, row, "["..rpad(t.label,4).."]")
      sfg(td.active and C.good or C.warn)
      gs(9, row, rpad(td.active and "ON" or "OFF", 7))
      sfg(bc)   gs(16, row, rpad(td.blades and ("%.0f%%"):format(td.blades) or "??", 8))
      sfg(C.fg) gs(24, row, rpad(("%.0f EU/t"):format(td.eu or 0), 14))
                gs(38, row, rpad(("%.0f%%"):format(td.steam or 0), 9))
      sfg(td.maint and C.warn or C.dim)
      gs(47, row, td.maint and "[MAINT]" or "       ")
    else
      sfg(C.dim)
      gs(1, row, "[ -- ] ---    ---%  --------EU/t  -------%  -------")
    end
    row = row + 1
  end
end

-- ============================================================
--  TAB: COOLANT LOOP
-- ============================================================
local function drawCoolant()
  local row = CONTENT_Y

  -- Heat exchangers
  local hxCnt = #shared.devices.heatexes
  sfg(C.title)
  gs(1, row, ("HEAT EXCHANGERS  (%d detected)"):format(hxCnt))
  row = row + 1

  if hxCnt == 0 then
    sfg(C.crit) gs(3, row, "!! NO HEAT EXCHANGER DETECTED"); row = row + 1
  else
    sfg(C.dim)
    gs(3, row, rpad("LABEL", 8)) gs(11, row, rpad("STATUS", 10))
    gs(21, row, "MAINT")
    row = row + 1
    for _, hx in ipairs(shared.devices.heatexes) do
      sfg(C.fg) gs(3, row, rpad("["..hx.label.."]", 8))
      sfg(hx.active and C.good or C.warn)
      gs(11, row, rpad(hx.active and "ACTIVE" or "INACTIVE", 10))
      sfg(hx.maint and C.warn or C.dim)
      gs(21, row, hx.maint and "[MAINT]" or "[OK   ]")
      row = row + 1
      if row >= BDR_BOT - 6 then break end
    end
  end

  row = row + 1
  sfg(C.title) gs(1, row, "FLUID LEVELS"); row = row + 1

  local function fluidRow(lbl, dat, wL, sL)
    if row >= BDR_BOT then return end
    local st  = dat.stored or 0
    local cp  = dat.cap    or 1
    local f   = clamp(st/cp, 0, 1)
    local col = st<=sL and C.crit or st<=wL and C.warn or C.good
    local tag = st<=sL and "[SCRAM]" or st<=wL and "[ WARN]" or "[  OK ]"
    sfg(C.fg) gs(1, row, rpad(lbl, 17))
    sfg(col)  gs(19, row,
      ("%-7s / %-7s  %5.1f%%  %s"):format(
        fmtL(st), fmtL(cp), f*100, tag))
    row = row + 1
    -- Trend info
    local trKey = lbl:lower():find("water") and "water" or "cool"
    local tr = shared.trends and shared.trends[trKey]
    if tr and tr.scramIn then
      sfg(C.warn) gs(3, row,
        ("↓ SCRAM in ~%.0fs"):format(tr.scramIn))
      row = row + 1
    elseif tr and (tr.rate or 0) < -10 then
      sfg(C.dim) gs(3, row,
        ("rate: %s/s"):format(fmtL(math.abs(tr.rate))))
      row = row + 1
    end
  end

  fluidRow("Distilled Water:", shared.watD, CCFG.WATER_WARN_L, CCFG.WATER_SCRAM_L)
  fluidRow("Coolant:",         shared.cooD, CCFG.COOL_WARN_L,  CCFG.COOL_SCRAM_L)
end

-- ============================================================
--  TAB: LOG
-- ============================================================
local function drawLog()
  local row  = CONTENT_Y
  local maxR = BDR_BOT - row
  sfg(C.title) gs(1, row, "LOG"); row = row + 1
  sfg(C.dim)
  local startIdx = math.max(1, logScroll + 1)
  for i = startIdx, math.min(#shared.log, startIdx + maxR - 2) do
    if row >= BDR_BOT then break end
    local isScram = shared.log[i]:find("SCRAM", 1, true) or
                    shared.log[i]:find("FAULT", 1, true)
    sfg(isScram and C.scf or C.dim)
    gs(1, row, rpad(shared.log[i], W))
    row = row + 1
  end
  if #shared.log == 0 then
    sfg(C.dim) gs(1, row, "(no log entries yet)")
  end
  -- Scroll hint
  if #shared.log > maxR then
    sfg(C.dim) gs(W-12, BDR_BOT-1,
      ("%d/%d"):format(logScroll+1, #shared.log))
  end
end

-- ============================================================
--  STATUS BANNER
-- ============================================================
local function drawStatusBanner()
  local row = BDR_BOT - 1
  if row < CONTENT_Y then return end
  if shared.scram then
    sbg(C.scb) GP.fill(1, row, W, 1, " ")
    sfg(C.scf)
    gs(1, row, rpad(
      "!! SCRAM: "..(shared.smsg or "").."  [CLR SCRAM] to reset", W))
  else
    sbg(C.bg)
    local rOn = shared.rxOn and not shared.scram
    local isStandby = not rOn and shared.mode == "AUTO"
    sfg(rOn and C.good or isStandby and C.title or C.warn)
    gs(1, row, rpad("STATUS: "..(
      rOn and "RUNNING NORMALLY" or
      isStandby and "AUTO — STANDBY" or
      "OFFLINE — MANUAL"), W))
  end
  sbg(C.bg)
end

-- ============================================================
--  FULL REDRAW
-- ============================================================
local function drawAll()
  if not GP then return end
  -- No full-screen clear here — each section clears its own rows before
  -- drawing, so this would just cause a visible blank flash on every redraw.
  -- (The content area, header, tab bar, strip, and buttons all do GP.fill()
  -- on their own rows. Double-buffering via flushBuffer() handles T3 GPUs.)

  -- Header
  sbg(C.hdr) sfg(C.title) GP.fill(1,1,W,1," ")
  gs(1, 1, "SKALA  REACTOR CONTROL SYSTEM  " .. VERSION)
  sfg(C.dim) gs(40, 1, os.date("%Y-%m-%d  %H:%M:%S"))
  sfg(shared.mode=="AUTO" and C.good or C.warn)
  gs(W-8, 1, "["..shared.mode.."]")
  sbg(C.bg)

  drawTabBar()
  hline(BDR_TOP)

  -- Tab content
  sbg(C.bg) GP.fill(1, CONTENT_Y, W, CONTENT_H, " ")
  if     curTab == "OVER"  then drawOverview()
  elseif curTab == "REACT" then drawReactor()
  elseif curTab == "TURB"  then drawTurbines()
  elseif curTab == "COOL"  then drawCoolant()
  elseif curTab == "LOG"   then drawLog()
  end

  drawStatusBanner()
  hline(BDR_BOT)
  drawStrip()
  drawBtns()
  sbg(C.bg) sfg(C.fg)
  flushBuffer()
end

-- ============================================================
--  SCREENSAVER
-- ============================================================
local function drawScreensaver()
  if not GP then return end
  sbg(0x000000) GP.fill(1,1,W,H," ")
  -- Show just the critical status in the center
  local mid = math.floor(H/2)
  local rOn = shared.rxOn and not shared.scram
  sfg(shared.scram and C.scf or rOn and C.good or C.warn)
  local msg = shared.scram and ("SCRAM: "..(shared.smsg or "")) or
              rOn and "SKALA ·  REACTOR ONLINE" or
              "SKALA ·  MONITORING"
  gs(math.floor((W - #msg) / 2) + 1, mid, msg)
  local hf = (shared.rxD.heat or 0) / math.max(shared.rxD.maxHeat or 1, 1)
  sfg(C.dim)
  gs(math.floor((W - 24)/2) + 1, mid+2,
    ("Heat: %5.1f%%  Mode: %s"):format(hf*100, shared.mode))
  flushBuffer()
end

-- ============================================================
--  ALARM THREAD
-- ============================================================
thread.create(function()
  -- os.sleep, not event.pull: a bare event.pull(t) returns on ANY signal,
  -- so every modem packet or touch fired an extra pair of beeps, and each
  -- numeric beep pauses the whole computer for its duration.
  local okA, errA = pcall(function()
    while shared.running do
      if shared.scram then
        shared.alarmHi = not shared.alarmHi
        pcall(computer.beep, shared.alarmHi and 1000 or 420, 0.15)
        pcall(computer.beep, shared.alarmHi and 420 or 1000, 0.15)
        os.sleep(0.7)
      else
        os.sleep(0.5)
      end
    end
  end)
  -- Ctrl+Alt+C landed in this thread: treat it as a request to exit.
  if not okA and tostring(errA):find("interrupted", 1, true) then
    shared.running = false
  end
end):detach()

-- ============================================================
--  INPUT HANDLING
-- ============================================================
local function hitTestTabBar(x, y)
  if y ~= TAB_Y then return nil end
  for _, b in ipairs(TAB_BTNS) do
    if x >= b.x and x < b.x + b.w then return b.name end
  end
  return nil
end

local function hitTestBtns(x, y)
  -- Exactly the button row. The old ±1 tolerance meant a tap on the status
  -- strip above could land on START or SCRAM.
  if y ~= BTN_Y then return nil end
  for _, b in ipairs(BTNS) do
    if x >= b.x and x < b.x + b.w then return b.key end
  end
  return nil
end

local function handleBtn(key)
  if     key == "start"  then table.insert(shared.commands, "start")
  elseif key == "stop"   then table.insert(shared.commands, "stop")
  elseif key == "clr"    then table.insert(shared.commands, "clr")
  elseif key == "auto"   then table.insert(shared.commands, "auto")
  elseif key == "manual" then table.insert(shared.commands, "manual")
  elseif key == "mscram" then table.insert(shared.commands, "scram")
  elseif key == "exit"   then shared.running = false; return true
  end
  return false
end

-- ============================================================
--  WAIT FOR CONTROLLER READY
-- ============================================================
local waited = 0
while not shared.ready and waited < 5 do
  os.sleep(0.1); waited = waited + 0.1
end

drawAll()

-- ============================================================
--  MAIN UI LOOP
-- ============================================================
local function onInterrupt() shared.running = false end
event.listen("interrupted", onInterrupt)

-- pcall so the listener below is removed even if a draw errors; the
-- error is re-raised after. (2026-12, Claude Opus 5.5)
local loopOk, loopErr = pcall(function()
while shared.running do
  local deadline = computer.uptime() + 0.5

  -- Screensaver check
  local idle = computer.uptime() - lastInput
  if idle > SCREEN_TIMEOUT then
    if not screenSaving then screenSaving = true end
    drawScreensaver()
  elseif not screenSaving then
    drawAll()
  end

  repeat
    local rem = deadline - computer.uptime()
    if rem <= 0 then break end
    local ev, p1, p2, p3, p4 = event.pull(rem)

    if ev == "touch" or ev == "key_down" then
      lastInput = computer.uptime()
      if screenSaving then
        -- Any input wakes screensaver
        screenSaving = false
        drawAll()
        goto continue
      end
    end

    if ev == "touch" then
      local tabHit = hitTestTabBar(p2, p3)
      if tabHit then curTab = tabHit; goto continue end

      local btnHit = hitTestBtns(p2, p3)
      if btnHit and handleBtn(btnHit) then break end

      -- Log tab scroll
      if curTab == "LOG" then
        if p3 >= CONTENT_Y and p3 < BDR_BOT then
          -- Click top half to scroll up, bottom half to scroll down
          local mid = CONTENT_Y + math.floor(CONTENT_H / 2)
          if p3 < mid then
            logScroll = math.max(0, logScroll - 1)
          else
            logScroll = math.min(math.max(0, #shared.log - CONTENT_H + 2),
              logScroll + 1)
          end
        end
      end

    elseif ev == "key_down" then
      -- Tab shortcuts F1-F5 (p3 = scancode)
      if     p3 == 59 then curTab = "OVER"
      elseif p3 == 60 then curTab = "REACT"
      elseif p3 == 61 then curTab = "TURB"
      elseif p3 == 62 then curTab = "COOL"
      elseif p3 == 63 then curTab = "LOG"
      elseif p3 == 16 then shared.running = false  -- Q
      end

    elseif ev == "interrupted" then
      shared.running = false
    end

    ::continue::
  until computer.uptime() >= deadline
end

end)
event.ignore("interrupted", onInterrupt)
if not loopOk then error(loopErr, 0) end

-- Shutdown display
-- IMPORTANT: reset active buffer to screen (0) before any GPU calls.
-- If setActiveBuffer(BUF) was called at startup, all writes go to the
-- off-screen buffer; the shell inherits that state and nothing appears.
if GP then
  if BUF then
    GP.setActiveBuffer(0)   -- back to screen
    pcall(GP.freeBuffer, BUF)
    BUF = nil
  end
  GP.setBackground(0x000000)
  GP.setForeground(0x556677)
  GP.fill(1,1,W,H," ")
  GP.setForeground(0xffffff)
  GP.setBackground(0x000000)
  GP.set(2, 1, "SKALA stopped.  Reactor commanded OFF.")
end
