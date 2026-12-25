-- ============================================================
-- asgard/server.lua  —  ASGARD update server
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Pulls signed releases from GitHub, caches the files, sounds the
-- Gjallarhorn (an "update available" beacon), hands files to Bifrost
-- clients in chunks, and hands out the single update slot.
--
-- Asgard decides nothing about safety itself: every box checks the
-- release signature (Heimdall) before installing anything, so Asgard can
-- move to any computer, or be replaced, without reconfiguring the nodes.
--
-- Files on the Asgard box:
--   /etc/asgard/asgard.cfg     url=<raw GitHub base URL ending in />
--                              poll_s=1800  horn_s=600
--   /var/asgard/manifest.lua   current signed release
--   /var/asgard/blobs/<sha>    cached files, named by their SHA-256
--   /var/log/asgard.log
-- ============================================================

local computer = require("computer")
local U        = require("bifrost.util")
local H        = require("bifrost.sha256")
local P        = require("bifrost.proto")

local S = {}
S.CFG_FILE   = "/etc/asgard/asgard.cfg"
S.MANIFEST   = "/var/asgard/manifest.lua"
S.BLOBS      = "/var/asgard/blobs/"
S.LOG        = "/var/log/asgard.log"
S.LEASE_S    = 300      -- an update slot expires if not released in 5 min
S.HOLD_FRESH = 120      -- a Colossus "hold" counts for this long
S.MAX_FILE   = 262144   -- refuse any single download over 256 KB

local log = function(msg) end

-- ------------------------------------------------------------
-- State
-- ------------------------------------------------------------
local st = {
  text = nil,        -- signed manifest text as served
  body = nil,        -- parsed manifest table
  mhash = nil,       -- first 16 hex chars of sha256(text)
  slot = nil,        -- { box=, until= }
  hold = false, holdAt = -math.huge,
}
S.state = st

local function hornPacket()
  local pk, pl = {}, {}
  if st.body then
    for name, p in pairs(st.body.packages or {}) do pk[name] = p.ver; pl[name] = p.label end
  end
  return { t = "horn", release = st.body and st.body.release or 0,
           mhash = st.mhash, pk = pk, pl = pl }
end
S.hornPacket = hornPacket

-- What Colossus shows in its header and NODES tab: the beacon plus who holds
-- the update slot and whether the hold is on. Sent as a local signal every
-- few seconds; nothing goes on the network. (2026-12, Claude Opus 5.5)
function S.statusPacket(now)
  now = now or computer.uptime()
  local h = hornPacket()
  h.t = "status"
  if st.slot and now < st.slot["until"] then
    h.slot, h.slotLeft = st.slot.box, math.floor(st.slot["until"] - now)
  end
  h.hold = S.holdActive(now)
  return h
end

-- Load (or reload) the cached manifest from disk.
function S.loadCached()
  local text = U.read(S.MANIFEST)
  if not text then return false end
  local _, body = P.splitManifest(text)
  local ok, t = pcall(require("serialization").unserialize, body or "")
  if not ok or type(t) ~= "table" then return false end
  st.text, st.body, st.mhash = text, t, H.hex(text):sub(1, 16)
  return true
end

-- ------------------------------------------------------------
-- Request handling (pure: packet in, reply out)
-- ------------------------------------------------------------
local function readChunk(blob, idx)
  local data
  if blob == "manifest" then
    data = st.text
    if not data then return nil, "no release cached yet" end
  else
    if type(blob) ~= "string" or not blob:match("^%x+$") or #blob ~= 64 then
      return nil, "bad blob name"
    end
    data = U.read(S.BLOBS .. blob)
    if not data then return nil, "blob not cached" end
  end
  local n = math.max(1, math.ceil(#data / P.CHUNK))
  if type(idx) ~= "number" or idx < 1 or idx > n then return nil, "bad chunk index" end
  return data:sub((idx - 1) * P.CHUNK + 1, idx * P.CHUNK), n
end

function S.holdActive(now)
  return st.hold and (now - st.holdAt) < S.HOLD_FRESH
end

function S.handle(pkt, from, now)
  now = now or computer.uptime()
  local t = pkt.t
  if t == "who" then
    local h = hornPacket(); h.rid = pkt.rid
    return h
  elseif t == "get" then
    local data, n = readChunk(pkt.blob, pkt.idx)
    if not data then return { t = "err", why = n, rid = pkt.rid } end
    return { t = "chunk", blob = pkt.blob, idx = pkt.idx, n = n, data = data, rid = pkt.rid }
  elseif t == "slot" then
    local box = tostring(pkt.box or from)
    if st.slot and now >= st.slot["until"] then
      log("slot lease expired for " .. st.slot.box)
      st.slot = nil
    end
    if pkt.op == "release" then
      if st.slot and st.slot.box == box then
        st.slot = nil
        log("slot released by " .. box)
      end
      return { t = "slotrep", ok = true, rid = pkt.rid }
    end
    -- acquire (or renew)
    if st.slot and st.slot.box ~= box then
      return { t = "slotrep", ok = false, holder = st.slot.box,
               why = "another box is updating", rid = pkt.rid }
    end
    if not st.slot and S.holdActive(now) then
      return { t = "slotrep", ok = false, why = "grid busy (Colossus hold)", rid = pkt.rid }
    end
    if not st.slot then log("slot granted to " .. box) end
    st.slot = { box = box, ["until"] = now + S.LEASE_S }
    return { t = "slotrep", ok = true, lease = S.LEASE_S, rid = pkt.rid }
  elseif t == "hold" then
    if st.hold ~= (pkt.hold == true) then
      log("Colossus hold " .. (pkt.hold and "ON" or "OFF"))
    end
    st.hold, st.holdAt = pkt.hold == true, now
    return nil
  end
  return nil
end

-- ------------------------------------------------------------
-- Fetching releases from GitHub
-- ------------------------------------------------------------
S.httpGet = function(...) return U.httpGet(...) end

-- Check GitHub for a new release. Returns true if a new one went live.
-- `get` is S.httpGet (tests pass a fake).
function S.poll(get)
  get = get or S.httpGet
  local cfg = U.loadKV(S.CFG_FILE)
  local base = cfg.url
  if type(base) ~= "string" or base == "" then return false, "no url in asgard.cfg" end
  if not base:match("/$") then base = base .. "/" end

  local text, why = get(base .. "manifest.lua", 20, 65536)
  if not text then return false, "manifest fetch: " .. tostring(why) end
  if text == st.text then return false, "unchanged" end

  local sig, body = P.splitManifest(text)
  if not sig then return false, "not a signed manifest" end
  -- Heimdall on the server too, when this box has the key (it always does
  -- on a box that also runs Bifrost). Never cache a forged release.
  local key = U.loadKey()
  if key and not H.equal(H.hmacHex(key, body), sig:lower()) then
    log("REJECTED release: bad signature")
    return false, "bad signature"
  end
  local ok, t = pcall(require("serialization").unserialize, body)
  if not ok or type(t) ~= "table" or type(t.packages) ~= "table" then
    return false, "manifest unreadable"
  end
  if st.body and (t.release or 0) < (st.body.release or 0) then
    log("REJECTED release " .. tostring(t.release) .. ": older than current")
    return false, "older release"
  end

  -- Download every file we don't already have, checking each hash.
  U.mkdirs(S.BLOBS)
  for pname, p in pairs(t.packages) do
    for _, f in ipairs(p.files or {}) do
      if not U.exists(S.BLOBS .. f.sha) then
        local data, w = get(base .. f.src, 20, S.MAX_FILE)
        if not data then return false, ("%s: %s"):format(f.src, tostring(w)) end
        data = data:gsub("\r\n", "\n")
        if H.hex(data) ~= f.sha then
          return false, ("%s: hash mismatch (GitHub still updating?)"):format(f.src)
        end
        U.write(S.BLOBS .. f.sha, data)
      end
    end
  end

  -- Go live, then drop blobs that neither this nor the previous release use.
  local keep = {}
  for _, m in ipairs({ t, st.body }) do
    for _, p in pairs(m and m.packages or {}) do
      for _, f in ipairs(p.files or {}) do keep[f.sha] = true end
    end
  end
  U.write(S.MANIFEST, text)
  st.text, st.body, st.mhash = text, t, H.hex(text):sub(1, 16)
  for _, name in ipairs(U.list(S.BLOBS)) do
    if not keep[name] then U.remove(S.BLOBS .. name) end
  end
  log(("release %s is live"):format(tostring(t.release)))
  return true
end

-- ------------------------------------------------------------
-- Running (threads; used by /etc/rc.d/asgard.lua)
-- ------------------------------------------------------------
function S.start()
  local thread, event = require("thread"), require("event")
  local component = require("component")
  log = U.logger(S.LOG)
  S.loadCached()
  local ctl = { running = true, S = S }
  local cfg = U.loadKV(S.CFG_FILE)
  local HORN_S = tonumber(cfg.horn_s) or 600
  local POLL_S = tonumber(cfg.poll_s) or 1800

  local modem = component.isAvailable("modem") and component.modem or nil
  if modem then modem.open(P.PORT) end

  local function horn()
    local pkt = P.enc(hornPacket())
    if modem then pcall(modem.broadcast, P.PORT, pkt) end
    computer.pushSignal(P.SIG_REP, pkt)          -- Bifrost on this box
  end

  -- Server thread: answers requests, sounds the horn.
  thread.create(function()
    local okT, errT = pcall(function()
      local lastHorn, lastStatus = -math.huge, -math.huge
      while ctl.running do
        local now = computer.uptime()
        if now - lastHorn >= HORN_S or ctl.hornNow then
          ctl.hornNow = false; lastHorn = now; horn()
        end
        if now - lastStatus >= 5 then
          lastStatus = now
          computer.pushSignal("asgard_status", P.enc(S.statusPacket(now)))
        end
        local ev, a, b, c, d, e = event.pull(1)
        local pkt, reply
        if ev == "modem_message" and c == P.PORT then
          pkt = P.dec(e)
          if pkt then
            reply = S.handle(pkt, b, computer.uptime())
            if reply and modem then pcall(modem.send, b, P.PORT, P.enc(reply)) end
          end
        elseif ev == "asgard_ctl" and a == "stop" then
          -- Bifrost on this box is about to update Asgard itself.
          ctl.running = false
          computer.pushSignal("asgard_ctl_ack")
        elseif ev == P.SIG_REQ then
          pkt = P.dec(a)
          if pkt then
            reply = S.handle(pkt, "local", computer.uptime())
            if reply then computer.pushSignal(P.SIG_REP, P.enc(reply)) end
          end
        end
      end
    end)
    if not okT and ctl.running then log("server thread died: " .. tostring(errT)) end
    ctl.running = false
  end):detach()

  -- Fetch thread: checks GitHub on start and every poll_s.
  thread.create(function()
    pcall(function()
      os.sleep(5)
      while ctl.running do
        local okP, res, why = pcall(S.poll)
        local retrySoon = false
        if okP and res then ctl.hornNow = true
        elseif not okP then log("poll error: " .. tostring(res)); retrySoon = true
        elseif why ~= "unchanged" then log("poll: " .. tostring(why)); retrySoon = true end
        -- A failed check (often GitHub's file cache still serving old copies
        -- right after a push) is retried in 2 minutes, not a full poll_s.
        local untilT = computer.uptime() + (retrySoon and math.min(120, POLL_S) or POLL_S)
        while ctl.running and computer.uptime() < untilT do
          os.sleep(5)
          if ctl.pollNow then ctl.pollNow = false; break end
        end
      end
    end)
  end):detach()

  log("Asgard started")
  function ctl.stop() ctl.running = false; log("Asgard stopped") end
  function ctl.checkNow() ctl.pollNow = true end
  return ctl
end

function S.setLogger(fn) log = fn end

return S
