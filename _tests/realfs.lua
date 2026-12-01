-- OpenOS-style `filesystem` backed by the real disk, for Bifrost/Asgard tests.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
-- Uses PYFS, provided by the test runner (desktop Lua has no directory API).
local fs = {}
function fs.exists(p) return PYFS.exists(p) end
function fs.isDirectory(p) return PYFS.isdir(p) end
function fs.makeDirectory(p) return PYFS.mkdir(p) end
function fs.remove(p) return PYFS.remove(p) end
function fs.rename(a, b) local ok = os.rename(a, b); return ok and true or false end
function fs.list(p)
  local t, i = PYFS.list(p), 0
  return function() i = i + 1; return t[i] end
end
return fs
