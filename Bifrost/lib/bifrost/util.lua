-- ============================================================
-- bifrost/util.lua  —  small file/config helpers shared by Bifrost and Asgard
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
-- All paths go through U.path(), so tests can run against a temp folder
-- (U.root = "/tmp/xyz"). In game U.root is "".
-- ============================================================

local fs = require("filesystem")
local U = { root = "" }

function U.path(p) return U.root .. p end

function U.exists(p) return fs.exists(U.path(p)) end

function U.mkdirs(p)
  if not fs.exists(U.path(p)) then fs.makeDirectory(U.path(p)) end
end

local function dirOf(p) return p:match("^(.*)/[^/]*$") or "" end
U.dirOf = dirOf

function U.read(p)
  local f = io.open(U.path(p), "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

-- Write via a temp file + rename, so a crash or power loss mid-write never
-- leaves a half-written program behind.
function U.write(p, data)
  local d = dirOf(p)
  if d ~= "" then U.mkdirs(d) end
  local tmp = p .. ".tmp"
  local f, why = io.open(U.path(tmp), "wb")
  if not f then return nil, why end
  f:write(data)
  f:close()
  if fs.exists(U.path(p)) then fs.remove(U.path(p)) end
  local ok, why2 = fs.rename(U.path(tmp), U.path(p))
  if not ok then return nil, why2 or "rename failed" end
  return true
end

function U.remove(p) if fs.exists(U.path(p)) then fs.remove(U.path(p)) end end

function U.list(p)
  local out = {}
  if not fs.exists(U.path(p)) then return out end
  for name in fs.list(U.path(p)) do out[#out+1] = (name:gsub("/$", "")) end
  table.sort(out)
  return out
end

-- key=value config files (the format Colossus and the nodes already use).
-- Values that look like numbers or true/false are converted.
function U.parseKV(text)
  local t = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    if not line:match("^%s*#") then
      local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
      if k then
        if v == "true" then v = true elseif v == "false" then v = false
        elseif tonumber(v) then v = tonumber(v)
        else v = v:gsub('^"(.*)"$', "%1") end
        t[k] = v
      end
    end
  end
  return t
end

function U.loadKV(p) return U.parseKV(U.read(p)) end

function U.saveKV(p, t, header)
  local keys = {}
  for k in pairs(t) do keys[#keys+1] = k end
  table.sort(keys)
  local lines = { header and ("# " .. header) or nil }
  for _, k in ipairs(keys) do lines[#lines+1] = k .. "=" .. tostring(t[k]) end
  return U.write(p, table.concat(lines, "\n") .. "\n")
end

-- The shared signing key: 64 hex chars in /etc/bifrost/key.
U.KEY_FILE = "/etc/bifrost/key"
function U.loadKey()
  local s = U.read(U.KEY_FILE)
  if not s then return nil end
  s = s:match("^%s*(%x+)%s*$")
  if not s or #s ~= 64 then return nil end
  return require("bifrost.sha256").fromHex(s:lower())
end

-- Append-only log with a size cap (keeps the last ~16 KB).
function U.logger(p)
  return function(msg)
    local line = ("[%.0f] %s\n"):format(require("computer").uptime(), msg)
    local old = U.read(p) or ""
    if #old > 16384 then old = old:sub(-8192) end
    pcall(U.write, p, old .. line)
  end
end

-- Reads the internet card directly with a hard deadline (the OpenOS
-- internet.request iterator can wait forever on a stalled server).
function U.httpGet(url, timeoutS, maxBytes)
  local component = require("component")
  local computer = require("computer")
  if not component.isAvailable("internet") then return nil, "no internet card" end
  local req
  local ok, res, why = pcall(function()
    req = component.internet.request(url)
    if not req then return nil, "request refused" end
    local parts, size = {}, 0
    local deadline = computer.uptime() + (timeoutS or 15)
    while true do
      local chunk, reason = req.read()
      if not chunk then
        if reason then return nil, tostring(reason) end
        break
      elseif #chunk > 0 then
        size = size + #chunk
        if size > (maxBytes or 262144) then return nil, "response too large" end
        parts[#parts+1] = chunk
      elseif computer.uptime() > deadline then
        return nil, "timed out"
      else
        os.sleep(0.05)
      end
    end
    -- A 404 from GitHub comes back as a short text body; the caller's
    -- signature/hash checks reject it, so no status parsing is needed.
    return table.concat(parts)
  end)
  if req then pcall(req.close) end
  if not ok then return nil, tostring(res) end
  return res, why
end

return U
