#!/usr/bin/env python3
"""ABBA launch report from baseline.py launch rows: per arm median, spread (min–max) of each mark,
and the change against the first arm; a change inside the base's own spread is flagged as noise.

    abmarks.py OUT/launch.jsonl [--drop 1]
"""
import json, statistics as st, sys

rows = [json.loads(l) for l in open(sys.argv[1])]
drop = int(sys.argv[sys.argv.index("--drop") + 1]) if "--drop" in sys.argv else 1
rows = [r for r in rows if r["round"] >= drop]
arms = list(dict.fromkeys(r["arm"] for r in rows))
arms.sort(key=lambda a: a != "base")  # the base first, whatever order the rounds ran in
keys = ["restored", "window", "page.ask", "page.paint", "settled", "launchBusy", "total_mb", "app_mb"]


def vals(arm, k):
    out = []
    for r in rows:
        if r["arm"] != arm:
            continue
        v = r["launchBusy"] if k == "launchBusy" else r["total_mb"] if k == "total_mb" else \
            (r.get("by_kind") or {}).get("app") if k == "app_mb" else r["marks"].get(k)
        if v is not None:
            out.append(v)
    return out


def vals_r(arm, k, rnd):
    global rows
    keep = rows
    rows = [r for r in keep if r["round"] == rnd]
    try:
        return vals(arm, k)
    finally:
        rows = keep


base = arms[0]
print(f"| mark (ms from process start) | " + " | ".join(f"{a} median (min–max)" for a in arms) + " | Δ median | verdict |")
print("|---|" + "---|" * (len(arms) + 2))
for k in keys:
    cells, meds = [], []
    for a in arms:
        xs = vals(a, k)
        meds.append(st.median(xs) if xs else None)
        cells.append(f"{st.median(xs):.0f} ({min(xs):.0f}–{max(xs):.0f}), n={len(xs)}" if xs else "–")
    b = vals(base, k)
    d = (meds[-1] - meds[0]) if None not in (meds[0], meds[-1]) else None
    spread = (max(b) - min(b)) if b else None
    other = vals(arms[-1], k)
    clean = d is not None and other and ((d < 0 and max(other) < min(b)) or (d > 0 and min(other) > max(b)))
    verdict = "–" if d is None else ("beyond base spread" if clean else f"within noise (base spread {spread:.0f})")
    print(f"| {k} | " + " | ".join(cells) + f" | {d:+.0f} | {verdict} |" if d is not None else f"| {k} | " + " | ".join(cells) + " | – | – |")

# Paired: each round ran both arms back to back (ABBA), so the per-round difference cancels the drift.
if len(arms) == 2:
    print()
    print("| mark | paired Δ per round, median (min–max) | rounds faster |")
    print("|---|---|---|")
    for k in keys:
        ds = []
        for r in sorted({x["round"] for x in rows}):
            a = [v for v in (vals_r(arms[0], k, r) or [])]
            b = [v for v in (vals_r(arms[1], k, r) or [])]
            if a and b:
                ds.append(b[0] - a[0])
        if ds:
            print(f"| {k} | {st.median(ds):+.0f} ({min(ds):+.0f}–{max(ds):+.0f}) | {sum(d < 0 for d in ds)}/{len(ds)} |")
