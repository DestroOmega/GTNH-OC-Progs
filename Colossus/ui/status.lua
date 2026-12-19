-- ============================================================
-- ui/status.lua  —  COLOSSUS v2.0
-- [STATUS] tab — per-node detail view with type renderers.
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- ============================================================

local M = {}
local shared, C, W, H, CONTENT_Y, CONTENT_H
local sfg, sbg, gs, drawBar, rpad, lpad, fmtEU, fmtL, clamp, GP

function M.init(deps)
  shared=deps.shared; C=deps.C; W=deps.W; H=deps.H
  CONTENT_Y=deps.CONTENT_Y; CONTENT_H=deps.CONTENT_H
  sfg=deps.sfg; sbg=deps.sbg; gs=deps.gs; GP=deps.GP
  drawBar=deps.drawBar; rpad=deps.rpad; lpad=deps.lpad
  fmtEU=deps.fmtEU; fmtL=deps.fmtL; clamp=deps.clamp
end

-- Threshold lookup: prefer the live values the node reports in st.thr
-- (these change when edited on the CONFIG tab), fall back to defaults.
-- The renderers used to hardcode the defaults, so after a setcfg the
-- [WARN]/[SCRAM] tags and bar colours no longer matched the node.
local function T(st, key, default)
  local v = st and st.thr and tonumber(st.thr[key])
  return v or default
end

-- ============================================================
--  BUTTONS  (built once per draw, not per frame)
-- ============================================================
local BTN_Y = 0
local BTNS  = {}

local function buildBtns(y, x, isLCE)
  BTN_Y = y
  BTNS = {
    { x=x,    w=9,  label=" START  ", key="start"  },
    { x=x+10, w=8,  label=" STOP   ", key="stop"   },
    { x=x+19, w=11,
      label = isLCE and " CLR FAULT " or " CLR SCRAM ",
      key="clr" },
    { x=x+31, w=8,  label="  AUTO  ", key="auto"   },
    { x=x+40, w=8,  label=" MANUAL ", key="manual" },
    { x=x+50, w=8,
      label = isLCE and " FAULT  " or " SCRAM  ",
      key="mscram" },
  }
end

local function buildBtnsDEHP(y, x)
  BTN_Y = y
  BTNS = {
    { x=x,    w=9,  label=" START  ", key="start"  },
    { x=x+10, w=8,  label=" STOP   ", key="stop"   },
    { x=x+19, w=11, label=" CLR SCRAM ", key="clr"    },
    { x=x+31, w=8,  label="  AUTO  ", key="auto"   },
    { x=x+40, w=8,  label=" MANUAL ", key="manual" },
    { x=x+50, w=9,  label=" RESCAN ", key="rescan" },
    { x=x+60, w=8,  label=" SCRAM  ", key="mscram" },
  }
end

local function drawBtns(st, isLCE)
  for _, b in ipairs(BTNS) do
    if b.key == "mscram" then
      sbg(0x3a0000) sfg(C.scf)
    else
      local hi = (b.key=="auto"   and st.mode=="AUTO") or
                 (b.key=="manual" and st.mode=="MANUAL")
      sbg(hi and C.btn_hi or C.btn_bg) sfg(C.btn_fg)
    end
    gs(b.x, BTN_Y, b.label)
  end
  sbg(C.bg)
end

-- ============================================================
--  FISSION RENDERER
-- ============================================================
local function renderFission(n, st, y1, x1, dw)
  local rOn = st.rxOn and not st.scram

  -- Reactor status row
  sfg(C.title) gs(x1, y1, "REACTOR")
  sfg(C.fg)    gs(x1+8, y1, "│ Status:")
  sfg(st.scram and C.scf or rOn and C.good or C.warn)
  gs(x1+18, y1, rpad(
    st.scram and "SCRAM" or rOn and "ONLINE" or "OFFLINE", 8))
  sfg(C.fg)    gs(x1+27, y1, "│ Output:")
  sfg(rOn and C.good or C.dim)
  gs(x1+37, y1, rpad(("%.0f EU/t"):format(st.euOut or 0), 14))
  sfg(C.fg)    gs(x1+52, y1, "│ HX:")
  sfg(st.hxOn and C.good or C.warn)
  gs(x1+58, y1, st.hxOn and "ACTIVE  " or "INACTIVE")
  sfg(C.fg)    gs(x1+67, y1, "│ Hu/t:")
  sfg(rOn and C.title or C.dim)
  gs(x1+74, y1, rpad(("%.0f"):format(st.huOut or 0), 8))

  -- Heat bar
  local heat = st.heat    or 0
  local maxH = st.maxHeat or 1
  local hf   = heat / maxH
  local hW, hS = T(st, "HEAT_WARN_F", 0.05), T(st, "HEAT_SCRAM_F", 0.10)
  local hcol = hf>=hS and C.crit or hf>=hW and C.warn or C.good
  sfg(C.fg)  gs(x1, y1+1, "Heat:")
  sfg(hcol)  gs(x1+6, y1+1,
    ("%6.0f/%-6.0f %5.1f%%"):format(heat, maxH, hf*100))
  drawBar(x1+27, y1+1, dw-34, hf, hW, hS, true)
  sbg(C.bg) sfg(hcol)
  gs(x1+dw-6, y1+1,
    hf>=hS and " CRIT" or hf>=hW and " WARN" or "  OK ")

  -- Turbines header
  -- Columns (relative to x1+10): NAME@0 STAT@7 BLADES@15 OUTPUT@24 SPEED@39 MAINT@49
  sfg(C.title) gs(x1, y1+3, "TURBINES")
  sfg(C.dim)   gs(x1+10, y1+3,
    "NAME   STAT    BLADES   OUTPUT         SPEED     MAINT")

  local turbs    = st.turb or {}
  local numTurbs = math.max(#turbs, 1)

  for i = 1, numTurbs do
    local row = y1+3+i
    local td  = turbs[i]
    if td then
      local bc = td.blades == nil and C.warn
              or td.blades>=75 and C.good
              or td.blades>=40 and C.warn or C.crit
      -- Label padded to 3 chars so LP1/LP2/HP1 etc. align cleanly
      sfg(C.fg) gs(x1+10, row, "[" .. rpad(td.label or "---", 3) .. "]")
      sfg(td.active and C.good or C.warn)
      gs(x1+17, row, rpad(td.active and "ON" or "OFF", 7))
      sfg(bc)   gs(x1+25, row, rpad(td.blades and ("%.0f%%"):format(td.blades) or "??", 8))
      sfg(C.fg) gs(x1+34, row, rpad(("%.0f EU/t"):format(td.eu or 0), 14))
                gs(x1+49, row, rpad(("%.0f%%"):format(td.speed or 0), 9))
      sfg(td.maint and C.warn or C.dim)
      gs(x1+59, row, td.maint and "[MAINT]" or "       ")
    else
      sfg(C.dim)
      gs(x1+10, row,
        "[ --- ] ---    ---%    ------- EU/t  ---------%  ------")
    end
  end

  -- turbEnd is the last turbine row; everything below shifts with it.
  local turbEnd = y1+3+numTurbs

  -- Coolant loop
  sfg(C.title) gs(x1, turbEnd+2, "COOLANT LOOP")

  local function fluidRow(row, lbl, stored, cap, wL, sL)
    stored=stored or 0; cap=cap or 1
    local f   = clamp(stored/cap, 0, 1)
    local col = stored<=sL and C.crit or stored<=wL and C.warn or C.good
    local tag = stored<=sL and "[SCRAM]"
             or stored<=wL and "[ WARN]" or "[  OK ]"
    sfg(C.fg) gs(x1, row, rpad(lbl, 17))
    drawBar(x1+17, row, 38, f,
      clamp(wL/cap,0,1), clamp(sL/cap,0,1), false)
    sbg(C.bg) sfg(col)
    gs(x1+57, row, (" %-6s / %-6s %5.1f%% %s"):format(
      fmtL(stored), fmtL(cap), f*100, tag))
  end

  local cool  = st.cool  or {stored=0,cap=1}
  local water = st.water or {stored=0,cap=1}
  fluidRow(turbEnd+3, "Distilled Water:",
    water.stored, water.cap,
    T(st, "WATER_WARN_L", 2000000), T(st, "WATER_SCRAM_L", 1000000))
  fluidRow(turbEnd+4, "Coolant:        ",
    cool.stored,  cool.cap,
    T(st, "COOL_WARN_L", 1000000),  T(st, "COOL_SCRAM_L", 250000))

  -- Status banner
  local srow = turbEnd+6
  if st.scram then
    sbg(C.scb) GP.fill(x1, srow, dw, 1, " ")
    sfg(C.scf)
    gs(x1, srow, rpad(
      "!! SCRAM: "..(st.smsg or "")..
      "  │  fix condition then press [CLR SCRAM]", dw))
  else
    sbg(C.bg)
    local isStandby = not rOn and st.mode == "AUTO"
    sfg(rOn and C.good or isStandby and C.title or C.warn)
    local stxt = rOn and "RUNNING NORMALLY"
              or (isStandby and "AUTO — STANDBY" or "OFFLINE — MANUAL")
    gs(x1, srow, rpad("STATUS: "..stxt, dw))
  end
  sbg(C.bg)

  -- Buttons
  buildBtns(turbEnd+8, x1, false)
  drawBtns(st, false)
end

-- ============================================================
--  LCE RENDERER
-- ============================================================
local function renderLCE(n, st, y1, x1, dw)
  local rOn = st.rxOn and not st.scram

  sfg(C.title) gs(x1, y1, "ENGINES")
  sfg(C.fg)    gs(x1+8, y1, "│ Status:")
  sfg(st.scram and C.scf or rOn and C.good or C.warn)
  gs(x1+18, y1,
    rpad(st.scram and "FAULT" or rOn and "RUNNING" or "OFFLINE", 8))
  sfg(C.fg)    gs(x1+27, y1, "│ Total Output:")
  sfg(rOn and C.good or C.dim)
  gs(x1+42, y1, rpad(("%.0f EU/t"):format(st.euOut or 0), 14))

  sfg(C.dim) gs(x1, y1+2,
    rpad("NAME   STAT     EU/t            FUEL             EFF   MAINT", dw))

  local engines = st.engines or {}
  for i, e in ipairs(engines) do
    local row = y1+2+i
    local fc  = (e.fuelCap or 1)>0 and (e.fuel or 0)/(e.fuelCap or 1) or 0
    local fcol= (e.fuel or 0)<=500  and C.crit
             or (e.fuel or 0)<=5000 and C.warn or C.good
    sfg(C.fg) gs(x1, row, "[" .. rpad(e.label or "--", 4) .. "]")
    sfg(e.active and C.good or C.warn)
    gs(x1+7, row, rpad(e.active and "ON" or "OFF", 8))
    sfg(C.fg)
    gs(x1+16, row, rpad(("%.0f EU/t"):format(e.eu or 0), 14))
    drawBar(x1+31, row, 18, clamp(fc,0,1),
      clamp(5000/math.max(1,e.fuelCap or 1),0,1),
      clamp(500/math.max(1,e.fuelCap or 1),0,1), false)
    sbg(C.bg) sfg(fcol)
    gs(x1+51, row, (" %-6s/%-6s %4.1f%%"):format(
      fmtL(e.fuel or 0), fmtL(e.fuelCap or 1), fc*100))
    sfg(C.fg)
    gs(x1+70, row, rpad(("%.0f%%"):format(e.eff or 0), 5))
    sfg(e.maint and C.warn or C.dim)
    gs(x1+76, row, e.maint and "[MAINT]" or "       ")
  end

  -- Status banner
  local srow = y1 + 9
  if st.scram then
    sbg(C.scb) GP.fill(x1, srow, dw, 1, " ")
    sfg(C.scf)
    gs(x1, srow, rpad(
      "!! FAULT: "..(st.smsg or "")..
      "  │  fix condition then press [CLR FAULT]", dw))
  else
    sbg(C.bg)
    local isStandby = not rOn and st.mode == "AUTO"
    sfg(rOn and C.good or isStandby and C.title or C.warn)
    local stxt = rOn and "RUNNING"
              or (isStandby and "AUTO — STANDBY" or "OFFLINE — MANUAL")
    gs(x1, srow, rpad("STATUS: "..stxt, dw))
  end
  sbg(C.bg)

  buildBtns(y1+11, x1, true)
  drawBtns(st, true)
end

-- ============================================================
--  EU REACTOR RENDERER  (Prometheus — no coolant loop)
-- ============================================================
local function renderEUReactor(n, st, y1, x1, dw)
  local rOn = st.rxOn and not st.scram

  sfg(C.title) gs(x1, y1, "EU REACTOR")
  sfg(C.fg)    gs(x1+11, y1, "│ Status:")
  sfg(st.scram and C.scf or rOn and C.good or C.warn)
  gs(x1+21, y1, rpad(
    st.scram and "SCRAM" or rOn and "ONLINE" or "OFFLINE", 8))
  sfg(C.fg)    gs(x1+30, y1, "│ Output:")
  sfg(rOn and C.good or C.dim)
  gs(x1+40, y1, rpad(("%.0f EU/t"):format(st.euOut or 0), 14))

  -- Heat bar
  local heat = st.heat    or 0
  local maxH = st.maxHeat or 1
  local hf   = heat / math.max(maxH, 1)
  local hW, hS = T(st, "HEAT_WARN_F", 0.05), T(st, "HEAT_SCRAM_F", 0.10)
  local hcol = hf>=hS and C.crit or hf>=hW and C.warn or C.good
  sfg(C.fg)  gs(x1, y1+2, "Heat:")
  sfg(hcol)  gs(x1+6, y1+2,
    ("%6.0f/%-6.0f %5.1f%%"):format(heat, maxH, hf*100))
  drawBar(x1+27, y1+2, dw-34, hf, hW, hS, true)
  sbg(C.bg) sfg(hcol)
  gs(x1+dw-6, y1+2,
    hf>=hS and " CRIT" or hf>=hW and " WARN" or "  OK ")

  -- Status banner
  local srow = y1+4
  if st.scram then
    sbg(C.scb) GP.fill(x1, srow, dw, 1, " ")
    sfg(C.scf)
    gs(x1, srow, rpad(
      "!! SCRAM: "..(st.smsg or "")..
      "  │  fix condition then press [CLR SCRAM]", dw))
  else
    sbg(C.bg)
    local isStandby = not rOn and st.mode == "AUTO"
    sfg(rOn and C.good or isStandby and C.title or C.warn)
    local stxt = rOn and "RUNNING NORMALLY"
              or (isStandby and "AUTO — STANDBY" or "OFFLINE — MANUAL")
    gs(x1, srow, rpad("STATUS: "..stxt, dw))
  end
  sbg(C.bg)

  buildBtns(y1+6, x1, false)
  drawBtns(st, false)
end

-- ============================================================
--  DEHP RENDERER  (Vulcanus — geothermal heat pump + turbines)
-- ============================================================
local function renderDEHP(n, st, y1, x1, dw)
  local rOn = st.rxOn and not st.scram

  -- DEHP status row
  sfg(C.title) gs(x1, y1, "DEHP")
  sfg(C.fg)    gs(x1+5, y1, "│ Status:")
  sfg(st.scram and C.scf or rOn and C.good or C.warn)
  gs(x1+15, y1, rpad(
    st.scram and "SCRAM" or rOn and "ONLINE" or "OFFLINE", 8))
  sfg(C.fg)    gs(x1+24, y1, "│ Output:")
  sfg(rOn and C.good or C.dim)
  gs(x1+34, y1, rpad(("%.0f EU/t"):format(st.euOut or 0), 14))
  sfg(C.fg)    gs(x1+49, y1, "│ EHX:")
  sfg(st.hxOn and C.good or C.warn)
  gs(x1+56, y1, st.hxOn and "ACTIVE  " or "INACTIVE")
  sfg(C.fg)    gs(x1+65, y1, "│ Steam:")
  sfg(rOn and C.title or C.dim)
  gs(x1+74, y1, rpad(("%.0f"):format(st.hxSteam or 0), 8))

  -- EU draw / EHX health row (replaces heat bar — DEHP has no variable heat)
  sfg(C.fg)  gs(x1, y1+1, "EU Draw:")
  sfg(rOn and C.title or C.dim)
  gs(x1+9, y1+1, rpad(("%.0f EU/t"):format(st.euIn or 0), 14))
  local overheat = st.hxOverheat or 0
  if overheat > 0 and st.hxAlarm then
    sfg(C.crit)
    gs(x1+24, y1+1, rpad(("!! EHX OVERHEAT: %.0f L/s — SCRAM"):format(overheat), 36))
  elseif overheat > 0 then
    sfg(C.warn)
    gs(x1+24, y1+1, rpad(("EHX overheat: %.0f L/s"):format(overheat), 36))
  else
    sfg(C.dim)
    gs(x1+24, y1+1, rpad("EHX heat loop nominal", 36))
  end

  -- Turbines header
  sfg(C.title) gs(x1, y1+3, "TURBINES")
  sfg(C.dim)   gs(x1+10, y1+3,
    "NAME   STAT    BLADES   OUTPUT         SPEED     MAINT")

  local turbs    = st.turb or {}
  local numTurbs = math.max(#turbs, 1)

  for i = 1, numTurbs do
    local row = y1+3+i
    local td  = turbs[i]
    if td then
      local bc = td.blades == nil and C.warn
              or td.blades>=75 and C.good
              or td.blades>=40 and C.warn or C.crit
      sfg(C.fg) gs(x1+10, row, "[" .. rpad(td.label or "---", 3) .. "]")
      sfg(td.active and C.good or C.warn)
      gs(x1+17, row, rpad(td.active and "ON" or "OFF", 7))
      sfg(bc)   gs(x1+25, row, rpad(td.blades and ("%.0f%%"):format(td.blades) or "??", 8))
      sfg(C.fg) gs(x1+34, row, rpad(("%.0f EU/t"):format(td.eu or 0), 14))
                gs(x1+49, row, rpad(("%.0f%%"):format(td.speed or 0), 9))
      sfg(td.maint and C.warn or C.dim)
      gs(x1+59, row, td.maint and "[MAINT]" or "       ")
    else
      sfg(C.dim)
      gs(x1+10, row,
        "[ --- ] ---    ---%    ------- EU/t  ---------%  ------")
    end
  end

  local turbEnd = y1+3+numTurbs

  -- Coolant loop
  sfg(C.title) gs(x1, turbEnd+2, "COOLANT LOOP")

  local function fluidRow(row, lbl, stored, cap, wL, sL)
    stored=stored or 0; cap=cap or 1
    local f   = clamp(stored/cap, 0, 1)
    local col = stored<=sL and C.crit or stored<=wL and C.warn or C.good
    local tag = stored<=sL and "[SCRAM]"
             or stored<=wL and "[ WARN]" or "[  OK ]"
    sfg(C.fg) gs(x1, row, rpad(lbl, 17))
    drawBar(x1+17, row, 38, f,
      clamp(wL/cap,0,1), clamp(sL/cap,0,1), false)
    sbg(C.bg) sfg(col)
    gs(x1+57, row, (" %-6s / %-6s %5.1f%% %s"):format(
      fmtL(stored), fmtL(cap), f*100, tag))
  end

  local cool  = st.cool  or {stored=0,cap=1}
  local water = st.water or {stored=0,cap=1}
  fluidRow(turbEnd+3, "Distilled Water:",
    water.stored, water.cap,
    T(st, "WATER_WARN_L", 5000000), T(st, "WATER_SCRAM_L", 2000000))
  fluidRow(turbEnd+4, "Coolant:        ",
    cool.stored,  cool.cap,
    T(st, "COOL_WARN_L", 1000000),  T(st, "COOL_SCRAM_L", 250000))

  -- Status banner
  local srow = turbEnd+6
  if st.scram then
    sbg(C.scb) GP.fill(x1, srow, dw, 1, " ")
    sfg(C.scf)
    gs(x1, srow, rpad(
      "!! SCRAM: "..(st.smsg or "")..
      "  │  fix condition then press [CLR SCRAM]", dw))
  else
    sbg(C.bg)
    local isStandby = not rOn and st.mode == "AUTO"
    sfg(rOn and C.good or isStandby and C.title or C.warn)
    local stxt = rOn and "RUNNING NORMALLY"
              or (isStandby and "AUTO — STANDBY" or "OFFLINE — MANUAL")
    gs(x1, srow, rpad("STATUS: "..stxt, dw))
  end
  sbg(C.bg)

  buildBtnsDEHP(turbEnd+8, x1)
  drawBtns(st, false)
end

-- ============================================================
--  RENDERER DISPATCH
-- ============================================================
local RENDERERS = {
  fission    = renderFission,
  dehp       = renderDEHP,
  gasturbine = renderLCE,
  eu_reactor = renderEUReactor,
  lftr       = function(n, st, y1, x1, dw)
    sfg(C.dim)
    gs(x1, y1+2, "[ LFTR renderer not yet implemented ]")
  end,
}

function M.draw()
  local id = shared.ui.selected
  if not id then
    sfg(C.dim)
    gs(2, CONTENT_Y+3, "No node selected. Go to [NODES] tab and select one.")
    return
  end

  local n  = shared.nodes[id]
  local st = n and n.state

  -- Node header bar
  sbg(C.hdr) sfg(C.title)
  GP.fill(1, CONTENT_Y, W, 1, " ")
  local label = n and n.cfg and n.cfg.label or id
  gs(2, CONTENT_Y,
    rpad("  " .. label:upper() .. "  ·  " ..
      ((n and n.ntype or "?"):upper()), W-12))
  sfg((st and st.mode=="AUTO") and C.good or C.warn)
  gs(W-8, CONTENT_Y, "[" .. (st and st.mode or "?") .. "]")
  sbg(C.bg)

  if not st then
    sfg(C.dim)
    gs(2, CONTENT_Y+3, "Waiting for state data from " .. id .. "...")
    return
  end

  local renderer = RENDERERS[n and n.ntype or "?"] or
    function() sfg(C.dim); gs(2, CONTENT_Y+3, "Unknown node type.") end

  renderer(n, st, CONTENT_Y+2, 2, W-2)
end

function M.handleInput(x, y)
  -- Check button hits
  if y == BTN_Y then
    for _, b in ipairs(BTNS) do
      if x >= b.x and x < b.x + b.w then
        local id = shared.ui.selected
        if id then
          local cmd = b.key == "mscram" and "scram" or b.key
          table.insert(shared.commands, { id=id, cmd=cmd })
        end
        break
      end
    end
  end
end

return M
