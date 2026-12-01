-- ============================================================
-- stats.lua  —  COLOSSUS v2.2
--
-- Disk persistence for power history.
-- CSV format: timestamp,bucket,net_avg,net_min,net_max,in_avg,out_avg
--   bucket = "15M" | "1H" | "1D"
--
-- Boundary detection:
--   Every 15M: write a 15M entry from raw samples.
--   When the hour changes: write a 1H entry from the previous hour's 15M entries.
--   When the day changes:  write a 1D entry from the previous day's 1H entries.
--
-- On boot: load the last MAX_DAILY_DAYS CSV files and partition by bucket.
-- Old-format entries (no bucket column) are treated as 15M.
-- ============================================================

local computer = require("computer")
local event    = require("event")
local fs       = require("filesystem")
local os       = require("os")

local LIB = "/usr/lib/colossus/"
do  -- append once: re-appending on every launch grew package.path until reboot
  local add = ";" .. LIB .. "?.lua"
  if not package.path:find(add, 1, true) then package.path = package.path .. add end
end
local shared = require("shared")

-- Self-heal: ensure the stats table has all required fields even if shared.lua
-- is an older cached version that predates the hourly/daily fields.
local st = shared.stats
st.hourly    = st.hourly    or {}
st.daily     = st.daily     or {}
st.maxHourly = st.maxHourly or 168
st.maxDaily  = st.maxDaily  or 30

-- ============================================================
--  CONFIGURATION
-- ============================================================
local CFG = {
  LOG_DIR        = "/var/log/colossus/",
  WRITE_INTERVAL = 900,    -- 15 minutes in real seconds (computer.uptime)
  MAX_DAILY_DAYS = 7,
  MAX_FILE_LINES = 1000,
  TIME_URL       = "https://timeapi.io/api/v1/time/current/utc",
}

-- ============================================================
--  UTC TIME FETCH
-- ============================================================
local internetOk = false

local function checkInternet()
  local ok, comp = pcall(require, "component")
  internetOk = ok and comp.isAvailable("internet")
  return internetOk
end

-- Returns { date="2026-06-17", datetime="2026-06-17 14:23:45" } or nil.
-- Also updates shared.utcRef so the UI can show a real-time clock.
local function fetchUTC()
  if not internetOk then return nil end
  -- Talk to the internet card directly. The OpenOS internet.request()
  -- iterator loops inside itself until data arrives, so the old 5s check
  -- between chunks never ran: a stalled timeapi.io hung this thread for
  -- good (OC's requestTimeout defaults to "never"), and the stuck thread
  -- and its open connection outlived Colossus. (2026-12, Claude Opus 5.5)
  local req
  local ok, result = pcall(function()
    local inet = require("component").internet
    req = inet.request(CFG.TIME_URL)
    if not req then return nil end
    local parts    = {}
    local deadline = computer.uptime() + 5
    while true do
      local chunk, reason = req.read()
      if not chunk then
        if reason then return nil end
        break                                  -- end of response
      elseif #chunk > 0 then
        parts[#parts+1] = chunk
      elseif computer.uptime() > deadline or not shared.running then
        return nil                             -- stalled: give up
      else
        os.sleep(0.05)
      end
    end
    return table.concat(parts)
  end)
  if req then pcall(req.close) end
  if not ok or not result then return nil end
  local iso  = result:match('"utc_time"%s*:%s*"([^"]+)"')
  if not iso then return nil end
  local date = iso:match("^(%d%d%d%d%-%d%d%-%d%d)")
  local time = iso:match("T(%d%d:%d%d:%d%d)")
  if not date then return nil end
  shared.utcRef = { date=date, hms=time or "00:00:00", at=computer.uptime() }
  return { date=date, datetime=date .. " " .. (time or "00:00:00") }
end

local function sessionName()
  return ("session-%d"):format(math.floor(computer.uptime() / 86400))
end

-- ============================================================
--  FILE UTILITIES
-- ============================================================
local function ensureDir()
  if not fs.exists(CFG.LOG_DIR) then pcall(fs.makeDirectory, CFG.LOG_DIR) end
end

local function countLines(fname)
  local f = io.open(fname, "r")
  if not f then return 0 end
  local n = 0
  for _ in f:lines() do n = n + 1 end
  f:close()
  return n
end

local function pruneOldFiles()
  ensureDir()
  local files = {}
  for f in fs.list(CFG.LOG_DIR) do
    if f:match("%d%d%d%d%-%d%d%-%d%d%.csv$") then table.insert(files, f) end
  end
  table.sort(files)
  while #files > CFG.MAX_DAILY_DAYS do
    pcall(fs.remove, CFG.LOG_DIR .. table.remove(files, 1))
  end
end

-- ============================================================
--  SUMMARISE HELPERS
-- ============================================================
-- Summarise a list of entries using given field keys.
-- For min/max: prefers entry.net_min / entry.net_max if present (summary entries),
-- otherwise falls back to the netK field (raw entries).
local function summariseEntries(entries, netK, inK, outK)
  local n = #entries
  if n == 0 then return nil end
  local net_sum, in_sum, out_sum = 0, 0, 0
  local net_min, net_max = math.huge, -math.huge
  for _, e in ipairs(entries) do
    net_sum = net_sum + (e[netK] or 0)
    in_sum  = in_sum  + (e[inK]  or 0)
    out_sum = out_sum + (e[outK] or 0)
    local mn = (e.net_min ~= nil) and e.net_min or (e[netK] or 0)
    local mx = (e.net_max ~= nil) and e.net_max or (e[netK] or 0)
    if mn < net_min then net_min = mn end
    if mx > net_max then net_max = mx end
  end
  return {
    net_avg = net_sum / n,
    net_min = (net_min == math.huge)  and 0 or net_min,
    net_max = (net_max == -math.huge) and 0 or net_max,
    in_avg  = in_sum  / n,
    out_avg = out_sum / n,
  }
end

-- ============================================================
--  WRITE ENTRY
-- ============================================================
-- Write one summarised entry to disk and the appropriate in-memory list.
-- entries:  list of samples to summarise
-- netK/inK/outK: field names within those samples
-- bucket:   "15M" | "1H" | "1D"
-- timeStr:  timestamp string to stamp the entry with
-- dateStr:  which daily CSV file to write to
-- Summarise the raw column buffer (raw.net[i], raw.inn[i], raw.out[i]).
local function summariseRaw(raw)
  local n = raw and raw.net and #raw.net or 0
  if n == 0 then return nil end
  local ns, is, os_, mn, mx = 0, 0, 0, math.huge, -math.huge
  for i = 1, n do
    local v = raw.net[i] or 0
    ns = ns + v; is = is + (raw.inn[i] or 0); os_ = os_ + (raw.out[i] or 0)
    if v < mn then mn = v end
    if v > mx then mx = v end
  end
  return { net_avg=ns/n, net_min=mn, net_max=mx, in_avg=is/n, out_avg=os_/n }
end

local function writeEntry(bucket, entries, netK, inK, outK, timeStr, dateStr)
  local s
  if entries and entries.net and entries[1] == nil then
    s = summariseRaw(entries)          -- raw column buffer
  else
    s = summariseEntries(entries, netK, inK, outK)
  end
  if not s then return nil end

  ensureDir()
  local fname = CFG.LOG_DIR .. (dateStr or sessionName()) .. ".csv"
  local lc    = countLines(fname)
  if lc >= CFG.MAX_FILE_LINES then
    local archive = fname:gsub("%.csv$",
      ("_%s"):format((timeStr or ""):gsub("[: ]", "-")) .. ".csv")
    pcall(fs.rename, fname, archive)
    lc = 0
  end

  local f = io.open(fname, "a")
  if f then
    if lc == 0 then
      f:write("timestamp,bucket,net_avg,net_min,net_max,in_avg,out_avg\n")
    end
    f:write(string.format("%s,%s,%.0f,%.0f,%.0f,%.0f,%.0f\n",
      timeStr or "?", bucket,
      s.net_avg, s.net_min, s.net_max, s.in_avg, s.out_avg))
    f:close()
  end

  -- Store in the appropriate in-memory buffer
  local entry = { t=timeStr or "?",
    net_avg=s.net_avg, net_min=s.net_min, net_max=s.net_max,
    in_avg=s.in_avg, out_avg=s.out_avg }

  local list, maxN
  if bucket == "1H" then
    list = shared.stats.hourly;  maxN = shared.stats.maxHourly
  elseif bucket == "1D" then
    list = shared.stats.daily;   maxN = shared.stats.maxDaily
  else
    list = shared.stats.summary; maxN = shared.stats.maxSumm
  end
  table.insert(list, entry)
  while #list > maxN do table.remove(list, 1) end

  return entry
end

-- ============================================================
--  LOAD HISTORY ON BOOT
-- ============================================================
local function loadRecentHistory()
  ensureDir()
  -- Discover all dated CSV files and load the most recent MAX_DAILY_DAYS.
  local files = {}
  for f in fs.list(CFG.LOG_DIR) do
    if f:match("%d%d%d%d%-%d%d%-%d%d%.csv$") then table.insert(files, f) end
  end
  table.sort(files)
  while #files > CFG.MAX_DAILY_DAYS do table.remove(files, 1) end

  for _, fname in ipairs(files) do
    local f = io.open(CFG.LOG_DIR .. fname, "r")
    if not f then goto nextfile end
    local first = true
    for line in f:lines() do
      if first then first = false; goto nextline end
      -- Parse: may be 7-column (new) or 6-column (old, assume 15M)
      local parts = {}
      for p in line:gmatch("[^,\r\n]+") do table.insert(parts, p) end

      local ts, bucket, na, nm, nx, ia, oa
      if #parts == 7 then
        ts, bucket, na, nm, nx, ia, oa =
          parts[1], parts[2], parts[3], parts[4], parts[5], parts[6], parts[7]
      elseif #parts == 6 then
        -- Old format — no bucket column, treat as 15M
        ts, bucket, na, nm, nx, ia, oa =
          parts[1], "15M", parts[2], parts[3], parts[4], parts[5], parts[6]
      end

      if na then
        local entry = {
          t       = ts or "?",
          net_avg = tonumber(na) or 0,
          net_min = tonumber(nm) or 0,
          net_max = tonumber(nx) or 0,
          in_avg  = tonumber(ia) or 0,
          out_avg = tonumber(oa) or 0,
        }
        local list, maxN
        if bucket == "1H" then
          list = shared.stats.hourly;  maxN = shared.stats.maxHourly
        elseif bucket == "1D" then
          list = shared.stats.daily;   maxN = shared.stats.maxDaily
        else
          list = shared.stats.summary; maxN = shared.stats.maxSumm
        end
        table.insert(list, entry)
        while #list > maxN do table.remove(list, 1) end
      end
      ::nextline::
    end
    f:close()
    ::nextfile::
  end
end

-- Initialise hour/day boundary trackers from whatever was loaded.
local function initBoundaryKeys()
  local hourKey, dayKey
  local summ = shared.stats.summary
  if #summ > 0 then
    hourKey = tostring(summ[#summ].t):match("^(%d%d%d%d%-%d%d%-%d%d %d%d)")
  end
  local hourly = shared.stats.hourly
  if #hourly > 0 then
    dayKey = tostring(hourly[#hourly].t):match("^(%d%d%d%d%-%d%d%-%d%d)")
  end
  return hourKey, dayKey
end

-- ============================================================
--  MAIN STATS LOOP
-- ============================================================
checkInternet()
loadRecentHistory()
pruneOldFiles()
fetchUTC()  -- seed shared.utcRef immediately so the UI clock shows on boot

local lastWrite   = computer.uptime()
local lastPrune   = computer.uptime()
local lastHourKey, lastDayKey = initBoundaryKeys()

while shared.running do
  local now = computer.uptime()

  -- ── 15-minute write ────────────────────────────────────────
  if (now - lastWrite) >= CFG.WRITE_INTERVAL then
    lastWrite = now

    -- Fresh UTC fetch — updates shared.utcRef for the UI clock too
    local utc     = fetchUTC()
    local dateStr = utc and utc.date     or sessionName()
    local timeStr = utc and utc.datetime or ("session+%.0fs"):format(now)

    -- Write 15M entry
    writeEntry("15M", shared.stats.raw, "net", "inn", "out", timeStr, dateStr)

    -- ── Hour boundary ─────────────────────────────────────────
    if utc then
      local hkey = utc.datetime:match("^(%d%d%d%d%-%d%d%-%d%d %d%d)")
      if lastHourKey and hkey ~= lastHourKey then
        -- Collect all 15M entries stamped with the previous hour
        local hourEntries = {}
        for _, e in ipairs(shared.stats.summary) do
          if tostring(e.t):match("^(%d%d%d%d%-%d%d%-%d%d %d%d)") == lastHourKey then
            table.insert(hourEntries, e)
          end
        end
        writeEntry("1H", hourEntries,
          "net_avg", "in_avg", "out_avg",
          lastHourKey .. ":00:00", lastHourKey:match("^(%d%d%d%d%-%d%d%-%d%d)"))

        -- ── Day boundary ───────────────────────────────────────
        local dkey = utc.date
        if lastDayKey and dkey ~= lastDayKey then
          -- Collect all 1H entries stamped with the previous day
          local dayEntries = {}
          for _, e in ipairs(shared.stats.hourly) do
            if tostring(e.t):match("^(%d%d%d%d%-%d%d%-%d%d)") == lastDayKey then
              table.insert(dayEntries, e)
            end
          end
          writeEntry("1D", dayEntries,
            "net_avg", "in_avg", "out_avg",
            lastDayKey .. " 00:00:00", lastDayKey)
        end
        lastDayKey = utc.date
      end
      lastHourKey = hkey
    end
  end

  -- ── Daily file prune ───────────────────────────────────────
  if (now - lastPrune) >= 3600 then
    lastPrune = now
    pruneOldFiles()
  end

  event.pull(60)
end
