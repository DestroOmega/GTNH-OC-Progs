-- test_netout.lua : nodes send logs/hellos straight to Colossus once it has
-- tagged a packet from="colossus", and fall back to broadcast after 45 s.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_netout.lua
-- Lifts the same helper block out of all four node programs.
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local function lift(path)
  local f = assert(io.open(path)); local src = f:read("a"); f:close()
  local a = src:find("local COLOSSUS = {", 1, true)
  local b = src:find("local function noteColossus", a, true)
  local e = select(2, src:find("\nend\n", b, true))
  local clock = { t = 0 }
  local env = setmetatable({ computer = { uptime = function() return clock.t end } }, { __index = _G })
  local chunk = src:sub(a, e) .. "\nreturn netOut, noteColossus"
  local netOut, note = assert(load(chunk, "=" .. path, "t", env))()
  return netOut, note, clock
end

for _, path in ipairs({ "../Skala/controller.lua", "../Vulcan/vulcan.lua",
                        "../Icarus/lce.lua", "../Prometheus/reactor.lua" }) do
  local name = path:match("%.%./(%w+)/")
  local netOut, note, clock = lift(path)
  local last
  local modem = { broadcast = function(port, d) last = { "b" } end,
                  send = function(addr, port, d) last = { "u", addr } end }
  netOut(modem, 1337, "x")
  check(name .. ": broadcasts before Colossus is known", last[1] == "b")
  note("huginn", { type = "query" })                       -- untagged (old Colossus / dev tool)
  netOut(modem, 1337, "x")
  check(name .. ": untagged query doesn't switch it", last[1] == "b")
  note("col-a", { type = "log", from = "colossus" })       -- wrong packet type
  netOut(modem, 1337, "x")
  check(name .. ": only query/cmd count", last[1] == "b")
  clock.t = 10; note("col-a", { type = "query", from = "colossus" })
  netOut(modem, 1337, "x")
  check(name .. ": tagged query -> sends straight to it", last[1] == "u" and last[2] == "col-a")
  clock.t = 54; netOut(modem, 1337, "x")
  check(name .. ": still direct at 44 s of silence", last[1] == "u")
  clock.t = 56; netOut(modem, 1337, "x")
  check(name .. ": back to broadcast after 45 s of silence", last[1] == "b")
  note("col-b", { type = "cmd", from = "colossus" })       -- Colossus on a new card
  netOut(modem, 1337, "x")
  check(name .. ": follows Colossus to a new address", last[1] == "u" and last[2] == "col-b")
end

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
