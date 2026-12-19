#!/usr/bin/env python3
"""
release.py - sign and publish a GTNH-OC-Progs release for Asgard/Bifrost.
Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.

    python tools/release.py keygen     make the signing key (once)
    python tools/release.py            build manifest.lua + dist/bifrost-boot.lua
    python tools/release.py --major colossus [more names]
                                       same, but those packages go up a
                                       major version (6.3 -> 7.0)
    python tools/release.py check      re-verify manifest.lua against the files

Then commit and push with GitHub Desktop. Asgard picks the release up on its
next check (every 30 minutes, or `rc asgard check` in game).

The key lives OUTSIDE the repo, in your user folder:
    %USERPROFILE%\\.gtnh-oc-progs\\signing.key
Every OC box needs the same key once:  bifrost key <the 64 hex characters>

Versioning is automatic: a package's version goes up by one whenever any of
its files (or its definition in packages.json) changes. Packages you didn't
touch keep their number, so their boxes don't update.

Two numbers per package:
  ver    plain counter Bifrost compares to decide "is this newer?" (never
         changes meaning, so older boxes keep updating correctly)
  label  what people read, "major.minor": minor goes up on its own with
         every change, major only when you say --major. Shown on screens.
"""
import hashlib, hmac, json, os, re, secrets, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLS = os.path.join(ROOT, "tools")
PACKAGES = os.path.join(TOOLS, "packages.json")
STATE = os.path.join(TOOLS, "release-state.json")   # committed: versions so far
MANIFEST = os.path.join(ROOT, "manifest.lua")
BOOT = os.path.join(ROOT, "dist", "bifrost-boot.lua")
KEY_DIR = os.path.join(os.path.expanduser("~"), ".gtnh-oc-progs")
KEY_FILE = os.environ.get("GTNH_OC_KEY") or os.path.join(KEY_DIR, "signing.key")


def read_norm(rel):
    """File bytes with Windows line endings turned into \\n, the way GitHub
    stores and serves them (see .gitattributes)."""
    with open(os.path.join(ROOT, rel), "rb") as f:
        return f.read().replace(b"\r\n", b"\n")


def load_key():
    if not os.path.exists(KEY_FILE):
        sys.exit(f"No signing key at {KEY_FILE}\nRun:  python tools/release.py keygen")
    hexkey = open(KEY_FILE).read().strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", hexkey):
        sys.exit(f"{KEY_FILE} doesn't hold a 64-character hex key")
    return bytes.fromhex(hexkey)


# ---- Lua literal writer (deterministic, so the signature is stable) ----
IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
LUA_KEYWORDS = {"and", "break", "do", "else", "elseif", "end", "false", "for", "function",
                "goto", "if", "in", "local", "nil", "not", "or", "repeat", "return", "then",
                "true", "until", "while"}


def lua(v, ind=0):
    pad = "  " * (ind + 1)
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return repr(v)
    if isinstance(v, str):
        out = ['"']
        for ch in v:
            o = ord(ch)
            if ch == '"': out.append('\\"')
            elif ch == "\\": out.append("\\\\")
            elif ch == "\n": out.append("\\n")
            elif o < 32 or o == 127: out.append("\\%03d" % o)
            else: out.append(ch)
        out.append('"')
        return "".join(out)
    if isinstance(v, list):
        if not v:
            return "{}"
        return "{\n" + ",\n".join(pad + lua(x, ind + 1) for x in v) + "\n" + "  " * ind + "}"
    if isinstance(v, dict):
        if not v:
            return "{}"
        items = []
        for k in sorted(v):
            key = k if IDENT.match(k) and k not in LUA_KEYWORDS else "[" + lua(k) + "]"
            items.append(pad + key + " = " + lua(v[k], ind + 1))
        return "{\n" + ",\n".join(items) + "\n" + "  " * ind + "}"
    raise TypeError(f"can't write {type(v)} as Lua")


def build_packages():
    with open(PACKAGES, encoding="utf-8") as f:
        defs = json.load(f)
    defs.pop("_about", None)
    pk = {}
    for name, d in defs.items():
        files = []
        for fd in d["files"]:
            data = read_norm(fd["src"])
            files.append({"src": fd["src"], "dst": fd["dst"],
                          "sha": hashlib.sha256(data).hexdigest(), "size": len(data)})
        p = {k: v for k, v in d.items() if k != "files"}
        p["files"] = files
        pk[name] = p
    # every package's dependencies must exist
    for name, p in pk.items():
        for dep in p.get("needs", []):
            if dep not in pk:
                sys.exit(f"{name} needs '{dep}', which isn't defined")
    return pk


def digest(p):
    return hashlib.sha256(json.dumps(p, sort_keys=True).encode()).hexdigest()


def bundle_boot():
    """dist/bifrost-boot.lua: Bifrost's libraries in ONE file, for the first
    install on a box (wget it on the Asgard box, carry it on a floppy to the
    others)."""
    mods = [("bifrost.sha256", "sha256"), ("bifrost.util", "util"), ("bifrost.proto", "proto"),
            ("bifrost.core", "core"), ("bifrost.hook", "hook"), ("bifrost.cli", "cli")]
    parts = ["-- ============================================================",
             "-- bifrost-boot.lua  —  first-time Bifrost installer (GENERATED by",
             "-- tools/release.py — edit Bifrost/lib/bifrost/*.lua, not this file).",
             "-- Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.",
             "--",
             "--   bifrost-boot <package>             install from Asgard on the network",
             "--   bifrost-boot asgard --github       on the Asgard box, the very first time",
             "-- ============================================================",
             "local MODS = {}"]
    for modname, short in mods:
        src = read_norm(f"Bifrost/lib/bifrost/{short}.lua").decode("utf-8")
        level = 0
        while ("]" + "=" * level + "]") in src:
            level += 1
        eq = "=" * level
        parts.append(f'MODS["{modname}"] = [{eq}[\n{src}]{eq}]')
    parts.append(r'''
for name, src in pairs(MODS) do
  package.loaded[name] = nil
  package.preload[name] = function(...) return assert(load(src, "=" .. name))(...) end
end
local U = require("bifrost.util")
local cli = require("bifrost.cli")
local args = { ... }
if not args[1] then
  print("usage: bifrost-boot <package> [--github]   e.g. bifrost-boot skala")
  return
end
if not U.loadKey() then
  io.write("Signing key (64 hex characters, from tools/release.py keygen): ")
  -- Masked: the key doesn't stay on screen (or in screenshots).
  local okT, term = pcall(require, "term")
  local k
  if okT and term.read then
    k = term.read(nil, false, nil, "*")
    io.write("\n")
  else
    k = io.read("l")
  end
  if type(k) == "string" then k = k:gsub("[\r\n]", "") end
  if not (k and cli.key(k:match("^%s*(.-)%s*$"))) then return end
end
if cli.main("install", table.unpack(args)) then
  print("done.")
end
''')
    return ("\n".join(parts)).encode("utf-8")


def cmd_keygen():
    if os.path.exists(KEY_FILE):
        print(f"A key already exists at {KEY_FILE} — not overwriting it.")
        print("(Replacing it means re-entering the new key on every OC box.)")
    else:
        os.makedirs(KEY_DIR, exist_ok=True)
        with open(KEY_FILE, "w") as f:
            f.write(secrets.token_hex(32) + "\n")
        print(f"New signing key written to {KEY_FILE}")
    print("\nOn every OC box, once:\n  bifrost key " + open(KEY_FILE).read().strip())
    print("\nKeep it out of the repo (it is .gitignored, and stored outside it).")


def cmd_build(major_for=()):
    key = load_key()
    pk = build_packages()
    state = {"release": 0, "packages": {}}
    if os.path.exists(STATE):
        with open(STATE) as f:
            state = json.load(f)
    changed = []
    unknown = [n for n in major_for if n not in pk]
    if unknown:
        sys.exit("--major: no package called " + ", ".join(unknown))
    for name, p in pk.items():
        old = state["packages"].get(name)
        d = digest(p)
        if old is None:
            ver, major, minor = 1, 1, 0
            changed.append(f"{name} 1.0 (new)")
        else:
            # Packages from before labels existed start from "<ver>.0".
            major = old.get("major", old["ver"])
            minor = old.get("minor", 0)
            ver = old["ver"]
            if old["digest"] != d:
                ver += 1
                was = f"{major}.{minor}"
                if name in major_for: major, minor = major + 1, 0
                else: minor += 1
                changed.append(f"{name} {was} -> {major}.{minor}")
            elif name in major_for:
                print(f"note: {name} has no changes, so --major does nothing for it")
        p["ver"] = ver
        p["label"] = f"{major}.{minor}"
        state["packages"][name] = {"ver": ver, "digest": d, "major": major, "minor": minor}
    for gone in set(state["packages"]) - set(pk):
        del state["packages"][gone]
        changed.append(f"{gone} removed")
    if not changed and os.path.exists(MANIFEST):
        print(f"Nothing changed — release {state['release']} stays as is.")
        return
    state["release"] += 1
    body = lua({"release": state["release"], "packages": pk}) + "\n"
    sig = hmac.new(key, body.encode("utf-8"), hashlib.sha256).hexdigest()
    with open(MANIFEST, "wb") as f:
        f.write(("--HMAC " + sig + "\n" + body).encode("utf-8"))
    with open(STATE, "w") as f:
        json.dump(state, f, indent=2, sort_keys=True)
        f.write("\n")
    os.makedirs(os.path.dirname(BOOT), exist_ok=True)
    with open(BOOT, "wb") as f:
        f.write(bundle_boot())
    print(f"Release {state['release']} signed:")
    for c in changed:
        print("  " + c)
    print("\nNow commit and push (manifest.lua, tools/release-state.json, dist/ and the changed files).")


def cmd_check():
    key = load_key()
    text = open(MANIFEST, "rb").read().decode("utf-8")
    m = re.match(r"--HMAC ([0-9a-f]{64})\n(.*)\Z", text, re.S)
    if not m:
        sys.exit("manifest.lua isn't signed")
    if not hmac.compare_digest(m.group(1), hmac.new(key, m.group(2).encode(), hashlib.sha256).hexdigest()):
        sys.exit("SIGNATURE DOES NOT MATCH this key")
    bad = 0
    for sha, src in re.findall(r'sha = "([0-9a-f]{64})",\s*size = \d+,\s*src = "([^"]+)"', m.group(2)):
        if hashlib.sha256(read_norm(src)).hexdigest() != sha:
            print("changed since signing: " + src)
            bad += 1
    print("signature OK; " + ("all files match" if not bad else f"{bad} file(s) changed — run a new build"))


if __name__ == "__main__":
    args = sys.argv[1:]
    if args and args[0] == "--major":
        if len(args) < 2: sys.exit("--major needs at least one package name")
        cmd_build(tuple(args[1:]))
    else:
        cmd = args[0] if args else "build"
        {"keygen": cmd_keygen, "build": cmd_build, "check": cmd_check}.get(
            cmd, lambda: sys.exit(__doc__))()
