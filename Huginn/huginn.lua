-- huginn.lua : component scout for the GTNH OC suite
-- Written by Claude (Opus 5.5), directed by DestroOmega.
--
-- Huginn is Odin's raven of thought: he flies out, looks at everything,
-- and comes back to report. This one walks every component the computer
-- can see (adapters next to ME blocks, EnderIO blocks, transposers next
-- to chests...) and writes down what each one is and what it can do,
-- so the storage library can be written against the real modpack.
--
-- It is READ-ONLY. It only calls methods named get*/is*/has* with no
-- arguments, plus a few known-safe transposer reads. It never crafts,
-- moves items, or changes settings.
--
-- Usage:
--   huginn                 scan everything, report to /home/huginn.txt
--   huginn me              only components whose type contains "me"
--   huginn --deep          also run the heavy network-wide listings
--                          (getItemsInNetwork etc.) on ME blocks; can use a
--                          lot of memory on a big network, so try it last
--   huginn --out <path>    write the report somewhere else (e.g. a floppy)
--   huginn --paste         also upload the report (paste.rs, then dpaste.com
--                          as a fallback; needs an internet card) and print
--                          the link. Anyone with
--                          the link can read it; reports only hold component
--                          addresses, method lists and sample item stacks.
--
-- Read the report with:  less /home/huginn.txt   (q to quit)

local component = require("component")
local computer  = require("computer")

local VERSION = "4"

---------------------------------------------------------------- arguments
local args, deep, outPath, filter, paste = { ... }, false, "/home/huginn.txt", nil, false
local i = 1
while i <= #args do
  local a = args[i]
  if a == "--deep" then deep = true
  elseif a == "--out" then i = i + 1; outPath = args[i]
  elseif a == "--paste" then paste = true
  elseif a == "-h" or a == "--help" then
    print("huginn [--deep] [--paste] [--out <path>] [type-filter]"); return
  else filter = a end
  i = i + 1
end

---------------------------------------------------------------- output
local out, err = io.open(outPath, "w")
if not out then io.stderr:write("huginn: can't write " .. tostring(outPath) .. ": " .. tostring(err) .. "\n"); return end
local function w(s) out:write(s, "\n") end

local function yield() os.sleep(0) end   -- keeps OC's "too long without yielding" away

---------------------------------------------------------------- helpers
-- Plain hardware/OS parts: listed, never poked.
local SYSTEM = {
  computer = true, gpu = true, screen = true, keyboard = true, filesystem = true,
  eeprom = true, internet = true, modem = true, tunnel = true, data = true,
  disk_drive = true, redstone = false,  -- redstone is listed with methods (handy later)
}

-- Network-wide listings that can be huge. Only run with --deep.
local HEAVY = {
  getItemsInNetwork = true, getFluidsInNetwork = true, getEssentiaInNetwork = true,
  getCraftables = true, allItems = true, getItems = true,
}

local function isGetter(name)
  return name:match("^get%u") or name:match("^is%u") or name:match("^has%u")
end

local function short(s, n)
  s = tostring(s):gsub("[\r\n]+", " ")
  n = n or 70
  if #s > n then s = s:sub(1, n - 3) .. "..." end
  return s
end

-- Compact one-line summary of any value (depth-limited).
local function summarize(v, depth)
  depth = depth or 0
  local t = type(v)
  if t == "string" then return string.format("%q", short(v, 60)) end
  if t ~= "table" then return tostring(v) end
  if depth >= 2 then return "{...}" end
  local n = 0
  for _ in pairs(v) do n = n + 1 end
  if n == 0 then return "{}" end
  local parts, shown = {}, 0
  if #v > 0 then
    for k = 1, math.min(#v, 3) do parts[#parts + 1] = summarize(v[k], depth + 1) end
    shown = math.min(#v, 3)
    local s = "[" .. #v .. " entries] " .. table.concat(parts, ", ")
    if #v > shown then s = s .. ", ..." end
    return s
  end
  -- Identity fields first so a stack/item always shows what it IS,
  -- then everything else alphabetically.
  local FIRST = { label = 1, name = 2, size = 3, damage = 4, amount = 5 }
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  table.sort(keys, function(a, b)
    local fa, fb = FIRST[a] or 99, FIRST[b] or 99
    if fa ~= fb then return fa < fb end
    return a < b
  end)
  for k = 1, math.min(#keys, 6) do
    local key = keys[k]
    local val = v[key]; if val == nil then val = v[tonumber(key)] end
    parts[#parts + 1] = key .. "=" .. summarize(val, depth + 1)
  end
  local s = "{" .. table.concat(parts, ", ")
  if #keys > 6 then s = s .. ", +" .. (#keys - 6) .. " more" end
  return s .. "}"
end

local function call(proxy, name, ...)
  local res = table.pack(pcall(proxy[name], ...))
  if not res[1] then return false, short(res[2], 80) end
  if res.n <= 1 then return true, "(nothing)" end
  local parts = {}
  for k = 2, res.n do parts[#parts + 1] = summarize(res[k]) end
  return true, table.concat(parts, " | ")
end

local SIDES = { [0] = "down", "up", "north", "south", "west", "east" }

---------------------------------------------------------------- special cases
local function scanTransposer(proxy)
  w("  -- sides --")
  for side = 0, 5 do
    local okN, name = pcall(proxy.getInventoryName, side)
    local okS, size = pcall(proxy.getInventorySize, side)
    local okT, tanks = pcall(proxy.getTankCount, side)
    local bits = {}
    if okN and name then bits[#bits + 1] = "inv=" .. tostring(name) end
    if okS and size then bits[#bits + 1] = "slots=" .. tostring(size) end
    if okT and tanks and tanks > 0 then bits[#bits + 1] = "tanks=" .. tostring(tanks) end
    w(string.format("  %-5s %s", SIDES[side], #bits > 0 and table.concat(bits, " ") or "(nothing)"))
    -- sample the first few non-empty slots so we see the stack format
    if okS and type(size) == "number" and size > 0 and proxy.getStackInSlot then
      local found = 0
      for slot = 1, math.min(size, 27) do
        local ok, st = pcall(proxy.getStackInSlot, side, slot)
        if ok and type(st) == "table" then
          w(string.format("        slot %d: %s", slot, summarize(st)))
          found = found + 1
          if found >= 3 then break end
        end
      end
    end
    if okT and type(tanks) == "number" and tanks > 0 and proxy.getFluidInTank then
      local ok, fl = pcall(proxy.getFluidInTank, side)
      if ok then w("        fluids: " .. summarize(fl)) end
    end
  end
end

---------------------------------------------------------------- scan
local found = {}          -- type -> count
local entries = {}
for addr, ctype in component.list() do
  if not filter or ctype:find(filter, 1, true) then
    entries[#entries + 1] = { addr = addr, type = ctype }
  end
end
table.sort(entries, function(a, b)
  if a.type ~= b.type then return a.type < b.type end
  return a.addr < b.addr
end)

w("HUGINN v" .. VERSION .. " report")
w("computer " .. computer.address() .. "  uptime " .. math.floor(computer.uptime()) .. "s")
w(string.format("memory free %d / %d   deep=%s   filter=%s",
  computer.freeMemory(), computer.totalMemory(), tostring(deep), tostring(filter)))
w(string.rep("=", 60))

print(string.format("Huginn: %d components to look at...", #entries))

for _, e in ipairs(entries) do
  found[e.type] = (found[e.type] or 0) + 1
  w("")
  w("[" .. e.type .. "]  " .. e.addr)
  if SYSTEM[e.type] then
    w("  (system part, not probed)")
  else
    local proxy = component.proxy(e.addr)
    local methods = {}
    local ok, m = pcall(component.methods, e.addr)
    if ok and m then for name in pairs(m) do methods[#methods + 1] = name end end
    table.sort(methods)
    w("  " .. #methods .. " methods")
    local nCalled = 0
    for _, name in ipairs(methods) do
      local okD, doc = pcall(component.doc, e.addr, name)
      local sig = (okD and doc) and short(doc, 110) or ""
      w("  - " .. name .. (sig ~= "" and ("  :: " .. sig) or ""))
      if isGetter(name) and (deep or not HEAVY[name]) then
        local before = computer.freeMemory()
        local okC, res = call(proxy, name)
        if okC then
          w("      = " .. res)
          if HEAVY[name] then
            w(string.format("      (memory used by this call: ~%d bytes)", before - computer.freeMemory()))
          end
        else
          w("      ! " .. res)   -- usually "needs arguments"; the signature above says which
        end
        nCalled = nCalled + 1
      elseif HEAVY[name] then
        w("      (skipped: network-wide listing, run with --deep)")
      end
    end
    if e.type == "transposer" then scanTransposer(proxy) end
    print(string.format("  %-28s %3d methods, %d read", short(e.type, 28), #methods, nCalled))
  end
  out:flush()
  yield()
end

---------------------------------------------------------------- verdict
w("")
w(string.rep("=", 60))
w("SUMMARY")
local function has(pat)
  for t, n in pairs(found) do if t:find(pat) then return t, n end end
end
local lines = {}
if filter then
  lines[#lines + 1] = "(filtered to \"" .. filter .. "\": anything not matching was not scanned,"
  lines[#lines + 1] = " so \"nothing\" below only means nothing matching was found)"
end
local t = has("^me_")
lines[#lines + 1] = t and ("ME:      found " .. t .. " -> AE2 is reachable from OC")
                      or  "ME:      nothing. Adapter must TOUCH an ME Interface/Controller that has a channel."
t = has("transposer")
lines[#lines + 1] = t and "Chests:  transposer found -> plain inventories readable (see sides above)"
                      or  "Chests:  no transposer"
t = has("capacitor") or has("enderio") or has("conduit")
lines[#lines + 1] = t and ("EnderIO: found " .. t)
                      or  "EnderIO: nothing EnderIO-named (check the full list above for odd type names)"
for _, l in ipairs(lines) do w(l); print(l) end
local types = {}
for k, n in pairs(found) do types[#types + 1] = k .. (n > 1 and ("x" .. n) or "") end
table.sort(types)
w("all types: " .. table.concat(types, ", "))
out:close()
print("Report written to " .. outPath .. "  (less " .. outPath .. ")")

---------------------------------------------------------------- paste
-- Upload the report to a public pastebin and get a link back. Two
-- services, tried in order; each failure is printed so we can see why.
-- Hard deadline: OpenOS's request reader can otherwise wait forever.
local UA = "Huginn/" .. VERSION .. " (OpenComputers; GTNH-OC-Progs)"

local function urlencode(t)
  return (t:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function post(url, body, headers, timeoutS)
  if not component.isAvailable("internet") then return nil, "no internet card" end
  local req
  local ok, res, why = pcall(function()
    req = component.internet.request(url, body, headers)
    if not req then return nil, "request refused" end
    local parts = {}
    local deadline = computer.uptime() + timeoutS
    while true do
      local chunk, reason = req.read()
      if not chunk then
        if reason then return nil, tostring(reason) end
        break
      elseif #chunk > 0 then parts[#parts + 1] = chunk
      elseif computer.uptime() > deadline then return nil, "timed out"
      else os.sleep(0.05) end
    end
    local reply = table.concat(parts):gsub("^%s+", ""):gsub("%s+$", "")
    if not reply:match("^https?://%S+$") then return nil, "unexpected reply: " .. short(reply, 60) end
    return reply
  end)
  if req then pcall(req.close) end
  if not ok then return nil, tostring(res) end
  return res, why
end

local SERVICES = {
  { name = "paste.rs", go = function(text)
      return post("https://paste.rs/", text,
        { ["Content-Type"] = "text/plain; charset=utf-8", ["User-Agent"] = UA }, 20)
    end },
  { name = "dpaste.com", go = function(text)   -- expires after 7 days
      return post("https://dpaste.com/api/v2/",
        "content=" .. urlencode(text) .. "&title=huginn&expiry_days=7",
        { ["Content-Type"] = "application/x-www-form-urlencoded", ["User-Agent"] = UA }, 20)
    end },
}

local function upload(text)
  for _, svc in ipairs(SERVICES) do
    io.write("Uploading to " .. svc.name .. "... ")
    local url, why = svc.go(text)
    if url then print("done"); return url end
    print("failed: " .. short(why, 90))
    os.sleep(1)
  end
end

if paste then
  local f = io.open(outPath, "r")
  local text = f and f:read("*a"); if f then f:close() end
  if not text then print("Paste: couldn't re-read " .. outPath); return end
  local url = upload(text)
  if url then
    print("  " .. url)
    local lf = io.open("/home/huginn-link.txt", "w")
    if lf then lf:write(url, "\n"); lf:close(); print("  (also saved in /home/huginn-link.txt)") end
  else
    print("All uploads failed; the report is still in " .. outPath)
  end
end
