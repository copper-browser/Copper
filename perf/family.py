#!/usr/bin/env python3
"""The memory of a Copper world's whole process family: the app and every
WebKit process macOS holds it responsible for (WebContent, GPU, Networking),
by phys_footprint — what Activity Monitor's Memory column shows — not RSS.

    family.py WORLD            one JSON line: per process and per tab (`bench heat`)
    family.py PID              the same for any app pid
"""
import ctypes, json, os, subprocess, sys

lib = ctypes.CDLL(None)
lib.responsibility_get_pid_responsible_for_pid.restype = ctypes.c_int


class RUsageV0(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime")]


def footprint(pid):
    info = RUsageV0()
    if lib.proc_pid_rusage(pid, 0, ctypes.byref(info)) != 0:
        return None
    return info.phys_footprint


def kind(command):
    for k in ("WebContent", "GPU", "Networking"):
        if f"WebKit.{k}" in command:
            return k
    return "app" if command.endswith("/Copper") else "other"


def family(app_pid):
    ps = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True).stdout
    rows = []
    for line in ps.splitlines():
        pid, _, command = line.strip().partition(" ")
        pid = int(pid)
        if pid != app_pid and lib.responsibility_get_pid_responsible_for_pid(pid) != app_pid:
            continue
        bytes_ = footprint(pid)
        if bytes_ is not None:
            rows.append({"pid": pid, "kind": kind(command.strip()), "mb": round(bytes_ / 1048576), "name": os.path.basename(command.strip())[:40]})
    totals = {}
    for r in rows:
        totals[r["kind"]] = totals.get(r["kind"], 0) + r["mb"]
    return {"total_mb": sum(r["mb"] for r in rows), "by_kind": totals,
            "count": {k: sum(1 for r in rows if r["kind"] == k) for k in totals},
            "procs": sorted(rows, key=lambda r: -r["mb"])}


def main(arg):
    if arg.isdigit():
        print(json.dumps(family(int(arg))))
        return
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import perf
    pid = perf.pid_of(arg)
    out = family(pid) if pid else {"error": "not running"}
    try:
        heat = perf.ask(arg, {"do": "heat"}, timeout=10).get("tabs", [])
        by_pid = {}
        for t in heat:
            by_pid.setdefault(t.get("pid"), []).append(t.get("title", "")[:40])
        for p in out.get("procs", []):
            if p["pid"] in by_pid:
                p["tabs"] = by_pid[p["pid"]]
        out["built_tabs"] = len(heat)
    except Exception as e:
        out["heat_error"] = str(e)
    print(json.dumps(out))


if __name__ == "__main__":
    main(sys.argv[1])
