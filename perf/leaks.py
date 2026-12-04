#!/usr/bin/env python3
"""Do closed and slept tabs give their processes back? Runs on the Mac against a running world.

    leaks.py WORLD
"""
import json, sys, time, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf, family

W = sys.argv[1]
URLS = ["https://en.wikipedia.org/wiki/Copper", "https://news.ycombinator.com/", "https://github.com/copper-browser/Copper",
        "https://www.bbc.com/news", "https://developer.apple.com/documentation/webkit", "https://www.reddit.com/r/macapps/",
        "https://www.nytimes.com/", "https://stackoverflow.com/questions"]


def snap(label):
    f = family.family(perf.pid_of(W))
    wc = [p for p in f["procs"] if p["kind"] == "WebContent"]
    print(json.dumps({"at": label, "total_mb": f["total_mb"], "webcontent": len(wc), "wc_mb": sum(p["mb"] for p in wc),
                      "by_kind": f["by_kind"]}), flush=True)
    return f


snap("start")
ids = []
for u in URLS:
    ids.append(perf.ask(W, {"do": "open", "url": u}).get("id"))
for i in ids:
    perf.ask(W, {"do": "wait", "id": i, "seconds": 20}, timeout=30)
time.sleep(5)
snap("opened8")
for i in ids:
    perf.ask(W, {"do": "close", "id": i})
for s in (2, 10, 30):
    time.sleep(s if s == 2 else s - (2 if s == 10 else 10))
    snap(f"closed+{s}s")
ids = []
for u in URLS:
    ids.append(perf.ask(W, {"do": "open", "url": u}).get("id"))
for i in ids:
    perf.ask(W, {"do": "wait", "id": i, "seconds": 20}, timeout=30)
time.sleep(5)
snap("reopened8")
for i in ids:
    print(json.dumps(perf.ask(W, {"do": "sleep", "id": i}, timeout=30)))
time.sleep(10)
snap("slept8+10s")
