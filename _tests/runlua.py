# Desktop test runner for the _tests folder (needs: pip install lupa).
# Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.
#   python runlua.py . test_skala.lua ../Skala
# Runs a Lua 5.3 script via lupa: runlua.py <cwd> <script> [args...]
# Exposes PYFS (real-disk helpers) and PYSH (run a shell command) for tests.
import sys, os, shutil, subprocess, lupa.lua53 as L
os.chdir(sys.argv[1])
rt = L.LuaRuntime(unpack_returned_tuples=True)
g = rt.globals()
def _list(p):
    try: names = sorted(os.listdir(p))
    except OSError: return rt.table()
    return rt.table(*[n + ("/" if os.path.isdir(os.path.join(p, n)) else "") for n in names])
def _remove(p):
    if os.path.isdir(p): shutil.rmtree(p, ignore_errors=True)
    elif os.path.exists(p): os.remove(p)
    return True
g.PYFS = rt.table_from({
    "exists": lambda p: os.path.exists(p), "isdir": lambda p: os.path.isdir(p),
    "mkdir": lambda p: (os.makedirs(p, exist_ok=True), True)[1], "remove": _remove, "list": _list})
g.PYSH = lambda c: subprocess.call(c, shell=True)
rt.execute("arg = {}")
for i, a in enumerate(sys.argv[3:], 1):
    g.arg[i] = a
g.arg[0] = sys.argv[2]
try:
    rt.execute("dofile(arg[0])")
except Exception as e:
    print("LUA ERROR:", e); sys.exit(1)
