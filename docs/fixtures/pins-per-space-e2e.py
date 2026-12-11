#!/usr/bin/env python3
"""One headless probe-world Copper: Settings › Tabs › Each space has its own pins.

    docs/fixtures/pins-per-space-e2e.py BINARY

BINARY is a Copper executable (.build/debug/Search). World `perpins`, never the
browser in use. Checks: off by default, a new pin keeps to its space, Show in
Every Space, reorder in a filtered grid, off shows all, a pin's space survives a
relaunch, deleting a space frees its pins.
"""
import json, os, socket, subprocess, sys, time

BIN = sys.argv[1]
W = "perpins"
RESULTS = []
FOLDER = os.path.expanduser(f"~/Library/Application Support/Copper ({W})")


def ask(req):
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(os.path.join(FOLDER, "bench.sock"))
        s.sendall((json.dumps(req) + "\n").encode())
        out = b""
        while chunk := s.recv(1 << 16):
            out += chunk
    return json.loads(out)


def spaces(op="list", arg=""):
    return ask({"do": "spaces", "op": op, "arg": arg})


def check(label, ok, detail=""):
    RESULTS.append(ok)
    print(("  ok   " if ok else "  FAIL ") + label + ("" if ok else f" — {detail}"))


def launch(fresh=True):
    suite = f"com.collinrijock.copper.test.{W}"
    if fresh:
        subprocess.run(["rm", "-rf", FOLDER])
        subprocess.run(["defaults", "delete", suite], capture_output=True)
        for key in ("bench", "welcomed"):
            subprocess.run(["defaults", "write", suite, key, "-bool", "true"])
    env = dict(os.environ, SEARCH_PROBE=W, SEARCH_HEADLESS="1", SEARCH_MCP_PORT="4183", SEARCH_HEADLESS_SIZE="1440x1000")
    proc = subprocess.Popen([BIN], env=env, stdout=open(f"/tmp/copper-{W}.log", "w"), stderr=subprocess.STDOUT)
    for _ in range(80):
        try:
            ask({"do": "tabs"})
            return proc
        except Exception:
            time.sleep(0.5)
    sys.exit("never answered")


def shown():
    """URLs of the pins in the window's row right now, in order."""
    pinned = {p["id"] for p in spaces()["pins"]}
    return [t["url"] for t in ask({"do": "tabs"})["tabs"] if t["id"] in pinned]


def pin(url):
    # A real tab (`windows open`), not a bench one: bench tabs aren't kept in the session.
    ask({"do": "windows", "op": "open", "arg": f"0 {url}"})
    time.sleep(0.5)
    tab = next(t for t in ask({"do": "tabs"})["tabs"] if t["url"].startswith(url))
    ask({"do": "pin", "id": tab["id"]})
    time.sleep(0.3)
    return tab["id"]


def only():
    return {p["url"]: p["only"] for p in spaces()["pins"]}


proc = launch()
try:
    one, two, three = "https://example.com/one", "https://example.org/two", "https://example.net/three"
    check("off by default", spaces()["perSpacePins"] is False, spaces().get("perSpacePins"))
    spaces("new", "Work")
    spaces("select", "0")
    a = pin(one)
    spaces("select", "1")
    check("off: a pin made on Home shows on Work", shown() == [one], shown())

    print("== on")
    spaces("perpins", "on")
    b = pin(two)
    check("a new pin on Work keeps to Work", only().get(two) == "Work", only())
    check("the older pin stays in every space", only().get(one) == "", only())
    spaces("select", "0")
    check("Home shows only the every-space pin", shown() == [one], shown())
    spaces("select", "1")
    check("Work shows both", shown() == [one, two], shown())

    print("== reorder in Work's grid")
    ask({"do": "reorder", "id": b, "index": 0})
    time.sleep(0.3)
    check("Work's pins swap", shown() == [two, one], shown())

    print("== Show in Every Space / Keep to")
    spaces("pin-space", f"{b} all")
    spaces("select", "0")
    check("Home shows both after Show in Every Space", sorted(shown()) == sorted([one, two]), shown())
    spaces("pin-space", f"{b} Work")
    check("Keep to Work hides it on Home", shown() == [one], shown())

    print("== a pin of Home's while on Home")
    c = pin(three)
    check("kept to Home", only().get(three) == "Home", only())
    spaces("select", "1")
    check("Work doesn't show Home's pin", three not in shown(), shown())
    check("three pins in all", len(spaces()["pins"]) == 3, spaces()["pins"])

    print("== off: every pin everywhere")
    spaces("perpins", "off")
    check("Work shows all three", sorted(shown()) == sorted([one, two, three]), shown())
    spaces("perpins", "on")
    check("on again: each back in place", sorted(shown()) == sorted([one, two]), shown())

    print("== a relaunch keeps each pin's space")
    time.sleep(2)
    ask({"do": "windows", "op": "quit"})
    proc.wait(timeout=30)
    proc = launch(fresh=False)
    check("still on after a relaunch", spaces()["perSpacePins"] is True)
    check("pins keep their spaces", only() == {one: "", two: "Work", three: "Home"}, only())

    print("== deleting Work (from Home) lets its pin go everywhere")
    spaces("select", "0")
    spaces("remove", "Work")
    time.sleep(0.5)
    check("Work's pin is in every space", only().get(two) == "", only())
    check("Home shows all three", sorted(shown()) == sorted([one, two, three]), shown())
    ask({"do": "windows", "op": "open", "arg": "0 https://example.com/after"})
    time.sleep(0.5)
    check("a change on Home after the delete keeps every pin", len(spaces()["pins"]) == 3, spaces()["pins"])
finally:
    proc.terminate()
    print(f"\n{sum(RESULTS)}/{len(RESULTS)} passed")
    sys.exit(0 if all(RESULTS) else 1)
