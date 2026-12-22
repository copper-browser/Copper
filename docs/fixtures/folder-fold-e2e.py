#!/usr/bin/env python3
"""A folder opens and shuts in place (Fork: folder-fold).

December 2026: a click on a folder threw the whole column down (or up) by half
of the folder's height, and it slid back while the folder's rows faded in over
the rows still moving out of their way.

  1. Opening and shutting a folder, pictured every 16 ms: what stands above it
     is the same, pixel for pixel, in every picture.
  2. The same with a folder inside another, and one taller than the column.
  3. Shut while scrolled to the foot of the column, nothing jumps: from one
     picture to the next the rows move by a part of the way, not all of it.
     Clicked again before it is shut, the column is not scrolled further down.

A fresh SEARCH_PROBE world with the column drawn in a window behind the others;
no network needed, no real Copper world touched.

    ./build.sh && docs/fixtures/folder-fold-e2e.py [--app build/Copper.app]
"""
import json, os, pathlib, shutil, struct, subprocess, sys, tempfile, time, zlib

root = pathlib.Path(__file__).resolve().parents[2]
app = pathlib.Path(sys.argv[sys.argv.index("--app") + 1]) if "--app" in sys.argv else root / "build/Copper.app"
world = f"fold-{os.getpid()}"
folder = pathlib.Path.home() / f"Library/Application Support/Copper ({world})"
domain = f"com.collinrijock.copper.test.{world}"
films = pathlib.Path(tempfile.mkdtemp(prefix="folder-fold-"))


def bench(*args):
    out = subprocess.run([str(root / "bench"), "--world", world, *args], capture_output=True, text=True, timeout=30)
    return out.stdout + out.stderr


def fail(why):
    print("FAIL", why, "— pictures in", films)
    raise SystemExit(1)


def pixels(path):
    """A PNG's rows, as bytes (8 bits a channel, not interlaced: what the bench writes)."""
    data, at, body = path.read_bytes(), 8, b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind == b"IHDR": wide, _, _, colour = struct.unpack(">IIBB", data[at + 8:at + 18])
        if kind == b"IDAT": body += data[at + 8:at + 8 + size]
        at += size + 12
    each = {2: 3, 6: 4}[colour]
    body, long, rows, last = zlib.decompress(body), wide * each, [], bytearray(wide * each)
    for start in range(0, len(body), long + 1):
        how, row = body[start], bytearray(body[start + 1:start + 1 + long])
        for i in range(long):
            a, b, c = row[i - each] if i >= each else 0, last[i], last[i - each] if i >= each else 0
            if how == 1: row[i] = row[i] + a & 255
            elif how == 2: row[i] = row[i] + b & 255
            elif how == 3: row[i] = row[i] + (a + b >> 1) & 255
            elif how == 4:
                p = a + b - c
                row[i] = row[i] + min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2] & 255
        rows.append(bytes(row))
        last = row
    return rows


def film(name, label):
    to = films / label.replace(" ", "-")
    to.mkdir()
    said = bench("groups", "film", name, str(to))
    time.sleep(2)
    shots = sorted(to.glob("*.png"), key=lambda shot: int(shot.stem))
    if len(shots) < 8: fail(f"{label}: only {len(shots)} pictures ({said[:200]})")
    return [(int(s.stem), pixels(s)) for s in shots]


def still(name, label, above):
    """Nothing in the first `above` points moves while the folder does."""
    shots = film(name, label)
    if shots[0][1] == shots[-1][1]: fail(f"{label}: the folder did not move")
    for ms, rows in shots:
        if rows[:above] != shots[0][1][:above]: fail(f"{label}: the rows above the folder moved, {ms} ms after the click")
    print(f"ok   {label}: {len(shots)} pictures, the {above} points above it the same in each")


space = "AAAAAAAA-0000-4000-8000-000000000001"
folder.mkdir(parents=True)
(folder / "session.json").write_text(json.dumps({
    "active": 0, "space": space, "spaces": [{"id": space, "name": "Work", "hue": 0.6}],
    "tabs": [{"url": f"file://{root}/docs/fixtures/heavy.html?name=Row%20{i}", "title": f"Row {i}", "space": space, "saved": True} for i in range(1, 61)]}))
for key, kind, value in [("bench", "-bool", "true"), ("welcomed", "-bool", "true"), ("sidebar", "-bool", "true")]:
    subprocess.run(["defaults", "write", domain, key, kind, value], check=True)
copper = subprocess.Popen([str(app / "Contents/MacOS/Copper")], env={**os.environ, "SEARCH_PROBE": world},
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(60):
        if "Row 60" in bench("tabs"): break
        time.sleep(0.5)
    else: fail("the bench did not start")
    time.sleep(2)  # the launch is settled: a folder made before that goes with the restore
    ids = {}
    for line in bench("tabs").splitlines():
        words = line.replace("●", " ").split()
        if "Row" in words: ids[int(words[words.index("Row") + 1])] = words[0]
    for name, rows in {"Outer": range(3, 6), "Outer › Inner": range(6, 9), "Tall": range(10, 35), "Last": range(52, 58)}.items():
        for i in rows: bench("groups", "assign", ids[i], name)
    time.sleep(1)
    # The space's name and two rows stand above Outer; six more and two folders' names above Tall.
    for how in ("shut", "open"):
        still("Outer", f"a folder with one inside it, {how}", 100)
        still("Tall", f"a folder taller than the column, {how}", 100)
    bench("wheel", "4000", "--at", "120,400")
    time.sleep(1.5)
    shots = film("Last", "shut at the foot of the column")

    def shift(a, b):
        """How far down b's rows stand from a's: where a band of a's titles differs least."""
        band = [row[70 * 4:112 * 4:4] for row in a[60:180]] # one channel, over the titles' numbers
        strip = [row[70 * 4:112 * 4:4] for row in b]
        def off(by): return sum(abs(x - y) for one, two in zip(band, strip[60 + by:180 + by]) for x, y in zip(one, two))
        return min(range(0, 300), key=off)

    way = shift(shots[0][1], shots[-1][1])
    if way < 150: fail(f"the column did not follow the folder at its foot: {way} points")
    at = [shift(shots[0][1], rows) for _, rows in shots]
    # No two pictures further apart than the curve goes in the time between them, and a little.
    for (a, b), (ms, _), (then, _) in zip(zip(at, at[1:]), shots[1:], shots):
        most = way * min(1, 0.25 + (ms - then) / 100)
        if abs(b - a) > most: fail(f"the column jumped {b - a} of {way} points between {then} and {ms} ms")
    print(f"ok   shut at the foot of the column: {way} points, at " + ", ".join(f"{ms} ms {y}" for (ms, _), y in zip(shots, at) if ms < 350))
    # Clicked again while it shuts: back open, the scroll where it was.
    bench("wheel", "4000", "--at", "120,400")
    bench("groups", "toggle", "Last")
    time.sleep(1)
    bench("wheel", "-30", "--at", "120,400")
    time.sleep(1)
    before = json.loads(bench("spaces", "scroll"))["y"]
    (films / "twice").mkdir()
    bench("groups", "film", "Last", str(films / "twice"))
    bench("groups", "film", "Last", str(films / "twice"))
    time.sleep(2)
    after = json.loads(bench("spaces", "scroll"))["y"]
    if after > before + 1: fail(f"a second click scrolled the column down, {before} to {after}")
    print(f"ok   clicked twice at the foot: the column stands at {after}, from {before}")
    print("PASS folder-fold")
    shutil.rmtree(films)
finally:
    copper.terminate()
    copper.wait()
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    (pathlib.Path.home() / f"Library/Preferences/{domain}.plist").unlink(missing_ok=True)
    shutil.rmtree(folder, ignore_errors=True)
