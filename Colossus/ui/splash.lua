-- ui/splash.lua : COLOSSUS boot sequence.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Runs while colossus.lua waits for its control thread to come up, so it
-- costs no time: the control, comms and stats threads are already running
-- when this starts. The status lines are real (control thread, supercap,
-- nodes heard, Asgard); the litany is decoration. Any key skips it.
-- Off: run "colossus --nosplash", or create /etc/colossus/nosplash.

local component = require("component")
local computer  = require("computer")
local event     = require("event")

local S = {}
S.MIN_S, S.MAX_S = 3.5, 10      -- always show this long; never longer than this

local AMBER, DIM, GREEN, RED, WHITE, BG = 0xFFB000, 0x7A5A10, 0x33FF66, 0xFF4433, 0xFFFFFF, 0x000000

-- 5-row block font, just the letters COLOSSUS needs
local FONT = {
  C = { " ### ", "#    ", "#    ", "#    ", " ### " },
  O = { " ### ", "#   #", "#   #", "#   #", " ### " },
  L = { "#    ", "#    ", "#    ", "#    ", "#### " },
  S = { " ####", "#    ", " ### ", "    #", "#### " },
  U = { "#   #", "#   #", "#   #", "#   #", " ### " },
}

-- Banner rows for a word; `wide` doubles every pixel horizontally.
function S.banner(word, wide)
  local rows = { "", "", "", "", "" }
  for ch in word:gmatch(".") do
    local g = FONT[ch] or FONT.O
    for r = 1, 5 do
      local line = g[r] .. " "
      if wide then line = line:gsub(".", "%0%0") end
      rows[r] = rows[r] .. line
    end
  end
  for r = 1, 5 do rows[r] = rows[r]:gsub("#", "\u{2588}"):gsub("%s+$", "") end
  return rows
end

local function ulen(s) return utf8.len(s) or #s end
local function usub(s, n)
  if n <= 0 then return "" end
  local b = utf8.offset(s, n + 1)
  return b and s:sub(1, b - 1) or s
end

-- version label, if Bifrost installed us
local function version()
  local okH, hook = pcall(require, "bifrost.hook")
  if okH and type(hook) == "table" and hook.active then
    local okL, l = pcall(function() return hook.label and hook.label() end)
    if okL and l then return "v" .. l end
    local okV, v = pcall(hook.version)
    if okV and v then return "v" .. tostring(v) end
  end
  return "dev"
end

function S.wanted(args)
  for _, a in ipairs(args or {}) do if a == "--nosplash" then return false end end
  local f = io.open("/etc/colossus/nosplash", "r")
  if f then f:close(); return false end
  return component.isAvailable("gpu") and component.isAvailable("screen")
end

function S.run(shared)
  local gpu = component.gpu
  local W, H = gpu.maxResolution()
  gpu.setResolution(W, H)
  local color = (gpu.getDepth and gpu.getDepth() or 1) > 1
  local fg, bg = nil, nil
  local function col(f, b)
    if not color then return end
    if b and b ~= bg then gpu.setBackground(b); bg = b end
    if f ~= fg then gpu.setForeground(f); fg = f end
  end
  col(AMBER, BG)
  gpu.fill(1, 1, W, H, " ")

  local t0 = computer.uptime()
  local skipped = false
  -- one animation frame; returns false once a key was pressed
  local function frame(s)
    if skipped then return false end
    local ev = event.pull(s or 0.05, "key_down")
    if ev then skipped = true; return false end
    return true
  end

  -- 1. Banner sweeps in left to right
  local wide = W >= 110
  local rows = S.banner("COLOSSUS", wide)
  local bw = ulen(rows[1])
  local bx = math.max(1, (W - bw) // 2 + 1)
  local by = math.max(2, H // 2 - 10)
  local step = wide and 8 or 4
  for shown = step, bw + step, step do
    for r = 1, 5 do
      col(r == 3 and AMBER or (r % 2 == 0 and AMBER or DIM))
      gpu.set(bx, by + r - 1, usub(rows[r], math.min(shown, bw)))
    end
    if not frame(0.03) then break end
  end
  for r = 1, 5 do col(AMBER); gpu.set(bx, by + r - 1, rows[r]) end

  local function center(y, text, c)
    col(c); gpu.set(math.max(1, (W - ulen(text)) // 2 + 1), y, text)
  end
  center(by + 6, "POWER GRID MASTER  \u{2219}  " .. version(), WHITE)
  center(by + 8, "++ THE MACHINE SPIRIT AWAKENS ++", DIM)

  -- 2. Boot log: decoration first, then real checks as they resolve
  local lw = math.min(64, W - 4)
  local lx = math.max(1, (W - lw) // 2 + 1)
  local ly = by + 11
  local line = 0
  local function logLine(label, status, sc)
    line = line + 1
    local y = ly + line - 1
    if y > H - 3 then return y end
    local dots = lw - ulen(label) - ulen(status) - 2
    col(GREEN); gpu.set(lx, y, label .. " " .. ("."):rep(math.max(1, dots)) .. " ")
    col(sc or GREEN); gpu.set(lx + lw - ulen(status), y, status)
    return y
  end
  local function setStatus(y, label, status, sc)        -- redraw the whole row
    if y > H - 3 then return end
    local dots = lw - ulen(label) - ulen(status) - 2
    col(GREEN); gpu.set(lx, y, label .. " " .. ("."):rep(math.max(1, dots)) .. " ")
    col(sc or GREEN); gpu.set(lx + lw - ulen(status), y, status)
  end

  local litany = {
    { "Invoking the Machine Spirit", "[ OK ]" },
    { ("Anointing the cogitator (%d KB free)"):format(
        math.floor((computer.freeMemory and computer.freeMemory() or 0) / 1024)), "[ OK ]" },
    { "Reciting the Litany of Ignition", "[ OK ]" },
  }
  for _, l in ipairs(litany) do
    logLine(l[1], l[2])
    if not frame(0.25) then break end
  end

  -- real checks: shown as WAIT until they come true (or time runs out)
  local checks = {
    { label = "Control thread", test = function() return shared.ready and "[ OK ]" end },
    { label = "Supercapacitor link", test = function()
        return shared.cap and shared.cap.online and ("%.1f%%"):format((shared.cap.pct or 0) * 100) end },
    { label = "Vox-net (nodes heard)", test = function()
        local n = 0
        for _, nd in pairs(shared.nodes or {}) do if nd.lastSeen and nd.lastSeen > 0 then n = n + 1 end end
        return n > 0 and (n .. " heard") end },
    { label = "Asgard update server", test = function()
        return shared.asgard and ("rel " .. tostring(shared.asgard.release)) end },
  }
  if not skipped then
    for _, c in ipairs(checks) do c.y = logLine(c.label, "[WAIT]", AMBER) end
  end

  -- 3. Progress bar and wait: until every check resolves (after MIN_S),
  --    or MAX_S passes, or a key is pressed.
  local barY = H - 1
  local barW = math.min(64, W - 4)
  local barX = math.max(1, (W - barW) // 2 + 1)
  local lastFill = -1
  while not skipped do
    local now = computer.uptime() - t0
    local pending = 0
    for _, c in ipairs(checks) do
      if not c.done then
        local ok, res = pcall(c.test)
        if ok and res then c.done = true; setStatus(c.y, c.label, res, GREEN)
        else pending = pending + 1 end
      end
    end
    local fill = math.floor(barW * math.min(1, now / S.MIN_S))
    if fill ~= lastFill and color then
      lastFill = fill
      gpu.setBackground(AMBER); gpu.fill(barX, barY, fill, 1, " ")
      gpu.setBackground(0x2A2000); gpu.fill(barX + fill, barY, barW - fill, 1, " ")
      gpu.setBackground(BG); bg = BG
    end
    if now >= S.MIN_S and (pending == 0 or shared.ready and now >= S.MIN_S + 2) then break end
    if now >= S.MAX_S then break end
    if not frame(0.1) then break end
  end

  -- whatever never answered gets marked
  if not skipped then
    for _, c in ipairs(checks) do
      if not c.done then setStatus(c.y, c.label, c.label == "Control thread" and "[FAIL]" or "[ -- ]",
        c.label == "Control thread" and RED or DIM) end
    end
    center(H - 2, "Praise the Omnissiah.", DIM)
    frame(0.6)
  end
  col(WHITE, BG)
  return skipped
end

return S
