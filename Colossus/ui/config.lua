-- ============================================================
-- ui/config.lua  —  COLOSSUS v2.2
-- Written by Claude (Anthropic), directed by DestroOmega.
-- [CONFIG] tab — per-node configuration editor.
-- Fixed: keyboard input, backspace, per-node save, notes field,
--        maintenance group button.
-- ============================================================

local M = {}
local shared, C, W, H, CONTENT_Y, CONTENT_H
local sfg, sbg, gs, rpad, lpad, GP
local fs = require("filesystem")

function M.init(deps)
  shared=deps.shared; C=deps.C; W=deps.W; H=deps.H
  CONTENT_Y=deps.CONTENT_Y; CONTENT_H=deps.CONTENT_H
  sfg=deps.sfg; sbg=deps.sbg; gs=deps.gs; GP=deps.GP
  rpad=deps.rpad; lpad=deps.lpad
end

local computer = require("computer")

-- Edit state
local editing       = nil   -- field key being edited
local editBuf       = ""
local editBtns      = {}    -- populated on draw
local confirmDelete = false -- waiting for decommission confirmation

local GROUPS = { "baseload", "peaking", "backup", "maintenance" }

local function saveNodeCfg(id)
  local n = shared.nodes[id]
  if not n then return end
  local dir = "/etc/colossus/nodes/"
  if not fs.exists(dir) then pcall(fs.makeDirectory, dir) end
  local f = io.open(dir .. id .. ".cfg", "w")
  if f then
    f:write("priority=" .. (n.cfg.priority or 99)         .. "\n")
    f:write("cap_on="   .. (n.cfg.cap_on   or 0.40)       .. "\n")
    f:write("cap_off="  .. (n.cfg.cap_off  or 0.80)       .. "\n")
    f:write("group="    .. (n.cfg.group    or "baseload")  .. "\n")
    f:write("label="    .. (n.cfg.label    or id)          .. "\n")
    f:write("notes="    .. (n.cfg.notes    or "")          .. "\n")
    f:write("ntype="    .. (n.ntype        or "unknown")   .. "\n")
    f:close()
  end
end

local function drawField(row, label, value, fieldKey, editCol)
  sfg(C.dim) gs(2, row, rpad(label, 18))
  local isEditing = (editing == fieldKey)
  sbg(isEditing and C.sel_bg or C.bg)
  sfg(isEditing and C.sel_fg or C.fg)
  local dispVal = isEditing and (editBuf .. "_") or tostring(value or "")
  gs(editCol, row, rpad(dispVal, 30))
  sbg(C.bg)
  -- Only register clickable if editable
  if fieldKey then
    table.insert(editBtns, { x=editCol, y=row, w=30, key=fieldKey })
  end
end

-- The framework only wipes the content area on a tab switch, and this tab's
-- layout changes shape (edit help line, decommission prompt, threshold
-- list, long notes). Wipe it ourselves whenever the shape changes, or the
-- old text stays on screen: e.g. "[ YES, REMOVE ]" after cancelling.
local lastLayout = nil

function M.draw()
  editBtns = {}

  local id = shared.ui.selected
  do
    local node = id and shared.nodes[id]
    local thr  = node and node.state and node.state.thr
    local nThr = 0
    if type(thr) == "table" then for _ in pairs(thr) do nThr = nThr + 1 end end
    local layout = table.concat({ tostring(id), tostring(editing),
      tostring(confirmDelete), nThr }, "|")
    if layout ~= lastLayout then
      lastLayout = layout
      sbg(C.bg) GP.fill(1, CONTENT_Y, W, CONTENT_H, " ")
    end
  end
  if not id then
    sfg(C.dim)
    gs(2, CONTENT_Y+2, "No node selected. Go to [NODES] tab first.")
    return
  end

  local n = shared.nodes[id]
  if not n then return end

  local cfg = n.cfg or {}
  local y   = CONTENT_Y + 1
  local ex  = 22

  -- Header
  sbg(C.hdr) sfg(C.title) GP.fill(1, CONTENT_Y, W, 1, " ")
  gs(2, CONTENT_Y, "  CONFIG: " .. (cfg.label or id):upper())
  if editing then
    sfg(C.warn)
    gs(W-35, CONTENT_Y, "Editing — Enter to save, Esc to cancel")
  end
  sbg(C.bg)

  -- Node identity
  sfg(C.title) gs(2, y, "NODE IDENTITY"); y = y + 1
  drawField(y, "Label:",   cfg.label or id,  "label",    ex); y = y + 1
  drawField(y, "Notes:",   cfg.notes or "",  "notes",    ex); y = y + 1
  -- Display-only fields (no fieldKey)
  sfg(C.dim) gs(2, y, rpad("Node ID:", 18))
  sfg(C.fg)  gs(ex, y, rpad(id, 30)); y = y + 1
  sfg(C.dim) gs(2, y, rpad("Type:", 18))
  sfg(C.fg)  gs(ex, y, rpad(n.ntype or "?", 30)); y = y + 2

  -- Auto control
  sfg(C.title) gs(2, y, "AUTO CONTROL"); y = y + 1
  drawField(y, "Start below (%):",
    ("%.0f"):format((cfg.cap_on  or 0.4)*100), "cap_on",  ex); y = y + 1
  drawField(y, "Stop above (%):",
    ("%.0f"):format((cfg.cap_off or 0.8)*100), "cap_off", ex); y = y + 1
  drawField(y, "Priority:",
    cfg.priority or 99,                         "priority", ex); y = y + 1

  -- Group selector
  sfg(C.dim) gs(2, y, rpad("Group:", 18))
  local bx = ex
  for _, grp in ipairs(GROUPS) do
    local active = (cfg.group == grp)
    sbg(active and C.btn_hi or C.btn_bg)
    sfg(active and C.sel_fg or C.btn_fg)
    -- Color maintenance group differently
    if grp == "maintenance" then
      sbg(active and 0x3a2200 or C.btn_bg)
      sfg(active and C.warn  or C.dim)
    end
    local lbl = " " .. grp .. " "
    gs(bx, y, lbl)
    table.insert(editBtns, { x=bx, y=y, w=#lbl, key="group_"..grp })
    bx = bx + #lbl + 1
  end
  sbg(C.bg); y = y + 2

  -- Node-reported thresholds (live values from state packets). Edits are
  -- pushed via 'setcfg'; the node validates, applies, and persists them,
  -- and the shown value refreshes from its next state packet (~2s).
  local thr = n.state and n.state.thr
  if type(thr) == "table" and next(thr) then
    sfg(C.title) gs(2, y, "NODE THRESHOLDS  (pushed to node)"); y = y + 1
    local keys = {}
    for k in pairs(thr) do table.insert(keys, k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
      drawField(y, k .. ":", thr[k], "thr_" .. k, ex); y = y + 1
    end
    y = y + 1
  end

  -- Save button
  sbg(C.btn_bg) sfg(C.btn_fg)
  gs(2, y, " [ SAVE CONFIG ] ")
  table.insert(editBtns, { x=2, y=y, w=17, key="save" })
  sbg(C.bg)

  -- Decommission button / confirm prompt
  if not confirmDelete then
    sbg(0x2a0808) sfg(C.scf)
    gs(22, y, " [ DECOMMISSION NODE ] ")
    table.insert(editBtns, { x=22, y=y, w=23, key="decommission" })
    sbg(C.bg)
  else
    sbg(0x3a0000) sfg(C.warn)
    GP.fill(2, y, W-3, 1, " ")
    gs(2, y, "CONFIRM decommission " .. (cfg.label or id) .. "?  ")
    sfg(C.scf)
    gs(40, y, " [ YES, REMOVE ] ")
    table.insert(editBtns, { x=40, y=y, w=17, key="decommission_yes" })
    sbg(C.btn_bg) sfg(C.dim)
    gs(58, y, " [ CANCEL ] ")
    table.insert(editBtns, { x=58, y=y, w=12, key="decommission_cancel" })
    sbg(C.bg)
  end

  -- Help text
  if editing then
    y = y + 2
    sfg(C.dim)
    gs(2, y, "Editing: " .. editing ..
      " — type value, Enter to confirm, Esc to cancel, Backspace to delete")
  end
end

function M.handleInput(x, y)
  for _, b in ipairs(editBtns) do
    if y == b.y and x >= b.x and x < b.x + b.w then
      local id = shared.ui.selected
      local n  = id and shared.nodes[id]
      if not n then return end

      if b.key == "save" then
        editing = nil
        saveNodeCfg(id)
        shared.ui.dirty = true

      elseif b.key == "decommission" then
        confirmDelete = true
        shared.ui.dirty = true

      elseif b.key == "decommission_cancel" then
        confirmDelete = false
        shared.ui.dirty = true

      elseif b.key == "decommission_yes" then
        -- SCRAM the node before removing it
        local c = package.loaded["colossus_comms"]
        if c then c.sendCmd(id, "scram") end

        -- Remove from order list
        for i = #shared.order, 1, -1 do
          if shared.order[i] == id then
            table.remove(shared.order, i)
            break
          end
        end

        -- Remove from node registry
        shared.nodes[id] = nil

        -- Delete config file
        local cfgPath = "/etc/colossus/nodes/" .. id .. ".cfg"
        if fs.exists(cfgPath) then pcall(fs.remove, cfgPath) end

        -- Log the event (LOG tab only: writing to stderr here printed
        -- straight across the live UI)
        local label = n.cfg and n.cfg.label or id
        local log = shared.log
        if log then
          table.insert(log, 1, {
            t     = computer.uptime(),
            msg   = "Node " .. label .. " decommissioned",
            level = "WARN",
          })
          while #log > (shared.maxLog or 200) do table.remove(log) end
        end

        -- Reset UI state and switch to NODES tab
        confirmDelete       = false
        editing             = nil
        shared.ui.selected  = nil
        shared.ui.tab       = "NODES"
        shared.ui.scroll    = 0
        shared.ui.dirty     = true

      elseif b.key and b.key:sub(1,6) == "group_" then
        n.cfg.group = b.key:sub(7)
        shared.ui.dirty = true

      elseif b.key and b.key:sub(1,4) == "thr_" then
        editing = b.key
        local thr = n.state and n.state.thr
        local tk  = b.key:sub(5)
        editBuf = (thr and thr[tk] ~= nil) and tostring(thr[tk]) or ""
        shared.ui.dirty = true

      elseif b.key then
        editing = b.key
        -- Pre-fill with current value
        if     b.key == "cap_on"   then
          editBuf = tostring(math.floor((n.cfg.cap_on  or 0.4)*100))
        elseif b.key == "cap_off"  then
          editBuf = tostring(math.floor((n.cfg.cap_off or 0.8)*100))
        elseif b.key == "priority" then
          editBuf = tostring(n.cfg.priority or 99)
        elseif b.key == "label"    then
          editBuf = n.cfg.label or id
        elseif b.key == "notes"    then
          editBuf = n.cfg.notes or ""
        end
        shared.ui.dirty = true
      end
      return
    end
  end
end

-- init.lua asks this before treating Q / F-keys as shortcuts, so typing
-- a "q" into a label no longer pops the exit prompt.
function M.isEditing() return editing ~= nil end

function M.handleKey(char, code)
  if not editing then return end
  local id = shared.ui.selected
  local n  = id and shared.nodes[id]
  if not n then return end

  if code == 28 then  -- Enter: confirm
    local val = editBuf
    if editing == "cap_on"  then
      n.cfg.cap_on = math.max(0.01, math.min(0.99,
        (tonumber(val) or 40)/100))
    elseif editing == "cap_off" then
      n.cfg.cap_off = math.max(0.01, math.min(0.99,
        (tonumber(val) or 80)/100))
    elseif editing == "priority" then
      n.cfg.priority = math.max(1, math.min(99, tonumber(val) or 99))
      -- Re-sort now; the order used to be fixed until the next restart.
      table.sort(shared.order, function(a, b)
        local pa = shared.nodes[a] and shared.nodes[a].cfg.priority or 99
        local pb = shared.nodes[b] and shared.nodes[b].cfg.priority or 99
        return pa < pb
      end)
    elseif editing == "label" then
      n.cfg.label = val:sub(1, 24)
    elseif editing == "notes" then
      n.cfg.notes = val:sub(1, 60)
    elseif editing:sub(1,4) == "thr_" then
      -- Queue a setcfg push to the node (validated + persisted there)
      local num = tonumber(val)
      if num then
        table.insert(shared.commands,
          { id=id, cmd="setcfg", key=editing:sub(5), val=num })
      end
    end
    editing = nil
    -- Ensure cap_on is always below cap_off
    if (n.cfg.cap_on or 0.4) >= (n.cfg.cap_off or 0.8) then
      n.cfg.cap_off = math.min(0.99, (n.cfg.cap_on or 0.4) + 0.10)
    end
    shared.ui.dirty = true

  elseif code == 1 then  -- Esc: cancel
    editing       = nil
    editBuf       = ""
    confirmDelete = false
    shared.ui.dirty = true

  elseif code == 14 then  -- Backspace
    if #editBuf > 0 then
      editBuf = editBuf:sub(1, -2)
      shared.ui.dirty = true
    end

  elseif char and char >= 32 and char < 127 then
    -- Printable ASCII only — excludes control chars like backspace (8)
    if #editBuf < 60 then
      editBuf = editBuf .. string.char(char)
      shared.ui.dirty = true
    end
  end
end

return M
