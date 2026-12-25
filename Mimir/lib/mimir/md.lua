-- mimir/md.lua : Markdown -> screen lines for Mimir.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- M.render(text, width) returns a "page":
--   lines   : plain strings, already wrapped to width
--   kinds   : per line, nil or "h1" "h2" "h3" "code" "quote" "rule" "table" "th"
--   spans   : per line, nil or a list of { from, to, kind } BYTE offsets
--             (1-based, inclusive) for inline colour: "code" "bold" "em"
--             "link" "lnum" "img" "strike" "bullet" "bar"
--   links   : { { text=, url= }, ... } numbered in reading order (the small
--             superscript number after each link is its index here)
--   anchors : GitHub-style heading slug -> line number, for "#section" links
--
-- It covers what READMEs actually use: ATX and underlined headings, fenced
-- and indented code, quotes, nested and numbered lists, task lists, rules,
-- GitHub tables, inline code/bold/italic/strikethrough, links (inline,
-- reference, <auto> and bare URLs), images, a little HTML and entities.
-- It is not a full CommonMark parser, and doesn't try to be.

local M = {}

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
M.ulen, M.usub = ulen, usub

local SUP = { ["0"]="⁰", ["1"]="¹", ["2"]="²", ["3"]="³", ["4"]="⁴",
              ["5"]="⁵", ["6"]="⁶", ["7"]="⁷", ["8"]="⁸", ["9"]="⁹" }
local function sup(n) return (tostring(n):gsub("%d", SUP)) end

local ENT = { amp="&", lt="<", gt=">", quot='"', apos="'", nbsp=" ", copy="©",
              reg="®", trade="™", hellip="…", mdash="—", ndash="–", rarr="→",
              larr="←", times="×", deg="°", middot="·", bull="•" }

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

---------------------------------------------------------------- inline
-- One run of inline Markdown -> plain text plus colour ranges.
-- ctx = { links = {}, refs = {} } is shared across the whole document.
local inline

-- Emphasis closer: same marker run, not preceded by whitespace.
local function findCloser(s, i, mark, fail)
  -- fail[mark] = a start position already known to find nothing; any later
  -- start finds nothing too, so don't rescan (pathological input).
  if fail and fail[mark] and i >= fail[mark] then return nil end
  local n = #mark
  local j = i
  while true do
    local a = s:find(mark, j, true)
    if not a then
      if fail then fail[mark] = math.min(fail[mark] or i, i) end
      return nil
    end
    local before = s:sub(a - 1, a - 1)
    local after = s:sub(a + n, a + n)
    local okEnd = before ~= "" and not before:match("%s")
    if mark:sub(1, 1) == "_" and after:match("[%w]") then okEnd = false end
    -- a longer run (*** where we want **) still closes at its end
    if okEnd and a > i then return a end
    j = a + 1
  end
end

-- One pass over a run of text: match every [ with its ], every ( with its ).
-- Doing this up front keeps unmatched brackets from rescanning the rest of
-- the paragraph each time (that made pathological input quadratic).
-- Backslash escapes and `code spans` are skipped, as in CommonMark.
local function matchPairs(s)
  local mb, mp, sb, sp = {}, {}, {}, {}
  local noClose = {}                    -- backtick run length -> first pos known unclosed
  local j, n = 1, #s
  while j <= n do
    local c = s:sub(j, j)
    if c == "\\" then j = j + 2
    elseif c == "`" then
      local run = s:match("^`+", j)
      local close = (not noClose[#run] or j < noClose[#run]) and s:find(run, j + #run, true)
      if close then j = close + #run
      else noClose[#run] = math.min(noClose[#run] or j, j); j = j + #run end
    else
      if c == "[" then sb[#sb + 1] = j
      elseif c == "]" and #sb > 0 then mb[sb[#sb]] = j; sb[#sb] = nil
      elseif c == "(" then sp[#sp + 1] = j
      elseif c == ")" and #sp > 0 then mp[sp[#sp]] = j; sp[#sp] = nil end
      j = j + 1
    end
  end
  return mb, mp
end

-- [text] starting at i: -> text, index after "]"
local function bracket(s, i, mb)
  local j = mb[i]
  if j then return s:sub(i + 1, j - 1), j + 1 end
end

-- (url "title") starting at i: -> url, index after ")"
local function parens(s, i, mp)
  if s:sub(i, i) ~= "(" then return nil end
  local j = mp[i]
  if not j then return nil end
  local inner = trim(s:sub(i + 1, j - 1))
  local url = inner:match("^<(.-)>") or inner:match("^(%S+)") or ""
  return url, j + 1
end

local function entity(s, i)
  local name, j = s:match("^&(#?[%w]+);()", i)
  if not name then return nil end
  local ch, cp
  if name:match("^#[xX]%x+$") then cp = tonumber(name:sub(3), 16)
  elseif name:match("^#%d+$") then cp = tonumber(name:sub(2))
  else ch = ENT[name] end
  if cp then   -- out-of-range or control code points would break the screen
    if cp < 32 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then ch = "?"
    else ch = utf8.char(cp) end
  end
  if ch then return ch, j end
end

function inline(s, ctx)
  local out, ranges, len = {}, {}, 0
  local mb, mp = matchPairs(s)
  local fail = {}
  local function put(t) out[#out + 1] = t; len = len + #t end
  local function sub(text, kind, extra)       -- recurse, shift child ranges
    local p, r = inline(text, ctx)
    local a = len + 1
    put(p)
    for _, x in ipairs(r) do ranges[#ranges + 1] = { x[1] + a - 1, x[2] + a - 1, x[3] } end
    if kind and #p > 0 then ranges[#ranges + 1] = { a, len, kind } end
    return a
  end
  local function linkText(text)            -- link text can't hold more links
    local was = ctx.noLink; ctx.noLink = true
    local a = sub(text, "link")
    ctx.noLink = was
    return a
  end
  local function link(textPlainFn, url)
    ctx.links[#ctx.links + 1] = { url = url }
    local idx = #ctx.links
    local a = textPlainFn()
    ctx.links[idx].text = table.concat(out):sub(a)
    local n = sup(idx)
    local b = len + 1
    put(n)
    ranges[#ranges + 1] = { b, len, "lnum" }
  end

  local i, n = 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if c == "\\" and s:sub(i + 1, i + 1):match("%p") then
      put(s:sub(i + 1, i + 1)); i = i + 2
    elseif c == "`" then
      local run = s:match("^`+", i)
      local close = s:find(run, i + #run, true)
      while close and s:sub(close + #run, close + #run) == "`" do
        close = s:find(run, close + #run + 1, true)
      end
      if close then
        local code = s:sub(i + #run, close - 1):gsub("\n", " ")
        if code:match("^ .* $") then code = code:sub(2, -2) end
        local a = len + 1
        put(code)
        if #code > 0 then ranges[#ranges + 1] = { a, len, "code" } end
        i = close + #run
      else put(run); i = i + #run end
    elseif c == "!" and s:sub(i + 1, i + 1) == "[" then
      local alt, j = bracket(s, i + 1, mb)
      local url, k
      if alt then url, k = parens(s, j, mp) end
      if url then
        local a = len + 1
        put("[img: " .. (alt ~= "" and select(1, inline(alt, { links = {}, refs = ctx.refs })) or "image") .. "]")
        ranges[#ranges + 1] = { a, len, "img" }
        i = k
      else put("!"); i = i + 1 end
    elseif c == "[" and not ctx.noLink then
      local text, j = bracket(s, i, mb)
      local done = false
      if text then
        -- task box at the very start of an item is handled by the block
        -- parser; here [x] is just text unless it's a link
        local url, k = parens(s, j, mp)
        if not url then
          local ref, k2 = s:match("^%[([^%]]*)%]()", j)
          local key = (ref and ref ~= "" and ref or text):lower():gsub("%s+", " ")
          if ctx.refs[key] and (ref or not s:match("^%(", j)) then
            url = ctx.refs[key]; k = ref and k2 or j
          end
        end
        if url == "" then                       -- [text]() goes nowhere: just text
          sub(text); i = k; done = true
        elseif url then
          link(function() return linkText(text) end, url)
          i = k; done = true
        end
      end
      if not done then put("["); i = i + 1 end
    elseif c == "<" then
      local auto, j = s:match("^<(%a[%w+.%-]*:[^%s<>]+)>()", i)
      local mail, jm = s:match("^<([^%s<>@]+@[^%s<>]+)>()", i)
      local tag, jt = s:match("^(</?%a[%w%-]*[^<>]*>)()", i)
      local comment, jc = s:match("^(<!%-%-.-%-%->)()", i)
      if auto and ctx.noLink then put(auto); i = j
      elseif auto then
        link(function() local a = len + 1; put(auto); ranges[#ranges + 1] = { a, len, "link" }; return a end, auto)
        i = j
      elseif mail then
        link(function() local a = len + 1; put(mail); ranges[#ranges + 1] = { a, len, "link" }; return a end, "mailto:" .. mail)
        i = jm
      elseif comment then i = jc
      elseif tag then
        local t = tag:lower()
        local name = t:match("^</?([%w]+)")
        if name == "br" then put("\n")
        elseif name == "img" then
          local alt = tag:match('[Aa][Ll][Tt]%s*=%s*"([^"]*)"') or tag:match("[Aa][Ll][Tt]%s*=%s*'([^']*)'")
          local a = len + 1
          put("[img: " .. ((alt and alt ~= "") and alt or "image") .. "]")
          ranges[#ranges + 1] = { a, len, "img" }
        elseif name == "a" and not t:match("^</") then
          -- <a href="x">text</a>: keep the text, number the link
          local href = tag:match('[Hh][Rr][Ee][Ff]%s*=%s*"([^"]*)"') or tag:match("[Hh][Rr][Ee][Ff]%s*=%s*'([^']*)'")
          local close = s:find("</[aA]>", jt)
          if href and close then
            local text = s:sub(jt, close - 1)
            link(function() return linkText(text) end, href)
            jt = close + 4
          end
        end
        i = jt
      else put("<"); i = i + 1 end
    elseif c == "&" then
      local ch, j = entity(s, i)
      if ch then put(ch); i = j else put("&"); i = i + 1 end
    elseif c == "*" or c == "_" then
      local run = s:match("^%" .. c .. "+", i)
      local before = s:sub(i - 1, i - 1)
      local after = s:sub(i + #run, i + #run)
      local canOpen = after ~= "" and not after:match("%s")
      if c == "_" and before:match("[%w]") then canOpen = false end   -- snake_case
      local mark = #run >= 2 and c:rep(2) or c
      local close = canOpen and findCloser(s, i + #run, #run >= 3 and c:rep(3) or mark, fail)
      if close and #run >= 3 then
        sub(s:sub(i + 3, close - 1), "bold"); i = close + 3
      elseif close then
        sub(s:sub(i + #mark, close - 1), #mark == 2 and "bold" or "em"); i = close + #mark
        if #run > #mark then put(run:sub(#mark + 1)) end
      else put(run); i = i + #run end
    elseif c == "~" and s:sub(i, i + 1) == "~~" then
      local close = not fail["~~"] and s:find("~~", i + 2, true)
      if not close then fail["~~"] = true end
      if close then sub(s:sub(i + 2, close - 1), "strike"); i = close + 2
      else put("~~"); i = i + 2 end
    elseif c == "h" and not ctx.noLink and s:match("^https?://", i) and not (s:sub(i - 1, i - 1)):match("[%w/]") then
      local url = s:match("^https?://[^%s<>%)%]]+", i)
      local trimmed = url:gsub("[%.,;:!?'\"]+$", "")
      link(function() local a = len + 1; put(trimmed); ranges[#ranges + 1] = { a, len, "link" }; return a end, trimmed)
      i = i + #trimmed
    else
      -- copy a plain stretch in one go
      local j = s:find("[\\`!%[<&%*_~h]", i + 1) or n + 1
      put(s:sub(i, j - 1)); i = j
    end
  end
  return table.concat(out), ranges
end
M.inline = function(s, ctx) return inline(s, ctx or { links = {}, refs = {} }) end

---------------------------------------------------------------- wrapping
-- Nested formats (bold inside a link, an image inside a link) give
-- overlapping spans. Cut them into non-overlapping pieces where the inner
-- format wins: inner ranges are created first, so they have the lower
-- range number (ri); prefix spans (bullets, quote bars) have none and win.
function M.flatten(list)
  if #list < 2 then for _, x in ipairs(list) do x.ri = nil end; return list end
  local cuts, seen = {}, {}
  for _, x in ipairs(list) do
    for _, p in ipairs({ x[1], x[2] + 1 }) do
      if not seen[p] then seen[p] = true; cuts[#cuts + 1] = p end
    end
  end
  table.sort(cuts)
  local out = {}
  for k = 1, #cuts - 1 do
    local a, b = cuts[k], cuts[k + 1] - 1
    local best
    for _, x in ipairs(list) do
      if x[1] <= a and x[2] >= b then
        if not best or (x.ri or -1) < (best.ri or -1) then best = x end
      end
    end
    if best then
      local last = out[#out]
      if last and last[3] == best[3] and last[2] >= a - 2 then last[2] = b   -- across one space
      else out[#out + 1] = { a, b, best[3] } end
    end
  end
  return out
end

-- Word-wrap plain text (with "\n" as a forced break) into lines that start
-- with `first` (first line) / `rest` (the others), carrying colour ranges.
-- prefixSpans: spans for the prefix itself, applied to every line.
local function wrapInto(page, plain, ranges, width, first, rest, kind, firstSpans, restSpans)
  local lines, kinds, spans = page.lines, page.kinds, page.spans
  local cur, cols, bytes, curSpans, hasWord, lineNo = nil, 0, 0, nil, false, 0
  -- ranges sorted by start; ri keeps the original order (inner formats first)
  local order, active, nextR = {}, {}, 1
  for ri, r in ipairs(ranges) do order[ri] = { r[1], r[2], r[3], ri = ri } end
  table.sort(order, function(x, y) return x[1] < y[1] or (x[1] == y[1] and x.ri < y.ri) end)
  local function start()
    lineNo = lineNo + 1
    local pre = lineNo == 1 and first or rest
    cur, cols, bytes, hasWord = { pre }, ulen(pre), #pre, false
    curSpans = {}
    for _, sp in ipairs((lineNo == 1 and firstSpans or restSpans) or {}) do
      curSpans[#curSpans + 1] = { sp[1], sp[2], sp[3] }
    end
  end
  local function finish()
    lines[#lines + 1] = table.concat(cur)
    kinds[#lines] = kind
    if #curSpans > 0 then spans[#lines] = M.flatten(curSpans) end
  end
  local function add(w, ws)               -- w = plain bytes ws .. ws+#w-1
    if hasWord then cur[#cur + 1] = " "; cols = cols + 1; bytes = bytes + 1 end
    local ls = bytes + 1
    cur[#cur + 1] = w; cols = cols + ulen(w); bytes = bytes + #w
    hasWord = true
    local we = ws + #w - 1
    -- bring in ranges that start by the end of this word, drop finished ones
    while nextR <= #order and order[nextR][1] <= we do
      active[#active + 1] = order[nextR]; nextR = nextR + 1
    end
    local k = 1
    while k <= #active do
      if active[k][2] < ws then table.remove(active, k) else k = k + 1 end
    end
    for _, r in ipairs(active) do
      local ri = r.ri
      local a, b = math.max(r[1], ws), math.min(r[2], we)
      if a <= b then
        local sa, sb = ls + (a - ws), ls + (b - ws)
        local last = curSpans[#curSpans]
        if last and last.ri == ri and last[2] >= sa - 2 then last[2] = sb   -- bridge the space
        else curSpans[#curSpans + 1] = { sa, sb, r[3], ri = ri } end
      end
    end
  end

  -- split on forced breaks, remembering where each piece starts in `plain`
  local segs, p = {}, 1
  while true do
    local nl = plain:find("\n", p, true)
    segs[#segs + 1] = { p, plain:sub(p, (nl or #plain + 1) - 1) }
    if not nl then break end
    p = nl + 1
  end

  start()
  local freshRoom = width - ulen(rest)
  for k, sg in ipairs(segs) do
    if k > 1 then finish(); start() end
    for ws, w in sg[2]:gmatch("()(%S+)") do
      local at = sg[1] + ws - 1
      local wl = ulen(w)
      if wl > freshRoom and freshRoom > 0 then            -- won't fit anywhere: chop
        if hasWord then finish(); start() end
        while ulen(w) > width - cols and width - cols > 0 do
          local piece = usub(w, 1, width - cols)
          add(piece, at); finish(); start()
          at = at + #piece; w = w:sub(#piece + 1)
        end
        if #w > 0 then add(w, at) end
      else
        if hasWord and cols + 1 + wl > width then finish(); start() end
        add(w, at)
      end
    end
  end
  finish()
end

---------------------------------------------------------------- blocks
local BULLETS = { "•", "◦", "▪" }

local function slugify(s)
  return (s:lower():gsub("[^%w%- ]", ""):gsub(" ", "-"))
end

local function splitRow(row)
  row = trim(row)
  if row:sub(1, 1) == "|" then row = row:sub(2) end
  if row:sub(-1) == "|" and row:sub(-2, -2) ~= "\\" then row = row:sub(1, -2) end
  local cells, cur, i = {}, {}, 1
  while i <= #row do
    local c = row:sub(i, i)
    if c == "\\" and row:sub(i + 1, i + 1) == "|" then cur[#cur + 1] = "|"; i = i + 2
    elseif c == "|" then cells[#cells + 1] = trim(table.concat(cur)); cur = {}; i = i + 1
    else cur[#cur + 1] = c; i = i + 1 end
  end
  cells[#cells + 1] = trim(table.concat(cur))
  return cells
end

local function isTableSep(line)
  if not line or not line:find("-", 1, true) then return false end
  local cells = splitRow(line)
  if #cells == 0 then return false end
  for _, c in ipairs(cells) do
    if not c:match("^:?%-+:?$") then return false end
  end
  return line:find("|", 1, true) ~= nil or #cells > 1
end

function M.render(text, width)
  width = math.max(20, width or 80)
  local page = { lines = {}, kinds = {}, spans = {}, links = {}, anchors = {} }
  local ctx = { links = page.links, refs = {} }

  text = (text or ""):gsub("\r\n?", "\n")
  local raw = {}
  for l in (text .. "\n"):gmatch("(.-)\n") do
    -- tabs to 4 spaces (column-aware is overkill for READMEs)
    raw[#raw + 1] = l:gsub("\t", "    ")
  end

  -- YAML front matter (--- ... --- at the very top) isn't meant to be shown
  if raw[1] == "---" then
    for j = 2, #raw do
      if raw[j] == "---" or raw[j] == "..." then
        for k = 1, j do raw[k] = false end
        break
      end
    end
  end

  -- Pass 1: reference definitions [label]: url  (outside code fences)
  do
    local fence
    for idx, l in ipairs(raw) do
      if not l then goto nextLine end
      local f = l:match("^%s*(```+)") or l:match("^%s*(~~~+)")
      if f then
        if not fence then fence = f elseif f:sub(1, 1) == fence:sub(1, 1) and #f >= #fence then fence = nil end
      elseif not fence then
        local label, url = l:match("^ ? ? ?%[([^%]]+)%]:%s*<?([^%s>]+)>?")
        if label and not label:match("^%^") then
          ctx.refs[label:lower():gsub("%s+", " ")] = url
          raw[idx] = false                         -- drop the line
        end
      end
      ::nextLine::
    end
  end

  local lines, kinds, spans = page.lines, page.kinds, page.spans
  local function blank()
    if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
  end

  -- current paragraph
  local para                -- { parts = {}, first=, rest=, kind=, depth=, fs=, rs= }
  local listStack = {}      -- indents of open list levels
  local listCont            -- { indent = content column, rest = prefix, rs = spans } for continuation paragraphs

  local function qprefix(depth)
    if depth == 0 then return "", nil end
    local p = ("│ "):rep(depth)
    return p, { { 1, #p, "bar" } }
  end

  local function flush()
    if not para then return end
    local src = table.concat(para.parts)
    local plain, ranges = inline(src, ctx)
    if plain:match("^%s*$") then para = nil; return end
    wrapInto(page, plain, ranges, width, para.first, para.rest, para.kind, para.fs, para.rs)
    para = nil
  end

  local function heading(level, textIn)
    flush(); blank()
    local plain, ranges = inline(trim(textIn), ctx)
    local kind = level == 1 and "h1" or level == 2 and "h2" or "h3"
    local firstLine = #lines + 1
    wrapInto(page, plain, ranges, width, "", "", kind)
    local slug = slugify(plain)
    local key, k = slug, 1
    while page.anchors[key] do key = slug .. "-" .. k; k = k + 1 end
    page.anchors[key] = firstLine
    if level <= 2 then
      local w = 0
      for i = firstLine, #lines do w = math.max(w, ulen(lines[i])) end
      lines[#lines + 1] = (level == 1 and "═" or "─"):rep(math.max(3, math.min(w, width)))
      kinds[#lines] = kind
    end
  end

  local function codeLine(l, depth)
    local pre, ps = qprefix(depth)
    local room = width - ulen(pre)
    if room < 4 then room = width; pre = ""; ps = nil end
    local function add(s)
      lines[#lines + 1] = pre .. s; kinds[#lines] = "code"
      if ps then spans[#lines] = { { ps[1][1], ps[1][2], "bar" } } end
    end
    if ulen(l) <= room then add(l) return end
    add(usub(l, 1, room))
    local rest = usub(l, room + 1)
    while ulen(rest) > 0 do
      add("↳" .. usub(rest, 1, room - 1))
      rest = usub(rest, room)
    end
  end

  local function renderTable(rows, align, depth)
    flush()
    local pre, ps = qprefix(depth)
    local cells, widths, ncol = {}, {}, #rows[1]
    for r, row in ipairs(rows) do
      cells[r] = {}
      for c = 1, ncol do
        local plain, ranges = inline(row[c] or "", ctx)
        plain = plain:gsub("\n", " ")
        cells[r][c] = { plain, ranges }
        widths[c] = math.max(widths[c] or 1, ulen(plain))
      end
    end
    local total = ulen(pre) + (ncol - 1) * 3
    for c = 1, ncol do total = total + widths[c] end
    if total <= width then
      local function emit(r, kind)
        local out, sp, pos = { pre }, {}, #pre
        if ps then sp[1] = { 1, #pre, "bar" } end
        for c = 1, ncol do
          if c > 1 then out[#out + 1] = " │ "; sp[#sp + 1] = { pos + 1, pos + #" │ ", "bar" }; pos = pos + #" │ " end
          local plain, ranges = cells[r][c][1], cells[r][c][2]
          local gap = widths[c] - ulen(plain)
          local left = align[c] == "right" and gap or align[c] == "center" and gap // 2 or 0
          out[#out + 1] = (" "):rep(left); pos = pos + left
          local base = pos
          out[#out + 1] = plain; pos = pos + #plain
          for _, x in ipairs(ranges) do sp[#sp + 1] = { base + x[1], base + x[2], x[3] } end
          out[#out + 1] = (" "):rep(gap - left); pos = pos + gap - left
        end
        lines[#lines + 1] = (table.concat(out):gsub("%s+$", ""))
        kinds[#lines] = kind
        if #sp > 0 then spans[#lines] = sp end
      end
      emit(1, "th")
      local sep = { pre }
      for c = 1, ncol do
        if c > 1 then sep[#sep + 1] = "─┼─" end
        sep[#sep + 1] = ("─"):rep(widths[c])
      end
      lines[#lines + 1] = table.concat(sep); kinds[#lines] = "table"
      if ps then spans[#lines] = { { 1, #pre, "bar" } } end
      for r = 2, #rows do emit(r, "table") end
    else
      -- too wide for the screen: one card per row, "Header: value"
      for r = 2, #rows do
        for c = 1, ncol do
          local h = cells[1][c][1]
          local v = cells[r][c]
          if v[1] ~= "" then
            local label = h ~= "" and (h .. ": ") or ""     -- blank header: just the value
            local plain = label .. v[1]
            local ranges = label ~= "" and { { 1, #label - 1, "bold" } } or {}
            for _, x in ipairs(v[2]) do ranges[#ranges + 1] = { x[1] + #label, x[2] + #label, x[3] } end
            local fs = ps and { { 1, #pre, "bar" } } or nil
            wrapInto(page, plain, ranges, width, pre, pre .. "  ", "table", fs, fs)
          end
        end
        if r < #rows then lines[#lines + 1] = pre ~= "" and pre or ""; kinds[#lines] = "table" end
      end
    end
  end

  local fence -- { mark=, indent=, depth= }
  local i = 1
  while i <= #raw do
    local l = raw[i]
    if l == false then i = i + 1; goto continue end

    -- quote depth
    local depth, body = 0, l
    if not fence then
      while true do
        local rest = body:match("^ ? ? ?>%s?(.*)$")
        if not rest then break end
        depth = depth + 1; body = rest
      end
    else
      depth = fence.depth
      for _ = 1, depth do body = body:match("^ ? ? ?>%s?(.*)$") or body end
    end

    -- inside a fenced code block
    if fence then
      local close = body:match("^%s*(" .. fence.mark:sub(1, 1):gsub("%p", "%%%0") .. "+)%s*$")
      if close and #close >= #fence.mark then
        fence = nil
      else
        local strip = body:match("^" .. (" ?"):rep(fence.indent) .. "(.*)$") or body
        codeLine(strip, depth)
      end
      i = i + 1; goto continue
    end

    -- lazy continuation: a plain line after a quoted paragraph stays in it
    if para and depth < (para.depth or 0) and body:match("%S")
       and not body:match("^%s*[#>]") and not body:match("^%s*[%-%*%+]%s") then
      depth = para.depth
    end
    if para and depth ~= (para.depth or 0) then flush() end

    if not body:match("%S") then                -- blank line
      flush()
      if depth == 0 then blank() else
        local pre, ps = qprefix(depth)
        if lines[#lines] ~= pre then
          lines[#lines + 1] = pre; kinds[#lines] = "quote"
          if ps then spans[#lines] = ps end
        end
      end
      i = i + 1; goto continue
    end

    local indent = #body:match("^ *")
    local pre, ps = qprefix(depth)

    -- fence open
    do
      local fi, mark = body:match("^( *)(```+)")
      if not mark then fi, mark = body:match("^( *)(~~~+)") end
      if mark then
        flush()
        fence = { mark = mark, indent = #fi, depth = depth }
        i = i + 1; goto continue
      end
    end

    -- ATX heading
    do
      local hashes, htext = body:match("^ ? ? ?(#+)%s+(.-)%s*$")
      if not hashes then hashes = body:match("^ ? ? ?(#+)%s*$"); htext = "" end
      if hashes and #hashes <= 6 then
        htext = htext:gsub("%s+#+$", "")
        heading(#hashes, htext)
        listStack, listCont = {}, nil
        i = i + 1; goto continue
      end
    end

    -- setext underline (=== / ---) turns the paragraph above into a heading
    if para and not para.list and depth == 0 then
      if body:match("^ ? ? ?=+%s*$") then
        local t = table.concat(para.parts); para = nil
        heading(1, t); i = i + 1; goto continue
      elseif body:match("^ ? ? ?%-+%s*$") then
        local t = table.concat(para.parts); para = nil
        heading(2, t); i = i + 1; goto continue
      end
    end

    -- horizontal rule
    if body:match("^ ? ? ?([%-%*_])%s*%1%s*%1[%s%-%*_]*$") and not body:match("[^%s%-%*_]") then
      flush()
      lines[#lines + 1] = pre .. ("─"):rep(width - ulen(pre)); kinds[#lines] = "rule"
      if ps then spans[#lines] = ps end
      listStack, listCont = {}, nil
      i = i + 1; goto continue
    end

    -- table: a row with | followed by a separator row
    do
      local nextBody = raw[i + 1]
      if nextBody then
        for _ = 1, depth do nextBody = nextBody:match("^ ? ? ?>%s?(.*)$") or nextBody end
      end
      if body:find("|", 1, true) and isTableSep(nextBody) then
        local header = splitRow(body)
        local sepCells = splitRow(nextBody)
        local align = {}
        for c, sc in ipairs(sepCells) do
          align[c] = (sc:match("^:.*:$") and "center") or (sc:match(":$") and "right") or "left"
        end
        local rows = { header }
        local j = i + 2
        while j <= #raw and raw[j] do
          local b = raw[j]
          for _ = 1, depth do b = b:match("^ ? ? ?>%s?(.*)$") or b end
          if not b:match("%S") or not b:find("|", 1, true) then break end
          local cells = splitRow(b)
          rows[#rows + 1] = cells
          j = j + 1
        end
        for _, r in ipairs(rows) do while #r < #header do r[#r + 1] = "" end end
        renderTable(rows, align, depth)
        listStack, listCont = {}, nil
        i = j; goto continue
      end
    end

    -- list item
    do
      local lead, marker, gap, content = body:match("^( *)([%-%*%+])( +)(.*)$")
      if not marker then lead, marker, gap, content = body:match("^( *)(%d+[%.%)])( +)(.*)$") end
      if not marker then
        lead, marker = body:match("^( *)([%-%*%+])$"); content, gap = "", " "
        if not marker then lead, marker = body:match("^( *)(%d+[%.%)])$") end
      end
      if marker and #(lead or "") < (para and not para.list and 4 or 99) then
        flush()
        local ind = #lead
        while #listStack > 0 and listStack[#listStack] > ind do listStack[#listStack] = nil end
        if #listStack == 0 or listStack[#listStack] < ind then listStack[#listStack + 1] = ind end
        local level = #listStack
        local bullet = marker:match("%d") and marker or BULLETS[math.min(level, #BULLETS)]
        local task = content:match("^%[([ xX])%]%s")
        if task then content = content:sub(5); bullet = bullet .. " " .. (task == " " and "☐" or "☑") end
        local indentStr = ("  "):rep(level - 1)
        local first = pre .. indentStr .. bullet .. " "
        local rest = pre .. indentStr .. (" "):rep(ulen(bullet) + 1)
        local fs = { { #pre + #indentStr + 1, #pre + #indentStr + #bullet, "bullet" } }
        if ps then table.insert(fs, 1, { 1, #pre, "bar" }) end
        para = { parts = { content }, first = first, rest = rest, depth = depth,
                 fs = fs, rs = ps, list = true, kind = depth > 0 and "quote" or nil }
        listCont = { indent = ind + #marker + #(gap or " "), rest = rest, rs = ps }
        i = i + 1; goto continue
      end
    end

    -- indented code (not inside a list)
    if indent >= 4 and not para and #listStack == 0 then
      codeLine(body:sub(5), depth)
      i = i + 1; goto continue
    end

    -- paragraph text
    do
      local textLine = body:gsub("^%s+", "")
      local hard = body:match("  +$") or body:match("\\$")
      if hard then textLine = textLine:gsub("%s+$", ""):gsub("\\$", "") end
      if para then
        para.parts[#para.parts + 1] = " " .. textLine
      else
        local first, rest, fs, rs = pre, pre, ps, ps
        if listCont and indent >= math.min(listCont.indent, 2) and #listStack > 0 then
          first, rest, fs, rs = listCont.rest, listCont.rest, listCont.rs, listCont.rs
        else
          listStack, listCont = {}, nil
        end
        para = { parts = { textLine }, first = first, rest = rest, depth = depth,
                 fs = fs, rs = rs, kind = depth > 0 and "quote" or nil }
      end
      if hard then para.parts[#para.parts + 1] = "\n" end
    end
    i = i + 1
    ::continue::
  end
  flush()
  while #lines > 0 and lines[#lines] == "" do lines[#lines] = nil; kinds[#lines + 1] = nil end
  -- strip helper fields from spans
  for _, sp in pairs(spans) do for _, s in ipairs(sp) do s.ri = nil end end
  return page
end

---------------------------------------------------------------- links
-- Where a link goes, relative to the file it's in.
--   base = { owner=, repo=, dir= }  (dir: folder of the current file, "" for top)
-- -> kind, a, b
--   "anchor", slug
--   "gh", "owner/repo", path          (open inside Mimir's GitHub reader)
--   "url", url                        (open as a web page)
--   "none", reason
function M.resolve(href, base)
  href = trim(href or "")
  if href == "" then return "none", "empty link" end
  if href:sub(1, 1) == "#" then return "anchor", href:sub(2):lower() end
  if href:match("^mailto:") then return "none", "e-mail link: " .. href:sub(8) end
  local o, r, rest = href:match("^https?://github%.com/([%w%-%._]+)/([%w%-%._]+)/?(.*)$")
  if o then
    r = r:gsub("%.git$", "")
    local path = rest:match("^blob/[^/]+/(.*)$") or rest:match("^tree/[^/]+/(.*)$")
    if rest == "" then path = "" end
    if path then
      path = path:gsub("[#?].*$", "")
      return "gh", o .. "/" .. r, path
    end
    return "url", href
  end
  if href:match("^%a[%w+.%-]*:") then return "url", href end
  if href:sub(1, 2) == "//" then return "url", "https:" .. href end
  -- relative: inside the same repo
  if not base or not base.owner then return "none", "relative link outside a repo: " .. href end
  local path = href:gsub("[#?].*$", "")
  if path == "" then return "anchor", (href:match("#(.*)$") or ""):lower() end
  local parts = {}
  if path:sub(1, 1) ~= "/" and base.dir and base.dir ~= "" then
    for p in base.dir:gmatch("[^/]+") do parts[#parts + 1] = p end
  end
  for p in path:gmatch("[^/]+") do
    if p == ".." then parts[#parts] = nil
    elseif p ~= "." then parts[#parts + 1] = p end
  end
  return "gh", base.owner .. "/" .. base.repo, table.concat(parts, "/")
end

function M.isMarkdown(name)
  local ext = (name or ""):match("%.(%w+)$")
  ext = ext and ext:lower()
  return ext == "md" or ext == "markdown" or ext == "mdown" or ext == "mkd"
end

return M
