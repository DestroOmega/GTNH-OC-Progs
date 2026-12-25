-- test_md.lua : Mimir's Markdown renderer (mimir/md.lua).
-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
--   python runlua.py . test_md.lua
package.path = "../Mimir/lib/?.lua;" .. package.path
local md = require("mimir.md")
local results = {}
local function check(n, c) results[#results + 1] = (c and "PASS " or "FAIL ") .. n end

local function find(p, text)              -- first line containing text
  for i, l in ipairs(p.lines) do if l:find(text, 1, true) then return i, l end end
end
local function spanText(p, i, kind)       -- all span texts of one kind on line i
  local t = {}
  for _, s in ipairs(p.spans[i] or {}) do if s[3] == kind then t[#t + 1] = p.lines[i]:sub(s[1], s[2]) end end
  return table.concat(t, "|")
end

---------------------------------------------------------------- blocks
local p = md.render([[
---
front: matter
---
# Big Title
Para with **bold**, *em*, `code` and snake_case_word.

Under Two
---------

### Small
- one
- [ ] open
- [x] done
  - nested
1. first
2. second

> quote **here**
> > deeper

```lua
  keep   spacing
```

    indented code

***
]], 60)
check("front matter hidden", not find(p, "front: matter"))
local h = find(p, "Big Title")
check("h1: text, kind, underline", h and p.kinds[h] == "h1" and p.lines[h + 1]:find("^═") and p.kinds[h + 1] == "h1")
local para = find(p, "Para with")
check("inline markers removed", p.lines[para] == "Para with bold, em, code and snake_case_word.")
check("inline spans", spanText(p, para, "bold") == "bold" and spanText(p, para, "em") == "em" and spanText(p, para, "code") == "code")
local s2 = find(p, "Under Two")
check("setext h2", s2 and p.kinds[s2] == "h2" and p.lines[s2 + 1]:find("^─"))
check("h3 has no underline", p.kinds[find(p, "Small")] == "h3" and not p.lines[find(p, "Small") + 1]:find("─"))
check("bullets", find(p, "\u{2022} one") ~= nil)
check("task boxes", find(p, "\u{2610} open") and find(p, "\u{2611} done"))
check("nested bullet indented", select(2, find(p, "nested")) == "  \u{25E6} nested")
check("ordered list keeps numbers", find(p, "1. first") and find(p, "2. second"))
local q = find(p, "quote here")
check("quote bar and kind", p.lines[q] == "\u{2502} quote here" and p.kinds[q] == "quote")
check("nested quote", select(2, find(p, "deeper")) == "\u{2502} \u{2502} deeper")
local c = find(p, "keep   spacing")
check("fenced code keeps spacing", c and p.kinds[c] == "code" and p.lines[c] == "  keep   spacing")
local ic = find(p, "indented code")
check("indented code", ic and p.kinds[ic] == "code" and p.lines[ic] == "indented code")
local r = #p.lines
check("rule spans the width", p.kinds[r] == "rule" and utf8.len(p.lines[r]) == 60)
check("anchors", p.anchors["big-title"] == h and p.anchors["under-two"] == s2)

---------------------------------------------------------------- tables
local t = md.render("| Name | Qty |\n|:--|--:|\n| Iron | 5 |\n| Gold `Au` | 120 |\n", 40)
check("table header", t.kinds[1] == "th" and t.lines[1] == "Name    \u{2502} Qty")
check("table separator", t.lines[2] == ("\u{2500}"):rep(8) .. "\u{253C}" .. ("\u{2500}"):rep(4))
check("table right-aligns", t.lines[3] == "Iron    \u{2502}   5")
check("table cell formatting", spanText(t, 4, "code") == "Au")
local wide = md.render("| A | B |\n|---|---|\n| " .. ("x"):rep(30) .. " | " .. ("y"):rep(30) .. " |\n", 40)
check("too-wide table becomes cards", wide.lines[1]:find("^A: x+") and spanText(wide, 1, "bold") == "A:")
local blankHead = md.render("| Cmd | |\n|---|---|\n| " .. ("x"):rep(30) .. " | " .. ("y"):rep(30) .. " |\n", 40)
check("blank header: no 'col 2' label", find(blankHead, "col 2") == nil and find(blankHead, "yyyy") ~= nil)

---------------------------------------------------------------- links
local L = md.render([=[
See [docs](docs/a.md), <https://x.org/auto>, https://bare.example/p.
[![badge](https://img/x.svg)](https://ci.example)
Ref [Asgard][asg] and [Bifrost] and [same]().
<a href="https://html.example">html link</a> and [https://inside.example](https://outer.example)

[asg]: Asgard/README.md
[bifrost]: https://example.com/bifrost
]=], 80)
local urls = {}
for i, l in ipairs(L.links) do urls[i] = l.url end
check("links numbered in order", table.concat(urls, " ") ==
  "docs/a.md https://x.org/auto https://bare.example/p https://ci.example Asgard/README.md https://example.com/bifrost https://html.example https://outer.example")
check("bare URL drops trailing period", urls[3] == "https://bare.example/p")
check("superscript number after link", find(L, "docs\u{00B9}") ~= nil)
check("image shown as [img: alt]", find(L, "[img: badge]") ~= nil)
check("reference lines not shown", find(L, "[asg]:") == nil)
check("no link inside link text", #L.links == 8)
check("empty () is not a link", find(L, "same") ~= nil)

---------------------------------------------------------------- entities and HTML
local E = md.render("a &amp; b &lt;c&gt; &#x41; &#99999999; &copy; <br> next <!-- hidden --> <b>bold</b>", 80)
check("entities decoded, bad one replaced", E.lines[1] == "a & b <c> A ? \u{00A9}")
check("<br> breaks the line, comment and tags dropped", E.lines[2] == "next bold")

---------------------------------------------------------------- resolve
local base = { owner = "o", repo = "r", dir = "Skala" }
local function res(href) return table.concat({ md.resolve(href, base) }, " ") end
check("resolve: relative file", res("README.md") == "gh o/r Skala/README.md")
check("resolve: ../", res("../Colossus/x.lua#L5") == "gh o/r Colossus/x.lua")
check("resolve: repo-absolute", res("/tools/release.py") == "gh o/r tools/release.py")
check("resolve: anchor", res("#How-Updates") == "anchor how-updates")
check("resolve: github blob URL", res("https://github.com/A/B/blob/main/x/y.md") == "gh A/B x/y.md")
check("resolve: github repo URL", res("https://github.com/A/B") == "gh A/B ")
check("resolve: other URL", res("https://wiki.gtnewhorizons.com/wiki/X") == "url https://wiki.gtnewhorizons.com/wiki/X")
check("resolve: mailto refused", res("mailto:a@b.c"):find("^none") ~= nil)

---------------------------------------------------------------- never wider than the screen, never crashes
math.randomseed(4242)
local bits = { "*", "**", "_", "`", "```", "~~", "[", "]", "(", ")", "![", "<", ">", "&", "&#99999999;", "|", "-", "---",
  "#", "\n", "\n\n", "    ", "1. ", "- ", "> ", "http://x.y/z", "<br>", "\\", "word", "\u{00E9}", "\u{65E5}\u{672C}",
  "\t", "[x] ", ":-:", "[r]: u", "<!--", "-->", "===" }
local bad = 0
for _ = 1, 1500 do
  local d = {}
  for k = 1, math.random(1, 60) do d[k] = bits[math.random(#bits)] end
  local w = math.random(20, 100)
  local ok, pg = pcall(md.render, table.concat(d), w)
  if not ok then bad = bad + 1 else
    for i, l in ipairs(pg.lines) do
      if not utf8.len(l) or utf8.len(l) > w then bad = bad + 1; break end
      for _, s in ipairs(pg.spans[i] or {}) do if s[1] < 1 or s[2] > #l or s[1] > s[2] then bad = bad + 1; break end end
    end
  end
end
check("fuzz: 1500 random documents, no crash / overflow / bad span", bad == 0)

---------------------------------------------------------------- speed on hostile input
local slow = {}
for name, doc in pairs({ brackets = ("["):rep(20000), stars = ("a *"):rep(7000),
                         unders = ("a _b"):rep(5000), parens = ("[a]("):rep(5000), tildes = ("~~a "):rep(5000) }) do
  local t0 = os.clock(); md.render(doc, 80)
  if os.clock() - t0 > 0.25 then slow[#slow + 1] = name end
end
check("no quadratic blow-up on 20 KB of unmatched markers (" .. table.concat(slow, ",") .. ")", #slow == 0)

local fails = 0
for _, line in ipairs(results) do print(line); if line:find("^FAIL") then fails = fails + 1 end end
print(("%d checks, %d failed"):format(#results, fails))
