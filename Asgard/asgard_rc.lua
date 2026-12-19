-- ============================================================
-- /etc/rc.d/asgard.lua  —  ASGARD update server (OpenOS rc service)
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
--   rc asgard enable     start at every boot
--   rc asgard start      start now          rc asgard stop
--   rc asgard check      check GitHub for a release right now
--   rc asgard status     show the release, the slot, and the hold flag
--
-- Needs /etc/asgard/asgard.cfg with:  url=https://raw.githubusercontent.com/<you>/<repo>/main/
-- ============================================================

local handle

function start()
  if handle and handle.running then
    print("asgard: already running"); return
  end
  handle = require("asgard.server").start()
  print("asgard: started")
end

function stop()
  if handle then
    handle.stop(); handle = nil
  else
    -- No instance of our own: stop one this rc session didn't start (e.g.
    -- one Bifrost restarted during an update). Only in that case: sent
    -- always, the signal reached the NEW instance started straight after by
    -- `rc asgard restart` and shut it down. (2026-12 fix)
    require("computer").pushSignal("asgard_ctl", "stop")
  end
  print("asgard: stopped")
end

function check()
  if handle and handle.running then handle.checkNow(); print("asgard: checking GitHub")
  else print("asgard: not running") end
end

function status()
  if not handle then print("running : false"); return end
  -- Use the running instance's own module table (a fresh require() in
  -- another process could see an empty copy).
  local S = handle.S
  local st = S.state
  local now = require("computer").uptime()
  print("running : " .. tostring(handle ~= nil and handle.running))
  print("release : " .. tostring(st.body and st.body.release or "none cached"))
  if st.body then
    for name, p in pairs(st.body.packages or {}) do
      print(("  %-12s v%s"):format(name, p.label or tostring(p.ver)))
    end
  end
  print("slot    : " .. (st.slot and (st.slot.box .. (" (%ds left)"):format(math.floor(st.slot["until"] - now))) or "free"))
  print("hold    : " .. tostring(S.holdActive(now)))
end
