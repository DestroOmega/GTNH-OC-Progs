-- test_mimir.lua : Mimir against a fake internet card, GPU and keyboard.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_mimir.lua
local M = dofile("ocmock.lua")
M.install("../Mimir/lib/?.lua")
M.maxT = 5000
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

---------------------------------------------------------------- fakes
-- Internet card: url -> { code, body } (body may be a function(url, headers))
local routes, seen = {}, {}
local function route(pattern, code, body) routes[#routes + 1] = { p = pattern, code = code, body = body } end
M.addDevice("inet", "internet", { request = function(url, data, headers)
  seen[#seen + 1] = { url = url, headers = headers }
  local hit
  for _, r in ipairs(routes) do if url:find(r.p, 1, true) then hit = r end end   -- last match wins
  local code = hit and hit.code or 404
  local body = hit and hit.body or "not found"
  if type(body) == "function" then body = body(url, headers) end
  local pos = 1
  return {
    read = function(n)
      if pos > #body then return nil end
      local c = body:sub(pos, pos + (n or 8192) - 1); pos = pos + #c; return c
    end,
    response = function() return code, "msg", {} end,
    close = function() end,
  }
end })

-- GPU: remembers every string drawn.
local drawn, drawnFg, curFg = {}, {}, nil
M.addDevice("gpu", "gpu", {
  getResolution = function() return 60, 16 end, getDepth = function() return 8 end,
  setBackground = function() end, setForeground = function(c) curFg = c end,
  fill = function() end, set = function(x, y, s) drawn[#drawn + 1] = s; drawnFg[s] = curFg end,
})
local function screenHas(s)
  for _, d in ipairs(drawn) do if d:find(s, 1, true) then return true end end
  return false
end
package.loaded.term = { setCursor = function() end }

local function keys(list)        -- queue keypresses: strings type text, numbers are key codes
  for _, k in ipairs(list) do
    if type(k) == "number" then table.insert(M.events, { "key_down", "kb", 0, k })
    else for c in k:gmatch(".") do table.insert(M.events, { "key_down", "kb", c:byte(), 0 }) end end
  end
end
local ENTER, BACK, DOWN = 28, 14, 208

-- Saved files land here instead of on disk.
local saved = {}
local prevOpen = io.open
io.open = function(path, mode)
  if path:sub(1, 6) == "/home/" or path:sub(1, 5) == "/tmp/" then
    if mode == "w" then
      return { write = function(_, s) saved[path] = (saved[path] or "") .. s end, close = function() end }
    end
    return nil
  end
  return prevOpen(path, mode)
end

---------------------------------------------------------------- json
local json = require("mimir.json")
local v = json.decode('{"a":[1,2.5,-3e2,true,false,null],"s":"x\\n\\"y\\" \\u00e9 \\ud83d\\ude00","o":{}}')
check("json: array and numbers", v and v.a[1] == 1 and v.a[2] == 2.5 and v.a[3] == -300 and v.a[4] == true and v.a[5] == false)
check("json: null keeps array length", v and v.a[6] == json.null and #v.a == 6)
check("json: escapes and unicode", v and v.s == 'x\n"y" \u{e9} \u{1F600}')
check("json: empty object", v and type(v.o) == "table" and next(v.o) == nil)
local bad, why = json.decode('{"a":1,}')
check("json: rejects bad input with a reason", bad == nil and type(why) == "string")
check("json: rejects trailing data", json.decode("[1] x") == nil)

---------------------------------------------------------------- wrap
local V = require("mimir.view")
local lines, kinds = V.wrap("== Intro ==\nThe quick brown fox jumps over the lazy dog again", 20)
check("wrap: heading detected", lines[1] == "Intro" and kinds[1] == "head")
local okW = true
for _, l in ipairs(lines) do if V.ulen(l) > 20 then okW = false end end
check("wrap: no line wider than screen", okW and #lines >= 3)
local code = V.wrap("local x = " .. string.rep("a", 50), 20, true)
check("wrap: code hard-wraps with continuation mark", #code == 4 and code[2]:find("\u{21B3}", 1, true) == 1)
check("wrap: multibyte counted as one column", #V.wrap(string.rep("\u{e9}", 20), 20) == 1)
check("wrap: bad utf8 doesn't crash", pcall(V.wrap, "ok \255\254 ok", 10))

---------------------------------------------------------------- wiki
local S = require("mimir.sources")
S.cfg.wikis.t1 = "https://wiki.example"; table.insert(S.cfg.wikiOrder, "t1")
route("wiki.example/w/api.php", 404, "nope")
route("wiki.example/api.php?action=query&meta=siteinfo", 200, '{"query":{"general":{}}}')
route("wiki.example/api.php?action=opensearch", 200,
  '["iron",["Iron","Iron Ore"],["Metal","Rock"],["u1","u2"]]')
route("wiki.example/api.php?action=query&format=json&prop=extracts", 200,
  '{"query":{"pages":{"12":{"title":"Iron","extract":"Iron is a metal.\\n== Uses ==\\nTools."}}}}')
local api = S.apiFor("t1")
check("wiki: finds api.php after /w/api.php fails", api == "https://wiki.example/api.php")
local res = S.wikiSearch("t1", "iron ore")
check("wiki: search results", res and #res == 2 and res[1].title == "Iron" and res[2].desc == "Rock")
check("wiki: query is url-encoded", seen[#seen].url:find("search=iron%20ore", 1, true) ~= nil)
check("wiki: sends a user agent", seen[#seen].headers["User-Agent"]:find("^Mimir/") ~= nil)
local txt, note = S.wikiPage("t1", "Iron")
check("wiki: plain-text page", txt == "Iron is a metal.\n== Uses ==\nTools." and note == "plain text")

-- A wiki without TextExtracts: falls back to wikitext.
S.cfg.wikis.t2 = "https://old.example"
route("old.example/w/api.php?action=query&meta=siteinfo", 200, '{"query":{}}')
route("old.example/w/api.php?action=query&format=json&prop=extracts", 200, '{"query":{"pages":{"5":{"title":"Pump"}}}}')
route("old.example/w/api.php?action=parse", 200,
  '{"parse":{"wikitext":{"*":"The \'\'\'pump\'\'\' moves [[Water|water]].{{Recipe|a=b}}<ref>x</ref>\\n{|\\n|cell\\n|}\\n[[Category:Machines]]"}}}')
local t2, n2 = S.wikiPage("t2", "Pump")
check("wiki: wikitext fallback cleaned", t2 and t2:find("The pump moves water.", 1, true) and not t2:find("Recipe")
  and not t2:find("cell") and not t2:find("Category"))
check("wiki: fallback is labelled", n2 and n2:find("wikitext", 1, true))
route("old.example/w/api.php?action=query&format=json&prop=extracts&explaintext=1&redirects=1&titles=Nope", 200,
  '{"query":{"pages":{"-1":{"title":"Nope","missing":""}}}}')
local t3, w3 = S.wikiPage("t2", "Nope")
check("wiki: missing page says so", t3 == nil and w3:find("no page", 1, true))
local t4, w4 = S.wikiSearch("zzz", "x")
check("wiki: unknown site explained", t4 == nil and w4:find("no wiki called", 1, true))

---------------------------------------------------------------- github
route("api.github.com/repos/o/r/contents/", 200,
  '[{"name":"b.lua","path":"b.lua","type":"file","size":2048,"download_url":"https://raw.example/b.lua"},' ..
  '{"name":"Docs","path":"Docs","type":"dir","size":0,"download_url":null},' ..
  '{"name":"a.md","path":"a.md","type":"file","size":10,"download_url":"https://raw.example/a.md"}]')
route("raw.example/b.lua", 200, "local x = 1\nreturn x\n")
local list = S.ghList("o", "r", "")
check("gh: folders first, then files by name", list and list[1].name == "Docs" and list[2].name == "a.md" and list[3].name == "b.lua")
check("gh: null download_url handled", list and list[1].url == nil)
check("gh: sends github accept header", seen[#seen].headers.Accept == "application/vnd.github+json")
local body = S.ghFile(list[3])
check("gh: raw file text", body == "local x = 1\nreturn x\n")
route("api.github.com/repos/o/r/contents/one.lua", 200,
  '{"name":"one.lua","path":"one.lua","type":"file","size":5,"download_url":"https://raw.example/b.lua"}')
local l2, w2, f2 = S.ghList("o", "r", "one.lua")
check("gh: a file path comes back as a file", l2 == nil and w2 == nil and f2 and f2.name == "one.lua")
route("api.github.com/repos/o/limited", 403, '{"message":"API rate limit exceeded for 1.2.3.4."}')
local l3, w3b = S.ghList("o", "limited", "")
check("gh: rate limit explained", l3 == nil and w3b:find("rate limit exceeded", 1, true) and w3b:find("60 lookups", 1, true))
local o, r, p = S.ghParse("https://github.com/DestroOmega/GTNH-OC-Progs/tree/main/Skala")
check("gh: parses github.com URLs", o == "DestroOmega" and r == "GTNH-OC-Progs" and p == "Skala")
S.cfg.ghToken = "tok"
S.ghList("o", "r", "")
check("gh: token sent when configured", seen[#seen].headers.Authorization == "Bearer tok")
S.cfg.ghToken = nil

---------------------------------------------------------------- net limits
local net = require("mimir.net")
route("big.example", 200, string.rep("x", 5000))
local big, info = net.get("https://big.example/", nil, { maxBytes = 1000 })
check("net: size cap cuts the page", big and #big == 1000 and info.truncated)
local nb, nw = net.getJSON("https://big.example/", nil, { maxBytes = 1000 })
check("net: oversized JSON refused, not half-parsed", nb == nil and nw:find("too big", 1, true))
route("html.example", 200, "<html>Just a moment...</html>")
local hj, hw = net.getJSON("https://html.example/")
check("net: HTML instead of JSON explained (Cloudflare page)", hj == nil and hw:find("not JSON", 1, true))

---------------------------------------------------------------- whole program
local printed = {}
local function runMimir(...)
  local f = assert(loadfile("../Mimir/mimir.lua"))
  printed = {}
  local realPrint = print
  print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
  local ok, err = pcall(f, ...)
  print = realPrint
  for _, l in ipairs(printed) do if l:find("^mimir: ") then return false, l end end
  return ok, err
end
package.loaded["mimir.sources"].cfg.wikis.t1 = "https://wiki.example"

-- Wiki: search "iron" on t1, open the first hit, find "Tools", quit.
drawn = {}
keys({ ENTER, "/", "Tools", ENTER, "q" })
local okRun, err = runMimir("t1", "iron")
check("ui: wiki run ends cleanly", okRun and err == nil)
check("ui: results listed", screenHas("Iron Ore"))
check("ui: page shown", screenHas("Iron is a metal."))
check("ui: section heading shown", screenHas("Uses"))

-- GitHub: open repo o/r, go into the second entry (a.md), back, open b.lua, save it, quit.
drawn = {}
keys({ DOWN, DOWN, ENTER, "s", ENTER, "y", ENTER, ENTER, "q" })  -- ENTER after save: "any key"
okRun, err = runMimir("gh", "o/r")
check("ui: gh run ends cleanly", okRun and err == nil)
check("ui: folder listed", screenHas("Docs/") and screenHas("b.lua"))
check("ui: file shown", screenHas("local x = 1"))
check("ui: file saved untouched", saved["/home/b.lua"] == "local x = 1\nreturn x\n")

-- Markdown (2026-12, Claude Opus 5.5): a README is drawn formatted; 'r'
-- flips to raw and back; 'l' lists links and follows a relative one to
-- another file in the same repo.
route("api.github.com/repos/o/m/contents/README.md", 200,
  '{"name":"README.md","path":"README.md","type":"file","size":90,"download_url":"https://raw.example/m/README.md"}')
route("raw.example/m/README.md", 200,
  "# Title\n\nSee [the guide](docs/guide.md) and [top](#title).\n\n## Section\n- item **bold**\n")
route("api.github.com/repos/o/m/contents/docs/guide.md", 200,
  '{"name":"guide.md","path":"docs/guide.md","type":"file","size":40,"download_url":"https://raw.example/m/docs/guide.md"}')
route("raw.example/m/docs/guide.md", 200, "# The Guide\nBack to [readme](../README.md).\n")
drawn = {}
keys({ "q" })
okRun, err = runMimir("gh", "o/m", "README.md")
check("md: run ends cleanly", okRun and err == nil)
check("md: heading drawn without its #", screenHas("Title") and not screenHas("# Title"))
check("md: list bullet and bold markers gone", screenHas("\u{2022} item bold"))
check("md: link text drawn in link colour", drawnFg["the guide"] == 0x55AAFF)
drawn = {}
keys({ "r", "r", "l", ENTER, "q" })
okRun, err = runMimir("gh", "o/m", "README.md")
check("md: 'r' shows the raw text", screenHas("## Section") and screenHas("- item **bold**"))
check("md: 'l' lists the links", screenHas("1. the guide") and screenHas("2. top"))
check("md: relative link opened the other file", screenHas("The Guide"))

-- Following a #heading link jumps within the page (no error, no new file).
drawn = {}
keys({ "l", DOWN, ENTER, "q" })
okRun, err = runMimir("gh", "o/m", "README.md")
check("md: anchor link stays on the page", okRun and err == nil and not screenHas("The Guide") and not screenHas("No heading"))

-- A renderer failure (here: forced) falls back to raw text instead of crashing.
do
  local mdm = package.loaded["mimir.md"]
  local real = mdm.render
  mdm.render = function() error("not enough memory") end
  drawn = {}
  keys({ "q" })
  okRun, err = runMimir("gh", "o/m", "README.md")
  mdm.render = real
  check("md: render failure falls back to raw", okRun and err == nil and screenHas("# Title") and screenHas("not enough memory"))
end

-- markdown=off: raw text by default
package.loaded["mimir.sources"].cfg.markdown = false
drawn = {}
keys({ "q" })
okRun, err = runMimir("gh", "o/m", "README.md")
check("md: markdown=off shows raw", okRun and screenHas("# Title"))
package.loaded["mimir.sources"].cfg.markdown = nil

-- No internet card: polite message, no crash.
M.devices.inet = nil
okRun, err = runMimir()
check("ui: no internet card handled", okRun == false and tostring(err):find("no internet card", 1, true))

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
