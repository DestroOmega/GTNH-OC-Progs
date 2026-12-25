#!/usr/bin/env python3
"""
run_all.py - run every test in _tests with the arguments each one needs.
Written by Claude (Opus 5.5, Anthropic), directed by DestroOmega.

    cd _tests
    python run_all.py            (needs: pip install lupa)

Several tests take a node type, a file path or a mode. Run without them,
they "fail" in ways that look like real bugs, so this lists them all.
The Bifrost tests sign a throwaway copy of the repo with a throwaway key;
your real signing key is never touched.
"""
import os, re, secrets, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

PLAIN = [
    ["test_gtsensor.lua"], ["test_capmaint.lua"], ["test_mimir.lua"], ["test_netout.lua"], ["test_md.lua"], ["test_asgard_status.lua"], ["test_muninn.lua"], ["test_courier.lua"], ["test_holo.lua"],
    ["test_colossus.lua", "../Colossus"], ["test_ui.lua", "../Colossus"],
    ["test_peaking.lua", "../Colossus"], ["test_backup.lua", "../Colossus"], ["test_splash.lua", "../Colossus"], ["test_skala.lua", "../Skala"],
    ["test_skala_ui.lua", "../Skala"], ["test_skala_exit.lua", "../Skala"],
    ["test_vulcan.lua", "../Vulcan/vulcan.lua"], ["test_vulcan.lua", "../Vulcan/vulcan.lua", "hard"],
    ["test_nodes.lua", "icarus", "../Icarus/lce.lua"], ["test_nodes.lua", "prom", "../Prometheus/reactor.lua"],
]
PLAIN += [["test_colossus_control.lua", "../Colossus", m] for m in ("tick", "alerts", "emerg")]
PLAIN += [["test_colossus_bifrost.lua", "../Colossus", m] for m in ("comms", "control", "exit")]
for node, path in (("skala", "../Skala"), ("vulcan", "../Vulcan/vulcan.lua"), ("icarus", "../Icarus/lce.lua")):
    PLAIN += [["test_nodes_bifrost.lua", node, path, m] for m in ("exit", "resume")]
BIFROST = ["test_bifrost.lua", "test_bifrost_run.lua", "test_bifrost_service.lua"]


def run(args, env=None):
    r = subprocess.run([sys.executable, "runlua.py", "."] + args, cwd=HERE, env=env,
                       capture_output=True, text=True, timeout=600)
    out = r.stdout + r.stderr
    p = len(re.findall(r"^PASS", out, re.M))
    if args[0] == "test_skala_ui.lua" and re.search(r"exit:\s+true", out):
        p = 1   # a smoke test: it passes by drawing the UI without crashing
    f = re.findall(r"^FAIL.*$", out, re.M)
    if "LUA ERROR" in out or "Traceback" in out:
        f.append("crashed: " + (re.search(r"(LUA ERROR.*|Traceback.*)", out).group(1)))
    if p == 0 and not f:
        f.append("no checks ran")
    return p, f


def main():
    total_f = 0
    for args in PLAIN:
        p, f = run(args)
        total_f += len(f)
        print(("ok  " if not f else "FAIL") + f"  {p:3d} passed  " + " ".join(args))
        for line in f: print("        " + line)
    key = secrets.token_hex(32)
    tmp = tempfile.mkdtemp(prefix="gtnh-oc-tests-")
    keyfile = os.path.join(tmp, "testkey")
    open(keyfile, "w").write(key)
    env = dict(os.environ, GTNH_OC_KEY=keyfile)
    try:
        for t in BIFROST:
            copy = os.path.join(tmp, "repo-" + t)
            shutil.copytree(REPO, copy, ignore=shutil.ignore_patterns(".git"))
            for gone in ("tools/release-state.json", "manifest.lua"):
                if os.path.exists(os.path.join(copy, gone)): os.remove(os.path.join(copy, gone))
            subprocess.run([sys.executable, "tools/release.py"], cwd=copy, env=env,
                           capture_output=True, check=True)
            p, f = run([t, copy, os.path.join(tmp, "root-" + t), key], env)
            total_f += len(f)
            print(("ok  " if not f else "FAIL") + f"  {p:3d} passed  {t}")
            for line in f: print("        " + line)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("\nall passed" if total_f == 0 else f"\n{total_f} failure(s)")
    sys.exit(1 if total_f else 0)


if __name__ == "__main__":
    main()
