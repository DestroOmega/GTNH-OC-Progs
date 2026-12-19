-- ============================================================
-- bifrost/hook.lua  —  what a program sees of BIFROST, plus the
-- background agent and the supervisor that restarts it after an update.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- A program run as `bifrost run <pkg>` uses it like this:
--
--   local ok, hook = pcall(require, "bifrost.hook")
--   if not (ok and hook.active) then hook = nil end
--   ...
--   local resume = hook and hook.takeResume()   -- after an update restart
--   ...  each main-loop tick:
--   if hook and hook.poll(isIdle) == "update" then
--     -- announce maintenance, then stop cleanly:
--     hook.beginUpdateExit({ mode=..., scram=..., smsg=... })
--     running = false
--   end
--
-- Run any other way, require() still works but hook.active is false, so
-- the program behaves exactly as before.
-- ============================================================

local computer = require("computer")
local U = require("bifrost.util")
local Hs = require("bifrost.sha256")
local P = require("bifrost.proto")
local C = require("bifrost.core")

local K = {
  HEALTH_S     = 20,    -- program must poll healthy this long after an update
  PROBATION_MAX = 180,  -- ...starting within this long, or the slot is handed back
  CHECK_DELAY  = { 3, 15 },  -- random wait after a horn before downloading
  RETRY_S      = 600,   -- after a failed download, try again this much later
  SLOT_RETRY_S = 30,    -- after a refused slot, ask again this much later
  RENEW_S      = 60,    -- renew a held slot's lease this often
  WHO_S        = 1500,  -- no horn for this long -> ask "who" ourselves
  RESTART_GAP  = 3,     -- seconds between stopping and restarting a program
}

local hook = {
  active = false,
  K = K,
}

-- Internal state (one supervisor per process).
local S = {
  pkg = nil,          -- the program this supervisor runs
  names = {},         -- packages managed on this box
  server = nil,       -- Asgard: modem address or "local"
  staged = nil,       -- { body=, want={names}, release= }
  checkAt = nil,      -- when to fetch the manifest next
  slot = { state = "none" },   -- none|want|granted|denied|release
  exitReason = nil,
  resume = nil,
  probation = nil,    -- { pkgs={}, healthySince= }
  stopAgent = false,
}
hook._S = S

local log = function(m) end

-- ------------------------------------------------------------
-- Program-facing API
-- ------------------------------------------------------------
function hook.version()
  local st = C.loadState()
  return C.installedVer(st, S.pkg)
end

-- Human-readable version, "major.minor" (falls back to the plain number).
function hook.label()
  local st = C.loadState()
  return C.installedLabel(st, S.pkg)
end

-- Version this program will become once the pending update installs.
function hook.target()
  if not S.staged then return nil end
  local p = S.staged.body.packages[S.pkg]
  return p and p.ver or nil
end

function hook.takeResume()
  local r = S.resume
  S.resume = nil
  return r
end

function hook.beginUpdateExit(resume)
  S.resume = resume
  S.exitReason = "update"
  log("program stopping for update")
end

local function hasService()
  if not S.staged then return false end
  for _, n in ipairs(S.staged.want) do
    local p = S.staged.body.packages[n]
    if p and p.kind == "service" then return true end
  end
  return false
end

-- A program restart is due only once any staged services are done.
local function wantsProgramRestart()
  if not S.staged or hasService() then return false end
  return #S.staged.want > 0
end

-- Called by the program every main-loop tick. `idle` = safe to stop now
-- (reactor off, nothing queued). Returns "update" when it should stop.
function hook.poll(idle)
  local now = computer.uptime()
  S.lastPoll = now
  if S.probation then
    S.probation.healthySince = S.probation.healthySince or now
    if now - S.probation.healthySince >= K.HEALTH_S then
      local st = C.loadState()
      for _, n in ipairs(S.probation.pkgs) do
        log(("update confirmed: %s v%s"):format(n, tostring(C.installedVer(st, n))))
      end
      S.probation = nil
      S.slot.state = "release"
    end
    return nil
  end
  if not wantsProgramRestart() then return nil end
  if not idle then
    -- Busy again: don't sit on the slot while we can't use it.
    if S.slot.state == "granted" or S.slot.state == "want" then S.slot.state = "release" end
    return nil
  end
  local sl = S.slot
  if sl.state == "none" or sl.state == "release"
     or (sl.state == "denied" and now >= (sl.retryAt or 0)) then
    sl.state = "want"
  elseif sl.state == "granted" then
    return "update"
  end
  return nil
end

function hook.status()
  return { pkg = S.pkg, server = S.server, slot = S.slot.state, why = S.slot.why,
           staged = S.staged and S.staged.want or nil,
           probation = S.probation and S.probation.pkgs or nil }
end

-- ------------------------------------------------------------
-- Agent (background thread)
-- ------------------------------------------------------------
local modem = nil
local function transportFor(server)
  if server == "local" then return P.localTransport() end
  if modem then return P.netTransport(modem, server) end
  return nil
end

local function boxId() return computer.address() end

local function anyNewer(state, horn)
  for _, n in ipairs(S.names) do
    -- the program's dependencies change too (bifrost, ...): check them all
    local deps = { n }
    local rec = state.packages[n]
    for _, d in ipairs(rec and rec.needs or {}) do deps[#deps+1] = d end
    for _, d in ipairs(deps) do
      local v = horn.pk and horn.pk[d]
      local cur = C.installedVer(state, d)
      if v and (cur == nil or v > cur) and state.bad[d] ~= v then return true end
    end
  end
  return false
end

local function onHorn(pkt, from)
  S.lastHorn = computer.uptime()
  if S.server ~= from then
    log("Asgard found at " .. tostring(from))
    S.server = from
  end
  if S.staged or S.probation then return end
  local state = C.loadState()
  if anyNewer(state, pkt) and not S.checkAt then
    local lo, hi = K.CHECK_DELAY[1], K.CHECK_DELAY[2]
    S.checkAt = computer.uptime() + lo + math.random() * (hi - lo)
  end
end

-- Download and verify everything this box needs for the new release.
local function checkRelease()
  local T = transportFor(S.server)
  if not T then return nil, "no route to Asgard" end
  local key = U.loadKey()
  if not key then return nil, "no signing key — run: bifrost key <hex>" end
  local state = C.loadState()
  local text, why = P.fetchBlob(T, "manifest", 131072)
  if not text then return nil, "manifest: " .. tostring(why) end
  local body, w2 = C.verifyManifest(text, key, state.release)
  if not body then return nil, w2 end
  local want = C.wanted(state, body, S.names)
  if #want == 0 then return false end
  for _, n in ipairs(want) do
    local okS, w3 = C.stage(n, body.packages[n], function(f)
      return P.fetchBlob(T, f.sha, (f.size or 0) + 16)
    end)
    if not okS then return nil, w3 end
  end
  S.staged = { body = body, want = want, release = body.release }
  local parts = {}
  for _, n in ipairs(want) do parts[#parts+1] = n .. " v" .. tostring(body.packages[n].ver) end
  log("staged release " .. tostring(body.release) .. ": " .. table.concat(parts, ", "))
  return true
end

local function slotRequest(op)
  local T = transportFor(S.server)
  if not T then return nil, "no route to Asgard" end
  return P.request(T, { t = "slot", op = op, box = boxId() }, "slotrep")
end

-- Services (Asgard) update without restarting the program: stop the
-- service, install, start it again and wait to hear its horn.
local function updateServices()
  local services = {}
  for _, n in ipairs(S.staged.want) do
    local p = S.staged.body.packages[n]
    if p and p.kind == "service" then services[#services+1] = n end
  end
  if #services == 0 then return end
  if computer.uptime() < (S.svcRetryAt or 0) then return end
  local rep = slotRequest("acquire")
  if not (rep and rep.ok) then S.svcRetryAt = computer.uptime() + K.SLOT_RETRY_S; return end
  local state = C.loadState()
  local event = require("event")
  for _, n in ipairs(services) do
    local p = S.staged.body.packages[n]
    local svc = p.service or n
    computer.pushSignal(svc .. "_ctl", "stop")
    event.pull(5, svc .. "_ctl_ack")
    local okI, why = C.install(state, n, p)
    local healthy = false
    local files = {}
    for _, f in ipairs(p.files or {}) do files[#files+1] = f.dst end
    -- Start the NEW code, not the copy still cached in package.loaded.
    C.forgetModules(files)
    if okI then
      pcall(function() require("shell").execute("rc " .. svc .. " start") end)
      local T = P.localTransport()
      local deadline = computer.uptime() + 30
      while computer.uptime() < deadline and not healthy do
        local h = P.request(T, { t = "who" }, "horn")
        healthy = h ~= nil
      end
      if not healthy then
        computer.pushSignal(svc .. "_ctl", "stop")
        event.pull(5, svc .. "_ctl_ack")
        C.rollback(state, n, "service did not come back")
        C.forgetModules(files)
        pcall(function() require("shell").execute("rc " .. svc .. " start") end)
      else
        log(("service %s updated to v%s"):format(n, tostring(p.ver)))
      end
    else
      log("service install failed: " .. tostring(why))
    end
  end
  -- Drop the services from the pending set; anything left is for the program.
  local rest = {}
  for _, n in ipairs(S.staged.want) do
    local p = S.staged.body.packages[n]
    if not (p and p.kind == "service") then rest[#rest+1] = n end
  end
  if #rest == 0 then
    state.release = math.max(state.release or 0, S.staged.release or 0)
    C.saveState(state)
    S.staged = nil
  else
    S.staged.want = rest
  end
  slotRequest("release")
end

local function agentTick(now)
  -- A restarted program that never reports in (stuck, or cut off from
  -- Bifrost) must not hold the network's only update slot forever. Hand it
  -- back; if the program later stops, the supervisor still rolls it back.
  local pr = S.probation
  if pr and not pr.healthySince and not pr.slotReturned and pr.startedAt
     and now - pr.startedAt > K.PROBATION_MAX then
    pr.slotReturned = true
    log("program never reported healthy after the update; update slot released")
    if S.slot.state == "granted" then S.slot.state = "release" end
  end
  -- Ask for Asgard ourselves at start-up and if the horn goes quiet.
  if not S.lastWho or (now - (S.lastHorn or -math.huge) >= K.WHO_S
                       and now - S.lastWho >= K.WHO_S) then
    S.lastWho = now
    for _, kind in ipairs({ "local", "net" }) do
      local T = (kind == "local") and (U.exists("/etc/rc.d/asgard.lua") and P.localTransport())
                or (modem and P.netTransport(modem, nil))
      if T then
        local h, from = nil, nil
        T.send({ t = "who", rid = P.newRid() })
        h, from = T.recv(3)
        while h and h.t ~= "horn" do h, from = T.recv(1) end
        if h then onHorn(h, from); break end
      end
    end
  end
  if S.checkAt and now >= S.checkAt then
    S.checkAt = nil
    local okC, res, why = pcall(checkRelease)
    if not okC then why = res; res = nil end
    if res == nil then
      log("update check failed: " .. tostring(why))
      S.checkAt = now + K.RETRY_S
    end
  end
  -- Services (Asgard) always update through their own path, with a health
  -- check, before any program restart.
  if S.staged and S.slot.state ~= "granted" then pcall(updateServices) end
  local sl = S.slot
  if sl.state == "want" then
    local rep, why = slotRequest("acquire")
    if rep and rep.ok then
      sl.state, sl.why, sl.renewAt = "granted", nil, now + K.RENEW_S
      log("update slot granted")
    else
      sl.state = "denied"
      sl.why = rep and (rep.why or ("held by " .. tostring(rep.holder))) or why
      sl.retryAt = now + K.SLOT_RETRY_S
    end
  elseif sl.state == "granted" and now >= (sl.renewAt or 0) then
    slotRequest("acquire")
    sl.renewAt = now + K.RENEW_S
  elseif sl.state == "release" then
    slotRequest("release")
    sl.state = "none"
  end
end

local function agentLoop()
  local event = require("event")
  local component = require("component")
  modem = component.isAvailable("modem") and component.modem or nil
  if modem then pcall(modem.open, P.PORT) end
  local lastErr, lastErrAt = nil, -math.huge
  while not S.stopAgent do
    local okT, errT = pcall(agentTick, computer.uptime())
    if not okT then
      -- Log, but not the same error every second.
      local now = computer.uptime()
      if errT ~= lastErr or now - lastErrAt > 300 then
        log("agent error: " .. tostring(errT))
        lastErr, lastErrAt = errT, now
      end
    end
    local ev, a, b, c, _, e = event.pull(1)
    if ev == "modem_message" and c == P.PORT then
      local pkt = P.dec(e)
      if pkt and pkt.t == "horn" then onHorn(pkt, b) end
    elseif ev == P.SIG_REP then
      local pkt = P.dec(a)
      if pkt and pkt.t == "horn" then onHorn(pkt, "local") end
    end
  end
end
hook._agentTick = agentTick     -- tests drive these directly
hook._onHorn = onHorn
hook._checkRelease = checkRelease

-- ------------------------------------------------------------
-- Supervisor: `bifrost run <pkg>`
-- ------------------------------------------------------------
local function runProgram(entry)
  local fn, err = loadfile(U.path(entry))
  if not fn then return false, "cannot load " .. entry .. ": " .. tostring(err) end
  return xpcall(fn, function(e) return tostring(e) .. "\n" .. debug.traceback() end)
end

local function installStaged()
  local state = C.loadState()
  local done, files = {}, {}
  for _, n in ipairs(S.staged.want) do
    local okI, why = C.install(state, n, S.staged.body.packages[n])
    if not okI then
      for i = #done, 1, -1 do C.rollback(state, done[i], "install of " .. n .. " failed") end
      return nil, why
    end
    done[#done+1] = n
    for _, f in ipairs(S.staged.body.packages[n].files) do files[#files+1] = f.dst end
  end
  state.release = math.max(state.release or 0, S.staged.release or 0)
  C.saveState(state)
  C.forgetModules(files)
  package.loaded["bifrost.hook"] = hook   -- the program must get THIS hook back
  return done
end

function hook.supervise(pkg, opts)
  opts = opts or {}
  log = opts.log or C.useFileLog()
  C.setLogger(log)
  local state = C.loadState()
  local rec = state.packages[pkg]
  if not rec or not rec.entry then
    return nil, pkg .. " isn't installed through bifrost — run: bifrost install " .. pkg
  end
  S.pkg = pkg
  S.names = { pkg }
  for name, r in pairs(state.packages) do
    if r.kind == "service" then S.names[#S.names+1] = name end
  end
  hook.active = true
  package.loaded["bifrost.hook"] = hook

  if not opts.noAgent then
    local thread = require("thread")
    thread.create(function() pcall(agentLoop) end):detach()
  end

  local lastErr
  while true do
    S.exitReason = nil
    local entry = (C.loadState().packages[pkg] or rec).entry
    local okRun, err = runProgram(entry)
    if not okRun then lastErr = err; io.stderr:write(tostring(err) .. "\n") end

    if S.exitReason == "update" and S.staged then
      local done, why = installStaged()
      if done then
        log("installed " .. table.concat(done, ", ") .. "; restarting " .. pkg)
        S.probation = { pkgs = done, startedAt = computer.uptime() }
      else
        log("update install failed, keeping current version: " .. tostring(why))
        S.slot.state = "release"
      end
      S.staged = nil
      os.sleep(K.RESTART_GAP)
    elseif S.probation then
      -- Stopped before the new version proved itself: put the old one back.
      local st = C.loadState()
      for i = #S.probation.pkgs, 1, -1 do
        C.rollback(st, S.probation.pkgs[i], okRun and "stopped during probation"
                                                 or ("crashed: " .. tostring(err)))
      end
      local files = {}
      for _, r in pairs(st.packages) do for _, f in ipairs(r.files or {}) do files[#files+1] = f end end
      C.forgetModules(files)
      package.loaded["bifrost.hook"] = hook
      S.probation = nil
      S.slot.state = "release"
      io.stderr:write("[BIFROST] update failed its health check — previous version restored\n")
      os.sleep(K.RESTART_GAP)
    else
      break   -- the operator stopped the program: back to the shell
    end
  end
  -- Give the agent one last chance to hand back a held slot.
  if S.slot.state == "granted" then S.slot.state = "release"; pcall(agentTick, computer.uptime()) end
  S.stopAgent = true
  hook.active = false
  return true, lastErr
end

return hook
