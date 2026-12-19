-- ============================================================
-- bifrost/cli.lua  —  BIFROST commands
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
--   bifrost key <64 hex>        store the signing key (once per box)
--   bifrost install <pkg>       install a package from Asgard; carries the
--                               old copy's settings into node.cfg and sets
--                               up autostart
--   bifrost run <pkg>           run a program under Bifrost (what .shrc does)
--   bifrost status              what's installed, what's bad, the log tail
--   bifrost rollback <pkg>      put the previous version back by hand
-- ============================================================

local computer = require("computer")
local U = require("bifrost.util")
local Hs = require("bifrost.sha256")
local P = require("bifrost.proto")
local C = require("bifrost.core")

local M = {}
local out = function(s) io.write(s .. "\n") end
M.out = function(fn) out = fn end

-- Find an Asgard: this box first, then the network.
function M.findAsgard()
  local component = require("component")
  if U.exists("/etc/rc.d/asgard.lua") then
    local T = P.localTransport()
    local h = P.request(T, { t = "who" }, "horn")
    if h then return T, h end
  end
  if component.isAvailable("modem") then
    local modem = component.modem
    local T = P.netTransport(modem, nil)
    local pkt = { t = "who", rid = P.newRid() }
    for _ = 1, 3 do
      T.send(pkt)
      local deadline = computer.uptime() + 3
      while computer.uptime() < deadline do
        local h, from = T.recv(deadline - computer.uptime())
        if h and h.t == "horn" then return P.netTransport(modem, from), h end
      end
    end
  end
  return nil, "no Asgard answered (is it running? is this box on the same network?)"
end

function M.key(hex)
  if type(hex) ~= "string" or not hex:match("^%x+$") or #hex ~= 64 then
    out("usage: bifrost key <64 hex characters>   (from tools/release.py keygen)")
    return false
  end
  U.write(U.KEY_FILE, hex:lower() .. "\n")
  out("key saved to " .. U.KEY_FILE)
  return true
end

M.GITHUB = "https://raw.githubusercontent.com/DestroOmega/GTNH-OC-Progs/main/"

-- Where install reads a release from: an Asgard, or GitHub directly (only
-- for the very first install on the Asgard box itself).
local function asgardSource(T, horn)
  return {
    label = ("Asgard %s (release %s)"):format(tostring(T.addr), tostring(horn.release)),
    manifest = function() return P.fetchBlob(T, "manifest", 131072) end,
    file = function(f) return P.fetchBlob(T, f.sha, (f.size or 0) + 16) end,
  }
end

local function githubSource(base)
  if not base:match("/$") then base = base .. "/" end
  return {
    label = "GitHub " .. base,
    manifest = function() return U.httpGet(base .. "manifest.lua", 20, 131072) end,
    file = function(f)
      local d, w = U.httpGet(base .. f.src, 20)
      if d then d = d:gsub("\r\n", "\n") end
      return d, w
    end,
  }
end

function M.install(name, legacyPath, githubBase)
  if not name then
    out("usage: bifrost install <package> [old-file-path] [--github [url]]"); return false
  end
  local log = C.useFileLog()
  local key = U.loadKey()
  if not key then out("no signing key yet — run: bifrost key <hex>"); return false end
  local src
  if githubBase then
    src = githubSource(githubBase)
  else
    local T, h = M.findAsgard()
    if not T then out(h); return false end
    src = asgardSource(T, h)
  end
  out("source: " .. src.label)
  local text, why = src.manifest()
  if not text then out("manifest: " .. tostring(why)); return false end
  local state = C.loadState()
  local body, w2 = C.verifyManifest(text, key, state.release)
  if not body then out(w2); return false end
  out("signature OK (release " .. tostring(body.release) .. ")")
  local list, w3 = C.closure(body, name)
  if not list then out(w3); return false end

  local def = body.packages[name]
  -- Settings first: the old copy may sit exactly where the new one goes.
  if def.nodecfg then
    local okM, info, vals = C.migrateSettings(def, legacyPath and { legacyPath } or nil)
    if okM then
      out("settings carried over from " .. info .. ":")
      for k, v in pairs(vals) do out(("  %s = %s"):format(k, tostring(v))) end
    else
      out("settings: " .. tostring(info))
    end
  end

  for _, n in ipairs(list) do
    local p = body.packages[n]
    if C.installedVer(state, n) ~= p.ver then
      out(("downloading %s v%s (%d files)"):format(n, p.label or tostring(p.ver), #p.files))
      local okS, w4 = C.stage(n, p, src.file)
      if not okS then out(w4); return false end
      local okI, w5 = C.install(state, n, p)
      if not okI then out(w5); return false end
      out(("installed %s v%s"):format(n, p.label or tostring(p.ver)))
    else
      out(("%s v%s already installed"):format(n, p.label or tostring(p.ver)))
    end
  end
  state.release = math.max(state.release or 0, body.release or 0)
  C.saveState(state)

  if def.kind == "program" then
    for _, line in ipairs(C.fixAutostart(name, def)) do out("autostart: " .. line) end
    out("autostart: .shrc now runs 'bifrost run " .. name .. "'")
  elseif def.kind == "service" then
    local svc = def.service or name
    if def.cfgTemplate and not U.exists(def.cfgTemplate.file) then
      U.write(def.cfgTemplate.file, def.cfgTemplate.text)
      out("wrote " .. def.cfgTemplate.file)
    end
    pcall(function() require("shell").execute("rc " .. svc .. " enable") end)
    out("service enabled at boot; start it now with: rc " .. svc .. " start")
  end
  log("install " .. name .. " done")
  return true
end

function M.status()
  local state = C.loadState()
  out(("release %s   key %s"):format(tostring(state.release),
    U.loadKey() and "present" or "MISSING"))
  local names = {}
  for n in pairs(state.packages) do names[#names+1] = n end
  table.sort(names)
  for _, n in ipairs(names) do
    local r = state.packages[n]
    out(("  %-12s v%-6s %s%s"):format(n, r.label or tostring(r.ver), r.kind or "",
      state.bad[n] and ("  (v" .. state.bad[n] .. " was rolled back)") or ""))
  end
  local logText = U.read(C.LOG)
  if logText then
    out("-- last log lines --")
    local lines = {}
    for l in logText:gmatch("[^\n]+") do lines[#lines+1] = l end
    for i = math.max(1, #lines - 7), #lines do out(lines[i]) end
  end
  return true
end

function M.rollback(name)
  local state = C.loadState()
  if not name or not state.packages[name] then out("usage: bifrost rollback <installed package>"); return false end
  local okR, why = C.rollback(state, name, "rolled back by hand")
  out(okR and ("restored the previous " .. name) or tostring(why))
  return okR
end

function M.run(name)
  local hook = require("bifrost.hook")
  local okS, why = hook.supervise(name)
  if not okS then out(tostring(why)); return false end
  return true
end

function M.main(cmd, ...)
  local args = { ... }
  local a = args[1]
  if cmd == "key" then return M.key(a)
  elseif cmd == "install" then
    local legacy, gh
    for i = 2, #args do
      if args[i] == "--github" then
        gh = (args[i+1] and args[i+1]:match("^https?://")) and args[i+1] or M.GITHUB
      elseif not args[i]:match("^https?://") then legacy = args[i] end
    end
    return M.install(a, legacy, gh)
  elseif cmd == "run" then return M.run(a)
  elseif cmd == "status" then return M.status()
  elseif cmd == "rollback" then return M.rollback(a)
  end
  out("bifrost key|install|run|status|rollback — see /usr/lib/bifrost/cli.lua")
  return false
end

return M
