-- mimir/sources.lua : wiki and GitHub lookups for Mimir.
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--
-- Wikis go through the MediaWiki API (no HTML parsing): opensearch for
-- titles, then TextExtracts for plain text. Wikis without TextExtracts fall
-- back to raw wikitext, cleaned up roughly (templates and tables dropped).
-- GitHub goes through the contents API for folders and download_url for
-- file text, so no branch name is ever needed.

local net = require("mimir.net")

local S = {}

---------------------------------------------------------------- config
-- /etc/mimir/mimir.cfg, plain key=value lines:
--   wiki.<name>=<base url>      e.g. wiki.gtnh=https://wiki.gtnewhorizons.com
--   default_wiki=<name>
--   gh_token=<token>            optional; lifts GitHub's 60 calls/hour limit
--   max_kb=<n>                  biggest page to load (default 192)
--   markdown=off                show READMEs as raw text (default: formatted;
--                               'r' in the reader flips it per page anyway)
S.CFG_PATH = "/etc/mimir/mimir.cfg"
S.cfg = {
  wikis = {
    gtnh = "https://wiki.gtnewhorizons.com",
    wp   = "https://en.wikipedia.org",
  },
  wikiOrder = { "gtnh", "wp" },
  defaultWiki = "gtnh",
  ghToken = nil,
}

function S.loadConfig(path)
  local f = io.open(path or S.CFG_PATH, "r")
  if not f then return false end
  for line in f:lines() do
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    local k, v = line:match("^([^#=][^=]-)%s*=%s*(.+)$")
    if k then
      local wname = k:match("^wiki%.(.+)$")
      if wname then
        if not S.cfg.wikis[wname] then table.insert(S.cfg.wikiOrder, wname) end
        S.cfg.wikis[wname] = v:gsub("/+$", "")
      elseif k == "default_wiki" then S.cfg.defaultWiki = v
      elseif k == "gh_token" then S.cfg.ghToken = v
      elseif k == "max_kb" and tonumber(v) then net.maxBytes = math.floor(tonumber(v) * 1024)
      elseif k == "markdown" then S.cfg.markdown = not (v == "off" or v == "false" or v == "0" or v == "no")
      end
    end
  end
  f:close()
  return true
end

---------------------------------------------------------------- wiki
-- Where a wiki keeps api.php differs (/w/api.php on Wikipedia-style
-- installs, /api.php on others). Probe once per session and remember.
local apiCache = {}

local function apiFor(name)
  local base = S.cfg.wikis[name]
  if not base then return nil, "no wiki called '" .. tostring(name) .. "' (see " .. S.CFG_PATH .. ")" end
  if apiCache[name] then return apiCache[name] end
  if base:match("api%.php$") then apiCache[name] = base; return base end
  local lastWhy
  for _, p in ipairs({ "/w/api.php", "/api.php" }) do
    local url = base .. p
    local v, why = net.getJSON(url .. "?action=query&meta=siteinfo&format=json", nil, { timeout = 15 })
    if type(v) == "table" and v.query then apiCache[name] = url; return url end
    lastWhy = why
  end
  return nil, "couldn't reach " .. base .. " (" .. tostring(lastWhy) .. ")"
end
S.apiFor = apiFor

-- -> { {title=, desc=}, ... }  |  nil, why
function S.wikiSearch(name, query)
  local api, why = apiFor(name)
  if not api then return nil, why end
  local v, err = net.getJSON(api .. "?action=opensearch&format=json&limit=20&namespace=0&search="
    .. net.urlencode(query))
  if not v then return nil, err end
  if type(v) ~= "table" or type(v[2]) ~= "table" then return nil, "odd search reply" end
  local out = {}
  for i, title in ipairs(v[2]) do
    local d = type(v[3]) == "table" and v[3][i]
    out[#out + 1] = { title = title, desc = type(d) == "string" and d or "" }
  end
  return out
end

-- Rough wikitext -> text. Loses templates and tables on purpose: on the
-- GTNH wiki those are mostly recipe boxes that don't survive as text.
function S.cleanWikitext(t)
  t = t:gsub("<!%-%-.-%-%->", "")
  t = t:gsub("<ref[^>]-/>", ""):gsub("<ref.-</ref>", "")
  for _ = 1, 6 do                                  -- nested {{ }} and {| |}
    local before = t
    t = t:gsub("{{[^{}]*}}", ""):gsub("{|[^{}]-|}", "")
    if t == before then break end
  end
  t = t:gsub("%[%[[Ff]ile:[^%[%]]-%]%]", ""):gsub("%[%[[Ii]mage:[^%[%]]-%]%]", "")
  t = t:gsub("%[%[[Cc]ategory:[^%]]-%]%]", "")
  t = t:gsub("%[%[([^%]|]-)|([^%]]-)%]%]", "%2"):gsub("%[%[([^%]]-)%]%]", "%1")
  t = t:gsub("%[https?://%S+%s+([^%]]-)%]", "%1"):gsub("%[(https?://%S+)%]", "%1")
  t = t:gsub("'''", ""):gsub("''", "")
  t = t:gsub("<br%s*/?>", "\n"):gsub("<[^>]->", "")
  t = t:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&")
  t = t:gsub("\n\n\n+", "\n\n")
  return t
end

-- -> text, note  |  nil, why     (note says where the text came from)
function S.wikiPage(name, title)
  local api, why = apiFor(name)
  if not api then return nil, why end
  local q = "?action=query&format=json&prop=extracts&explaintext=1&redirects=1&titles=" .. net.urlencode(title)
  local v, err = net.getJSON(api .. q)
  if v and type(v.query) == "table" and type(v.query.pages) == "table" then
    for id, p in pairs(v.query.pages) do
      if tostring(id) == "-1" or p.missing then return nil, "no page called '" .. title .. "'" end
      if type(p.extract) == "string" and #p.extract > 0 then return p.extract, "plain text" end
    end
  end
  -- No TextExtracts on this wiki (or it returned nothing): use wikitext.
  local w, err2 = net.getJSON(api .. "?action=parse&format=json&prop=wikitext&redirects=1&page="
    .. net.urlencode(title))
  if not w then return nil, err2 or err end
  if type(w.error) == "table" then return nil, tostring(w.error.info or w.error.code) end
  local wt = type(w.parse) == "table" and w.parse.wikitext
  if type(wt) == "table" then wt = wt["*"] end
  if type(wt) ~= "string" then return nil, "page had no text" end
  return S.cleanWikitext(wt), "wikitext, tables and templates removed"
end

---------------------------------------------------------------- github
local function ghHeaders()
  local h = { Accept = "application/vnd.github+json" }
  if S.cfg.ghToken then h.Authorization = "Bearer " .. S.cfg.ghToken end
  return h
end

-- "owner/repo" or a github.com URL -> owner, repo, path
function S.ghParse(s)
  s = tostring(s or ""):gsub("^https?://", ""):gsub("^github%.com/", ""):gsub("/+$", "")
  local owner, repo, rest = s:match("^([%w%-%._]+)/([%w%-%._]+)/?(.*)$")
  if not owner then return nil end
  rest = rest:gsub("^tree/[^/]+/?", ""):gsub("^blob/[^/]+/?", "")
  return owner, repo, rest
end

-- -> { {name=, path=, type="dir"|"file", size=, url=} ... } dirs first
--    or, for a file path, nil, nil, entry
function S.ghList(owner, repo, path)
  local url = ("https://api.github.com/repos/%s/%s/contents/%s"):format(owner, repo, net.pathencode(path or ""))
  local v, err = net.getJSON(url, ghHeaders())
  if not v then
    if tostring(err):find("403", 1, true) or tostring(err):find("rate limit", 1, true) then
      err = err .. " (GitHub allows 60 lookups/hour without a token)"
    end
    return nil, err
  end
  if v.type == "file" then
    return nil, nil, { name = v.name, path = v.path, type = "file", size = v.size, url = v.download_url }
  end
  if type(v) ~= "table" or v[1] == nil and next(v) ~= nil then return nil, "odd reply from GitHub" end
  local out = {}
  for _, e in ipairs(v) do
    out[#out + 1] = { name = e.name, path = e.path, type = e.type == "dir" and "dir" or "file",
                      size = e.size, url = type(e.download_url) == "string" and e.download_url or nil }
  end
  table.sort(out, function(a, b)
    if a.type ~= b.type then return a.type == "dir" end
    return a.name:lower() < b.name:lower()
  end)
  return out
end

-- Raw text of a file (download_url, served from raw.githubusercontent.com:
-- doesn't count against the API limit).
function S.ghFile(entry)
  if not entry.url then return nil, "no download link (submodule or symlink?)" end
  local body, info = net.get(entry.url)
  if not body then return nil, info end
  return body, info.truncated and "cut short: over the size limit" or nil
end

return S
