-- ============================================================
-- bifrost/core.lua  —  BIFROST: verify, stage, install, roll back
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Files on every box:
--   /etc/bifrost/key            shared signing key (64 hex chars)
--   /etc/bifrost/installed.lua  what's installed: { packages={name={ver,files}},
--                                                   bad={name=ver}, release=n }
--   /var/bifrost/stage/<pkg>/   verified downloads waiting to be installed
--   /var/bifrost/backup/<pkg>/  the previous version, for rollback
--   /var/log/bifrost.log
-- ============================================================

local serial = require("serialization")
local U = require("bifrost.util")
local H = require("bifrost.sha256")
local P = require("bifrost.proto")

local C = {}
C.STATE  = "/etc/bifrost/installed.lua"
C.STAGE  = "/var/bifrost/stage/"
C.BACKUP = "/var/bifrost/backup/"
C.LOG    = "/var/log/bifrost.log"

local log = function(msg) end
function C.setLogger(fn) log = fn end
function C.useFileLog() log = U.logger(C.LOG); return log end

-- ------------------------------------------------------------
-- Installed-state record
-- ------------------------------------------------------------
function C.loadState()
  local t
  local s = U.read(C.STATE)
  if s then
    local ok, r = pcall(serial.unserialize, s)
    if ok and type(r) == "table" then t = r end
  end
  t = t or {}
  t.packages = t.packages or {}
  t.bad = t.bad or {}
  t.release = t.release or 0
  return t
end

function C.saveState(t) return U.write(C.STATE, serial.serialize(t)) end

function C.installedVer(state, name)
  local p = state.packages[name]
  return p and p.ver or nil
end

-- What people read, e.g. "6.1". Releases from before labels existed have
-- none, so fall back to the plain counter. (2026-12, Claude Opus 5.5)
function C.installedLabel(state, name)
  local p = state.packages[name]
  if not p then return nil end
  return p.label or (p.ver and tostring(p.ver)) or nil
end

-- ------------------------------------------------------------
-- Heimdall: check a manifest's signature, then (and only then) read it
-- ------------------------------------------------------------
function C.verifyManifest(text, key, minRelease)
  if not key then return nil, "no signing key in " .. U.KEY_FILE end
  local sig, body = P.splitManifest(text)
  if not sig then return nil, "not a signed manifest" end
  if not H.equal(H.hmacHex(key, body), sig:lower()) then
    return nil, "BAD SIGNATURE — release rejected"
  end
  local ok, t = pcall(serial.unserialize, body)
  if not ok or type(t) ~= "table" or type(t.packages) ~= "table" then
    return nil, "manifest unreadable"
  end
  -- An old (but genuinely signed) release replayed to us is still refused.
  if minRelease and (t.release or 0) < minRelease then
    return nil, ("release %s is older than installed release %s"):format(
      tostring(t.release), tostring(minRelease))
  end
  return t
end

-- A package plus everything it needs, dependencies first.
function C.closure(body, name, out, seen)
  out, seen = out or {}, seen or {}
  if seen[name] then return out end
  seen[name] = true
  local p = body.packages[name]
  if not p then return nil, "release has no package '" .. tostring(name) .. "'" end
  for _, dep in ipairs(p.needs or {}) do
    local _, why = C.closure(body, dep, out, seen)
    if why then return nil, why end
  end
  out[#out+1] = name
  return out
end

-- Which packages in `names` (and their deps) are newer in `body` than
-- what's installed, skipping versions already marked bad on this box.
function C.wanted(state, body, names)
  local want, seen = {}, {}
  for _, name in ipairs(names) do
    local list = C.closure(body, name) or {}
    for _, n in ipairs(list) do
      if not seen[n] then
        seen[n] = true
        local newV = body.packages[n].ver
        local curV = C.installedVer(state, n)
        if (curV == nil or newV > curV) and state.bad[n] ~= newV then
          want[#want+1] = n
        end
      end
    end
  end
  return want
end

-- ------------------------------------------------------------
-- Staging: download + hash-check into /var/bifrost/stage/
-- ------------------------------------------------------------
local function stageDir(name) return C.STAGE .. name .. "/" end

-- On the box that runs Asgard, its cache already holds every file, named by
-- its SHA-256 and checked on download. Using it directly instead of making
-- a second copy in the staging folder saves the whole package's size on
-- that disk. (Every file is still hash-checked again before it's installed.)
C.ASGARD_BLOBS = "/var/asgard/blobs/"
local function stagedPath(name, sha)
  local own = stageDir(name) .. sha
  if U.exists(own) then return own end
  local cached = C.ASGARD_BLOBS .. sha
  if U.exists(cached) then return cached end
  return nil
end
C.stagedPath = stagedPath

function C.isStaged(name, pkgDef)
  for _, f in ipairs(pkgDef.files or {}) do
    if not stagedPath(name, f.sha) then return false end
  end
  return true
end

-- fetch(fileDef) -> data. From Asgard by sha, or from GitHub by path.
function C.stage(name, pkgDef, fetch)
  U.mkdirs(stageDir(name))
  -- Clear anything staged for another version.
  local keepSha = {}
  for _, f in ipairs(pkgDef.files or {}) do keepSha[f.sha] = true end
  for _, old in ipairs(U.list(stageDir(name))) do
    if not keepSha[old] then U.remove(stageDir(name) .. old) end
  end
  for _, f in ipairs(pkgDef.files or {}) do
    local target = stageDir(name) .. f.sha
    local have = stagedPath(name, f.sha)
    if not have or H.hex(U.read(have) or "") ~= f.sha then
      local data, why = fetch(f)
      if not data then return nil, ("%s: %s"):format(f.dst, tostring(why)) end
      if H.hex(data) ~= f.sha then
        return nil, ("%s: hash mismatch — download rejected"):format(f.dst)
      end
      local ok, w = U.write(target, data)
      if not ok then return nil, ("%s: %s"):format(f.dst, tostring(w)) end
    end
  end
  return true
end

-- ------------------------------------------------------------
-- Install / rollback
-- ------------------------------------------------------------
-- Backup layout: /var/bifrost/backup/<pkg>/index.lua lists each path and
-- whether it existed; the old copies sit next to it as 1, 2, 3, ...
local function backupDir(name) return C.BACKUP .. name .. "/" end

local function makeBackup(name, paths, prevRecord)
  local dir = backupDir(name)
  for _, old in ipairs(U.list(dir)) do U.remove(dir .. old) end
  U.mkdirs(dir)
  local index = { files = {}, prev = prevRecord }
  for i, p in ipairs(paths) do
    local data = U.read(p)
    index.files[i] = { path = p, existed = data ~= nil }
    if data then
      local ok, why = U.write(dir .. tostring(i), data)
      if not ok then return nil, "backup failed: " .. tostring(why) end
    end
  end
  return U.write(dir .. "index.lua", serial.serialize(index))
end

function C.hasBackup(name) return U.exists(backupDir(name) .. "index.lua") end

-- Put the backed-up files back. Returns the previous installed record.
function C.restore(name)
  local dir = backupDir(name)
  local s = U.read(dir .. "index.lua")
  if not s then return nil, "no backup for " .. name end
  local ok, index = pcall(serial.unserialize, s)
  if not ok or type(index) ~= "table" then return nil, "backup index unreadable" end
  for i, f in ipairs(index.files) do
    if f.existed then
      local data = U.read(dir .. tostring(i))
      if data then U.write(f.path, data) end
    else
      U.remove(f.path)
    end
  end
  return index.prev or false
end

-- Install one staged package. Backs up every file it will touch (plus the
-- files of the old version it would orphan), then writes the new files.
-- Any failure part-way restores the backup before returning.
function C.install(state, name, pkgDef)
  if not C.isStaged(name, pkgDef) then return nil, name .. " is not fully staged" end
  local touch, seen = {}, {}
  for _, f in ipairs(pkgDef.files or {}) do
    if not seen[f.dst] then seen[f.dst] = true; touch[#touch+1] = f.dst end
  end
  local prev = state.packages[name]
  for _, dst in ipairs(prev and prev.files or {}) do
    if not seen[dst] then seen[dst] = true; touch[#touch+1] = dst end
  end
  local ok, why = makeBackup(name, touch, prev)
  if not ok then return nil, why end

  local newSet = {}
  for _, f in ipairs(pkgDef.files or {}) do
    local src = stagedPath(name, f.sha)
    local data = src and U.read(src)
    local okW, w = false, "staged file missing"
    if data and H.hex(data) == f.sha then okW, w = U.write(f.dst, data) end
    if not okW then
      C.restore(name)
      return nil, ("writing %s failed (%s) — previous version restored"):format(f.dst, tostring(w))
    end
    newSet[f.dst] = true
  end
  -- Files the old version had but the new one doesn't: remove them.
  for _, dst in ipairs(prev and prev.files or {}) do
    if not newSet[dst] then U.remove(dst) end
  end
  local files = {}
  for _, f in ipairs(pkgDef.files or {}) do files[#files+1] = f.dst end
  state.packages[name] = { ver = pkgDef.ver, label = pkgDef.label, files = files,
                           entry = pkgDef.entry, kind = pkgDef.kind,
                           needs = pkgDef.needs, service = pkgDef.service,
                           prevVer = prev and prev.ver or nil }
  C.saveState(state)
  for _, old in ipairs(U.list(stageDir(name))) do U.remove(stageDir(name) .. old) end
  log(("installed %s v%s (was %s)"):format(name, tostring(pkgDef.ver),
    prev and ("v" .. tostring(prev.ver)) or "not installed"))
  return true
end

-- Undo the last install of `name` and remember that version as bad.
function C.rollback(state, name, why)
  local badVer = C.installedVer(state, name)
  local prev, err = C.restore(name)
  if prev == nil then return nil, err end
  state.packages[name] = prev or nil
  if badVer then state.bad[name] = badVer end
  C.saveState(state)
  log(("ROLLED BACK %s v%s: %s"):format(name, tostring(badVer), tostring(why)))
  return true
end

-- ------------------------------------------------------------
-- Adoption: carry a box's existing settings into node.cfg
-- ------------------------------------------------------------
-- Pull `KEY = value` out of an old program's source (its CFG table or its
-- top-of-file locals). Strings, numbers and booleans only; anything that
-- isn't a plain literal is left for the new version's default.
function C.extractSettings(source, keys)
  local out = {}
  for _, k in ipairs(keys) do
    -- first assignment of this key: "  KEY = value," or "local KEY = value"
    local line = source:match("\n[ \t]*" .. k .. "%s*=%s*([^\n]+)")
              or source:match("\nlocal%s+" .. k .. "%s*=%s*([^\n]+)")
    if line then
      line = line:gsub("%-%-.*$", "")           -- strip comment
      line = line:gsub("[,%s]+$", "")            -- trailing comma/space
      local str = line:match('^"(.-)"$') or line:match("^'(.-)'$")
      if str then out[k] = str
      elseif line == "true" then out[k] = true
      elseif line == "false" then out[k] = false
      elseif tonumber(line) then out[k] = tonumber(line) end
    end
  end
  return out
end

-- Write node.cfg from the first legacy file that has the settings, unless
-- node.cfg already exists (never overwrite what's there).
function C.migrateSettings(pkgDef, extraPaths)
  local nc = pkgDef.nodecfg
  if not nc or not nc.file or not nc.keys then return false, "no settings to carry" end
  if U.exists(nc.file) then return false, nc.file .. " already exists — kept as is" end
  local paths = {}
  for _, p in ipairs(extraPaths or {}) do paths[#paths+1] = p end
  for _, p in ipairs(pkgDef.legacy or {}) do paths[#paths+1] = p end
  for _, p in ipairs(paths) do
    local src = U.read(p)
    if src then
      local vals = C.extractSettings("\n" .. src, nc.keys)
      if next(vals) then
        U.saveKV(nc.file, vals, "carried over by bifrost from " .. p)
        log("settings carried from " .. p .. " into " .. nc.file)
        return true, p, vals
      end
    end
  end
  return false, "no old copy found to carry settings from"
end

-- Point autostart at `bifrost run <pkg>`: lines that just launch the old
-- program (e.g. "skala" or "lce") in /home/.shrc are replaced, matching
-- lines in /home/autorun.lua are commented out. Old files are kept as .bak.
function C.fixAutostart(name, pkgDef)
  local words = {}
  for _, w in ipairs(pkgDef.launch or {}) do words[w] = true end
  local runLine = "bifrost run " .. name
  local changed = {}

  local shrc = U.read("/home/.shrc") or ""
  local out, hasRun = {}, false
  for line in (shrc .. "\n"):gmatch("([^\n]*)\n") do
    local bare = line:match("^%s*(.-)%s*$")
    local first = bare:match("^(%S+)") or ""
    first = first:gsub("%.lua$", ""):gsub("^.*/", "")
    if bare == runLine then hasRun = true; out[#out+1] = line
    elseif words[first] and not bare:find("bifrost", 1, true) then
      changed[#changed+1] = ".shrc: '" .. bare .. "' replaced"
    else
      out[#out+1] = line
    end
  end
  while #out > 0 and out[#out] == "" do out[#out] = nil end
  if not hasRun then out[#out+1] = runLine end
  local newShrc = table.concat(out, "\n") .. "\n"
  if newShrc ~= shrc then
    if shrc ~= "" then U.write("/home/.shrc.bak", shrc) end
    U.write("/home/.shrc", newShrc)
  end

  local auto = U.read("/home/autorun.lua")
  if auto then
    local o2, touched = {}, false
    for line in (auto .. "\n"):gmatch("([^\n]*)\n") do
      local hit = false
      for w in pairs(words) do
        if line:find("%f[%w]" .. w .. "%f[^%w]") and not line:match("^%s*%-%-") then hit = true end
      end
      if hit then
        o2[#o2+1] = "-- disabled by bifrost (now started from .shrc): " .. line
        touched = true
        changed[#changed+1] = "autorun.lua: '" .. line .. "' disabled"
      else
        o2[#o2+1] = line
      end
    end
    if touched then
      U.write("/home/autorun.lua.bak", auto)
      U.write("/home/autorun.lua", table.concat(o2, "\n"))
    end
  end
  return changed
end

-- Lua modules under the given files, so a restart loads the new code
-- instead of the copy still cached in package.loaded.
function C.forgetModules(files)
  local set = {}
  for _, f in ipairs(files) do set[U.path(f)] = true end
  local drop = {}
  for name in pairs(package.loaded) do
    -- Never Bifrost's own modules: the supervisor running right now IS that
    -- code, and its hook carries the program's saved state across the
    -- restart. Dropping it made a program updated together with Bifrost
    -- come back disconnected (BOOT SCRAM, no further updates). A new Bifrost
    -- takes effect the next time the box boots. (2026-12 fix)
    if type(name) == "string" and not name:match("^bifrost%.") and package.searchpath then
      local p = package.searchpath(name, package.path)
      if p and set[p] then drop[#drop+1] = name end
    end
  end
  -- Programs that share state through bare module names ("shared",
  -- "controller_cfg") are covered by their package listing those modules.
  for _, n in ipairs(drop) do package.loaded[n] = nil end
  return drop
end

return C
