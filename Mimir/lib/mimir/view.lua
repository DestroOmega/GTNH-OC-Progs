-- mimir/view.lua : screen drawing and keyboard input for Mimir.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Draws straight to the GPU (no term library), so it behaves the same on
-- every screen tier: colour on tier 2/3, plain on tier 1.

local component = require("component")
local event     = require("event")

local V = {}

local K = { enter = 28, back = 14, up = 200, down = 208, pgup = 201, pgdn = 209,
            home = 199, ["end"] = 207, esc = 1, left = 203, right = 205 }
V.K = K

local C = { bg = 0x000000, fg = 0xDDDDDD, barBg = 0x1F3A5F, barFg = 0xFFFFFF,
            head = 0xFFCC33, dim = 0x888888, selBg = 0x335577, err = 0xFF5555, hit = 0x55FF55 }

-- Markdown colours (2026-12, Claude Opus 5.5). Tier 2 screens snap these to
-- their 16-colour palette; tier 1 ignores colour and shows plain text.
local CODE_BG = 0x1A1A1A
local KIND = {           -- whole-line colour by line kind: fg, bg
  head = { 0xFFCC33 }, h1 = { 0xFFCC33 }, h2 = { 0xFFDD77 }, h3 = { 0xEEDDAA },
  code = { 0x99DDFF, CODE_BG }, quote = { 0xAAAAAA }, rule = { 0x666666 },
  table = { 0xDDDDDD }, th = { 0xFFFFFF },
}
local SPAN = {           -- inline colour by span kind: fg, bg
  code = { 0x99DDFF, CODE_BG }, bold = { 0xFFFFFF }, em = { 0xCCAAFF },
  link = { 0x55AAFF }, lnum = { 0x5588BB }, img = { 0x88AA88 }, strike = { 0x777777 },
  bullet = { 0xFFCC33 }, bar = { 0x557799 },
}

local gpu, W, H, color

function V.init()
  gpu = component.gpu
  W, H = gpu.getResolution()
  color = (gpu.getDepth and gpu.getDepth() or 1) > 1
  curBg, curFg = nil, nil              -- unknown until we set them
  V.W, V.H = W, H
  return W, H
end

---------------------------------------------------------------- text helpers
-- Bad UTF-8 would make wrapping miscount: turn stray bytes into '?'.
local function clean(s)
  if utf8.len(s) then return s end
  return (s:gsub("[\128-\255]", "?"))
end
V.clean = clean
local function ulen(s) return utf8.len(s) or #s end
local function usub(s, i, j)
  local n = ulen(s)
  j = j or n
  if j < 0 then j = n + j + 1 end
  if i > j or i > n then return "" end
  local a = utf8.offset(s, i)
  local b = utf8.offset(s, j + 1)
  return s:sub(a, (b or #s + 1) - 1)
end
V.ulen, V.usub = ulen, usub

-- -> lines, kinds ("head" for wiki section titles, nil otherwise)
function V.wrap(text, width, isCode)
  local lines, kinds = {}, {}
  text = clean(text):gsub("\r\n?", "\n")
  for raw in (text .. "\n"):gmatch("(.-)\n") do
    raw = raw:gsub("\t", "  ")
    local heading = not isCode and raw:match("^%s*=+%s*(.-)%s*=+%s*$")
    if heading then
      if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
      lines[#lines + 1] = usub(heading, 1, width); kinds[#lines] = "head"
    elseif ulen(raw) <= width then
      lines[#lines + 1] = raw
    elseif isCode then                              -- hard wrap, mark continuation
      lines[#lines + 1] = usub(raw, 1, width)
      local rest = usub(raw, width + 1)
      while ulen(rest) > 0 do
        lines[#lines + 1] = "\u{21B3}" .. usub(rest, 1, width - 1)
        rest = usub(rest, width)
      end
    else                                            -- word wrap, keep indent
      local indent = raw:match("^%s*")
      if #indent > width // 3 then indent = "" end
      local line = ""
      for word in raw:gmatch("%S+") do
        while ulen(word) > width - #indent do        -- monster word: chop it
          if line ~= "" then lines[#lines + 1] = line; line = "" end
          lines[#lines + 1] = indent .. usub(word, 1, width - #indent)
          word = usub(word, width - #indent + 1)
        end
        local cand = line == "" and (indent .. word) or (line .. " " .. word)
        if ulen(cand) > width then lines[#lines + 1] = line; line = indent .. word
        else line = cand end
      end
      if line ~= "" then lines[#lines + 1] = line end
    end
  end
  while #lines > 0 and lines[#lines] == "" do lines[#lines] = nil end
  return lines, kinds
end

---------------------------------------------------------------- drawing
-- Every GPU call spends part of a per-tick budget, so skip colour changes
-- that wouldn't change anything (coloured Markdown makes lots of them).
local curBg, curFg
local function setc(bg, fg)
  if not color then return end
  if bg ~= curBg then gpu.setBackground(bg); curBg = bg end
  if fg ~= curFg then gpu.setForeground(fg); curFg = fg end
end

local function pad(s, n)
  s = usub(s, 1, n)
  return s .. string.rep(" ", n - ulen(s))
end

function V.bar(y, left, right)
  setc(C.barBg, C.barFg)
  right = right or ""
  local room = W - ulen(right) - 1
  gpu.set(1, y, pad(" " .. left, room) .. right .. " ")
  setc(C.bg, C.fg)
end

function V.clear()
  setc(C.bg, C.fg)
  gpu.fill(1, 1, W, H, " ")
end

function V.status(msg, isErr)
  setc(C.bg, isErr and C.err or C.dim)
  gpu.set(1, H, pad(" " .. msg, W))
  setc(C.bg, C.fg)
end

---------------------------------------------------------------- input
local function key()
  while true do
    local ev, _, ch, code = event.pull("key_down")
    if ev == "key_down" then return ch or 0, code or 0 end
    if ev == nil then return 0, 0 end
  end
end
V.key = key

-- One-line text entry on the last row. Esc or empty Enter -> nil.
function V.prompt(label, default)
  local s = default or ""
  while true do
    setc(C.bg, C.fg)
    local shown = label .. s .. "_"
    if ulen(shown) > W then shown = usub(shown, ulen(shown) - W + 1) end
    gpu.set(1, H, pad(shown, W))
    local ch, code = key()
    if code == K.enter then return s ~= "" and s or nil
    elseif code == K.esc then return nil
    elseif code == K.back then s = usub(s, 1, ulen(s) - 1)
    elseif ch >= 32 then s = s .. utf8.char(ch) end
  end
end

---------------------------------------------------------------- screens
-- Pick one item. items = { {label=, hint=}, ... }
-- -> index | "back" | "quit" | "new" (the '/' key)
function V.pick(title, items, sel, footer)
  sel = math.max(1, math.min(sel or 1, #items))
  local top = 1
  local rows = H - 2
  while true do
    if sel < top then top = sel elseif sel >= top + rows then top = sel - rows + 1 end
    V.clear()
    V.bar(1, title, #items > 0 and (sel .. "/" .. #items) or "empty")
    for r = 1, rows do
      local i = top + r - 1
      local it = items[i]
      if not it then break end
      local text = it.label
      if it.hint and it.hint ~= "" then text = text .. "  " .. it.hint end
      if i == sel then setc(C.selBg, C.barFg) else setc(C.bg, it.dim and C.dim or C.fg) end
      gpu.set(1, r + 1, pad(" " .. text, W))
    end
    setc(C.bg, C.fg)
    V.status(footer or "Up/Down  Enter: open  Bksp: back  /: new search  q: quit")
    local ch, code = key()
    if code == K.up then sel = math.max(1, sel - 1)
    elseif code == K.down then sel = math.min(#items, sel + 1)
    elseif code == K.pgup then sel = math.max(1, sel - rows)
    elseif code == K.pgdn then sel = math.min(#items, sel + rows)
    elseif code == K.home then sel = 1
    elseif code == K["end"] then sel = #items
    elseif code == K.enter and #items > 0 then return sel
    elseif code == K.back or code == K.left then return "back"
    elseif ch == string.byte("q") then return "quit"
    elseif ch == string.byte("/") then return "new"
    end
  end
end

-- One page line: base colour from its kind, then inline spans on top.
-- spans = { {from, to, kind}, ... } in byte offsets of l.
local function drawLine(y, l, kind, sp, hit)
  if not color then gpu.set(1, y, l); return end
  if hit then setc(C.bg, C.hit); gpu.set(1, y, l); return end
  local k = KIND[kind]
  local bg = k and k[2] or C.bg
  setc(bg, k and k[1] or C.fg)
  if bg ~= C.bg then gpu.fill(1, y, W, 1, " ") end
  gpu.set(1, y, l)
  if sp then
    for _, s in ipairs(sp) do
      local c = SPAN[s[3]]
      if c then
        local piece = l:sub(s[1], s[2])
        local x = 1 + ulen(l:sub(1, s[1] - 1))
        setc(c[2] or bg, c[1])
        gpu.set(x, y, piece)
      end
    end
  end
  setc(C.bg, C.fg)
end
V.drawLine = drawLine

-- Read wrapped text. -> "back" | "quit" | "save" | "links" | "raw"
-- state.spans: per-line inline colour (Markdown); state.keys adds "l"/"r".
function V.read(title, lines, kinds, note, state)
  state = state or {}
  local rows = H - 2
  local top = state.top or 1
  local find = state.find
  local hitLine
  local function clampTop()
    top = math.max(1, math.min(top, math.max(1, #lines - rows + 1)))
  end
  local function seek(from)
    if not find then return false end
    local needle = find:lower()
    for i = from, #lines do
      if lines[i]:lower():find(needle, 1, true) then hitLine = i; top = i - 2; clampTop(); return true end
    end
    return false
  end
  local msg
  while true do
    clampTop()
    V.clear()
    local pct = #lines <= rows and "all" or (math.floor((top + rows - 1) * 100 / #lines) .. "%")
    V.bar(1, title, pct)
    for r = 1, rows do
      local i = top + r - 1
      local l = lines[i]
      if not l then break end
      drawLine(r + 1, l, kinds[i], state.spans and state.spans[i], i == hitLine)
    end
    setc(C.bg, C.fg)
    V.status(msg or note or (state.md
               and "Arrows/PgUp/PgDn  /: find  n: next  l: links  r: raw  s: save  Bksp  q"
               or  "Up/Down PgUp/PgDn  /: find  n: next  s: save  Bksp: back  q: quit"),
             msg and msg:find("^Not found") ~= nil)
    msg = nil
    local ch, code = key()
    if code == K.up then top = top - 1
    elseif code == K.down or code == K.enter then top = top + 1
    elseif code == K.pgup then top = top - rows + 1
    elseif code == K.pgdn or ch == 32 then top = top + rows - 1
    elseif code == K.home then top = 1
    elseif code == K["end"] then top = #lines
    elseif code == K.back or code == K.left then state.top = top; return "back"
    elseif ch == string.byte("q") then return "quit"
    elseif ch == string.byte("s") then state.top = top; return "save"
    elseif state.md and ch == string.byte("l") then state.top = top; return "links"
    elseif state.md ~= nil and ch == string.byte("r") then state.top = top; return "raw"
    elseif ch == string.byte("/") then
      find = V.prompt("Find: ", find); state.find = find
      if find and not seek(top) and not seek(1) then msg = "Not found: " .. find end
    elseif ch == string.byte("n") then
      if find and not seek((hitLine or top) + 1) and not seek(1) then msg = "Not found: " .. find end
    end
  end
end

return V
