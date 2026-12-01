-- ============================================================
-- /usr/bin/bifrost.lua  —  BIFROST launcher stub
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Kept deliberately small. If an update ever leaves Bifrost's own library
-- broken, this stub puts the previous Bifrost back; and if even that
-- fails, `bifrost run <pkg>` still starts the program directly (without
-- updates), so a node always comes back up after a reboot.
-- ============================================================

local args = { ... }

local function loadCli()
  for _, m in ipairs({ "bifrost.cli", "bifrost.hook", "bifrost.core",
                       "bifrost.proto", "bifrost.util", "bifrost.sha256" }) do
    package.loaded[m] = nil
  end
  return pcall(require, "bifrost.cli")
end

-- Minimal copy of core.restore(): no dependencies beyond OpenOS.
local function restoreBifrost()
  local serial = require("serialization")
  local fs = require("filesystem")
  local dir = "/var/bifrost/backup/bifrost/"
  local f = io.open(dir .. "index.lua", "r")
  if not f then return false end
  local okI, index = pcall(serial.unserialize, f:read("*a")); f:close()
  if not okI or type(index) ~= "table" then return false end
  for i, e in ipairs(index.files or {}) do
    if e.existed then
      local src = io.open(dir .. tostring(i), "rb")
      if src then
        local data = src:read("*a"); src:close()
        local d = e.path:match("^(.*)/") or "/"
        if not fs.exists(d) then fs.makeDirectory(d) end
        local dst = io.open(e.path, "wb")
        if dst then dst:write(data); dst:close() end
      end
    elseif fs.exists(e.path) then
      fs.remove(e.path)
    end
  end
  -- Record the broken version as bad so it isn't installed again.
  local sf = io.open("/etc/bifrost/installed.lua", "r")
  if sf then
    local okS, st = pcall(serial.unserialize, sf:read("*a")); sf:close()
    if okS and type(st) == "table" and st.packages then
      st.bad = st.bad or {}
      if st.packages.bifrost then st.bad.bifrost = st.packages.bifrost.ver end
      st.packages.bifrost = index.prev or nil
      local wf = io.open("/etc/bifrost/installed.lua", "w")
      if wf then wf:write(serial.serialize(st)); wf:close() end
    end
  end
  return true
end

-- Last resort for `run`: start the program the way it was started before
-- Bifrost existed.
local function runBare(pkg)
  local serial = require("serialization")
  local f = io.open("/etc/bifrost/installed.lua", "r")
  local entry
  if f then
    local okS, st = pcall(serial.unserialize, f:read("*a")); f:close()
    entry = okS and type(st) == "table" and st.packages and st.packages[pkg]
            and st.packages[pkg].entry
  end
  if not entry then
    io.stderr:write("[BIFROST] can't find how to start " .. tostring(pkg) .. "\n")
    return
  end
  io.stderr:write("[BIFROST] running " .. pkg .. " WITHOUT auto-updates\n")
  dofile(entry)
end

local ok, cli = loadCli()
if not ok then
  io.stderr:write("[BIFROST] library failed to load: " .. tostring(cli) .. "\n")
  if restoreBifrost() then
    io.stderr:write("[BIFROST] previous Bifrost restored\n")
    ok, cli = loadCli()
  end
end
if ok then
  return cli.main(table.unpack(args))
elseif args[1] == "run" then
  runBare(args[2])
else
  io.stderr:write("[BIFROST] unusable: " .. tostring(cli) .. "\n")
end
