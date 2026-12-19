-- mimir/net.lua : HTTP GET for Mimir, with a deadline and a size cap.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- net.get(url, headers, opts) -> body, info  |  nil, "why", info
--   opts.timeout  seconds before giving up (default 20)
--   opts.maxBytes stop reading past this many bytes (default net.maxBytes);
--                 the body comes back cut, and info.truncated = true
--   info = { code = <HTTP status or nil>, truncated = bool, bytes = n }
-- Never errors: every failure comes back as nil, reason.

local component = require("component")
local computer  = require("computer")

local net = {}
net.VERSION  = "1"
net.UA       = "Mimir/" .. net.VERSION .. " (OpenComputers; GTNH-OC-Progs; github.com/DestroOmega)"
net.maxBytes = 192 * 1024

function net.urlencode(s)
  return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- Path segments keep their slashes: "Skala/ui.lua" stays readable.
function net.pathencode(s)
  return (tostring(s):gsub("[^%w%-_%.~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function sleep(s)
  local os_ = package.loaded.os or os
  if os_.sleep then os_.sleep(s) end
end

function net.get(url, headers, opts)
  opts = opts or {}
  local info = { truncated = false, bytes = 0 }
  if not component.isAvailable("internet") then return nil, "no internet card", info end
  local inet = component.internet
  local h = { ["User-Agent"] = net.UA }
  for k, v in pairs(headers or {}) do h[k] = v end

  local timeout = opts.timeout or 20
  local cap = opts.maxBytes or net.maxBytes
  local req
  local ok, body, why = pcall(function()
    local r, reason = inet.request(url, nil, h)
    if not r then return nil, "request refused: " .. tostring(reason) end
    req = r
    local parts, n = {}, 0
    local deadline = computer.uptime() + timeout
    while true do
      local chunk, reason2 = r.read(math.min(8192, cap - info.bytes + 1))
      if not chunk then
        if reason2 then return nil, tostring(reason2) end
        break
      elseif #chunk > 0 then
        n = n + 1; parts[n] = chunk
        info.bytes = info.bytes + #chunk
        if info.bytes > cap then info.truncated = true; break end
        deadline = computer.uptime() + timeout     -- data is flowing: keep going
      elseif computer.uptime() > deadline then
        return nil, "timed out"
      else
        sleep(0.05)
      end
    end
    local s = table.concat(parts)
    if info.truncated then s = s:sub(1, cap) end
    return s
  end)
  if req then
    if req.response then
      local okR, code = pcall(req.response)
      if okR and type(code) == "number" then info.code = code end
    end
    pcall(req.close)
  end
  if not ok then return nil, tostring(body), info end
  if not body then return nil, why, info end
  if info.code and info.code >= 400 then
    return nil, "HTTP " .. info.code, info, body
  end
  return body, info
end

-- GET and decode JSON in one step.
function net.getJSON(url, headers, opts)
  local json = require("mimir.json")
  local body, info, i2, errBody = net.get(url, headers, opts)
  if not body then
    -- info holds the reason; try to surface an API's own error message
    local msg = info
    if errBody then
      local e = json.decode(errBody)
      if type(e) == "table" and type(e.message) == "string" then msg = msg .. ": " .. e.message end
    end
    return nil, msg, i2
  end
  if info.truncated then return nil, "reply too big (over " .. math.floor(net.maxBytes / 1024) .. " KB)", info end
  local v, err = json.decode(body)
  if v == nil then
    local peek = body:sub(1, 60):gsub("%s+", " ")
    return nil, "not JSON (" .. tostring(err) .. "): " .. peek, info
  end
  return v, info
end

return net
