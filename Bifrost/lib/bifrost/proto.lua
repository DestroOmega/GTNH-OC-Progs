-- ============================================================
-- bifrost/proto.lua  —  Asgard/Bifrost wire protocol
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Port 1338. Every packet is one serialized table with t = type:
--   horn     Asgard -> all   Gjallarhorn beacon: release, manifest hash,
--                            per-package versions. Every 10 min + on change.
--   who      Bifrost -> all  "is there an Asgard?" (answered with a horn)
--   get      Bifrost -> A    blob chunk request {blob, idx, rid}
--   chunk    A -> Bifrost    {blob, idx, n, data, rid}
--   slot     Bifrost -> A    {op="acquire"|"release", box, rid}
--   slotrep  A -> Bifrost    {ok, holder, lease, why, rid}
--   hold     Colossus -> all {hold=true|false} grid-busy veto on updates
--   err      A -> Bifrost    {why, rid}
--
-- A box running Asgard can't hear its own modem, so on that box Bifrost
-- and Asgard talk through computer signals instead (same packets):
--   "bifrost_req" (Bifrost -> Asgard), "asgard_rep" (Asgard -> Bifrost).
-- ============================================================

local P = {}

P.PORT        = 1338
P.CHUNK       = 4000      -- bytes of payload per chunk (packet limit is 8 KB)
P.SIG_REQ     = "bifrost_req"
P.SIG_REP     = "asgard_rep"
P.REPLY_S     = 3.0       -- wait this long for a reply ...
P.TRIES       = 4         -- ... this many times

local serial = require("serialization")
function P.enc(t) return serial.serialize(t) end
function P.dec(s)
  if type(s) ~= "string" or #s > 9000 then return nil end
  local ok, t = pcall(serial.unserialize, s)
  if ok and type(t) == "table" and type(t.t) == "string" then return t end
  return nil
end

local rid = math.floor((require("computer").uptime() * 1000) % 1e6)
function P.newRid() rid = rid + 1; return rid end

-- ------------------------------------------------------------
-- Transports. Each has send(pkt) and recv(timeout) -> pkt, from
-- ------------------------------------------------------------
-- Network: talks to one Asgard at `addr` (or broadcasts when addr is nil).
function P.netTransport(modem, addr)
  local event = require("event")
  local T = { kind = "net", addr = addr }
  pcall(modem.open, P.PORT)
  function T.send(pkt)
    local s = P.enc(pkt)
    if T.addr then return pcall(modem.send, T.addr, P.PORT, s) end
    return pcall(modem.broadcast, P.PORT, s)
  end
  function T.recv(timeout)
    local computer = require("computer")
    local deadline = computer.uptime() + timeout
    while true do
      local rem = deadline - computer.uptime()
      if rem <= 0 then return nil end
      local ev, _, from, port, _, data = event.pull(rem, "modem_message")
      if ev and port == P.PORT and (not T.addr or from == T.addr) then
        local pkt = P.dec(data)
        if pkt then return pkt, from end
      end
    end
  end
  return T
end

-- Local: Asgard on this same computer.
function P.localTransport()
  local event, computer = require("event"), require("computer")
  local T = { kind = "local", addr = "local" }
  function T.send(pkt) computer.pushSignal(P.SIG_REQ, P.enc(pkt)); return true end
  function T.recv(timeout)
    local deadline = computer.uptime() + timeout
    while true do
      local rem = deadline - computer.uptime()
      if rem <= 0 then return nil end
      local ev, data = event.pull(rem, P.SIG_REP)
      if ev then
        local pkt = P.dec(data)
        if pkt then return pkt, "local" end
      end
    end
  end
  return T
end

-- Request/response with retries; matches replies by rid.
function P.request(T, pkt, wantType)
  pkt.rid = P.newRid()
  for _ = 1, P.TRIES do
    T.send(pkt)
    local computer = require("computer")
    local deadline = computer.uptime() + P.REPLY_S
    while computer.uptime() < deadline do
      local rep = T.recv(deadline - computer.uptime())
      if rep and rep.rid == pkt.rid then
        if rep.t == "err" then return nil, rep.why or "server error" end
        if rep.t == wantType then return rep end
      end
    end
  end
  return nil, "no reply from Asgard"
end

-- Fetch a whole blob (manifest or a file by sha) chunk by chunk.
function P.fetchBlob(T, blob, maxBytes)
  local parts, n, idx = {}, nil, 1
  repeat
    local rep, why = P.request(T, { t = "get", blob = blob, idx = idx }, "chunk")
    if not rep then return nil, why end
    if type(rep.data) ~= "string" or type(rep.n) ~= "number" then
      return nil, "bad chunk"
    end
    n = rep.n
    -- n chunks hold at least (n-1)*CHUNK+1 bytes: refuse anything bigger
    -- than the caller expects before downloading the rest.
    if maxBytes and (n - 1) * P.CHUNK >= maxBytes then
      return nil, "blob too large"
    end
    parts[idx] = rep.data
    idx = idx + 1
  until idx > n
  local data = table.concat(parts)
  if maxBytes and #data > maxBytes then return nil, "blob too large" end
  return data
end

-- Manifest file layout:  first line "--HMAC <64 hex>", the rest is the body
-- (a serialized Lua table). The HMAC covers the body bytes exactly, and is
-- checked BEFORE the body is ever unserialized.
function P.splitManifest(text)
  if type(text) ~= "string" then return nil end
  local sig, body = text:match("^%-%-HMAC (%x+)\n(.*)$")
  return sig, body
end

return P
