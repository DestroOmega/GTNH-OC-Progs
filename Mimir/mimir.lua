-- mimir : read wikis and GitHub from an OpenComputers terminal.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Mimir is the well of wisdom Odin gave an eye to drink from.
--
--   mimir                        menu
--   mimir wiki [site] <search>   search a wiki (default: GTNH wiki)
--   mimir <site> <search>        same, e.g. "mimir wp Bessemer process"
--   mimir gh <owner/repo> [path] browse a GitHub repo ("mimir gh" = this suite)
--   mimir url <url>              read any URL as text
--   mimir test                   check which sites this box can reach
--
-- Needs an internet card. Settings: /etc/mimir/mimir.cfg (see sources.lua).
-- Keys: arrows/PgUp/PgDn to move, Enter to open, Backspace to go back,
--       '/' to search (in lists) or find (in pages), 'n' next match,
--       's' save the page or file to disk, 'q' to quit.
--       Markdown files (READMEs) are drawn formatted: 'l' lists the page's
--       links and follows one, 'r' flips between formatted and raw text.

local component = require("component")
local VERSION   = "2"

local args = { ... }

local function out(...) print(...) end

if not component.isAvailable("internet") then
  out("mimir: no internet card in this computer")
  return
end

local net = require("mimir.net")
local md  = require("mimir.md")
local S   = require("mimir.sources")
S.loadConfig()

local SUITE = "DestroOmega/GTNH-OC-Progs"
local CODE_EXT = { lua = true, py = true, json = true, cfg = true, txt = false, md = false,
                   sh = true, js = true, java = true, xml = true, toml = true, yml = true, yaml = true }

---------------------------------------------------------------- mimir test
-- Plain printed output, no GPU screens: meant to be run once to see which
-- sites let OpenComputers in (some sit behind Cloudflare and refuse it).
local function selfTest()
  out("Mimir v" .. VERSION .. " connection test")
  for _, name in ipairs(S.cfg.wikiOrder) do
    io.write(("  wiki %-6s %s ... "):format(name, S.cfg.wikis[name]))
    local api, why = S.apiFor(name)
    if not api then out("FAILED: " .. tostring(why))
    else
      local r, w2 = S.wikiSearch(name, "a")
      if r then out("ok (" .. api .. ")")
      else out("api found but search failed: " .. tostring(w2)) end
    end
  end
  io.write("  GitHub API ... ")
  local v, why = net.getJSON("https://api.github.com/rate_limit",
    { Accept = "application/vnd.github+json" })
  if v and type(v.rate) == "table" then
    out(("ok, %s of %s lookups left this hour"):format(tostring(v.rate.remaining), tostring(v.rate.limit)))
  else out("FAILED: " .. tostring(why)) end
  io.write("  GitHub raw files ... ")
  local body, why2 = net.get("https://raw.githubusercontent.com/" .. SUITE .. "/main/README.md")
  if body then out("ok") else out("FAILED: " .. tostring(why2)) end
end

---------------------------------------------------------------- screens
local V = require("mimir.view")

local function busy(msg) V.status(msg .. " ...") end

local function showError(msg)
  V.status(tostring(msg) .. "  (any key)", true)
  V.key()
end

local function saveText(defaultName, text)
  local path = V.prompt("Save to: ", "/home/" .. defaultName)
  if not path then return end
  local fs = require("filesystem")
  if fs.exists(path) then
    local yn = V.prompt(path .. " exists. Overwrite? (y/n) ")
    if not yn or not yn:lower():match("^y") then return end
  end
  local f, why = io.open(path, "w")
  if not f then showError("Couldn't save: " .. tostring(why)); return end
  f:write(text); f:close()
  V.status("Saved " .. path .. "  (any key)"); V.key()
end

local ghFlow, urlFlow     -- defined below; links in a page can open them

-- Pick one of a page's links and follow it. -> "quit" | "back" | line number (anchor)
local function followLink(page, ctx)
  if #page.links == 0 then showError("This page has no links"); return "back" end
  local items = {}
  for i, l in ipairs(page.links) do
    local t = (l.text or ""):gsub("%s+", " ")
    if t == "" then t = l.url end
    items[i] = { label = i .. ". " .. t, hint = t ~= l.url and l.url or nil }
  end
  local p = V.pick("Links", items, ctx.linkSel or 1, "Up/Down  Enter: follow  Bksp: back to the page  q: quit")
  if p == "quit" then return "quit" end
  if type(p) ~= "number" then return "back" end
  ctx.linkSel = p
  local kind, a, b = md.resolve(page.links[p].url, ctx.gh)
  if kind == "anchor" then
    local line = page.anchors[a]
    if not line then showError("No heading '#" .. a .. "' on this page"); return "back" end
    return line
  elseif kind == "gh" then return ghFlow(a, b)
  elseif kind == "url" then return urlFlow(a)
  else showError(a); return "back" end
end

-- Show a page; handles save, links and raw/formatted. -> "back" | "quit"
-- ctx (optional): { md = true, gh = { owner=, repo=, dir= } } for Markdown
local function reader(title, text, isCode, note, saveName, ctx)
  ctx = ctx or {}
  -- A formatted page takes ~6x the file's size in memory; past 64 KB start
  -- raw so a small box doesn't run out ('r' still tries).
  local MD_MAX = 64 * 1024
  local formatted = ctx.md and S.cfg.markdown ~= false and #text <= MD_MAX
  if ctx.md and S.cfg.markdown ~= false and not formatted then
    note = "Big file: shown raw. r: try formatting"
  end
  local state = {}
  local lines, kinds, page
  local function layout()
    if formatted then
      page = nil
      collectgarbage()
      local ok, res = pcall(md.render, text, V.W)
      if ok then
        page = res
        lines, kinds, state.spans = page.lines, page.kinds, page.spans
      else                                     -- out of memory or a renderer bug
        formatted = false
        page = nil; collectgarbage()
        local why = tostring(res):find("memory") and "not enough memory" or tostring(res):sub(1, 60)
        note = "Couldn't format (" .. why .. "): shown raw"
      end
    end
    if not formatted then
      lines, kinds = V.wrap(text, V.W, isCode and not ctx.md)
      state.spans, page = nil, nil
    end
    if ctx.md then state.md = formatted and true or false end
  end
  layout()
  while true do
    local r = V.read(title, lines, kinds, note, state)
    if r == "save" then saveText(saveName or "mimir.txt", text)
    elseif r == "raw" then
      local frac = (state.top or 1) / math.max(1, #lines)    -- keep roughly the same place
      formatted = not formatted
      layout()
      state.top = math.max(1, math.floor(frac * #lines))
    elseif r == "links" and page then
      local res = followLink(page, ctx)
      if res == "quit" then return "quit" end
      if type(res) == "number" then state.top = res end
    else return r end
  end
end

-- GitHub context for a file at `path` in owner/repo (for relative links)
local function ghCtx(owner, repo, path)
  return { md = true, gh = { owner = owner, repo = repo, dir = path:match("^(.*)/[^/]*$") or "" } }
end

local function safeName(s)
  return (s:gsub("[^%w%-_%.]+", "_"):sub(1, 40))
end

-- Wiki: search -> pick -> read, until back/quit.
local function wikiFlow(site, query)
  if not S.cfg.wikis[site] then showError("No wiki called '" .. tostring(site) .. "'"); return "back" end
  while true do
    query = query or V.prompt(("Search %s wiki: "):format(site))
    if not query then return "back" end
    busy("Searching " .. site .. " for '" .. query .. "'")
    local results, why = S.wikiSearch(site, query)
    if not results then showError(why); query = nil
    elseif #results == 0 then showError("Nothing found for '" .. query .. "'"); query = nil
    else
      local items = {}
      for i, r in ipairs(results) do items[i] = { label = r.title, hint = r.desc } end
      local sel = 1
      while true do
        local p = V.pick(("%s wiki: %s"):format(site, query), items, sel)
        if p == "quit" then return "quit" end
        if p == "back" then return "back" end
        if p == "new" then query = nil; break end
        sel = p
        local title = results[p].title
        busy("Loading " .. title)
        local text, note = S.wikiPage(site, title)
        if not text then showError(note)
        elseif reader(title, text, false, note and ("[" .. note .. "]  /: find  s: save  Bksp: back") or nil,
                      safeName(title) .. ".txt") == "quit" then
          return "quit"
        end
      end
    end
  end
end

-- GitHub: folders as lists, files as pages.
function ghFlow(spec, startPath)
  local owner, repo, path = S.ghParse(spec or SUITE)
  if not owner then showError("Use owner/repo, e.g. " .. SUITE); return "back" end
  path = startPath or path or ""
  local cache = {}                 -- path -> listing, saves API calls on Back
  local sels = {}
  while true do
    local list = cache[path]
    if not list then
      busy("Listing " .. owner .. "/" .. repo .. "/" .. path)
      local why, file
      list, why, file = S.ghList(owner, repo, path)
      if file then                 -- the path was a file, not a folder
        list = nil
        busy("Loading " .. file.name)
        local text, note = S.ghFile(file)
        if not text then showError(note) else
          local ext = file.name:match("%.(%w+)$")
          if reader(file.path, text, CODE_EXT[ext and ext:lower()] ~= false, note, safeName(file.name),
                    md.isMarkdown(file.name) and ghCtx(owner, repo, file.path) or nil) == "quit" then
            return "quit"
          end
        end
        path = path:match("^(.*)/[^/]*$") or ""
      elseif not list then
        showError(why)
        if path == "" then return "back" end
        path = path:match("^(.*)/[^/]*$") or ""
      else
        cache[path] = list
      end
    end
    if list then
      local items = {}
      if path ~= "" then items[1] = { label = "../", dim = true } end
      for _, e in ipairs(list) do
        items[#items + 1] = e.type == "dir" and { label = e.name .. "/" }
          or { label = e.name, hint = e.size and (math.ceil(e.size / 1024) .. " KB") or nil }
      end
      local p = V.pick(owner .. "/" .. repo .. "/" .. path, items, sels[path],
        "Up/Down  Enter: open  Bksp: up a folder  q: quit")
      if p == "quit" then return "quit" end
      if p == "new" then p = nil end
      if p == "back" or (p and path ~= "" and p == 1) then
        if path == "" then return "back" end
        path = path:match("^(.*)/[^/]*$") or ""
      elseif p then
        sels[path] = p
        local e = list[p - (path ~= "" and 1 or 0)]
        if e.type == "dir" then path = e.path
        else
          busy("Loading " .. e.name)
          local text, note = S.ghFile(e)
          if not text then showError(note)
          else
            local ext = e.name:match("%.(%w+)$")
            local isCode = CODE_EXT[ext and ext:lower()] ~= false
            if reader(e.path, text, isCode, note, safeName(e.name),
                      md.isMarkdown(e.name) and ghCtx(owner, repo, e.path) or nil) == "quit" then return "quit" end
          end
        end
      end
    end
  end
end

-- Any URL: shown as text, HTML tags stripped roughly. A github.com file or
-- folder link opens in the GitHub reader; a .md file is drawn formatted.
function urlFlow(url)
  url = url or V.prompt("URL: ", "https://")
  if not url then return "back" end
  do
    local kind, spec, path = md.resolve(url)
    if kind == "gh" then return ghFlow(spec, path) end
  end
  busy("Loading " .. url)
  local body, info = net.get(url)
  if not body then showError(info); return "back" end
  local text, isCode = body, true
  if body:sub(1, 600):lower():find("<html", 1, true) or body:sub(1, 200):lower():find("<!doctype", 1, true) then
    text = body:gsub("<script.-</script>", ""):gsub("<style.-</style>", "")
      :gsub("<br%s*/?>", "\n"):gsub("</p>", "\n\n"):gsub("<[^>]->", "")
      :gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
      :gsub("\n%s*\n%s*\n+", "\n\n")
    isCode = false
  end
  local ctx
  if isCode and md.isMarkdown(url:gsub("[#?].*$", "")) then
    -- raw.githubusercontent.com/owner/repo/branch/path keeps relative links working
    local o, r, p = url:match("^https?://raw%.githubusercontent%.com/([^/]+)/([^/]+)/[^/]+/([^#?]*)")
    ctx = o and ghCtx(o, r, p) or { md = true }
  end
  return reader(url, text, isCode, info.truncated and "cut short: over the size limit" or nil,
    safeName(url:match("([^/]+)/?$") or "page"), ctx)
end

local function home()
  while true do
    local items, acts = {}, {}
    for _, name in ipairs(S.cfg.wikiOrder) do
      items[#items + 1] = { label = "Search the " .. name .. " wiki", hint = S.cfg.wikis[name] }
      acts[#acts + 1] = function() return wikiFlow(name) end
    end
    items[#items + 1] = { label = "Browse this suite on GitHub", hint = SUITE }
    acts[#acts + 1] = function() return ghFlow(SUITE) end
    items[#items + 1] = { label = "Browse another GitHub repo" }
    acts[#acts + 1] = function()
      local spec = V.prompt("owner/repo: ")
      if not spec then return "back" end
      return ghFlow(spec)
    end
    items[#items + 1] = { label = "Open a URL" }
    acts[#acts + 1] = function() return urlFlow() end
    local p = V.pick("MIMIR v" .. VERSION, items, 1, "Up/Down  Enter: open  q: quit")
    if p == "quit" or p == "back" then return end
    if type(p) == "number" and acts[p]() == "quit" then return end
  end
end

---------------------------------------------------------------- dispatch
local cmd = args[1]
if cmd == "test" then selfTest(); return end
if cmd == "help" or cmd == "-h" or cmd == "--help" then
  out("mimir                        menu")
  out("mimir wiki [site] <search>   search a wiki (sites: " .. table.concat(S.cfg.wikiOrder, ", ") .. ")")
  out("mimir <site> <search>        e.g. mimir wp Bessemer process")
  out("mimir gh [owner/repo] [path] browse GitHub (default: " .. SUITE .. ")")
  out("mimir url <url>              read a URL as text")
  out("mimir test                   check which sites this box can reach")
  return
end

V.init()
local ok, err = pcall(function()
  if cmd == nil then home()
  elseif cmd == "wiki" then
    local site = S.cfg.defaultWiki
    local rest = { table.unpack(args, 2) }
    if rest[1] and S.cfg.wikis[rest[1]] then site = table.remove(rest, 1) end
    wikiFlow(site, #rest > 0 and table.concat(rest, " ") or nil)
  elseif S.cfg.wikis[cmd] then
    wikiFlow(cmd, #args > 1 and table.concat(args, " ", 2) or nil)
  elseif cmd == "gh" then ghFlow(args[2] or SUITE, args[3])
  elseif cmd == "url" then urlFlow(args[2])
  else error("unknown command '" .. tostring(cmd) .. "' (try: mimir help)", 0) end
end)

-- Leave the screen tidy for the shell.
pcall(function()
  local gpu = component.gpu
  gpu.setBackground(0x000000); gpu.setForeground(0xFFFFFF)
  gpu.fill(1, 1, V.W, V.H, " ")
  local term = require("term")
  term.setCursor(1, 1)
end)
if not ok then out("mimir: " .. tostring(err)) end
