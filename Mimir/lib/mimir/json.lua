-- mimir/json.lua : small JSON decoder (decode only) for Mimir.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- json.decode(str) -> value  |  nil, "error message"
-- Objects become tables with string keys, arrays become 1-based tables,
-- null becomes json.null (so arrays with nulls keep their length).

local json = {}
json.null = setmetatable({}, { __tostring = function() return "null" end })

local byte, sub, char = string.byte, string.sub, string.char
local ESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

local function utf8char(cp)
  if utf8 and utf8.char then return utf8.char(cp) end
  if cp < 0x80 then return char(cp) end
  if cp < 0x800 then return char(0xC0 | (cp >> 6), 0x80 | (cp & 0x3F)) end
  if cp < 0x10000 then
    return char(0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F))
  end
  return char(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F))
end

function json.decode(s)
  if type(s) ~= "string" then return nil, "not a string" end
  local pos = 1
  local function fail(msg) error({ msg = msg .. " at char " .. pos }, 0) end
  local function ws()
    local _, e = s:find("^[ \t\r\n]*", pos); pos = e + 1
  end
  local value

  local function str()
    pos = pos + 1                                -- opening quote
    local parts, n = {}, 0
    while true do
      local a, b = s:find('["\\]', pos)
      if not a then fail("unterminated string") end
      if a > pos then n = n + 1; parts[n] = sub(s, pos, a - 1) end
      if sub(s, a, a) == '"' then pos = a + 1; break end
      local c = sub(s, a + 1, a + 1)             -- escape
      if c == "u" then
        local hex = sub(s, a + 2, a + 5)
        local cp = tonumber(hex, 16) or fail("bad \\u escape")
        pos = a + 6
        if cp >= 0xD800 and cp <= 0xDBFF and sub(s, pos, pos + 1) == "\\u" then
          local lo = tonumber(sub(s, pos + 2, pos + 5), 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then
            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00); pos = pos + 6
          end
        end
        n = n + 1; parts[n] = utf8char(cp)
      else
        n = n + 1; parts[n] = ESC[c] or fail("bad escape")
        pos = a + 2
      end
    end
    return table.concat(parts)
  end

  local function arr()
    pos = pos + 1
    local t, n = {}, 0
    ws()
    if sub(s, pos, pos) == "]" then pos = pos + 1; return t end
    while true do
      n = n + 1; t[n] = value()
      ws()
      local c = sub(s, pos, pos); pos = pos + 1
      if c == "]" then return t end
      if c ~= "," then fail("expected , or ]") end
    end
  end

  local function obj()
    pos = pos + 1
    local t = {}
    ws()
    if sub(s, pos, pos) == "}" then pos = pos + 1; return t end
    while true do
      ws()
      if sub(s, pos, pos) ~= '"' then fail("expected key") end
      local k = str()
      ws()
      if sub(s, pos, pos) ~= ":" then fail("expected :") end
      pos = pos + 1
      t[k] = value()
      ws()
      local c = sub(s, pos, pos); pos = pos + 1
      if c == "}" then return t end
      if c ~= "," then fail("expected , or }") end
    end
  end

  function value()
    ws()
    local c = sub(s, pos, pos)
    if c == "{" then return obj()
    elseif c == "[" then return arr()
    elseif c == '"' then return str()
    elseif s:find("^true", pos) then pos = pos + 4; return true
    elseif s:find("^false", pos) then pos = pos + 5; return false
    elseif s:find("^null", pos) then pos = pos + 4; return json.null
    end
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
    if num and #num > 0 then pos = pos + #num; return tonumber(num) or fail("bad number") end
    fail("unexpected '" .. c .. "'")
  end

  local ok, res = pcall(function()
    local v = value(); ws()
    if pos <= #s then fail("trailing data") end
    return v
  end)
  if ok then return res end
  return nil, type(res) == "table" and res.msg or tostring(res)
end

return json
