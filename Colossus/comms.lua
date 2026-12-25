-- ============================================================
-- comms.lua  —  COLOSSUS v2.0
-- Modem handling, protocol dispatch, node discovery.
-- Runs as a detached thread.
-- Written by Claude (Anthropic), directed by DestroOmega. See CHANGELOG.md.
-- ============================================================

local component  = require("component")
local computer   = require("computer")
local event      = require("event")
local os         = require("os")
local serial     = require("serialization")

local LIB = "/usr/lib/colossus/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. LIB .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")

-- ============================================================
--  CONFIGURATION
-- ============================================================
local CFG = {
  MODEM_PORT = 1337,
  POLL_S     = 2.0,
  TIMEOUT_S  = 30,
  ACK_TIMEOUT_S = 3.0,  -- resend a command if no ack within this
  CMD_RETRIES   = 3,    -- total send attempts before giving up
}

-- ============================================================
--  UTILITIES
-- ============================================================
local function addLog(msg, level)
  local log = shared.log
  if not log then return end
  table.insert(log, 1, {t=computer.uptime(), msg=msg, level=level or "INFO"})
  while #log > (shared.maxLog or 200) do table.remove(log) end
end

local lastPoll = {}

-- Command delivery tracking: seq -> pending command awaiting node ack.
-- Commands are idempotent (start/stop/scram/...), so resending is safe.
local pendingCmds = {}
-- Start the counter somewhere unpredictable so a restarted Colossus doesn't
-- reuse sequence numbers a node still remembers (nodes dedupe on seq).
local cmdSeq = math.floor(computer.uptime() * 1000) % 100000
               + math.random(0, 999) * 100000

-- ============================================================
--  SEND HELPERS
-- ============================================================
-- component.modem THROWS when no modem is installed, so the friendly
-- "No modem found" path further down could never run.
local modem = component.isAvailable("modem") and component.modem or nil

local function sendTo(addr, pkt)
  if not modem then return end
  pcall(modem.send, addr, CFG.MODEM_PORT, serial.serialize(pkt))
end

local function queryNode(id)
  local n = shared.nodes[id]
  if not n or not n.modemAddr then return end
  -- from="colossus": newer nodes then send their logs and hellos straight
  -- here instead of broadcasting them. (2026-12, Claude Opus 5.5)
  sendTo(n.modemAddr, { type="query", id=id, ver=1, from="colossus" })
  lastPoll[id] = computer.uptime()
end

-- ── Tracked command send with ack + retry ────────────────────
local function txCmd(p)
  local n = shared.nodes[p.id]
  if not modem or not n or not n.modemAddr then return end
  pcall(modem.send, n.modemAddr, CFG.MODEM_PORT, serial.serialize({
    type="cmd", id=p.id, cmd=p.cmd, key=p.key, val=p.val,
    seq=p.seq, ver=1, from="colossus",
  }))
end

-- Commands that set the node's run state. A newer one supersedes any older
-- one still awaiting an ack; otherwise a lost ack could make Colossus
-- re-send an old "start" AFTER a newer "stop", turning the node back on.
local STATE_CMDS = { start=true, stop=true, scram=true, clr=true,
                     auto=true, manual=true, fault=true }

--
-- isAuto marks commands from auto-control. Those never outrank the
-- operator: while an operator command for the node is still unacknowledged,
-- an auto command is dropped (returns false) instead of cancelling it.
-- Without this, an auto "start" could erase a SCRAM whose first packet was
-- lost, and the SCRAM was then never retried.
local function sendCmd(id, cmd, key, val, isAuto)
  if STATE_CMDS[cmd] then
    if isAuto then
      for _, p in pairs(pendingCmds) do
        if p.id == id and STATE_CMDS[p.cmd] and not p.auto then
          return false
        end
      end
    end
    for seq, p in pairs(pendingCmds) do
      if p.id == id and STATE_CMDS[p.cmd] then pendingCmds[seq] = nil end
    end
  end
  cmdSeq = cmdSeq + 1
  pendingCmds[cmdSeq] = { id=id, cmd=cmd, key=key, val=val, auto=isAuto or nil,
                          seq=cmdSeq, sentAt=computer.uptime(), tries=1 }
  txCmd(pendingCmds[cmdSeq])
  return true
end

-- ============================================================
--  NODE REGISTRY HELPERS
-- ============================================================
-- Returns cfg, ntype.  Reading both in one pass avoids opening the file twice.
local function getNodeCfg(id)
  local cfg   = { priority=99, cap_on=0.40, cap_off=0.80,
                  group="baseload", label=id }
  local ntype = "unknown"
  local cfgFile = "/etc/colossus/nodes/" .. id .. ".cfg"
  local f = io.open(cfgFile, "r")
  if f then
    for line in f:lines() do
      local k, v = line:match("^(%w+)=(.+)$")
      if     k == "priority" then cfg.priority = tonumber(v) or 99
      elseif k == "cap_on"   then cfg.cap_on   = tonumber(v) or 0.40
      elseif k == "cap_off"  then cfg.cap_off  = tonumber(v) or 0.80
      elseif k == "group"    then cfg.group    = v
      elseif k == "label"    then cfg.label    = v
      elseif k == "notes"    then cfg.notes    = v
      elseif k == "ntype"    then ntype        = v
      end
    end
    f:close()
  end
  return cfg, ntype
end

local function saveNodeCfg(id)
  local n = shared.nodes[id]
  if not n then return end
  local dir = "/etc/colossus/nodes/"
  local fs = require("filesystem")
  if not fs.exists(dir) then pcall(fs.makeDirectory, dir) end
  local f = io.open(dir .. id .. ".cfg", "w")
  if f then
    f:write("priority=" .. n.cfg.priority .. "\n")
    f:write("cap_on="   .. n.cfg.cap_on   .. "\n")
    f:write("cap_off="  .. n.cfg.cap_off  .. "\n")
    f:write("group="    .. n.cfg.group    .. "\n")
    f:write("label="    .. n.cfg.label    .. "\n")
    f:write("notes="    .. (n.cfg.notes or "") .. "\n")
    f:write("ntype="    .. (n.ntype or "unknown") .. "\n")
    f:close()
  end
end

local function loadSavedNodes()
  local dir = "/etc/colossus/nodes/"
  local fs = require("filesystem")
  if not fs.exists(dir) then return end
  for file in fs.list(dir) do
    if file:match("%.cfg$") then
      local id = file:gsub("%.cfg$", "")
      local cfg, ntype = getNodeCfg(id)   -- single file read for all fields
      if not shared.nodes[id] then
        shared.nodes[id] = {
          id=id, ntype=ntype, modemAddr=nil,
          lastSeen=0, state=nil, cfg=cfg, dead=true,
        }
        table.insert(shared.order, id)
      end
    end
  end
  -- Sort by priority
  table.sort(shared.order, function(a, b)
    local pa = shared.nodes[a] and shared.nodes[a].cfg.priority or 99
    local pb = shared.nodes[b] and shared.nodes[b].cfg.priority or 99
    return pa < pb
  end)
end

local function getOrCreateNode(id, ntype)
  if shared.nodes[id] then return shared.nodes[id] end
  local cfg = (getNodeCfg(id))  -- caller provides ntype from packet; discard second return
  shared.nodes[id] = {
    id=id, ntype=ntype or "unknown", modemAddr=nil,
    lastSeen=computer.uptime(), state=nil, cfg=cfg, dead=false,
  }
  table.insert(shared.order, id)
  table.sort(shared.order, function(a, b)
    local pa = shared.nodes[a] and shared.nodes[a].cfg.priority or 99
    local pb = shared.nodes[b] and shared.nodes[b].cfg.priority or 99
    return pa < pb
  end)
  saveNodeCfg(id)
  shared.ui.dirty = true
  return shared.nodes[id]
end

-- ============================================================
--  PROTOCOL HANDLERS
-- ============================================================
local function clearLost(id)
  for i = #shared.alerts, 1, -1 do
    if shared.alerts[i].atype == "LOST" and shared.alerts[i].node_id == id then
      table.remove(shared.alerts, i)
    end
  end
end

-- Two boxes claiming one ID (e.g. a box with no node.cfg falling back to
-- the default "icarus_1"): both keep sending, so the same ID arrives from two
-- modem addresses within seconds of each other. A box that just swapped its
-- network card goes quiet on the old address, so that doesn't trip this.
-- Warns at most every 5 min per ID. (2026-12, Claude Opus 5.5)
local DUP_WINDOW_S, DUP_WARN_EVERY_S = 20, 300
local function noteAddr(n, id, remoteAddr)
  if not remoteAddr then return end
  local now = computer.uptime()
  n.addrSeen = n.addrSeen or {}
  n.addrSeen[remoteAddr] = now
  local others = {}
  for a, t in pairs(n.addrSeen) do
    if now - t > DUP_WINDOW_S then n.addrSeen[a] = nil
    elseif a ~= remoteAddr then others[#others + 1] = a end
  end
  n.dupId = #others > 0 or nil
  if n.dupId and (not n.dupWarnAt or now - n.dupWarnAt >= DUP_WARN_EVERY_S) then
    n.dupWarnAt = now
    addLog(("DUPLICATE ID %s: boxes %s and %s both use it. Set NODE_ID in that box's /etc/<program>/node.cfg")
      :format(id, remoteAddr:sub(1, 8), others[1]:sub(1, 8)), "WARN")
    shared.ui.dirty = true
  end
end

local function handleHello(pkt, remoteAddr)
  local n = getOrCreateNode(pkt.id, pkt.ntype)
  n.modemAddr = remoteAddr
  n.lastSeen  = computer.uptime()
  noteAddr(n, pkt.id, remoteAddr)
  -- Sync ntype if the node firmware reports a different one (e.g. after firmware update)
  if pkt.ntype and pkt.ntype ~= "unknown" and n.ntype ~= pkt.ntype then
    n.ntype = pkt.ntype
    saveNodeCfg(pkt.id)
    addLog("Node " .. (n.cfg and n.cfg.label or pkt.id) ..
      " ntype updated → " .. pkt.ntype, "INFO")
    shared.ui.dirty = true
  end
  if n.dead then
    n.dead = false
    clearLost(pkt.id)
    addLog("Node " .. (n.cfg and n.cfg.label or pkt.id) .. " reconnected", "INFO")
    shared.ui.dirty = true
  end
end

local function handleState(pkt, remoteAddr)
  local n = shared.nodes[pkt.id]
  if not n then
    n = getOrCreateNode(pkt.id, pkt.ntype)
  end
  n.modemAddr = remoteAddr  -- always update; covers reconnects and config-loaded nodes
  noteAddr(n, pkt.id, remoteAddr)
  -- Sync ntype from state packets too (state arrives every ~2s; hello every 15s)
  if pkt.ntype and pkt.ntype ~= "unknown" and n.ntype ~= pkt.ntype then
    n.ntype = pkt.ntype
    saveNodeCfg(pkt.id)
    addLog("Node " .. (n.cfg and n.cfg.label or pkt.id) ..
      " ntype updated → " .. pkt.ntype, "INFO")
    shared.ui.dirty = true
  end
  local wasScram = n.state and n.state.scram
  local wasDead  = n.dead
  local oldVer   = n.state and n.state.pver
  -- Back from an update? (The last packet sent just before the restart
  -- arrives within a second or two of the maint notice; ignore that one.)
  if n.maintUntil and (computer.uptime() - (n.maintAt or 0)) >= 4 then
    n.maintUntil = nil
  end
  if pkt.pver and oldVer and pkt.pver ~= oldVer then
    addLog(("Node %s: v%s → v%s"):format(n.cfg.label or pkt.id,
      tostring(oldVer), tostring(pkt.pver)), "INFO")
  end
  n.state    = pkt
  n.lastSeen = computer.uptime()
  n.dead     = false
  if wasDead then clearLost(pkt.id) end
  -- Alert if SCRAM state changed
  if pkt.scram and not wasScram then
    local scramMsg = (n.cfg.label or pkt.id) .. ": " .. (pkt.smsg or "SCRAM")
    local alert = {
      id       = shared.alertSeq + 1,
      atype    = "SCRAM",
      node_id  = pkt.id,
      msg      = scramMsg,
      time     = computer.uptime(),
      beepDone = false,
    }
    shared.alertSeq = alert.id
    table.insert(shared.alerts, alert)
    addLog(scramMsg, "CRIT")
  elseif not pkt.scram and wasScram then
    -- Auto-clear SCRAM alerts for this node
    for i = #shared.alerts, 1, -1 do
      if shared.alerts[i].node_id == pkt.id and
         shared.alerts[i].atype == "SCRAM" then
        table.remove(shared.alerts, i)
      end
    end
    addLog((n.cfg.label or pkt.id) .. ": SCRAM cleared", "INFO")
  end
  shared.ui.dirty = true
end

-- A node about to stop for a Bifrost update. Colossus leaves it alone (no
-- auto commands, no LOST alert) until it reports back or the window ends.
local function handleMaint(pkt)
  local n = shared.nodes[pkt.id]
  if not n then return end
  local now  = computer.uptime()
  local secs = math.max(30, math.min(600, tonumber(pkt.secs) or 300))
  n.maintAt, n.maintUntil = now, now + secs
  n.maintFrom = n.state and n.state.pver
  n.maintTo   = pkt.to
  addLog(("Node %s: updating%s — back within %ds"):format(
    (n.cfg and n.cfg.label or pkt.id),
    pkt.to and (" to v" .. tostring(pkt.to)) or "", secs), "INFO")
  shared.ui.dirty = true
end

local function handleAck(pkt)
  -- Ack received — stop retrying this command
  if pkt.seq and pendingCmds[pkt.seq] then
    pendingCmds[pkt.seq] = nil
  end
  if pkt.ok == false then
    addLog("NACK from " .. (pkt.id or "?") .. " for " .. (pkt.cmd or "?") ..
      (pkt.err and (" — " .. tostring(pkt.err)) or ""), "WARN")
  end
end

-- Node log lines streamed via broadcast — rendered in the LOG tab with a
-- per-machine source filter (entry.src carries the node id).
local function handleLog(pkt)
  if type(pkt.msg) ~= "string" or not pkt.id then return end
  local n     = shared.nodes[pkt.id]
  local label = (n and n.cfg and n.cfg.label) or pkt.id
  -- Infer a Colossus log level from the node's message text
  local up    = pkt.msg:upper()
  local level = "INFO"
  if up:find("SCRAM", 1, true) or up:find("FAULT", 1, true) then
    level = "CRIT"
  elseif up:find("WARN", 1, true) or up:find("REJECT", 1, true) then
    level = "WARN"
  end
  local log = shared.log
  if not log then return end
  table.insert(log, 1, { t=computer.uptime(), src=pkt.id,
    msg=label .. ": " .. pkt.msg, level=level })
  while #log > (shared.maxLog or 200) do table.remove(log) end
end

-- Version dispatch table
local PROTO = {
  [1] = { hello=handleHello, state=handleState, ack=handleAck,
          log=handleLog, maint=handleMaint },
}

local function handlePacket(remoteAddr, data)
  local ok, pkt = pcall(serial.unserialize, data)
  if not ok or type(pkt) ~= "table" then return end
  -- Node ids become file names (/etc/colossus/nodes/<id>.cfg). Anything
  -- beyond letters, digits, _ and - (e.g. "../../boot/x") is rejected so a
  -- stray or hostile packet can't write outside that folder.
  if type(pkt.id) ~= "string" or not pkt.id:match("^[%w_%-]+$")
     or #pkt.id > 32 then
    return
  end
  local handlers = PROTO[pkt.ver or 1]
  if not handlers then return end
  local h = handlers[pkt.type]
  if h then h(pkt, remoteAddr) end
end

-- ============================================================
--  TIMEOUT CHECKING
-- ============================================================
local lostCooldown = {}  -- id -> last LOST alert time

local function checkTimeouts()
  local now = computer.uptime()
  for id, n in pairs(shared.nodes) do
    if n.maintUntil and now >= n.maintUntil then
      -- The update window ran out without the node reporting back.
      n.maintUntil = nil
      addLog(("Node %s: update window expired"):format(
        n.cfg and n.cfg.label or id), "WARN")
    end
    -- Quiet is expected while updating. A node in the maintenance group
    -- (being worked on by hand) is still shown as LOST when it goes silent,
    -- so the screen stays truthful, but without an alert or alarm.
    if not n.maintUntil and not n.dead and n.modemAddr and
       (now - n.lastSeen) > CFG.TIMEOUT_S and
       n.cfg and n.cfg.group == "maintenance" then
      n.dead = true
      shared.ui.dirty = true
    end
    local excused = n.maintUntil
                 or (n.cfg and n.cfg.group == "maintenance")
    if not excused and not n.dead and n.modemAddr and
       (now - n.lastSeen) > CFG.TIMEOUT_S then
      n.dead = true
      -- Debounce: don't spam LOST alerts for flapping nodes
      if not lostCooldown[id] or (now - lostCooldown[id]) > 60 then
        lostCooldown[id] = now
        local label = (n.cfg and n.cfg.label or id)
        local alert = {
          id      = shared.alertSeq + 1,
          atype   = "LOST",
          node_id = id,
          msg     = label .. " LOST — no heartbeat",
          time    = now,
          beepDone= false,
        }
        shared.alertSeq = alert.id
        table.insert(shared.alerts, alert)
        addLog("Node " .. label .. " LOST — no heartbeat", "WARN")
      end
      shared.ui.dirty = true
    end
    if n.dead then lastPoll[id] = nil end
  end
end

-- ── Command retry sweep ──────────────────────────────────────
local function checkPendingCmds()
  local now = computer.uptime()
  for seq, p in pairs(pendingCmds) do
    if (now - p.sentAt) >= CFG.ACK_TIMEOUT_S then
      local n = shared.nodes[p.id]
      if p.tries >= CFG.CMD_RETRIES then
        pendingCmds[seq] = nil
        local label = (n and n.cfg and n.cfg.label) or p.id
        addLog(("CMD %s → %s: no ack after %d tries"):format(
          tostring(p.cmd), label, p.tries), "WARN")
      elseif not n or not n.modemAddr or n.dead then
        pendingCmds[seq] = nil   -- node gone; the LOST alert covers it
      else
        p.tries  = p.tries + 1
        p.sentAt = now
        txCmd(p)
      end
    end
  end
end

-- ============================================================
--  POLLING
-- ============================================================
local function pollNodes()
  local now = computer.uptime()
  for _, id in ipairs(shared.order) do
    local n = shared.nodes[id]
    if n and not n.dead and n.modemAddr then
      local last = lastPoll[id] or 0
      if (now - last) >= CFG.POLL_S then
        queryNode(id)
      end
    end
  end
end

-- ============================================================
--  MAIN COMMS LOOP
-- ============================================================
if not modem then
  addLog("No modem found — networking disabled", "WARN")
  return
end

-- Export sendCmd so control.lua can call it
-- Must happen before the main loop so control thread can find it immediately
package.loaded["colossus_comms"] = {
  sendCmd = sendCmd,
  -- control.lua uses these for the Asgard "hold" flag and its idle check
  broadcast = function(port, pkt) return pcall(modem.broadcast, port, serial.serialize(pkt)) end,
  pendingCount = function() local c = 0 for _ in pairs(pendingCmds) do c = c + 1 end return c end,
}

modem.open(CFG.MODEM_PORT)
loadSavedNodes()

-- Asgard on this box publishes its status (release, package versions, who
-- holds the update slot, the hold flag) as a local signal every 5 s.
-- (2026-12, Claude Opus 5.5)
local function onAsgardStatus(_, data)
  local ok, p = pcall(serial.unserialize, data)
  if ok and type(p) == "table" and p.t == "status" then
    p.at = computer.uptime()
    shared.asgard = p
  end
end
event.listen("asgard_status", onAsgardStatus)

while shared.running do
  checkTimeouts()
  pollNodes()
  checkPendingCmds()

  -- Block for up to 0.5s waiting for modem messages
  local ev, _, remote, port, _, data = event.pull(0.5, "modem_message")
  if ev and port == CFG.MODEM_PORT and data then
    handlePacket(remote, data)
  end
end
event.ignore("asgard_status", onAsgardStatus)
-- The port is deliberately left open: this thread can outlive Colossus by
-- half a second, and closing it then would deafen a Colossus that Bifrost
-- just restarted.
