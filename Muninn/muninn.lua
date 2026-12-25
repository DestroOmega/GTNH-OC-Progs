-- muninn : send items from ME storage to machines, and back.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Muninn is Odin's raven of memory.
--
--   muninn spots                         list delivery spots and check them
--   muninn probe                         what every transposer can see (setup help)
--   muninn add <name> <transposer> <machine side> [slot]
--                                        make a spot: finds the interface itself
--   muninn find <item>                   how much of something ME has
--   muninn send <count> <item> <spot> [--craft]
--                                        e.g. muninn send 64 Steel Ingot ebf1
--                                        --craft: have AE2 make what ME is short of
--   muninn back <spot>                   return what's in a spot to ME
--   muninn keep                          list keep-stocked rules
--   muninn keep <spot> <count> <item> [+craft]
--                                        keep that many at a spot (topped up by serve)
--   muninn unkeep <spot> <item>          drop a rule
--   muninn keep check                    top every rule up once, now
--   muninn serve                         answer requests from other boxes (port 1339)
--                                        and top up keep rules every 30 s
--
-- On a box with no ME interface of its own, find/send/back/spots are passed
-- to a Muninn server on the network instead (see muninn/client.lua).
--
-- Hardware per spot: a transposer touching the machine's input and an ME
-- interface; an adapter with a Database Upgrade touching that interface.
-- Keep the interface's config slot 9 empty: Muninn uses it.

local component = require("component")
local computer  = require("computer")
local core      = require("muninn.core")
local client    = require("muninn.client")
local VERSION   = "2"

local args = { ... }
local cmd = args[1]

local function out(...) print(...) end
local function fmt(n)
  n = tonumber(n) or 0
  if n >= 1e9 then return ("%.2fG"):format(n / 1e9) end
  if n >= 1e6 then return ("%.2fM"):format(n / 1e6) end
  if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
  return tostring(math.floor(n))
end
local local_me = component.isAvailable("me_interface")
local function anyME()
  for a in component.list("me_interface") do return component.proxy(a) end
end

---------------------------------------------------------------- the work (local)
-- Shared by the command line and the server. -> table reply
local OPS = {}
function OPS.spots()
  local spots, order, problems = core.loadSpots()
  local list = {}
  for _, n in ipairs(order) do
    local s = spots[n]
    local me, tp = core.open(s)
    list[#list + 1] = { name = n, ok = me ~= nil, why = (not me) and tp or nil,
                        line = core.spotLine(s) }
  end
  return { ok = true, spots = list, problems = problems }
end
function OPS.stock(req)
  local me = anyME()
  if not me then return { ok = false, why = "no ME interface on this box" } end
  local st, why = core.findItem(me, req.item)
  if not st then return { ok = false, why = why } end
  return { ok = true, label = st.label, id = core.idOf(st), count = core.countInME(me, st),
           craftable = st.isCraftable }
end
function OPS.send(req, progress)
  local spots = core.loadSpots()
  local spot = spots[req.spot or ""]
  if not spot then return { ok = false, why = "no spot called '" .. tostring(req.spot) .. "' (muninn spots)" } end
  local me, tp = core.open(spot)
  if not me then return { ok = false, why = tp } end
  local st, why = core.findItem(me, req.item)
  if not st then return { ok = false, why = why } end
  local count = math.floor(tonumber(req.count) or 0)
  local crafted
  if req.craft then
    local short = count - core.countInME(me, st)
    if short > 0 then
      if progress then progress(0, count, ("crafting %d %s ..."):format(short, tostring(st.label))) end
      local okC, whyC = core.craft(me, st, short, tonumber(req.craftWait) or 300)
      if not okC then
        -- still send what's there; say why the rest is missing
        local moved = core.countInME(me, st) > 0 and core.send(spot, st, count, progress) or 0
        return { ok = moved > 0, moved = moved, asked = count, label = st.label, why = whyC }
      end
      crafted = short
    end
  end
  local moved, why2 = core.send(spot, st, count, progress)
  return { ok = moved > 0 or not why2, moved = moved, asked = count, crafted = crafted,
           label = st.label, why = why2 }
end
function OPS.back(req)
  local spots = core.loadSpots()
  local spot = spots[req.spot or ""]
  if not spot then return { ok = false, why = "no spot called '" .. tostring(req.spot) .. "'" } end
  local moved, why = core.back(spot)
  return { ok = not why or moved > 0, moved = moved, why = why }
end

-- Run an op here if this box has ME, else ask a server. -> reply table
local function run(op, req, progress)
  if local_me then
    local ok, rep = pcall(OPS[op], req, progress)
    if not ok then return { ok = false, why = "error: " .. tostring(rep) } end
    return rep
  end
  local ok, rep, raw = client.request(op, req,
    op == "send" and math.min(600, 30 + 12 * math.ceil((tonumber(req.count) or 0) / 64)) or 30)
  if ok then return rep end
  return raw or { ok = false, why = rep }
end

---------------------------------------------------------------- commands
local function cmdSpots()
  local rep = run("spots", {})
  if not rep.ok then out("muninn: " .. tostring(rep.why)); return end
  if #rep.spots == 0 then out("No spots yet. Make one with: muninn add <name> <transposer> <machine side>") end
  for _, s in ipairs(rep.spots) do
    out(("%-12s %s%s"):format(s.name, s.ok and "ok   " or "BROKEN  ", s.ok and s.line or tostring(s.why)))
  end
  for _, p in ipairs(rep.problems or {}) do out("config problem: " .. p) end
end

local function cmdProbe()
  local tps, ifaces = core.probe()
  out(("%d transposer(s), %d ME interface component(s):"):format(#tps, #ifaces))
  for _, a in ipairs(ifaces) do out("  me_interface " .. a:sub(1, 8)) end
  for _, t in ipairs(tps) do
    out("transposer " .. t.addr:sub(1, 8))
    for _, s in ipairs(t.sides) do
      out(("  %-6s %-40s %3d slots%s"):format(core.SIDE_NAME[s.side], tostring(s.name):sub(1, 40), s.size,
        s.iface and "   <- ME interface" or ""))
    end
    if #t.sides == 0 then out("  (nothing with an inventory next to it)") end
  end
  out(component.isAvailable("database") and "database upgrade: found" or "database upgrade: MISSING (needed to pull items out of ME)")
end

local function cmdAdd(name, tpPrefix, sideArg, slot)
  if not (name and tpPrefix and sideArg) then
    out("usage: muninn add <name> <transposer> <machine side> [slot]"); return
  end
  if not name:match("^[%w_%-%.]+$") then out("muninn: spot names are letters, digits, - _ ."); return end
  local spots = core.loadSpots()
  if spots[name] then out("muninn: there's already a spot called " .. name); return end
  local tpAddr, why = core.resolve(tpPrefix, "transposer")
  if not tpAddr then out("muninn: " .. why); return end
  local side = core.side(sideArg)
  if not side then out("muninn: side must be down/up/north/south/west/east or 0-5"); return end
  local taken = {}
  for _, s in pairs(spots) do
    local a = core.resolve(s.iface, "me_interface"); if a then taken[a] = true end
  end
  -- An interface may serve several machines through several transposers,
  -- so 'taken' only narrows the search when it has to test.
  out("Finding which ME interface this transposer touches...")
  local ia, ifSide = core.pair(tpAddr, nil)
  if not ia then out("muninn: " .. tostring(ifSide)); return end
  if side == ifSide then out("muninn: the interface is on that side; give the machine's side"); return end
  local spot = { name = name, iface = ia:sub(1, 8), tp = tpAddr:sub(1, 8), ifaceSide = ifSide,
                 side = side, slot = tonumber(slot) }
  local ok, w = core.addSpotLine(spot)
  if not ok then out("muninn: couldn't write " .. core.CFG_PATH .. ": " .. tostring(w)); return end
  out("Added: " .. core.spotLine(spot))
end

local function cmdFind(text)
  local rep = run("stock", { item = text })
  if not rep.ok then out("muninn: " .. tostring(rep.why)); return end
  out(("%s  (%s)  x%s%s"):format(tostring(rep.label), tostring(rep.id), fmt(rep.count),
    rep.craftable and "  craftable" or ""))
end

local function cmdSend(rest)
  local craft = false
  for i = #rest, 1, -1 do
    if rest[i] == "--craft" or rest[i] == "-c" then craft = true; table.remove(rest, i) end
  end
  local count = tonumber(rest[1])
  local spot = rest[#rest]
  local item = table.concat(rest, " ", 2, #rest - 1)
  if not count or #rest < 3 or item == "" then
    out("usage: muninn send <count> <item> <spot>   e.g. muninn send 64 Steel Ingot ebf1"); return
  end
  local rep = run("send", { item = item, count = count, spot = spot, craft = craft or nil }, function(m, n, note)
    if note then print(note) else io.write(("\r  %d / %d"):format(m, n)) end
  end)
  if local_me then io.write("\n") end
  if rep.crafted then out(("AE2 crafted %d first"):format(rep.crafted)) end
  if rep.moved and rep.moved > 0 then
    out(("Sent %d of %d %s to %s%s"):format(rep.moved, count, tostring(rep.label or item), spot,
      rep.why and (" (stopped: " .. rep.why .. ")") or ""))
  else
    out("muninn: nothing sent: " .. tostring(rep.why))
  end
end

local function cmdBack(spot)
  if not spot then out("usage: muninn back <spot>"); return end
  local rep = run("back", { spot = spot })
  if rep.ok == false and not rep.moved then out("muninn: " .. tostring(rep.why)); return end
  out(("Returned %d item(s) from %s to ME%s"):format(rep.moved or 0, spot, rep.why and (" (" .. rep.why .. ")") or ""))
end

---------------------------------------------------------------- keep
local function printKeepReport(report)
  for _, l in ipairs(report) do
    local r = l.rule
    local parts = { ("%-10s %s: have %s/%d"):format(r.spot, r.item, tostring(l.have or "?"), r.count) }
    if l.sent and l.sent > 0 then parts[#parts + 1] = "sent " .. l.sent end
    if l.crafting then parts[#parts + 1] = l.crafting == true and "crafting..." or ("crafting " .. l.crafting) end
    if l.why then parts[#parts + 1] = "(" .. l.why .. ")" end
    out(table.concat(parts, ", "))
  end
end

local function cmdKeep(rest)
  local rules, problems = core.loadKeeps()
  if #rest == 0 then
    if #rules == 0 then out("No keep rules. Add one: muninn keep <spot> <count> <item> [+craft]") end
    for _, r in ipairs(rules) do out("  " .. core.keepLine(r)) end
    for _, p in ipairs(problems) do out("config problem: " .. p) end
    return
  end
  if rest[1] == "check" then
    if not local_me then out("muninn: keep check runs on the box with the ME interface"); return end
    local spots = core.loadSpots()
    local report = core.checkKeeps(spots, rules, {})
    if #report == 0 then out("No keep rules.") end
    printKeepReport(report)
    return
  end
  local r, why = core.parseKeep(table.concat(rest, " "))
  if not r then out("muninn: " .. tostring(why or "usage: muninn keep <spot> <count> <item> [+craft]")); return end
  local spots = core.loadSpots()
  if not spots[r.spot] then out("muninn: no spot called " .. r.spot .. " (muninn spots)"); return end
  for i = #rules, 1, -1 do                       -- replace a rule for the same spot + item
    if rules[i].spot == r.spot and rules[i].item:lower() == r.item:lower() then table.remove(rules, i) end
  end
  rules[#rules + 1] = r
  local ok, w = core.saveKeeps(rules)
  if not ok then out("muninn: couldn't write " .. core.KEEP_PATH .. ": " .. tostring(w)); return end
  out("Keeping: " .. core.keepLine(r) .. "   (muninn serve tops it up every 30 s)")
end

local function cmdUnkeep(rest)
  local spot, item = rest[1], table.concat(rest, " ", 2)
  if not spot or item == "" then out("usage: muninn unkeep <spot> <item>"); return end
  local rules = core.loadKeeps()
  local n = #rules
  for i = #rules, 1, -1 do
    if rules[i].spot == spot and rules[i].item:lower() == item:lower() then table.remove(rules, i) end
  end
  if #rules == n then out("muninn: no rule for " .. item .. " at " .. spot); return end
  core.saveKeeps(rules)
  out("Stopped keeping " .. item .. " at " .. spot)
end

---------------------------------------------------------------- serve
local function cmdServe()
  if not local_me then out("muninn: serve needs an ME interface on this box"); return end
  if not component.isAvailable("modem") then out("muninn: serve needs a network card"); return end
  local event, serial = require("event"), require("serialization")
  local modem = component.modem
  modem.open(client.PORT)
  out(("Muninn v%s serving on port %d. Ctrl+C to stop."):format(VERSION, client.PORT))
  local served = 0
  local KEEP_S = 30
  local jobs, nextKeep = {}, computer.uptime() + 2
  while true do
    -- keep rules: top up every KEEP_S seconds; only report what changed
    if computer.uptime() >= nextKeep then
      nextKeep = computer.uptime() + KEEP_S
      local rules = core.loadKeeps()
      if #rules > 0 then
        local okK, report = pcall(core.checkKeeps, core.loadSpots(), rules, jobs)
        if not okK then out("keep: error: " .. tostring(report))
        else
          local busy = {}
          for _, l in ipairs(report) do
            if (l.sent and l.sent > 0) or (l.crafting and l.crafting ~= true) or l.why then busy[#busy + 1] = l end
          end
          if #busy > 0 then printKeepReport(busy) end
        end
      end
    end
    local ev, _, from, port, _, msg = event.pull(math.max(0.5, nextKeep - computer.uptime()), "modem_message")
    if ev == nil then goto nextLoop end
    if port == client.PORT and type(msg) == "string" then
      local ok, req = pcall(serial.unserialize, msg)
      if ok and type(req) == "table" and req.type == "muninn" and OPS[req.op] then
        local okR, rep = pcall(OPS[req.op], req)
        if not okR then rep = { ok = false, why = "error: " .. tostring(rep) } end
        rep.type, rep.rid = "muninn_rep", req.rid
        pcall(modem.send, from, client.PORT, serial.serialize(rep))
        served = served + 1
        out(("[%d] %s %s %s -> %s"):format(served, req.op, tostring(req.count or ""), tostring(req.item or req.spot or ""),
          rep.ok and ("ok" .. (rep.moved and (" " .. rep.moved) or "")) or ("refused: " .. tostring(rep.why))))
      end
    end
    ::nextLoop::
  end
end

---------------------------------------------------------------- dispatch
if cmd == "spots" then cmdSpots()
elseif cmd == "probe" then cmdProbe()
elseif cmd == "add" then cmdAdd(args[2], args[3], args[4], args[5])
elseif cmd == "find" then cmdFind(table.concat(args, " ", 2))
elseif cmd == "send" then cmdSend({ table.unpack(args, 2) })
elseif cmd == "back" then cmdBack(args[2])
elseif cmd == "keep" then cmdKeep({ table.unpack(args, 2) })
elseif cmd == "unkeep" then cmdUnkeep({ table.unpack(args, 2) })
elseif cmd == "serve" then cmdServe()
else
  out("Muninn v" .. VERSION .. " - ME deliveries")
  out("  muninn spots | probe | add <name> <transposer> <machine side> [slot]")
  out("  muninn find <item> | send <count> <item> <spot> [--craft] | back <spot>")
  out("  muninn keep [<spot> <count> <item> [+craft] | check] | unkeep <spot> <item> | serve")
end
