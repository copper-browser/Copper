#!/usr/bin/env python3
"""YouTube and Slack: how long until each is usable, three ways (perf/README.md).

    sites.py run WORLD [N]       in a running probe world: for each site, N times each
                                   new     a new tab, opened and shown
                                   switch  back to its pin after another tab, the pin's page loaded
                                   left    back to its pin after it was left "two hours" (the bench's 1 s)
                                           with memory to spare: must not reload
                                   short   the same once macOS says memory is short: it dozes, and reloads
    sites.py cold APP WORLD [N]  N launches of APP with the site as the restored tab

`usable_ms` is from the app's own clock at the open, select or launch to the
moment the site's own marker is on the page (SITES below), polled every 25 ms
through the bench socket; `fcp`/`load` are the page's Navigation Timing. A
switch to a page already loaded reports `reloaded: false` and the time the
marker was first seen (one poll). Prints one JSON line per run, then a median
table. Regression check: a `left` row with reloaded 1/N means a big pin is
being reloaded when you come back to it (Copper ≤ .127 did that to Slack and
YouTube nearly every time); `new` well over the bare-WebKit control
(webkitbase.swift) means page loads got heavier.
"""
import json, os, statistics, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from perf import ask, folder, quit_world, connectable, seed  # noqa: E402

# Marker: the page is there to use, not just painted.
SITES = {
    "youtube": ("https://www.youtube.com/",
                "!!document.querySelector('ytd-rich-item-renderer, ytd-feed-nudge-renderer, #movie_player video')"),
    "slack": ("https://app.slack.com/client",
              # signed in: the message box; signed out: the sign-in form
              "!!document.querySelector('[data-qa=\"message_input\"], input[type=email], [data-qa=\"signin_domain_input\"]')"),
}

STATE_JS = "(() => JSON.stringify({origin: performance.timeOrigin, ready: %s, " \
           "fcp: (performance.getEntriesByType('paint').find(e => e.name === 'first-contentful-paint') || {}).startTime, " \
           "load: (performance.getEntriesByType('navigation')[0] || {}).loadEventEnd}))()"


def state(world, tid, marker):
    raw = ask(world, {"do": "eval", "id": tid, "js": STATE_JS % marker}, timeout=10)
    val = raw.get("value") or raw.get("result")
    try:
        return json.loads(val) if isinstance(val, str) else {}
    except Exception:
        return {}


def until_usable(world, tid, marker, t0, limit=45):
    """ms from t0 (epoch s) until the marker shows, and the page's timings."""
    end = time.time() + limit
    while time.time() < end:
        s = state(world, tid, marker)
        if s.get("ready"):
            reloaded = (s.get("origin") or 0) >= t0 * 1000 - 50
            return {"usable_ms": round(time.time() * 1000 - t0 * 1000), "reloaded": reloaded,
                    "fcp_ms": round(s["origin"] + s["fcp"] - t0 * 1000) if reloaded and s.get("fcp") else None,
                    "load_ms": round(s["origin"] + s["load"] - t0 * 1000) if reloaded and s.get("load") else None}
        time.sleep(0.025)
    return {"usable_ms": None, "reloaded": None}


def tabs(world):
    return ask(world, {"do": "tabs"}).get("tabs", [])


def other(world, not_id):
    return next((t["id"] for t in tabs(world) if t["id"] != not_id and not t.get("pin")), None)


def settings(world, **pairs):
    suite = f"com.collinrijock.copper.test.{world}"
    for k, v in pairs.items():
        subprocess.run(["defaults", "write", suite, k.replace("_", "."), "-int", str(v)], check=True)


def run(world, n):
    rows = []
    for site, (url, marker) in SITES.items():
        for i in range(n):  # new tab
            ask(world, {"do": "pace", "op": "reset"})
            t0 = time.time()
            tab = ask(world, {"do": "open", "url": url})
            t0 = tab.get("t0", t0 * 1000) / 1000
            ask(world, {"do": "select", "id": tab["id"]})
            row = {"site": site, "case": "new", "run": i, **until_usable(world, tab["id"], marker, t0)}
            rows.append(row); print(json.dumps(row), flush=True)
            ask(world, {"do": "close", "id": tab["id"]})
            time.sleep(1)
        # its pin: the session's own (a tab the bench opened never sleeps), else one pinned here
        host = url.split("/")[2]
        pin = next((t for t in tabs(world) if t.get("pin") and host in t.get("url", "")), None)
        made = pin is None
        if made:
            tid = ask(world, {"do": "open", "url": url})["id"]
            ask(world, {"do": "pin", "id": tid})
        else:
            tid = pin["id"]
        ask(world, {"do": "select", "id": tid})
        until_usable(world, tid, marker, time.time() - 60)
        time.sleep(3)
        for i in range(n):  # switch back, page loaded
            ask(world, {"do": "select", "id": other(world, tid)})
            time.sleep(2)
            t0 = time.time()
            ask(world, {"do": "select", "id": tid})
            row = {"site": site, "case": "switch", "run": i, **until_usable(world, tid, marker, t0)}
            rows.append(row); print(json.dumps(row), flush=True)
        for case, short in (("left", False), ("short", True)):
            # Left two hours (the bench's 1 s), with memory to spare, then with macOS saying memory is short.
            if short:
                ask(world, {"do": "sleep", "id": "pressure"})  # an older build ignores this
            for i in range(n):
                ask(world, {"do": "select", "id": other(world, tid)})
                time.sleep(2)
                for _ in range(20):  # a page still loading or playing sound isn't let sleep yet; "pinned" is the answer
                    ask(world, {"do": "eval", "id": tid, "js": "document.querySelectorAll('video').forEach(v => v.pause())"})
                    slept = ask(world, {"do": "sleep", "id": tid}, timeout=30)
                    if slept.get("asleep") or slept.get("said") == "pinned":
                        break
                    time.sleep(1)
                time.sleep(1)
                t0 = time.time()
                ask(world, {"do": "select", "id": tid})
                row = {"site": site, "case": case, "run": i, "slept": slept.get("said"), **until_usable(world, tid, marker, t0)}
                rows.append(row); print(json.dumps(row), flush=True)
                time.sleep(2)
        if made:
            ask(world, {"do": "unpin", "id": tid})
            ask(world, {"do": "close", "id": tid})
    return rows


def cold(app, world, n):
    rows = []
    for site, (url, marker) in SITES.items():
        os.environ["PERF_ACTIVE"] = url
        for i in range(n):
            quit_world(world)
            seed(world)
            if os.environ.get("SEED_SESSION"):  # another session file in place of the live one (before/after a cleanup)
                path = os.path.join(folder(world), "session.json")
                shape = json.load(open(os.environ["SEED_SESSION"]))
                for t in shape.get("tabs", []) + shape.get("pins", []):
                    t.pop("active", None)
                entries = [t for t in shape["tabs"] if t.get("space") == shape.get("space") and not t.get("pin")]
                entries[0].update(active=True, url=url, title="")
                json.dump(shape, open(path, "w"))
            if os.environ.get("CLEAN"):  # a clean profile: the one restored tab, no pins, no other tabs
                path = os.path.join(folder(world), "session.json")
                shape = json.load(open(path))
                shape["tabs"] = [t for t in shape["tabs"] if t.get("active")]
                shape["pins"] = []
                json.dump(shape, open(path, "w"))
            time.sleep(1.5)
            t0 = time.time()
            subprocess.run(["open", "-n", "-g", "-a", app, "--env", f"SEARCH_PROBE={world}", "--env", "SEARCH_MEASURE=1",
                            "--env", "SEARCH_HEADLESS=1", "--env", f"SEARCH_MCP_PORT={os.environ.get('PORT', '4191')}"], check=True)
            while not connectable(world) and time.time() - t0 < 60:
                time.sleep(0.02)
            tid = None
            while tid is None and time.time() - t0 < 60:
                tid = next((t["id"] for t in tabs(world) if t.get("active")), None)
                time.sleep(0.02)
            row = {"site": site, "case": "cold", "run": i, **until_usable(world, tid, marker, t0)}
            rows.append(row); print(json.dumps(row), flush=True)
    quit_world(world)
    return rows


def table(rows):
    print("\n| site | case | n | usable ms (median) | min–max | reloaded |")
    print("|---|---|---|---|---|---|")
    keys = sorted({(r["site"], r["case"]) for r in rows}, key=lambda k: (k[0], ["new", "switch", "left", "short", "cold"].index(k[1])))
    for site, case in keys:
        got = [r for r in rows if r["site"] == site and r["case"] == case and r.get("usable_ms") is not None]
        if not got:
            print(f"| {site} | {case} | 0 | — | — | — |"); continue
        ms = [r["usable_ms"] for r in got]
        print(f"| {site} | {case} | {len(ms)} | {round(statistics.median(ms))} | {min(ms)}–{max(ms)} | "
              f"{sum(1 for r in got if r.get('reloaded'))}/{len(got)} |")


if __name__ == "__main__":
    verb = sys.argv[1] if len(sys.argv) > 1 else ""
    if verb == "run":
        settings(sys.argv[2], pins_sleep_after=1, pins_sleep_mb=1)  # a pin may doze at once (`doze` case)
        table(run(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 3))
    elif verb == "cold":
        table(cold(sys.argv[2], sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else 3))
    else:
        print(__doc__)
