#!/usr/bin/env python3
"""Heavy public pages as pins: what each weighs, and how long one takes to come back after sleeping.
Runs on the Mac against a running world launched with "Let pinned tabs sleep after 2 hours hidden" on
and `pins.sleep.hidden.after` shortened (the bench), e.g. 5 s.

    pinwake.py WORLD OUT.jsonl [N]    N wakes per page (default 8)

Per page: open it as a person would (⌘T, address, Return), let it settle 30 s, pin it, weigh it
(phys_footprint of its web process, `bench heat`) 30 s later, then N times: step away, sleep it
(`bench sleep ID`, the normal path: typed? picture, then let go), select it, and read `bench pace`
steps since the select: wake.cover (the kept picture up), page.commit, page.paint, page.finish.
"""
import json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf

W, OUT = sys.argv[1], sys.argv[2]
N = int(sys.argv[3]) if len(sys.argv) > 3 else 8
PAGES = os.environ.get("PINWAKE_PAGES", "https://www.youtube.com/watch?v=jNQXAC9IVRw https://excalidraw.com/ "
                       "https://www.google.com/maps https://www.figma.com/community https://app.slack.com/client").split()


def ask(req, timeout=40):
    return perf.ask(W, req, timeout)


def emit(row):
    row["loadavg"] = round(os.getloadavg()[0], 2)
    with open(OUT, "a") as f:
        f.write(json.dumps(row) + "\n")
    print(json.dumps(row)[:300], flush=True)


home = next(t for t in ask({"do": "tabs"})["tabs"] if t.get("active"))["id"]
for url in PAGES:
    ask({"do": "newtab", "text": url, "go": True, "settle": 0.4, "how": "open"})
    tid = next(t for t in ask({"do": "tabs"})["tabs"] if t.get("active"))["id"]
    ask({"do": "wait", "id": tid, "seconds": 30})
    time.sleep(30)
    ask({"do": "pin", "id": tid})
    time.sleep(30)
    heat = {t["id"][:8].lower(): t for t in ask({"do": "heat"}).get("tabs", [])}
    emit({"url": url, "kind": "weight", "mb": (heat.get(tid) or {}).get("mb"), "title": (heat.get(tid) or {}).get("title", "")[:50]})
    for i in range(N):
        ask({"do": "select", "id": home})
        time.sleep(8)  # past pins.sleep.hidden.after
        said = ask({"do": "sleep", "id": tid}, timeout=60)
        time.sleep(2)
        ask({"do": "pace", "op": "reset"})
        t0 = time.time()
        ask({"do": "select", "id": tid})
        selected = (time.time() - t0) * 1000
        steps = {}
        end = time.time() + 25
        while time.time() < end:
            pace = ask({"do": "pace"})
            for name, at in pace.get("steps", []):
                steps.setdefault(name, at)
            if "page.finish" in steps:
                break
            time.sleep(0.05)
        emit({"url": url, "kind": "wake", "run": i, "said": said.get("said"), "select_ack_ms": round(selected),
              **{k: steps.get(k) for k in ("wake.cover", "page.ask", "page.commit", "page.paint", "page.finish")}})
    ask({"do": "select", "id": home})
    ask({"do": "unpin", "id": tid})
