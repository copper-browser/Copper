#!/usr/bin/env python3
"""A 500-tab, 12-space world, and the timings that matter with that many tabs.

    manytabs.py seed WORLD                 write the world: 500 tabs over 12 spaces, 8 pins
                                           (YouTube, Slack, X, Gmail…), folders, 50,000 history rows
    manytabs.py run OUT ROUNDS label=APP…  ROUNDS rounds, arms alternating ABBA, then the report; each round launches
                                           every arm once into a fresh copy of the world and times:
                                           launch, idle CPU + memory, space switches (first visit
                                           and back again), tab switches, ⌘F on a long page,
                                           ⌘K tab search and ⌘T suggestions, typed letter by letter
    manytabs.py report OUT                 medians (min–max) per arm and category, as Markdown

Synthetic and deterministic (no one's real session), so anyone can rerun it.
Main-thread numbers are `bench pace` (busy = summed run-loop passes, longest
pass), from just before the action to SETTLE seconds after (keys: ~0.8 s, as `bench key`
answers 0.5 s after the press). Only whole sessions are written. Runs on the Mac.
"""
import json, os, random, shutil, statistics, subprocess, sys, time, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import perf, family  # noqa: E402

SITE = "http://127.0.0.1:8799"
SETTLE = 1.0

HOSTS = [  # (host, title stem, paths) — a heavy, realistic mix
    ("www.youtube.com", "YouTube", ["watch?v=%s"]), ("app.slack.com", "Slack", ["client/T0%s"]),
    ("x.com", "X", ["home", "i/status/%s"]), ("mail.google.com", "Gmail", ["mail/u/0/#inbox/%s"]),
    ("github.com", "GitHub", ["copper-browser/Copper/pull/%s", "issues/%s"]),
    ("docs.google.com", "Google Docs", ["document/d/%s/edit"]), ("www.notion.so", "Notion", ["page-%s"]),
    ("www.figma.com", "Figma", ["file/%s"]), ("linear.app", "Linear", ["team/issue/%s"]),
    ("en.wikipedia.org", "Wikipedia", ["wiki/Article_%s"]), ("www.reddit.com", "Reddit", ["r/programming/comments/%s"]),
    ("news.ycombinator.com", "Hacker News", ["item?id=%s"]), ("www.amazon.com", "Amazon", ["dp/B0%s"]),
    ("calendar.google.com", "Google Calendar", ["calendar/u/0/r/week/%s"]), ("www.linkedin.com", "LinkedIn", ["feed/update/%s"]),
    ("stackoverflow.com", "Stack Overflow", ["questions/%s"]), ("developer.apple.com", "Apple Developer", ["documentation/%s"]),
    ("chatgpt.com", "ChatGPT", ["c/%s"]), ("claude.ai", "Claude", ["chat/%s"]), ("www.nytimes.com", "NYTimes", ["2026/12/%s.html"]),
]
WORDS = ("launch plan design review budget roadmap notes sprint hiring metrics invoice travel recipe music "
         "workout solar thermal battery policy deploy incident chart pitch draft research paper video").split()
SPACES = ["Work", "Casual", "Projects", "Research", "Home", "Media", "Travel", "Reading", "Shopping", "Archive", "Side", "Inbox"]
SIZES = [120, 80, 60, 50, 40, 35, 30, 25, 20, 15, 15, 10]  # 500 loose tabs, uneven as real spaces are
PINS = [("Y", "www.youtube.com", "watch?v=pin"), ("S", "app.slack.com", "client/T0PIN"), ("X", "x.com", "home"),
        ("G", "mail.google.com", "mail/u/0/#inbox"), ("H", "github.com", ""), ("C", "calendar.google.com", "calendar/u/0/r"),
        ("N", "www.notion.so", ""), ("F", "www.figma.com", "files")]


def page(rng, i):
    host, stem, paths = HOSTS[i % len(HOSTS)] if rng.random() < 0.6 else rng.choice(HOSTS)
    token = f"{rng.randrange(16**8):08x}"
    title = f"{' '.join(rng.sample(WORDS, 3)).title()} - {stem}"
    return f"https://{host}/" + rng.choice(paths).replace("%s", token), title


def seed(world):
    rng = random.Random(1206)
    dest = perf.folder(world)
    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(dest)
    now = time.time()
    spaces, groups, tabs = [], [], []
    for n, (name, size) in enumerate(zip(SPACES, SIZES)):
        sid = str(uuid.UUID(int=rng.getrandbits(128))).upper()
        spaces.append({"id": sid, "name": name, "hue": round(n / len(SPACES), 3)})
        # Two or three folders a space, each with a couple of sub-folders (Arc's nesting).
        leaves = []
        for f in range(2 + n % 2):
            top = {"id": str(uuid.UUID(int=rng.getrandbits(128))).upper(), "name": f"{name} {WORDS[(n + f) % len(WORDS)].title()}",
                   "space": sid, "hue": round(rng.random(), 2), "collapsed": f > 0}
            groups.append(top)
            leaves.append(top["id"])
            for c in range(2):
                sub = {"id": str(uuid.UUID(int=rng.getrandbits(128))).upper(), "name": f"{top['name']} › {WORDS[(n + f + c + 5) % len(WORDS)].title()}",
                       "hue": top["hue"], "collapsed": c == 1}
                groups.append(sub)
                leaves.append(sub["id"])
        for i in range(size):
            url, title = page(rng, len(tabs))
            saved = i < size * 0.6  # 60% kept (Saved), most of those in a folder; the rest Today
            # Today's rows seen in the last 12 h: older ones the 24 h archive would sweep at launch.
            seen = now - rng.random() * (30 * 86400 if saved else 12 * 3600)
            tab = {"space": sid, "url": url, "title": title, "seen": seen, "saved": saved}
            if tab["saved"]:
                if rng.random() < 0.8:
                    tab["group"] = rng.choice(leaves)
            tabs.append(tab)
    pins = [{"pin": letter, "space": spaces[0]["id"], "url": f"https://{host}/{path}", "title": host, "seen": now} for letter, host, path in PINS]
    # The restored tab: a local page in the first space's Today, so a launch measures the browser.
    first_today = next(t for t in tabs if t["space"] == spaces[0]["id"] and not t["saved"])
    first_today.update(active=True, url=f"{SITE}/index.html", title="Perf page")
    session = {"space": spaces[0]["id"], "spaces": spaces, "pins": pins, "active": 1, "tabs": pins + tabs}
    json.dump(session, open(os.path.join(dest, "session.json"), "w"))
    json.dump({"groups": groups}, open(os.path.join(dest, "groups.json"), "w"))
    # 50,000 visits, ~49,000 distinct places: what ⌘T ranks against (`last` is seconds since 2001).
    epoch2001 = 978307200
    history = []
    for i in range(int(os.environ.get("PERF_HISTORY", 50000))):
        url, title = page(rng, i)
        key = url.split("://", 1)[1].removeprefix("www.")
        history.append({"key": key, "url": url, "title": title, "count": max(1, int(rng.paretovariate(1.2))),
                        "last": now - epoch2001 - rng.random() * 365 * 86400})
    json.dump(history, open(os.path.join(dest, "history.json"), "w"))
    json.dump([], open(os.path.join(dest, "windows.json"), "w"))
    suite = f"com.collinrijock.copper.test.{world}"
    for key, kind, value in [("bench", "-bool", "true"), ("welcomed", "-bool", "true"), ("sidebar", "-bool", "true"),
                             ("glyph", "-string", "icons"), ("look", "-string", "system"), ("sidebar.width", "-float", "326")]:
        subprocess.run(["defaults", "write", suite, key, kind, value], check=True)
    print(json.dumps({"seeded": dest, "spaces": len(spaces), "tabs": len(tabs), "pins": len(pins), "groups": len(groups), "history": len(history)}))


def serve():
    site = os.path.join(HERE, "site")
    if not os.path.exists(os.path.join(site, "index.html")):
        subprocess.run([sys.executable, os.path.join(HERE, "site.py")], cwd=HERE, check=True)
    long_page = os.path.join(site, "long.html")
    if not os.path.exists(long_page):  # ~3 MB of text, one rare word near the end
        rng = random.Random(3)
        paras = [" ".join(rng.choice(WORDS) for _ in range(120)) for _ in range(4000)]
        paras[3900] += " zebra"
        open(long_page, "w").write("<!doctype html><title>Long page</title>" + "".join(f"<p>{p}</p>" for p in paras))
    if subprocess.run(["pgrep", "-f", "http.server 8799"], capture_output=True).returncode != 0:
        subprocess.Popen([sys.executable, "-m", "http.server", "8799", "-d", site], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1)


def ask(world, request, timeout=30):
    answer = perf.ask(world, request, timeout=timeout)
    if "error" in answer:  # a bench refusal is a failed session, not a fast one
        raise RuntimeError(f"{request.get('do')}: {answer['error']}")
    return answer


def timed(world, action, settle=SETTLE):
    """Main-thread time from just before ACTION to SETTLE s after, and the action's own wall time."""
    ask(world, {"do": "pace", "op": "reset"})
    t0 = time.time()
    out = action()
    wall = round((time.time() - t0) * 1000, 1)
    time.sleep(settle)
    pace = ask(world, {"do": "pace"})
    return {"wall_ms": wall, "busy": pace.get("busy"), "longest": pace.get("longest"), "slow": len(pace.get("slow", []))}, out


def active_id(world):
    return next((t["id"] for t in ask(world, {"do": "tabs"}).get("tabs", []) if t.get("active")), None)


def cpu_seconds(pids):
    total = 0.0
    out = subprocess.run(["ps", "-o", "time=", "-p", ",".join(map(str, pids))], capture_output=True, text=True).stdout
    for line in out.split():
        parts = line.split(":")
        total += float(parts[-1]) + 60 * float(parts[-2]) + (3600 * float(parts[-3]) if len(parts) > 2 else 0)
    return total


def session(app, world, emit):
    perf.quit_world(world)
    seed(world)
    t0 = time.time()
    subprocess.run(["open", "-n", "-g", "-a", app, "--env", f"SEARCH_PROBE={world}", "--env", "SEARCH_MEASURE=1"], check=True)
    while not perf.connectable(world):
        assert time.time() - t0 < 60, "no bench socket"
        time.sleep(0.02)
    while "settled" not in ask(world, {"do": "pace"}).get("marks", {}):
        assert time.time() - t0 < 90, "never settled"
        time.sleep(0.1)
    pace = ask(world, {"do": "pace"})
    marks = pace.get("marks", {})
    emit("launch", {k: marks.get(k) for k in ("window", "page.paint", "page.finish", "settled")} | {"launchBusy": pace.get("launchBusy"), "socket_ms": round((time.time() - t0) * 1000)})

    # Idle: 30 s to let the restore and the pins settle, then 30 s of CPU and the family's memory.
    time.sleep(30)
    pid = perf.pid_of(world)
    pids = [p["pid"] for p in family.family(pid)["procs"]]
    c0 = cpu_seconds(pids)
    time.sleep(30)
    fam = family.family(pid)
    emit("idle", {"cpu_pct": round((cpu_seconds(pids) - c0) / 30 * 100, 1), "family_mb": fam["total_mb"],
                  "by_kind": fam["by_kind"], "processes": len(fam["procs"])})

    # Space switches: every space once (first visit), then every space again (back).
    count = len(ask(world, {"do": "spaces", "op": "list", "arg": ""}).get("spaces", []))
    for visit in ("first", "again"):
        for n in list(range(1, count)) + [0]:
            m, _ = timed(world, lambda: ask(world, {"do": "spaces", "op": "select", "arg": str(n)}))
            emit("space", m | {"visit": "again" if n == 0 else visit, "to": n})  # space 0 is where it launched

    # Tab switches in the biggest space (on screen now): 10 rows, twice; the first pass wakes them.
    listing = ask(world, {"do": "tabs"}).get("tabs", [])
    space = next((t.get("space") for t in listing if t.get("active")), None)
    ids = [t["id"] for t in listing if t.get("space") == space and not t.get("pin") and not t.get("bench")][:10]
    for visit in ("asleep", "awake"):
        for tid in ids:
            m, _ = timed(world, lambda: ask(world, {"do": "select", "id": tid}))
            emit("tab", m | {"visit": visit})

    # ⌘F on a long page: open the find bar, type a word letter by letter.
    long_tab = ask(world, {"do": "open", "url": f"{SITE}/long.html"})["id"]
    if ask(world, {"do": "wait", "id": long_tab, "seconds": 20}, timeout=30).get("timeout"):
        raise RuntimeError("long page never loaded")
    ask(world, {"do": "select", "id": long_tab})
    time.sleep(1)
    for r in range(2):
        for word in ("lorem", "zebra"):  # no match anywhere; one match near the end
            m, _ = timed(world, lambda: ask(world, {"do": "key", "id": long_tab, "text": "⌘f", "via": "app"}), settle=0.3)
            emit("find", m | {"step": "open"})
            for i, letter in enumerate(word):
                m, _ = timed(world, lambda: ask(world, {"do": "key", "id": long_tab, "text": letter, "via": "app"}), settle=0.3)
                emit("find", m | {"step": "letter", "n": i, "word": word})
            ask(world, {"do": "key", "id": long_tab, "text": "⎋", "via": "app"})
            time.sleep(0.5)

    # ⌘K (find a tab by typing) and ⌘T (history suggestions), letter by letter.
    here = active_id(world)
    for combo, kind in (("⌘k", "tabsearch"), ("⌘t", "newtab")):
        for word in ("deploy", "github", "zzq"):
            m, _ = timed(world, lambda: ask(world, {"do": "key", "id": here, "text": combo, "via": "app"}), settle=0.3)
            emit(kind, m | {"step": "open"})
            for i, letter in enumerate(word):
                m, _ = timed(world, lambda: ask(world, {"do": "key", "id": here, "text": letter, "via": "app"}), settle=0.3)
                emit(kind, m | {"step": "letter", "n": i})
            ask(world, {"do": "key", "id": here, "text": "⎋", "via": "app"})
            time.sleep(0.5)
    # ⌘K's answers without the keyboard: the offers' own computation time.
    for word in ("de", "deploy", "github.com/copper", "you"):
        emit("tabsearch-offers", {"wall_ms": ask(world, {"do": "bar", "text": word}).get("milliseconds"), "text": word})
    # Memory again, every space and the tabs above visited: what keeping their columns costs.
    time.sleep(5)
    emit("after", {"family_mb": family.family(perf.pid_of(world))["total_mb"]})
    perf.quit_world(world)


def run(out, rounds, arms):
    serve()
    assert not (os.path.isdir(out) and os.listdir(out)), f"{out} has rows from another run: give a fresh folder"
    os.makedirs(out, exist_ok=True)
    world = os.environ.get("PERF_WORLD", "manytabs")
    # A sleeping display stops the window's updates (busy reads 0): keep it awake for the run.
    awake = subprocess.Popen(["caffeinate", "-d", "-u", "-t", "86400"])
    for r in range(rounds):
        order = arms if r % 2 == 0 else arms[::-1]
        for label, app in order:
            rows = []
            def emit(phase, row, label=label):
                row |= {"label": label, "round": r, "loadavg": round(os.getloadavg()[0], 2)}
                rows.append((phase, row))
                print(phase, json.dumps(row), flush=True)
            try:
                session(app, world, emit)
            except BaseException as e:  # a session counts whole or not at all
                print("session failed", label, r, repr(e), flush=True)
                perf.quit_world(world)
                if not isinstance(e, Exception):
                    awake.kill()
                    raise
                continue
            for phase, row in rows:
                with open(os.path.join(out, phase + ".jsonl"), "a") as f:
                    f.write(json.dumps(row) + "\n")
    awake.kill()
    report(out)


CATEGORIES = [  # (file, filter, metric, name)
    ("launch", {}, "window", "launch: window (ms from process start)"),
    ("launch", {}, "page.paint", "launch: restored page painted"),
    ("launch", {}, "launchBusy", "launch: main thread, first 20 s"),
    ("idle", {}, "family_mb", "idle 1 min: whole family memory (MB)"),
    ("idle", {}, "cpu_pct", "idle: CPU % (family, 30 s)"),
    ("after", {}, "family_mb", "after every space and 20 tabs: family memory (MB)"),
    ("space", {"visit": "first"}, "busy", "space switch, first visit: main thread"),
    ("space", {"visit": "again"}, "busy", "space switch, back again: main thread"),
    ("space", {}, "longest", "space switch: longest pass"),
    ("tab", {"visit": "asleep"}, "busy", "tab switch, asleep: main thread"),
    ("tab", {"visit": "awake"}, "busy", "tab switch, awake: main thread"),
    ("find", {"step": "open"}, "busy", "⌘F open: main thread"),
    ("find", {"step": "letter"}, "busy", "⌘F per letter: main thread"),
    ("tabsearch", {"step": "open"}, "busy", "⌘K open: main thread"),
    ("tabsearch", {"step": "letter"}, "busy", "⌘K per letter: main thread"),
    ("tabsearch-offers", {}, "wall_ms", "⌘K offers computed"),
    ("newtab", {"step": "open"}, "busy", "⌘T open: main thread"),
    ("newtab", {"step": "letter"}, "busy", "⌘T per letter: main thread"),
    ("newtab", {"step": "letter"}, "longest", "⌘T per letter: longest pass"),
]
# shortcut: `key` answers 0.5 s after the press, so key rows cover ~0.8 s; fine for A/B, not for absolute latency


def report(out):
    rows = {}
    for name in {c[0] for c in CATEGORIES}:
        path = os.path.join(out, name + ".jsonl")
        rows[name] = [json.loads(l) for l in open(path)] if os.path.exists(path) else []
    labels = sorted({r["label"] for rs in rows.values() for r in rs})
    print("| | " + " | ".join(labels) + " |\n|---|" + "---|" * len(labels))
    for name, where, metric, title in CATEGORIES:
        cells = []
        for label in labels:
            vals = [r[metric] for r in rows[name] if r["label"] == label and r.get(metric) is not None and all(r.get(k) == v for k, v in where.items())]
            cells.append(f"{statistics.median(vals):,.1f} ({min(vals):,.0f}–{max(vals):,.0f}) n={len(vals)}" if vals else "–")
        print(f"| {title} | " + " | ".join(cells) + " |")


def main(argv):
    if not argv:
        print(__doc__)
    elif argv[0] == "seed":
        seed(argv[1])
    elif argv[0] == "run":
        run(argv[1], int(argv[2]), [tuple(a.split("=", 1)) for a in argv[3:]])
    elif argv[0] == "report":
        report(argv[1])


if __name__ == "__main__":
    main(sys.argv[1:])
