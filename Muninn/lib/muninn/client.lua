-- muninn/client.lua : ask a Muninn server (another box) to move items.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- For programs and boxes that don't touch ME themselves:
--   local mc = require("muninn.client")
--   local ok, res = mc.send("ebf1", "Steel Ingot", 64)   -- res.moved, res.why
--   local ok, res = mc.back("ebf1")
--   local ok, res = mc.stock("Steel Ingot")             -- res.count, res.label
--   local ok, res = mc.spots()                          -- res.spots = { names }
--
-- The first request is broadcast; whichever server answers is remembered
-- (in /tmp, so it lasts until reboot) and later requests go straight to it.
-- If it stops answering, the next request broadcasts again.

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local serial    = require("serialization")

local C = {}
C.PORT = 1339
C.CACHE = "/tmp/muninn_server"

local function cached()
  local f = io.open(C.CACHE, "r")
  if not f then return nil end
  local a = f:read("l"); f:close()
  return a ~= "" and a or nil
end
local function remember(addr)
  local f = io.open(C.CACHE, "w")
  if f then f:write(addr or ""); f:close() end
end

local seq = 0
-- -> true, reply  |  false, reason
function C.request(op, args, timeout)
  if not component.isAvailable("modem") then return false, "no network card" end
  local modem = component.modem
  modem.open(C.PORT)
  seq = seq + 1
  local rid = ("%s-%d-%d"):format(computer.address():sub(1, 4), math.floor(computer.uptime() * 1000), seq)
  local pkt = { type = "muninn", op = op, rid = rid }
  for k, v in pairs(args or {}) do pkt[k] = v end
  local data = serial.serialize(pkt)
  local function attempt(addr, wait)
    if addr then modem.send(addr, C.PORT, data) else modem.broadcast(C.PORT, data) end
    local deadline = computer.uptime() + wait
    while computer.uptime() < deadline do
      local ev, _, from, port, _, msg = event.pull(deadline - computer.uptime(), "modem_message")
      if ev and port == C.PORT and type(msg) == "string" then
        local ok, rep = pcall(serial.unserialize, msg)
        if ok and type(rep) == "table" and rep.type == "muninn_rep" and rep.rid == rid then
          return rep, from
        end
      end
    end
  end
  timeout = timeout or 30
  local addr = cached()
  local rep, from
  if addr then rep, from = attempt(addr, math.min(5, timeout)) end   -- quick try first
  if rep and rep.busy and addr then rep, from = attempt(addr, timeout) end
  if not rep then rep, from = attempt(nil, timeout) end
  if not rep then remember(nil); return false, "no Muninn server answered" end
  remember(from)
  if rep.ok == false then return false, rep.why or "request refused", rep end
  return true, rep
end

function C.send(spot, item, count)
  count = tonumber(count) or 0
  -- a big delivery takes a while: ~10 s per stack in the worst case
  local t = math.min(600, 30 + 12 * math.ceil(count / 64))
  return C.request("send", { spot = spot, item = item, count = count }, t)
end
function C.back(spot)  return C.request("back", { spot = spot }, 60) end
function C.stock(item) return C.request("stock", { item = item }, 30) end
function C.spots()     return C.request("spots", {}, 10) end

return C
