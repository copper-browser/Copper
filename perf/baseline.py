#!/usr/bin/env python3
"""Launch marks and whole-family memory for one or more builds, ABBA. Runs on the Mac.

    baseline.py launch OUT N  label=APP...    N rounds of launches, arms alternating (ABBA);
                                              pace marks + family memory once settled
    baseline.py visit OUT N label=APP...       N rounds ABBA: visit PERF_VISIT tabs, memory at PERF_AFTER_MIN after
    baseline.py browse OUT N label=APP...      N rounds ABBA: two cross-site hops in each of PERF_BROWSE tabs
    baseline.py session OUT label=APP...      one launch per arm: family memory at launch, idle
                                              1/2/5/10 min (PERF_IDLE_MIN), then after visiting
                                              PERF_VISIT tabs (default 20), per process and per tab

Every launch re-seeds the world from PERF_SEED (a copy of a real session; never cookies).
Rows go to OUT/<phase>.jsonl. WORLD = PERF_WORLD (default p1204).
"""
import json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import perf, family  # noqa: E402

WORLD = os.environ.get("PERF_WORLD", "p1204")
SITE = "http://127.0.0.1:8799/index.html"


def emit(out, phase, row):
    row["loadavg"] = [round(x, 2) for x in os.getloadavg()]
    row["t"] = time.strftime("%H:%M:%S")
    with open(os.path.join(out, phase + ".jsonl"), "a") as f:
        f.write(json.dumps(row) + "\n")
    print(phase, json.dumps(row)[:400], flush=True)


def serve():
    if not os.path.exists(os.path.join(HERE, "site/index.html")):
        subprocess.run([sys.executable, os.path.join(HERE, "site.py")], cwd=HERE, check=True)
    if subprocess.run(["pgrep", "-f", "http.server 8799"], capture_output=True).returncode != 0:
        subprocess.Popen([sys.executable, "-m", "http.server", "8799", "-d", os.path.join(HERE, "site")],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1)


def defaults(label):
    """PERF_DEFAULTS="key -type value; …" for every arm, PERF_DEFAULTS_<label> for one: written into the
    world's settings after the seed (each launch first removes the keys any arm sets)."""
    suite = f"com.collinrijock.copper.test.{WORLD}"
    every = [x for k, v in os.environ.items() if k.startswith("PERF_DEFAULTS_") for x in v.split(";") if x.strip()]
    for item in every:
        subprocess.run(["defaults", "delete", suite, item.split()[0]], capture_output=True)
    mine = os.environ.get("PERF_DEFAULTS", "").split(";") + os.environ.get(f"PERF_DEFAULTS_{label}", "").split(";")
    for item in (x.split() for x in mine if x.strip()):
        subprocess.run(["defaults", "write", suite, *item], check=True)


def start(app, label=None):
    """Quit, re-seed, launch; wait for the socket and for `settled`."""
    perf.quit_world(WORLD)
    # Nothing else may hold the world (a stray instance answers the socket instead).
    assert not perf.pid_of(WORLD), f"another process still holds {WORLD}"
    import shutil
    shutil.rmtree(os.path.join(perf.folder(WORLD), "crashes"), ignore_errors=True)
    os.environ.setdefault("PERF_ACTIVE", SITE)
    so, sys.stdout = sys.stdout, open(os.devnull, "w")
    try:
        perf.seed(WORLD)
    finally:
        sys.stdout = so
    defaults(label)
    sock = os.path.join(perf.folder(WORLD), "bench.sock")
    if os.path.exists(sock):
        os.unlink(sock)
    time.sleep(2)
    flags = ["-n", "-a"] if os.environ.get("FG", "1") == "1" else ["-n", "-g", "-a"]
    extra = ["--env", "SEARCH_HEADLESS=1"] if os.environ.get("PERF_HEADLESS") else []
    # PERF_ENV="K=V K2=V2": more for the app (SEARCH_BW_PATH=… stands in for a Mac with bw installed).
    for kv in os.environ.get("PERF_ENV", "").split():
        extra += ["--env", kv]
    t0 = time.time()
    subprocess.run(["open", *flags, app, "--env", f"SEARCH_PROBE={WORLD}", "--env", "SEARCH_MEASURE=1", *extra], check=True)
    while time.time() - t0 < 60 and not perf.connectable(WORLD):
        time.sleep(0.01)
    pace = {}
    while time.time() - t0 < 30:
        try:
            pace = perf.ask(WORLD, {"do": "pace"}, timeout=5)
        except Exception:
            pace = {}
        if (pace.get("marks") or {}).get("settled"):
            break
        time.sleep(0.1)
    return t0, pace


def marks(pace):
    m = pace.get("marks") or {}
    return {k: m.get(k) for k in ("init", "restored", "window", "dressed", "page.ask", "page.commit", "page.paint", "page.finish", "settled")}


def mem():
    pid = perf.pid_of(WORLD)
    f = family.family(pid) if pid else {}
    try:
        heat = perf.ask(WORLD, {"do": "heat"}, timeout=10).get("tabs", [])
        listed = perf.ask(WORLD, {"do": "pins"}, timeout=10).get("pins", [])
        pins = {p["id"] for p in listed}
        asleep = sum(1 for p in listed if p.get("asleep"))
    except Exception:
        heat, pins, asleep = [], set(), None
    tabs = [{"mb": t.get("mb"), "pid": t.get("pid"), "title": (t.get("title") or "")[:40],
             "pin": (t.get("id") or "")[:8].lower() in pins} for t in heat]
    return {"total_mb": f.get("total_mb"), "by_kind": f.get("by_kind"), "count": f.get("count"),
            "procs": f.get("procs"), "tabs": tabs,
            "pins_mb": sum(t["mb"] or 0 for t in tabs if t["pin"]), "pins_asleep": asleep, "built": len(tabs)}


def arms(argv):
    return [(a.split("=", 1)[0], os.path.abspath(os.path.expanduser(a.split("=", 1)[1]))) for a in argv]


def launches(out, n, arms_):
    for r in range(n):
        for label, app in (arms_ if r % 2 == 0 else arms_[::-1]):
            _, pace = start(app, label)
            time.sleep(3)
            m = mem()
            emit(out, "launch", {"arm": label, "round": r, "marks": marks(pace), "launchBusy": pace.get("launchBusy"),
                                 "total_mb": m["total_mb"], "by_kind": m["by_kind"], "count": m["count"],
                                 "pins_mb": m["pins_mb"], "built": m["built"]})
    perf.quit_world(WORLD)


def session(out, arms_):
    idle = [float(x) for x in os.environ.get("PERF_IDLE_MIN", "1,2,5,10").split(",")]
    visit = int(os.environ.get("PERF_VISIT", "20"))
    for label, app in arms_:
        t0, pace = start(app, label)
        time.sleep(5)
        emit(out, "session", {"arm": label, "at": "launch", "marks": marks(pace), **mem()})
        for minute in idle:
            time.sleep(max(0, t0 + minute * 60 - time.time()))
            emit(out, "session", {"arm": label, "at": f"idle{minute:g}m", **mem()})
        if visit:
            so, sys.stdout = sys.stdout, open(os.devnull, "w")
            try:
                rows = perf.tabs(WORLD, 1, visit, settle=4.0)
            finally:
                sys.stdout = so
            time.sleep(5)
            emit(out, "session", {"arm": label, "at": f"visited{visit}", "visits": rows, **mem()})
        perf.quit_world(WORLD)


def visit(out, rounds, arms_):
    """ABBA: launch, settle 60 s, visit PERF_VISIT tabs, then family memory at PERF_AFTER_MIN minutes after."""
    after = [float(x) for x in os.environ.get("PERF_AFTER_MIN", "1,3,6,8").split(",")]
    n = int(os.environ.get("PERF_VISIT", "20"))
    for r in range(rounds):
        for label, app in (arms_ if r % 2 == 0 else arms_[::-1]):
            start(app, label)
            time.sleep(60)
            emit(out, "visit", {"arm": label, "round": r, "at": "before", **mem()})
            so, sys.stdout = sys.stdout, open(os.devnull, "w")
            try:
                perf.tabs(WORLD, 1, n, settle=4.0)
            finally:
                sys.stdout = so
            t0 = time.time()
            for minute in after:
                time.sleep(max(0, t0 + minute * 60 - time.time()))
                emit(out, "visit", {"arm": label, "round": r, "at": f"+{minute:g}m", **mem()})
            perf.quit_world(WORLD)


HOPS = ["https://en.wikipedia.org/wiki/Copper", "https://news.ycombinator.com/", "https://www.bbc.com/news",
        "https://developer.apple.com/documentation/webkit", "https://github.com/copper-browser/Copper"]


def browse(out, rounds, arms_):
    """ABBA: launch, settle 60 s, then in each of PERF_BROWSE tabs (default 8) follow two cross-site hops
    (a page left for another site stays alive in the back/forward cache), back to the first tab, and
    family memory at PERF_AFTER_MIN minutes after."""
    after = [float(x) for x in os.environ.get("PERF_AFTER_MIN", "1,4").split(",")]
    n = int(os.environ.get("PERF_BROWSE", "8"))
    for r in range(rounds):
        for label, app in (arms_ if r % 2 == 0 else arms_[::-1]):
            start(app, label)
            time.sleep(60)
            listing = perf.ask(WORLD, {"do": "tabs"}).get("tabs", [])
            first = next(t for t in listing if t.get("active"))
            ids = [t["id"] for t in listing if t.get("space") == first.get("space") and not t.get("pin") and t["id"] != first["id"]][:n]
            emit(out, "browse", {"arm": label, "round": r, "at": "before", **mem()})
            for i, tid in enumerate(ids):
                perf.ask(WORLD, {"do": "select", "id": tid})
                perf.ask(WORLD, {"do": "wait", "id": tid, "seconds": 15}, timeout=25)
                for k in range(2):
                    perf.ask(WORLD, {"do": "go", "id": tid, "url": HOPS[(i + k) % len(HOPS)]})
                    time.sleep(0.5)
                    perf.ask(WORLD, {"do": "wait", "id": tid, "seconds": 15}, timeout=25)
                    time.sleep(1)
            perf.ask(WORLD, {"do": "select", "id": first["id"]})
            t0 = time.time()
            emit(out, "browse", {"arm": label, "round": r, "at": "+0m", **mem()})
            for minute in after:
                time.sleep(max(0, t0 + minute * 60 - time.time()))
                emit(out, "browse", {"arm": label, "round": r, "at": f"+{minute:g}m", **mem()})
            perf.quit_world(WORLD)


def main(argv):
    serve()
    verb, out = argv[0], os.path.expanduser(argv[1])
    os.makedirs(out, exist_ok=True)
    if verb == "launch":
        launches(out, int(argv[2]), arms(argv[3:]))
    elif verb == "browse":
        browse(out, int(argv[2]), arms(argv[3:]))
    elif verb == "visit":
        visit(out, int(argv[2]), arms(argv[3:]))
    elif verb == "session":
        session(out, arms(argv[2:]))


if __name__ == "__main__":
    main(sys.argv[1:])
