-- Minimal OpenComputers/OpenOS mock for exercising the controllers headlessly.
local M = {}
M.t = 0
M.devices = {}      -- addr -> { type=, proxy= }
M.hooks = {}        -- list of { at=, fn= }
M.events = {}
M.maxT = 200
M.sent = {}

local computer = {
  uptime = function() return M.t end,
  energy = function() return M.energy or 1000 end,
  maxEnergy = function() return 1000 end,
  beep = function() end,
  address = function() return "mock-computer-address" end,
  pushSignal = function(...) table.insert(M.events, table.pack(...)) return true end,
  pullSignal = function(timeout) M.advance(timeout or 0); return nil end,
}
M.computer = computer

function M.advance(dt)
  if dt <= 0 then dt = 0.001 end
  local target = M.t + dt
  while true do
    table.sort(M.hooks, function(a,b) return a.at < b.at end)
    local h = M.hooks[1]
    if h and h.at <= target then
      table.remove(M.hooks, 1)
      M.t = math.max(M.t, h.at)
      h.fn()
    else break end
  end
  M.t = target
  if M.t > M.maxT then error("SIM TIMEOUT", 0) end
end
function M.at(t, fn) table.insert(M.hooks, { at=t, fn=fn }) end

local component = {
  list = function(filter)
    local keys = {}
    for a, d in pairs(M.devices) do
      if not filter or d.type:find(filter, 1, true) then keys[#keys+1] = a end
    end
    table.sort(keys)
    local i = 0
    return function() i = i + 1; local a = keys[i]; if a then return a, M.devices[a].type end end
  end,
  proxy = function(a) local d = M.devices[a]; return d and d.proxy or nil end,
  type = function(a) local d = M.devices[a]; if d then return d.type end; return nil, "no such component" end,
  isAvailable = function(t) for _, d in pairs(M.devices) do if d.type == t then return true end end; return false end,
}
setmetatable(component, { __index = function(_, k)
  for a, d in pairs(M.devices) do if d.type == k then return d.proxy end end
end })
M.component = component

-- Event model, matching OpenOS (lib/event.lua, boot/02_os.lua):
--   * event.pull returns as soon as a matching signal arrives; signals that
--     don't match the filter are DISCARDED.
--   * Listeners (event.listen) see every signal regardless of filter.
--   * Ctrl+C is a soft interrupt: an "interrupted" EVENT, not an error.
--     Set M.interruptAt = t to press it.
--   * Ctrl+Alt+C is a hard interrupt: error("interrupted") inside the pull.
--     Set M.hardInterruptAt = t to press it.
-- (Until 2026-11 this mock raised an error for plain Ctrl+C, which made the
-- "Ctrl+C turns the machine off" checks pass when the real thing did nothing.)
M.listeners = {}
local event = {}
function event.pull(timeout, filter)
  if type(timeout) == "string" then filter, timeout = timeout, nil end
  local deadline = M.t + (timeout or 0.05)
  while true do
    if M.hardInterruptAt and M.t >= M.hardInterruptAt then
      M.hardInterruptAt = nil; error("interrupted", 0)
    end
    if M.interruptAt and M.t >= M.interruptAt then
      M.interruptAt = nil; table.insert(M.events, { "interrupted", M.t })
    end
    while #M.events > 0 do
      local e = table.remove(M.events, 1)
      for _, l in ipairs(M.listeners) do
        if l.name == e[1] then l.fn(table.unpack(e)) end
      end
      if not filter or e[1]:match(filter) then return table.unpack(e) end
      -- no match: dropped, exactly like a filtered pull on OpenOS
    end
    if M.t >= deadline then return nil end
    M.advance(math.min(0.05, deadline - M.t))
  end
end
function event.listen(name, fn) table.insert(M.listeners, { name=name, fn=fn }); return true end
function event.ignore(name, fn)
  for i, l in ipairs(M.listeners) do
    if l.name == name and l.fn == fn then table.remove(M.listeners, i); return true end
  end
  return false
end
-- os.sleep on OpenOS is a loop of unfiltered pulls: it eats events.
function M.sleep(s)
  local deadline = M.t + (s or 0)
  repeat event.pull(math.max(0, deadline - M.t)) until M.t >= deadline
end
M.event = event

local fsfiles = {}
M.fs = {
  exists = function(p) return true end,
  makeDirectory = function() return true end,
  list = function() return function() end end,
  remove = function() end, rename = function() end,
}
local realOpen = io.open
M.io_open = function(path, mode)
  if path:sub(1,5) == "/etc/" or path:sub(1,5) == "/var/" then
    if mode == "r" then
      local c = fsfiles[path]; if not c then return nil end
      local lines = {}
      for l in c:gmatch("[^\n]+") do lines[#lines+1] = l end
      local i = 0
      return { lines = function() return function() i = i + 1; return lines[i] end end, close = function() end }
    else
      fsfiles[path] = (mode == "a" and fsfiles[path] or "") 
      return { write = function(_, s) fsfiles[path] = fsfiles[path] .. s end, close = function() end }
    end
  end
  return realOpen(path, mode)
end
M.files = fsfiles

M.thread = { create = function(fn) M.threads = M.threads or {}; table.insert(M.threads, fn)
  return { detach = function() end, status = function() return "running" end } end }

function M.install(extraPath)
  package.loaded.component = component
  package.loaded.computer = computer
  package.loaded.event = event
  package.loaded.filesystem = M.fs
  package.loaded.thread = M.thread
  package.loaded.os = setmetatable({ sleep = M.sleep }, { __index = os })
  os.sleep = M.sleep
  package.loaded.serialization = {
    serialize = function(t) local function s(v) if type(v)=="table" then local q={} for k,x in pairs(v) do q[#q+1]="["..(type(k)=="string" and ("%q"):format(k) or k).."]="..s(x) end return "{"..table.concat(q,",").."}" elseif type(v)=="string" then return ("%q"):format(v) else return tostring(v) end end return s(t) end,
    unserialize = function(s) return load("return "..s, "=d", "t", {})() end,
  }
  io.open = M.io_open
  if extraPath then package.path = extraPath .. ";" .. package.path end
end

-- Device factories -----------------------------------------------------
function M.addDevice(addr, typ, proxy)
  proxy.address = addr
  -- Real OC proxies call component.invoke(address, ...), which throws
  -- "no such component" once the device is gone. Mirror that.
  for k, v in pairs(proxy) do
    if type(v) == "function" then
      proxy[k] = function(...)
        if not M.devices[addr] then error("no such component", 0) end
        return v(...)
      end
    end
  end
  M.devices[addr] = { type=typ, proxy=proxy }
  return proxy
end
function M.gtTurbine(label) local p = { name=label, active=true, work=true }
  p.getName = function() return p.name end
  p.isMachineActive = function() return p.active end
  p.isWorkAllowed = function() return p.work end
  p.getEUOutputAverage = function() return p.active and 4096 or 0 end
  p.getSensorInformation = function() return { "Turbine Damage: 10 %", "Current Speed: 100 %", "Maintenance Status: Working perfectly" } end
  return p end
function M.gtHX(name) local p = { name=name, active=true, work=true }
  p.getName = function() return p.name end
  p.isMachineActive = function() return p.active end
  p.isWorkAllowed = function() return p.work end
  p.setWorkAllowed = function(v) p.work = v end
  p.getSensorInformation = function() return { "Maintenance Status: Working perfectly", "Steam Output is equal to 1000 EU/t", "Overheated Threshold: " .. (p.overheat or 0) .. " L/s" } end
  return p end
function M.tank(fluid, stored, cap) local p = { fluid=fluid, stored=stored, cap=cap }
  p.getSensorInformation = function() return { "Stored Fluid:", p.fluid, ("%d L %d L"):format(p.stored, p.cap) } end
  p.getSteamStored = function() return p.stored end
  p.getSteamCapacity = function() return p.cap end
  return p end
function M.ic2reactor() local p = { active=false, heat=0, maxHeat=10000, broken=false }
  local function chk() if p.broken then error("no such component") end end
  p.getHeat = function() chk(); return p.heat end
  p.getMaxHeat = function() chk(); return p.maxHeat end
  p.getReactorEUOutput = function() chk(); return 0 end
  p.getEmitHeat = function() chk(); return p.active and 800 or 0 end
  p.producesEnergy = function() chk(); return p.active end
  p.setActive = function(v) chk(); p.active = v end
  return p end
function M.modem() local p = {}
  p.open = function() end; p.close = function() end
  -- M.how: how each packet went out ("b"roadcast / "u"nicast), for the
  -- direct-to-Colossus checks. (2026-12, Claude Opus 5.5)
  p.broadcast = function(port, data) table.insert(M.sent, data)
    M.how = M.how or {}; table.insert(M.how, { "b", nil, data, M.t }) end
  p.send = function(addr, port, data) table.insert(M.sent, data)
    M.how = M.how or {}; table.insert(M.how, { "u", addr, data, M.t }) end
  return p end
return M
