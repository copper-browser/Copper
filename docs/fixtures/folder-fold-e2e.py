#!/usr/bin/env python3
"""A folder opens and shuts in place (Fork: folder-fold).

December 2026: a click on a folder threw the whole column down (or up) by half
of the folder's height, and it slid back while the folder's rows faded in over
the rows still moving out of their way.

  1. Opening and shutting a folder, pictured every 16 ms: what stands above it
     is the same, pixel for pixel, in every picture.
  2. It is a drawer: above its edge, every picture is the folder open, pixel
     for pixel; below it, the rows under the folder, on the edge. The first
     version faded the folder's rows in, and they ran ahead of the edge.
     Checked with a folder inside another, and one taller than the column.
  3. Shut while scrolled to the foot of the column, the rows under the folder
     have nowhere to go: they stand still, and those above come down to them.

A fresh SEARCH_PROBE world, headless: in a window on screen, the pointer resting
on it lights a row. No network needed, no real Copper world touched.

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


def part(rows, top, bottom, left=20, right=200):
    return [row[left * 4:right * 4] for row in rows[top:bottom]]


def shift(a, b, top, tall=120, most=300):
    """How far down b's rows stand from a's: where a band of a's titles differs least."""
    band = [row[45 * 4:112 * 4:4] for row in a[top:top + tall]]  # one channel, over the titles
    strip = [row[45 * 4:112 * 4:4] for row in b]
    def off(by):
        pairs = list(zip(band, strip[top + by:]))
        return sum(abs(x - y) for one, two in pairs for x, y in zip(one, two)) / len(pairs)
    return min(range(0, min(most, len(b) - top - 40)), key=off)


def drawer(name, label, opening, above):
    """Nothing in the first `above` points moves, and the rest is a drawer."""
    shots = film(name, label)
    shut, open_ = (shots[0][1], shots[-1][1]) if opening else (shots[-1][1], shots[0][1])
    if shut == open_: fail(f"{label}: the folder did not move")
    # Where the folder's first title is, open, and the first row's under it, shut.
    top = next(y for y in range(above, len(shut)) if part(shut, y, y + 1, 45) != part(open_, y, y + 1, 45))
    edges = []
    for ms, rows in shots:
        if rows[:above] != shots[0][1][:above]: fail(f"{label}: the rows above the folder moved, {ms} ms after the click")
        edge = shift(shut, rows, top)
        edges.append(f"{ms} ms {edge}")
        # A title starts some ten points into its row, and the rows are four apart.
        if part(rows, top, top + edge - 18) != part(open_, top, top + edge - 18):
            fail(f"{label}: {ms} ms after the click the folder is not as it is open, above its edge at {edge}")
    print(f"ok   {label}: {len(shots)} pictures" + (", edge at " + ", ".join(e for e in edges if int(e.split()[0]) < 450) if name == "Outer" else ""))


space = "AAAAAAAA-0000-4000-8000-000000000001"
folder.mkdir(parents=True)
(folder / "session.json").write_text(json.dumps({
    "active": 0, "space": space, "spaces": [{"id": space, "name": "Work", "hue": 0.6}],
    "tabs": [{"url": f"file://{root}/docs/fixtures/heavy.html?name=Row%20{i}", "title": f"Row {i}", "space": space, "saved": True} for i in range(1, 61)]}))
for key, kind, value in [("bench", "-bool", "true"), ("welcomed", "-bool", "true"), ("sidebar", "-bool", "true")]:
    subprocess.run(["defaults", "write", domain, key, kind, value], check=True)
copper = subprocess.Popen([str(app / "Contents/MacOS/Copper")], env={**os.environ, "SEARCH_PROBE": world, "SEARCH_HEADLESS": "1"},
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
        drawer("Outer", f"a folder with one inside it, {how}", how == "open", 100)
        drawer("Tall", f"a folder taller than the column, {how}", how == "open", 100)
    bench("spaces", "scroll", "100000")
    time.sleep(1.5)
    shots = film("Last", "shut at the foot of the column")

    way = shift(shots[0][1], shots[-1][1], 60)
    if way < 150: fail(f"the column did not follow the folder at its foot: {way} points")
    foot = len(shots[0][1]) - 150  # the last rows, which have nowhere to go
    for ms, rows in shots:
        if part(rows, foot, foot + 140) != part(shots[0][1], foot, foot + 140): fail(f"the rows at the column's foot moved, {ms} ms after the click")
    print(f"ok   shut at the foot of the column: the rows above came down {way} points, those under it stood still")
    print("PASS folder-fold")
    shutil.rmtree(films)
finally:
    copper.terminate()
    copper.wait()
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    (pathlib.Path.home() / f"Library/Preferences/{domain}.plist").unlink(missing_ok=True)
    shutil.rmtree(folder, ignore_errors=True)
