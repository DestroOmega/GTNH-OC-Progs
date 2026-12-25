-- test_splash.lua : Colossus boot splash.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_splash.lua ../Colossus
local DIR = arg and arg[1] or "../Colossus"
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local function scenario(w, h, depth, setup)
  for k in pairs(package.loaded) do
    if k == "component" or k == "computer" or k == "event" or k == "ui/splash" then package.loaded[k] = nil end
  end
  local M = dofile("ocmock.lua")
  M.install(DIR .. "/?.lua")
  M.maxT = 100
  local screen, calls, colorCalls, tooWide = {}, 0, 0, false
  M.addDevice("gpu", "gpu", {
    maxResolution = function() return w, h end, setResolution = function() return true end,
    getDepth = function() return depth end,
    setForeground = function() calls = calls + 1; colorCalls = colorCalls + 1 end,
    setBackground = function() calls = calls + 1; colorCalls = colorCalls + 1 end,
    fill = function() calls = calls + 1 end,
    set = function(x, y, s)
      calls = calls + 1
      if x + (utf8.len(s) or #s) - 1 > w or y > h or y < 1 then tooWide = true end
      screen[#screen + 1] = s
    end,
  })
  M.addDevice("screen", "screen", {})
  local shared = { nodes = {}, cap = { online = false }, ready = false }
  if setup then setup(M, shared) end
  local splash = require("ui/splash")
  local t0 = M.t
  local okR, skipped = pcall(splash.run, shared)
  local function has(t) for _, s in ipairs(screen) do if s:find(t, 1, true) then return true end end return false end
  return { ok = okR, err = skipped, skipped = okR and skipped, dur = M.t - t0, calls = calls,
           colorCalls = colorCalls, tooWide = tooWide, has = has }
end

-- Tier 3: everything comes up within 2 s except Asgard (never)
local r = scenario(160, 50, 8, function(M, shared)
  M.at(1.0, function() shared.ready = true end)
  M.at(1.5, function() shared.cap.online = true; shared.cap.pct = 0.642 end)
  M.at(2.0, function() shared.nodes.skala_1 = { lastSeen = 2 } end)
end)
check("tier 3: runs without error (" .. tostring(r.err) .. ")", r.ok)
check("tier 3: banner drawn in block letters", r.has("\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}"))
check("tier 3: live checks resolve", r.has("[ OK ]") and r.has("64.2%") and r.has("1 heard"))
check("tier 3: Asgard never answered is marked, not FAIL", r.has("[ -- ]"))
check(("tier 3: at least the minimum, gives up on Asgard soon after (%.1f s)"):format(r.dur), r.dur >= 3.5 and r.dur <= 7)
check("tier 3: nothing drawn off screen", not r.tooWide)
check(("tier 3: GPU calls stay modest (%d)"):format(r.calls), r.calls < 400)

-- Tier 2 (80x25): narrow banner, still fits
r = scenario(80, 25, 4, function(M, shared)
  M.at(0.5, function() shared.ready = true; shared.cap.online = true; shared.cap.pct = 0.5
    shared.nodes.a = { lastSeen = 1 }; shared.asgard = { release = 12 } end)
end)
check("tier 2: fits an 80x25 screen", r.ok and not r.tooWide)
check("tier 2: all checks OK, ends right after the minimum", r.has("rel 12") and r.dur >= 3.5 and r.dur <= 5)

-- Control thread never comes up: FAIL shown, capped at MAX_S
r = scenario(160, 50, 8, nil)
check(("control thread missing: [FAIL] and gives up at the cap (%.1f s)"):format(r.dur), r.has("[FAIL]") and r.dur >= 9.5 and r.dur <= 11)

-- A key skips it straight away
r = scenario(160, 50, 8, function(M, shared)
  M.at(0.4, function() table.insert(M.events, { "key_down", "kb", 32, 57 }) end)
end)
check(("any key skips (%.1f s)"):format(r.dur), r.ok and r.skipped and r.dur < 1)

-- Tier 1 (no colour): no colour calls at all
r = scenario(50, 16, 1, function(M, shared) M.at(0.2, function() shared.ready = true end) end)
check("tier 1: plain text, no colour calls", r.ok and r.colorCalls == 0 and not r.tooWide)

-- wanted(): --nosplash
package.loaded["ui/splash"] = nil
local M = dofile("ocmock.lua"); M.install(DIR .. "/?.lua")
M.addDevice("gpu", "gpu", {}); M.addDevice("screen", "screen", {})
local splash = require("ui/splash")
check("--nosplash turns it off", splash.wanted({ "--nosplash" }) == false)

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
