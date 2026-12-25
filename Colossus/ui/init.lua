-- ============================================================
-- ui/init.lua  —  COLOSSUS v2.0
-- Tab framework, main draw loop, input routing.
-- Alert beep thread. Global strip and master buttons.
-- Runs in the foreground (called from colossus launcher).
-- ============================================================

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local os        = require("os")
local thread    = require("thread")

local LIB = "/usr/lib/colossus/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. LIB .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")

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
  -- Colossus UI requires Tier 3 GPU (160×50). Column positions up to 140
  -- and full-color hex values break on Tier 2 (80×25). Hard-stop here so
  -- the operator knows exactly what's wrong rather than seeing garbled output.
  if W < 130 or H < 40 then
    io.stderr:write(
      "[COLOSSUS] ERROR: Tier 3 GPU required (min 130×40, got " ..
      W .. "×" .. H .. ").\n")
    io.stderr:write(
      "[COLOSSUS] Install a Tier 3 GPU and Tier 3 Screen, then restart.\n")
    shared.running = false
    return
  end
else
  -- No GPU at all — display-less mode (headless run). Still functional for
  -- comms/control threads; just nothing to draw.
  W, H = 160, 50
end

-- Double-buffering (same scheme Skala's UI uses): draw into an off-screen
-- VRAM buffer and copy it to the screen once per frame. Writes to a buffer
-- cost almost none of the per-tick GPU budget, so a full redraw no longer
-- competes with the control/comms threads, and there is no partial-frame
-- flicker. Falls back to direct drawing if the GPU has no buffer support.
local BUF = nil
if GP and GP.allocateBuffer then
  local ok, b = pcall(GP.allocateBuffer, W, H)
  if ok and b then
    BUF = b
    GP.setActiveBuffer(BUF)
  end
end

local function flushBuffer()
  if BUF then GP.bitblt(0, 1, 1, W, H, BUF, 1, 1) end
end

-- ============================================================
--  LAYOUT
-- ============================================================
local HDR_Y     = 1   -- header bar
local TAB_Y     = 2   -- tab bar
local BORDER_Y  = 3   -- top border of content area
local CONTENT_Y = 4   -- first row of tab content
local BOT_BDR_Y = H - 4  -- bottom border
local STRIP_Y   = H - 3  -- supercap strip
local ALERT_Y   = H - 2  -- alert message strip
local BTN_Y     = H - 1  -- master buttons

local CONTENT_H = BOT_BDR_Y - CONTENT_Y   -- usable content rows

-- ============================================================
--  COLOURS
-- ============================================================
local C = {
  bg     = 0x050510,  fg     = 0xc8c8d8,  border = 0x1e2d4a,
  hdr    = 0x080818,  title  = 0x5588ee,
  good   = 0x33cc44,  warn   = 0xddbb00,  crit   = 0xff3322,
  dim    = 0x445566,  muted  = 0x778899,
  sel_bg = 0x0a1a30,  sel_fg = 0xaaccff,
  btn_bg = 0x0f1e34,  btn_fg = 0x7799cc,  btn_hi = 0x1e3e6a,
  scb    = 0x3a0000,  scf    = 0xff5544,
  bar_m  = 0x0a0f18,  panel  = 0x080818,
  tab_ac = 0x1e3e6a,  tab_in = 0x080818,
}

-- ============================================================
--  DISPLAY HELPERS
-- ============================================================
local function sfg(c) if GP then GP.setForeground(c) end end
local function sbg(c) if GP then GP.setBackground(c) end end
local function gs(x, y, s) if GP then GP.set(x, y, s) end end
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function rpad(s, w)
  s = tostring(s)
  return s .. (" "):rep(math.max(0, w - #s))
end

local function lpad(s, w)
  s = tostring(s)
  return (" "):rep(math.max(0, w - #s)) .. s
end

local function fmtEU(n)
  n = n or 0
  local sign = n < 0 and "-" or ""
  local a    = math.abs(n)
  if     a >= 1e18 then return sign..("%.2fEEU"):format(a/1e18)
  elseif a >= 1e15 then return sign..("%.2fPEU"):format(a/1e15)
  elseif a >= 1e12 then return sign..("%.2fTEU"):format(a/1e12)
  elseif a >= 1e9  then return sign..("%.2fGEU"):format(a/1e9)
  elseif a >= 1e6  then return sign..("%.2fMEU"):format(a/1e6)
  elseif a >= 1e3  then return sign..("%.1fkEU"):format(a/1e3)
  else                   return sign..("%.0fEU" ):format(a) end
end

local function fmtL(n)
  n = n or 0
  if     n >= 1e9 then return ("%.2fGL"):format(n/1e9)
  elseif n >= 1e6 then return ("%.2fML"):format(n/1e6)
  elseif n >= 1e3 then return ("%.1fkL"):format(n/1e3)
  else                 return ("%dL"   ):format(n) end
end

local function drawBar(x, y, w, ratio, warnF, critF, dirHi)
  if not GP then return end
  ratio = clamp(ratio, 0, 1)
  local fill = math.floor(ratio * w)
  local col
  if dirHi then
    col = ratio>=critF and C.crit or ratio>=warnF and C.warn or C.good
  else
    col = ratio<=critF and C.crit or ratio<=warnF and C.warn or C.good
  end
  sbg(col)     GP.fill(x, y, math.max(0,fill), 1, " ")
  sbg(C.bar_m) GP.fill(x+fill, y, w-fill, 1, " ")
  sbg(C.bg)
end

-- ============================================================
--  DEPENDENCY BUNDLE  (passed to tab modules)
-- ============================================================
local deps = {
  shared=shared, C=C, W=W, H=H,
  CONTENT_Y=CONTENT_Y, CONTENT_H=CONTENT_H,
  sfg=sfg, sbg=sbg, gs=gs, GP=GP,
  drawBar=drawBar, rpad=rpad, lpad=lpad,
  fmtEU=fmtEU, fmtL=fmtL, clamp=clamp,
}

-- ============================================================
--  LOAD TAB MODULES
-- ============================================================
local tabs = {}
local tabOrder = { "NODES", "STATUS", "CONFIG", "STATS", "LOG" }

local function loadTab(name, file)
  local ok, mod = pcall(require, file)
  if ok and mod then
    mod.init(deps)
    tabs[name] = mod
  else
    tabs[name] = {
      draw=function()
        sfg(C.dim)
        gs(2, CONTENT_Y+2, "Tab " .. name .. " failed to load: " .. tostring(mod))
      end,
      handleInput=function() end,
      handleKey=function() end,
    }
  end
end

loadTab("NODES",  "ui/nodes")
loadTab("STATUS", "ui/status")
loadTab("CONFIG", "ui/config")
loadTab("STATS",  "ui/stats_tab")
loadTab("LOG",    "ui/log")

-- ============================================================
--  ALERT BEEP THREAD
-- ============================================================
-- 3 short beeps on new alert, then single reminder every 30s.
local lastAlertBeep = 0

thread.create(function()
 local okA, errA = pcall(function()
  while shared.running do
    local alerts = shared.alerts
    if #alerts > 0 then
      local now = computer.uptime()

      -- Check for any unbeep'd alert
      local hasNew = false
      for _, a in ipairs(alerts) do
        if not a.beepDone then hasNew = true; break end
      end

      if hasNew then
        -- 3 short attention beeps
        for _ = 1, 3 do
          pcall(computer.beep, 880, 0.1)
          os.sleep(0.15)
        end
        for _, a in ipairs(alerts) do a.beepDone = true end
        lastAlertBeep = computer.uptime()
      elseif (now - lastAlertBeep) >= 30 then
        -- Single reminder beep every 30s while alerts persist
        pcall(computer.beep, 660, 0.15)
        lastAlertBeep = now
      end
    end

    os.sleep(1.0)
  end
 end)
 -- Ctrl+Alt+C landed in this thread: treat it as a request to exit.
 if not okA and tostring(errA):find("interrupted", 1, true) then
   shared.running = false
 end
end):detach()

-- ============================================================
--  HEADER BAR
-- ============================================================
local function currentUTCStr()
  local ref = shared.utcRef
  if not ref then return "??:??:??" end
  local elapsed = math.floor(computer.uptime() - ref.at)
  local h, m, s = ref.hms:match("(%d+):(%d+):(%d+)")
  local total = (tonumber(h) or 0)*3600 + (tonumber(m) or 0)*60 + (tonumber(s) or 0) + elapsed
  total = total % 86400
  return ("%s  %02d:%02d:%02d UTC"):format(
    ref.date,
    math.floor(total/3600),
    math.floor((total%3600)/60),
    total%60)
end

-- Version shown in the title: the package version Bifrost installed
-- (it goes up with every release that changes Colossus). Run without
-- Bifrost, it says "dev". (2026-12, Claude Opus 5.5)
local VERSION do
  VERSION = "dev"
  local okH, hook = pcall(require, "bifrost.hook")
  if okH and type(hook) == "table" and hook.active then
    -- hook.label is newer than hook.version: boxes on an older Bifrost
    -- won't have it, so fall back to the plain number.
    local okL, l = pcall(function() return hook.label and hook.label() end)
    local okV, v = pcall(hook.version)
    if okL and l then VERSION = "v" .. tostring(l)
    elseif okV and v then VERSION = "v" .. tostring(v) end
  end
end

local function drawHeader()
  sbg(C.hdr) sfg(C.title) GP.fill(1, HDR_Y, W, 1, " ")
  gs(2, HDR_Y, "COLOSSUS  POWER GRID MASTER  " .. VERSION)
  sfg(C.dim)
  gs(40, HDR_Y, currentUTCStr())

  -- Alert count badge (column 70 to avoid overlapping the 24-char UTC string at col 40)
  local ac = #shared.alerts
  if ac > 0 then
    sfg(C.crit) gs(70, HDR_Y, ("!! %d ALERT%s !!"):format(
      ac, ac == 1 and "" or "S"))
  end

  -- Updates (2026-12, Claude Opus 5.5): release Asgard is serving and who
  -- holds the update slot. Only when Asgard on this box has reported lately.
  local a = shared.asgard
  if a and W >= 130 and computer.uptime() - (a.at or 0) < 30 then
    local who
    if a.slot then
      who = a.slot == computer.address() and "colossus" or a.slot:sub(1, 8)
      for _, id in ipairs(shared.order) do
        local n = shared.nodes[id]
        if n and n.state and n.state.box == a.slot then who = id; break end
      end
    end
    local txt = ("REL %s  "):format(tostring(a.release or "?"))
    sfg(C.dim) gs(88, HDR_Y, txt)
    if who then
      sfg(C.warn) gs(88 + #txt, HDR_Y, ("UPDATING %s %ds"):format(who, a.slotLeft or 0))
    elseif a.hold then
      sfg(C.warn) gs(88 + #txt, HDR_Y, "UPDATES HELD")
    else
      sfg(C.dim) gs(88 + #txt, HDR_Y, "slot free")
    end
  end

  -- Node summary
  local live, total = 0, #shared.order
  for _, id in ipairs(shared.order) do
    if shared.nodes[id] and not shared.nodes[id].dead then
      live = live + 1
    end
  end
  sfg(C.dim)
  gs(W-20, HDR_Y, ("Nodes: %d/%d"):format(live, total))
end

-- ============================================================
--  TAB BAR
-- ============================================================
local TAB_BTNS = {}

local function drawTabBar()
  TAB_BTNS = {}
  sbg(C.bg) sfg(C.dim) GP.fill(1, TAB_Y, W, 1, " ")
  local x = 2
  for _, name in ipairs(tabOrder) do
    local active = (shared.ui.tab == name)
    sbg(active and C.tab_ac or C.tab_in)
    sfg(active and C.sel_fg or C.btn_fg)
    local lbl = " [" .. name .. "] "
    gs(x, TAB_Y, lbl)
    table.insert(TAB_BTNS, { x=x, w=#lbl, name=name })
    x = x + #lbl + 1
  end
  sbg(C.bg)
end

-- ============================================================
--  GLOBAL STRIP
-- ============================================================
local MASTER_BTNS = {
  { x=2,  w=12, label=" SCRAM ALL  ", key="scramall" },
  { x=15, w=12, label=" AUTO: ON   ", key="auto"     },
  { x=28, w=8,  label="  EXIT  ",    key="exit"     },
}

-- Import autoEnabled state from control.lua via a shared flag
-- We use shared to communicate this since control.lua is a thread
if shared.autoEnabled == nil then shared.autoEnabled = true end

local function drawGlobalStrip()
  -- Border
  sfg(C.border) sbg(C.bg)
  gs(1, BOT_BDR_Y, ("─"):rep(W))

  -- Supercap strip
  sbg(C.panel) sfg(C.title) GP.fill(1, STRIP_Y, W, 1, " ")
  local d      = shared.cap
  local pct    = d.pct    or 0
  local online = d.online ~= false  -- true when sensors are healthy
  local ccol   = not online and C.crit
              or pct<=0.10 and C.crit or pct<=0.35 and C.warn or C.good

  gs(2, STRIP_Y, "SUPERCAP")
  if not online then
    sfg(C.crit) gs(12, STRIP_Y, "│ !! OFFLINE — auto-control suspended !!")
  else
    sfg(C.fg) gs(12, STRIP_Y, "│ Charge:")
    sfg(ccol) gs(22, STRIP_Y,
      rpad(fmtEU(d.stored or 0) .. " / " .. fmtEU(d.cap or 1), 26))
    sfg(ccol) gs(49, STRIP_Y, ("%5.1f%%"):format(pct*100))

    drawBar(56, STRIP_Y, W-90, pct, 0.35, 0.10, false)
    sbg(C.panel)

    -- Passive loss and time-to-empty overlaid on bar
    if (d.passiveLoss or 0) > 0 then
      sfg(C.dim) gs(58, STRIP_Y,
        ("Loss:%.0f/t"):format(d.passiveLoss))
    end
    if d.timeStr then
      sfg(ccol) gs(76, STRIP_Y, d.timeStr:sub(1, 20))
    end
    -- Maintenance tag at the right end of the bar: amber [MAINT] when the
    -- supercap needs it, grey MAINT? when it reports nothing either way.
    local mx = 56 + (W - 90) - 8
    if d.maint then
      sfg(C.warn) gs(mx, STRIP_Y, "[MAINT]")
    elseif d.maintKnown == false then
      sfg(C.dim) gs(mx, STRIP_Y, " MAINT?")
    end
  end

  -- Net EU/t — fixed width fields to prevent truncation
  local net  = d.net or 0
  local inn  = d.inn or 0
  local out  = d.out or 0
  -- Right-anchor the IO section with fixed column positions
  local IO_X = W - 50
  sfg(C.fg)   gs(IO_X,    STRIP_Y, "│ In:")
  sfg(C.good) gs(IO_X+6,  STRIP_Y, lpad(fmtEU(inn), 10))
  sfg(C.fg)   gs(IO_X+17, STRIP_Y, "│ Out:")
  sfg(C.warn) gs(IO_X+24, STRIP_Y, lpad(fmtEU(out), 10))
  sfg(C.fg)   gs(IO_X+35, STRIP_Y, "│ Net:")
  -- Net gets 8 chars — wide enough for any EU/t value
  sfg(net>=0 and C.good or C.crit)
  gs(IO_X+42, STRIP_Y, lpad(fmtEU(net), 8))

  -- Alert strip
  sbg(#shared.alerts>0 and C.scb or C.bg)
  sfg(#shared.alerts>0 and C.scf or C.dim)
  GP.fill(1, ALERT_Y, W, 1, " ")
  if #shared.alerts > 0 then
    local a = shared.alerts[1]
    gs(2, ALERT_Y, rpad(
      ("!! [%s] %s"):format(a.atype or "?", a.msg or ""), W-2))
  else
    sfg(C.dim) gs(2, ALERT_Y, "No active alerts.")
  end
  sbg(C.bg)

  -- Master buttons
  sfg(C.dim) GP.fill(1, BTN_Y, W, 1, " ")
  MASTER_BTNS[2].label = shared.autoEnabled
    and " AUTO: ON   " or " AUTO: OFF  "

  for _, b in ipairs(MASTER_BTNS) do
    if b.key == "scramall" then
      sbg(0x3a0000) sfg(C.scf)
    else
      local hi = (b.key=="auto" and shared.autoEnabled)
      sbg(hi and C.btn_hi or C.btn_bg) sfg(C.btn_fg)
    end
    gs(b.x, BTN_Y, b.label)
  end
  sbg(C.bg) sfg(C.fg)
end

-- ============================================================
--  FULL DRAW
-- ============================================================
-- Forward-declare so drawAll can reference them (Lua local scope starts
-- after the declaration, so functions defined before these would see globals).
local exitPrompt = false
local drawExitPrompt

-- Track the previously-drawn tab so we only clear the content area on switches.
-- Clearing every frame is what causes the flash: the blank state is briefly
-- visible before the tab repaints, even though all GPU calls are "atomic"
-- relative to event.pull yields.
local lastDrawnTab = nil

local function drawAll()
  if not GP then return end

  local tabChanged = (shared.ui.tab ~= lastDrawnTab)
  lastDrawnTab = shared.ui.tab

  -- Each section fully repaints its own rows, so a full-screen clear is
  -- never needed.  Only wipe the content area when switching tabs (to
  -- remove any text the previous tab left behind).
  if tabChanged then
    sbg(C.bg) GP.fill(1, CONTENT_Y, W, CONTENT_H, " ")
  end

  drawHeader()
  drawTabBar()

  -- Top content border
  sfg(C.border) sbg(C.bg)
  gs(1, BORDER_Y, ("─"):rep(W))

  -- Tab content (tabs are responsible for filling their own remaining rows)
  local tab = tabs[shared.ui.tab]
  if tab then tab.draw() end

  drawGlobalStrip()
  if exitPrompt then drawExitPrompt() end
  sbg(C.bg) sfg(C.fg)
  shared.ui.dirty = false
  flushBuffer()
end

-- ============================================================
--  INPUT HANDLING
-- ============================================================
local EXIT_BTNS = {
  { x=0, w=8,  label=" STOP   ", key="stop"   },
  { x=9, w=8,  label=" SCRAM  ", key="scram"  },
  { x=18, w=10, label=" CANCEL ", key="cancel" },
}

drawExitPrompt = function()
  -- Overlay a prompt bar on the button row
  sbg(0x1a1a00) sfg(C.warn)
  GP.fill(1, BTN_Y, W, 1, " ")
  gs(2, BTN_Y, "Exit: send to all nodes →")
  local bx = 28
  for _, b in ipairs(EXIT_BTNS) do
    b.x = bx
    if b.key == "scram" then sbg(0x3a0000) sfg(C.scf)
    elseif b.key == "cancel" then sbg(C.btn_bg) sfg(C.dim)
    else sbg(C.btn_hi) sfg(C.sel_fg) end
    gs(bx, BTN_Y, b.label)
    bx = bx + b.w + 1
  end
  sbg(C.bg) sfg(C.fg)
end

local function handleMasterBtn(key)
  if key == "scramall" then
    for _, id in ipairs(shared.order) do
      table.insert(shared.commands, { id=id, cmd="scram" })
    end
  elseif key == "auto" then
    shared.autoEnabled = not shared.autoEnabled
  elseif key == "exit" then
    exitPrompt = true; shared.ui.exitPrompt = true
  end
  shared.ui.dirty = true
end

local function handleExitBtn(key)
  if key == "stop" or key == "scram" then
    -- Send directly via comms rather than queuing — avoids race where
    -- shared.running = false prevents control thread from draining queue
    local c = package.loaded["colossus_comms"]
    if c then
      for _, id in ipairs(shared.order) do
        c.sendCmd(id, key)
      end
    end
    shared.running = false
  elseif key == "cancel" then
    exitPrompt = false; shared.ui.exitPrompt = false
    shared.ui.dirty = true
  end
end

local function handleTouch(x, y)
  -- Tab bar click
  if y == TAB_Y then
    for _, b in ipairs(TAB_BTNS) do
      if x >= b.x and x < b.x + b.w then
        if b.name == "NODES" then shared.ui.scroll = 0 end
        shared.ui.tab = b.name
        shared.ui.dirty = true
        return
      end
    end
  end

  -- Master buttons / exit prompt — only the actual button row
  if y == BTN_Y then
    if exitPrompt then
      for _, b in ipairs(EXIT_BTNS) do
        if x >= b.x and x < b.x + b.w then
          handleExitBtn(b.key); return
        end
      end
    else
      for _, b in ipairs(MASTER_BTNS) do
        if x >= b.x and x < b.x + b.w then
          handleMasterBtn(b.key); return
        end
      end
    end
  end

  -- Route to active tab
  local tab = tabs[shared.ui.tab]
  if tab and tab.handleInput then
    tab.handleInput(x, y)
    shared.ui.dirty = true
  end
end

local function handleKeyDown(char, code)
  -- While a CONFIG field is being edited, every key goes to the editor
  -- (previously Q opened the exit prompt mid-typing).
  local cur = tabs[shared.ui.tab]
  if cur and cur.isEditing and cur.isEditing() then
    cur.handleKey(char, code)
    return
  end
  -- Tab shortcuts: F1-F5
  if code == 59 then shared.ui.tab="NODES"; shared.ui.scroll=0; shared.ui.dirty=true; return end
  if code == 60 then shared.ui.tab="STATUS"; shared.ui.dirty=true; return end
  if code == 61 then shared.ui.tab="CONFIG"; shared.ui.dirty=true; return end
  if code == 62 then shared.ui.tab="STATS";  shared.ui.dirty=true; return end
  if code == 63 then shared.ui.tab="LOG";    shared.ui.dirty=true; return end
  -- Q = show exit prompt
  if code == 16 then exitPrompt = true; shared.ui.exitPrompt = true; shared.ui.dirty = true; return end

  -- Route to active tab (for config text input etc)
  local tab = tabs[shared.ui.tab]
  if tab and tab.handleKey then
    tab.handleKey(char, code)
  end
end

-- ============================================================
--  WAIT FOR READY
-- ============================================================
local waited = 0
while not shared.ready and waited < 10 do
  os.sleep(0.1); waited = waited + 0.1
end

-- ============================================================
--  MAIN UI LOOP
-- ============================================================
local function onInterrupt() shared.running = false end
event.listen("interrupted", onInterrupt)

drawAll()

-- pcall so the listener below is removed even if a draw errors; the
-- error is re-raised after. (2026-12, Claude Opus 5.5)
local loopOk, loopErr = pcall(function()
while shared.running do
  local deadline = computer.uptime() + 0.5

  if shared.ui.dirty then drawAll() end

  repeat
    local rem = deadline - computer.uptime()
    if rem <= 0 then break end
    local ev, p1, p2, p3, p4, p5 = event.pull(rem)

    if ev == "touch" then
      handleTouch(p2, p3)
    elseif ev == "key_down" then
      handleKeyDown(p2, p3)
    elseif ev == "scroll" then
      -- p4 = direction: 1 = wheel-up (show items above), -1 = wheel-down
      if shared.ui.tab == "NODES" then
        local maxScroll = math.max(0, #shared.order - CONTENT_H + 1)
        shared.ui.scroll = clamp((shared.ui.scroll or 0) - p4, 0, maxScroll)
        shared.ui.dirty = true
      elseif shared.ui.tab == "LOG" then
        local maxLogScroll = math.max(0, #shared.log - CONTENT_H + 8)
        shared.ui.logScroll = clamp((shared.ui.logScroll or 0) - p4, 0, maxLogScroll)
        shared.ui.dirty = true
      end
    elseif ev == "interrupted" then
      shared.running = false
    end

    -- Redraw straight away after user input. Input used to wait for the
    -- next half-second frame, so typing and tab switches lagged visibly.
    if (ev == "touch" or ev == "key_down" or ev == "scroll")
       and shared.ui.dirty and shared.running then
      drawAll()
    end
  until computer.uptime() >= deadline

  -- Force redraw on tick regardless (clock, supercap updates)
  shared.ui.dirty = true
end

end)
event.ignore("interrupted", onInterrupt)
if not loopOk then error(loopErr, 0) end

-- Shutdown display
-- Hand the GPU back to the real screen first, or the shell stays invisible.
if GP then
  if BUF then
    GP.setActiveBuffer(0)
    pcall(GP.freeBuffer, BUF)
    BUF = nil
  end
  GP.setBackground(0x000000)
  GP.setForeground(0x556677)
  GP.fill(1, 1, W, H, " ")
  GP.setForeground(0x88aacc)
  GP.set(2, 1, "COLOSSUS stopped.")
end