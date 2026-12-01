-- ============================================================
-- bifrost/sha256.lua  —  SHA-256 and HMAC-SHA256 ("Heimdall")
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Pure Lua, runs on both the Lua 5.2 and 5.3 OC architectures.
-- If a data card is installed its sha256() is used instead (much faster).
--
--   local H = require("bifrost.sha256")
--   H.hex(s)                 -> 64-char hex digest
--   H.hmacHex(keyBytes, s)   -> 64-char hex HMAC
--   H.fromHex(hex)           -> raw bytes
--   H.setYield(fn)           -> fn() is called every few blocks so a
--                               long hash can't trip "too long without
--                               yielding" (Bifrost passes os.sleep(0))
-- ============================================================

local H = {}

-- ---- 32-bit operations -------------------------------------------------
local band, bor, bxor, bnot, rshift, rrotate
local ok53 = load and load("return function(a,b) return a & b end")
if ok53 then
  -- Lua 5.3: native integer operators (compiled from strings so this file
  -- still loads on a 5.2 CPU, where that syntax is an error).
  local ops = load([[
    local M = 0xffffffff
    return function(a,b) return a & b end,
           function(a,b) return a | b end,
           function(a,b) return a ~ b end,
           function(a)   return (~a) & M end,
           function(a,n) return a >> n end,
           function(a,n) return ((a >> n) | (a << (32 - n))) & M end
  ]])
  band, bor, bxor, bnot, rshift, rrotate = ops()
else
  band, bor, bxor, bnot = bit32.band, bit32.bor, bit32.bxor, bit32.bnot
  rshift, rrotate = bit32.rshift, bit32.rrotate
end
local MOD = 4294967296

local K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
}

local yieldFn = nil
function H.setYield(fn) yieldFn = fn end

local function be32(n)  -- big-endian 4 bytes
  return string.char(band(rshift(n, 24), 255), band(rshift(n, 16), 255),
                     band(rshift(n, 8), 255), band(n, 255))
end

local function pad(msg)
  local len = #msg
  local extra = 64 - ((len + 9) % 64)
  if extra == 64 then extra = 0 end
  local bits = len * 8
  -- 64-bit length; messages here are far below 2^32 bytes
  local hi = math.floor(bits / MOD)
  local lo = bits - hi * MOD
  return msg .. "\128" .. string.rep("\0", extra) .. be32(hi) .. be32(lo)
end

local function digestPure(msg)
  msg = pad(msg)
  local h0,h1,h2,h3 = 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a
  local h4,h5,h6,h7 = 0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
  local w = {}
  local blocks = 0
  for off = 1, #msg, 64 do
    for i = 0, 15 do
      local a, b, c, d = msg:byte(off + i*4, off + i*4 + 3)
      w[i] = ((a * 256 + b) * 256 + c) * 256 + d
    end
    for i = 16, 63 do
      local x, y = w[i-15], w[i-2]
      local s0 = bxor(bxor(rrotate(x, 7), rrotate(x, 18)), rshift(x, 3))
      local s1 = bxor(bxor(rrotate(y, 17), rrotate(y, 19)), rshift(y, 10))
      w[i] = (w[i-16] + s0 + w[i-7] + s1) % MOD
    end
    local a,b,c,d,e,f,g,h = h0,h1,h2,h3,h4,h5,h6,h7
    for i = 0, 63 do
      local S1 = bxor(bxor(rrotate(e, 6), rrotate(e, 11)), rrotate(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = (h + S1 + ch + K[i+1] + w[i]) % MOD
      local S0 = bxor(bxor(rrotate(a, 2), rrotate(a, 13)), rrotate(a, 22))
      local mj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
      local t2 = (S0 + mj) % MOD
      h, g, f, e = g, f, e, (d + t1) % MOD
      d, c, b, a = c, b, a, (t1 + t2) % MOD
    end
    h0 = (h0 + a) % MOD; h1 = (h1 + b) % MOD; h2 = (h2 + c) % MOD; h3 = (h3 + d) % MOD
    h4 = (h4 + e) % MOD; h5 = (h5 + f) % MOD; h6 = (h6 + g) % MOD; h7 = (h7 + h) % MOD
    blocks = blocks + 1
    if yieldFn and blocks % 16 == 0 then yieldFn() end
  end
  return be32(h0)..be32(h1)..be32(h2)..be32(h3)..be32(h4)..be32(h5)..be32(h6)..be32(h7)
end

-- Data card fast path (tier 1 card has sha256). Checked on each call so a
-- card added or removed at runtime is picked up; any failure falls back.
local function dataCard()
  local ok, component = pcall(require, "component")
  if ok and component and component.isAvailable and component.isAvailable("data") then
    local d = component.data
    if d and d.sha256 then return d end
  end
  return nil
end

H.forcePure = false   -- tests set this to exercise the pure-Lua path

function H.raw(msg)
  if not H.forcePure then
    local d = dataCard()
    if d then
      local ok, r = pcall(d.sha256, msg)
      if ok and type(r) == "string" and #r == 32 then return r end
    end
  end
  return digestPure(msg)
end

local function toHex(raw)
  return (raw:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end
function H.toHex(raw) return toHex(raw) end

function H.fromHex(hex)
  return (hex:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end))
end

function H.hex(msg) return toHex(H.raw(msg)) end

local function xorPad(key, byte)
  return (key:gsub(".", function(c) return string.char(bxor(c:byte(), byte)) end))
end

function H.hmacRaw(key, msg)
  if #key > 64 then key = H.raw(key) end
  key = key .. string.rep("\0", 64 - #key)
  return H.raw(xorPad(key, 0x5c) .. H.raw(xorPad(key, 0x36) .. msg))
end

function H.hmacHex(key, msg) return toHex(H.hmacRaw(key, msg)) end

-- Constant-time-ish compare (timing attacks are not a real concern in OC,
-- but there's no reason to short-circuit).
function H.equal(a, b)
  if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then return false end
  local diff = 0
  for i = 1, #a do diff = bor(diff, bxor(a:byte(i), b:byte(i))) end
  return diff == 0
end

return H
