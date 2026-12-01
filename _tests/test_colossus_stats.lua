-- Colossus stats regression tests (2026-12). Written by Claude (Opus 5.5), directed by DestroOmega.
--   lua5.3 test_colossus_stats.lua ../Colossus stall|ok
-- Uses the real OpenOS lib/internet.lua (openos_internet.lua, copied from the
-- GTNH OpenComputers repo) so the old code fails the way it does in-game.
local DIR, mode = arg[1], arg[2]
local M = dofile("ocmock.lua")
M.install(DIR .. "/?.lua")
M.maxT = 400
package.loaded.buffer = {}
checkArg = function() end                      -- OpenOS global
-- On OC, os.sleep(0) still waits a tick; the mock's returns instantly,
-- which would spin the old code's loop at zero simulated time.
local mockSleep = os.sleep
os.sleep = function(s) mockSleep(math.max(s or 0, 0.05)) end
package.loaded.os.sleep = os.sleep
package.loaded.internet = dofile("openos_internet.lua")
local closed, sentBody = false, false
M.addDevice("inet", "internet", { request = function(url)
  return {
    read = function()
      if mode == "ok" and not sentBody then sentBody = true
        return '{"utc_time":"2026-12-01T14:23:45.123Z"}' end
      if mode == "ok" then return nil end      -- EOF
      return ""                                -- stall: connected, no data, forever
    end,
    close = function() closed = true end,
  } end })
local shared = require("shared")
shared.running = true
shared.stats = { raw={ t={}, net={}, inn={}, out={} }, maxRaw=900, summary={}, hourly={}, daily={},
  maxSumm=96, maxHourly=168, maxDaily=30 }
M.at(30, function() shared.running = false end)
local ok, err = pcall(dofile, DIR .. "/stats.lua")
print("exit:", ok, err, "t=", M.t)
local function check(n, c) print((c and "PASS " or "FAIL ") .. n) end
if mode == "stall" then
  check("stalled time server doesn't hang the stats thread", ok and M.t < 120)
  check("stalled connection is closed", closed)
else
  check("UTC parsed from a normal response", shared.utcRef and shared.utcRef.hms == "14:23:45")
end
