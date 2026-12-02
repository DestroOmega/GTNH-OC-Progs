-- A program that never reports in after an update gives the slot back (2026-12).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
local M = dofile("ocmock.lua")
M.install()
package.path = "../Bifrost/lib/?.lua;" .. package.path
local hook = require("bifrost.hook")
local results = {}
local function check(n, c) results[#results+1] = (c and "PASS " or "FAIL ") .. n end
local sent = {}
local P = require("bifrost.proto")
local lastRid
P.localTransport = function() return { addr = "local",
  send = function(p) sent[#sent+1] = p.op or p.t; lastRid = p.rid; return true end,
  recv = function() return { t = "slotrep", ok = true, rid = lastRid }, "local" end } end
local S = hook._S
S.server, S.lastWho = "local", 1e9
S.slot = { state = "granted", renewAt = 1e9 }
S.probation = { pkgs = { "skala" }, startedAt = 100 }
pcall(hook._agentTick, 150)
check("slot kept while inside the probation window", S.slot.state == "granted")
pcall(hook._agentTick, 100 + hook.K.PROBATION_MAX + 1)
check("slot handed back when the program never reported", S.slot.state == "none" or S.slot.state == "release")
check("release actually sent to Asgard", (function() for _, x in ipairs(sent) do if x == "release" then return true end end end)())
check("probation itself kept (a later stop still rolls back)", S.probation ~= nil)
-- A program that DID report in keeps the slot through probation.
S.slot = { state = "granted", renewAt = 1e9 }; S.probation = { pkgs = { "skala" }, startedAt = 100, healthySince = 120 }
pcall(hook._agentTick, 100 + hook.K.PROBATION_MAX + 1)
check("healthy program keeps the slot", S.slot.state == "granted")
for _, r in ipairs(results) do print(r) end
