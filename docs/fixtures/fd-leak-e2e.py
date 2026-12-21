#!/usr/bin/env python3
"""Copper's open pipes stay flat, however long agents drive it (ExtensionNative.swift, Fork/Descriptors.swift).

December 2026: Copper on a Mac where agents use it all day ended each day holding ~4,800 pipes.
Past that the agent port reset every connection, `copper` said "isn't running" and writes failed.
Every native messaging host an extension connected to (`runtime.connectNative`) left its two
pipe ends open after it exited, and Bitwarden's extension runs its desktop proxy every five
seconds while the Bitwarden app is closed.

  1. --calls CLI calls of the kinds agents make (tabs, open, go, snapshot, text, find, eval,
     shot, signin, bitwarden status, health): the pipe count per kind, and ±10 over all of them.
  2. A native host that stays connected still talks both ways and stops with its port; then
     --connects hosts that exit at once (Bitwarden's proxy with its app closed) and as many
     `sendNativeMessage` round trips: ±10 again.
  2b. A content script unregistered and registered again 30 times (Bitwarden's worker does it at
     every start): the script store's open files stay flat too.
  3. A Copper that is up, deaf, and whose last pulse in the trail is at its limit is told apart
     from one that isn't running: `copper tabs` says it is out of file handles.

A fresh SEARCH_PROBE world of the given build, headless, pages from a local server and stand-in
hosts: no network, no real Copper world, no app on this Mac touched.

    ./build.sh && docs/fixtures/fd-leak-e2e.py [--app build/Copper.app] [--port 4176] [--calls 500] [--connects 200] [--keep-going]
"""
import http.server
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
args = sys.argv[1:]


def opt(name, default):
    return args[args.index(name) + 1] if name in args else default


app = os.path.abspath(opt("--app", os.path.join(root, "build/Copper.app")))
port = int(opt("--port", "4176"))
calls = int(opt("--calls", "500"))
connects = int(opt("--connects", "200"))
keep_going = "--keep-going" in args
assert port != 4123, "4123 is the installed Copper's"
binary = os.path.join(app, "Contents/MacOS/Copper")
world = f"fdleak-{os.getpid()}"
folder = os.path.expanduser(f"~/Library/Application Support/Copper ({world})")
domain = f"com.collinrijock.copper.test.{world}"
tmp = tempfile.mkdtemp(prefix="fd-leak-")
log = os.path.join(tmp, "copper.log")
label = f"dev.copper.e2e.{world}"
plist = f"/tmp/{label}.plist"
started = False
failures = []
slack = 10


def store_folders():
    # Store.probeStore: FNV-1a of the world's name in the store's identifier.
    h = 2166136261
    for byte in world.encode():
        h = ((h ^ byte) * 16777619) & 0xFFFFFFFF
    kit = os.path.expanduser("~/Library/WebKit/com.collinrijock.copper.dev")
    stem = f"5E4C{h >> 16:04X}-{h & 0xFFFF:04X}"
    out = []
    for sub, name in (("WebsiteDataStore", stem), ("WebsiteDataStore", stem.lower()), ("WebExtensions", stem)):
        d = os.path.join(kit, sub)
        if os.path.isdir(d):
            out += [os.path.join(d, n) for n in os.listdir(d) if n.startswith(name)]
    return out


def health():
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=1):
            return True
    except Exception:
        return False


def cleanup():
    global started
    if started:
        pid = copper_pid()
        if pid:  # step 3 may have left it stopped
            try:
                os.kill(pid, signal.SIGCONT)
            except OSError:
                pass
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{label}"], capture_output=True)
        for _ in range(40):
            if not health():
                break
            time.sleep(0.25)
    started = False
    if os.path.exists(plist):
        os.remove(plist)
    subprocess.run(["defaults", "delete", domain], capture_output=True)
    shutil.rmtree(folder, ignore_errors=True)
    for d in store_folders():
        shutil.rmtree(d, ignore_errors=True)
    shutil.rmtree(tmp, ignore_errors=True)


def check(ok, what, detail=""):
    print(("PASS " if ok else "FAIL ") + what + ("" if ok or not detail else f" — {detail}"), flush=True)
    if not ok:
        failures.append(what)
        if not keep_going:
            if os.path.exists(log):
                print("".join(open(log, errors="replace").readlines()[-15:]))
            cleanup()
            sys.exit(1)


def copper_pid():
    """The probe's pid, 0 once it is gone (its lock file outlives a crash)."""
    try:
        pid = int(open(os.path.join(folder, "instance.lock")).read().strip())
        os.kill(pid, 0)
        return pid
    except (OSError, ValueError):
        return 0


def pipes():
    """(open pipes, everything open) of the probe, as lsof counts them."""
    out = subprocess.run(["lsof", "-p", str(copper_pid())], capture_output=True, text=True).stdout.splitlines()[1:]
    return sum(1 for line in out if " PIPE " in line), len(out)


def settled():
    """The pipe count once it has stopped moving (a host just ended, a helper just exited)."""
    last = pipes()[0]
    for _ in range(20):
        time.sleep(0.5)
        now = pipes()[0]
        if now == last:
            return now
        last = now
    return last


# --- the pages and the hosts ----------------------------------------------------
site = os.path.join(tmp, "site")
os.makedirs(site)
for name, body in {
    "a.html": "<!doctype html><title>Page A</title><h1>A</h1><a href=b.html>to B</a><button id=plain>Plain</button>",
    "b.html": "<!doctype html><title>Page B</title><h1>B</h1><a href=a.html>to A</a>",
    "login.html": "<!doctype html><title>Sign in</title><form><input name=username autocomplete=username>"
                  "<input type=password name=password autocomplete=current-password><button>Sign in</button></form>",
}.items():
    with open(os.path.join(site, name), "w") as f:
        f.write(body)


class Pages(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=site, **k)

    def log_message(self, *a):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_address[1]}"

hosts = os.path.join(tmp, "hosts")
os.makedirs(hosts)
# Bitwarden's desktop_proxy with the Bitwarden app closed: no frame, exit 1, at once.
with open(os.path.join(hosts, "gone"), "w") as f:
    f.write("#!/bin/sh\nexit 1\n")
# A host that answers one message and ends.
with open(os.path.join(hosts, "echo"), "w") as f:
    f.write("#!/usr/bin/env python3\nimport struct, sys\n"
            "n = struct.unpack('<I', sys.stdin.buffer.read(4))[0]\nbody = sys.stdin.buffer.read(n)\n"
            "sys.stdout.buffer.write(struct.pack('<I', len(body)) + body)\nsys.stdout.buffer.flush()\n")
# A host that stays: every frame back, until its input closes.
with open(os.path.join(hosts, "talk"), "w") as f:
    f.write("#!/usr/bin/env python3\nimport struct, sys\n"
            "while True:\n    head = sys.stdin.buffer.read(4)\n    if len(head) < 4: break\n"
            "    body = sys.stdin.buffer.read(struct.unpack('<I', head)[0])\n"
            "    sys.stdout.buffer.write(struct.pack('<I', len(body)) + body)\n    sys.stdout.buffer.flush()\n")
for name in ("gone", "echo", "talk"):
    os.chmod(os.path.join(hosts, name), 0o755)

# --- the world --------------------------------------------------------------------
env = dict(os.environ, SEARCH_PROBE=world, SEARCH_HEADLESS="1", SEARCH_MCP_PORT=str(port), SEARCH_NATIVE_HOSTS=hosts)
subprocess.run(["defaults", "write", domain, "welcomed", "-bool", "true"], check=False)
subprocess.run(["defaults", "write", domain, "bench", "-bool", "true"], check=False)
# A launchd job in the GUI session, so it works over ssh too; stopped by its label.
with open(plist, "w") as f:
    keys = "".join(f"<key>{k}</key><string>{env[k]}</string>" for k in ("SEARCH_PROBE", "SEARCH_HEADLESS", "SEARCH_MCP_PORT", "SEARCH_NATIVE_HOSTS"))
    f.write('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
            f'<key>Label</key><string>{label}</string><key>EnvironmentVariables</key><dict>{keys}</dict>'
            '<key>RunAtLoad</key><true/><key>KeepAlive</key><false/><key>LimitLoadToSessionType</key><string>Aqua</string>'
            f'<key>ProgramArguments</key><array><string>{binary}</string></array>'
            f'<key>StandardOutPath</key><string>{log}</string><key>StandardErrorPath</key><string>{log}</string></dict></plist>')
subprocess.run(["launchctl", "bootstrap", f"gui/{os.getuid()}", plist], check=True)
started = True
limit = time.time() + 60
while not (health() and os.path.exists(os.path.join(folder, "agent.json")) and copper_pid()):
    if time.time() > limit:
        check(False, "probe world answers on its port", log)
    time.sleep(0.25)
probe = copper_pid()
print(f"  {app} · world {world} · port {port} · pid {probe}", flush=True)


def copper(*words, timeout=60):
    return subprocess.run([binary, "--cli", *words], env=env, capture_output=True, text=True, timeout=timeout)


def bench(*words, timeout=120):
    return subprocess.run([os.path.join(root, "bench"), "--world", world, *words], capture_output=True, text=True, timeout=timeout)


try:
    # 1. the CLI, by kind of call
    opened = copper("--json", "open", f"{base}/a.html")
    check(opened.returncode == 0, "copper open gives a tab", (opened.stderr or opened.stdout)[:200])
    time.sleep(2)  # the first page's web process and its helpers are up
    shot = os.path.join(tmp, "shot.png")
    kinds = [
        ("tabs", lambda i: copper("tabs")),
        ("open", lambda i: copper("open", f"{base}/{'ab'[i % 2]}.html?n={i}")),
        ("go", lambda i: copper("go", f"{base}/{'ba'[i % 2]}.html")),
        ("snapshot", lambda i: copper("snapshot")),
        ("text", lambda i: copper("text")),
        ("find", lambda i: copper("find", "to")),
        ("eval", lambda i: copper("eval", "document.title")),
        ("shot", lambda i: copper("shot", shot)),
        ("signin", lambda i: copper("signin", "--no-submit")),  # nothing saved here: the lookup still runs
        ("bitwarden", lambda i: copper("bitwarden", "status")),
        ("health", lambda i: copper("health")),
    ]
    each = max(1, calls // len(kinds))
    before = settled()
    print(f"  pipes at the start: {before} ({pipes()[1]} open in all); {each} calls of each kind", flush=True)
    made = 0
    for name, call in kinds:
        if name == "signin":
            copper("go", f"{base}/login.html")
        was, ok = settled(), 0
        for i in range(each):
            ok += call(i).returncode == 0
        now = settled()
        made += each
        print(f"  {name:9} {each} calls ({ok} ok)  pipes {was} → {now}  ({now - was:+d})", flush=True)
    after = settled()
    check(abs(after - before) <= slack, f"{made} CLI calls leave the pipe count flat (±{slack})", f"{before} → {after}")

    # 2. native messaging hosts
    bench("ext-folder", os.path.join(root, "docs/fixtures/fd-leak"), "--yes")
    ext = ""
    for _ in range(60):
        try:
            listed = json.loads(bench("extensions").stdout)["extensions"]
        except (ValueError, KeyError):
            listed = []
        ext = next((e["id"] for e in listed if e["name"] == "Copper fd-leak fixture" and e["loaded"]), "")
        if ext:
            break
        time.sleep(0.25)
    check(bool(ext), "the fixture extension loads")
    for name in ("gone", "echo", "talk"):
        with open(os.path.join(hosts, f"dev.copper.fdleak.{name}.json"), "w") as f:
            json.dump({"name": f"dev.copper.fdleak.{name}", "path": os.path.join(hosts, name), "type": "stdio",
                       "allowed_origins": [f"chrome-extension://{ext}/"]}, f)
    connect = """
      let ended = 0;
      for (let i = 0; i < COUNT; i++) {
        await new Promise((done) => {
          let port;
          try { port = chrome.runtime.connectNative("dev.copper.fdleak.gone"); } catch (e) { done(); return; }
          port.onDisconnect.addListener(() => { void chrome.runtime.lastError; ended++; done(); });
          // Said to a host that is already gone, as an extension greeting its app would.
          try { port.postMessage({ hello: i }); } catch (e) {}
          setTimeout(done, 5000);
        });
      }
      return ended;"""
    send = """
      let answered = 0;
      for (let i = 0; i < COUNT; i++) {
        try { const got = await chrome.runtime.sendNativeMessage("dev.copper.fdleak.echo", { n: i }); if (got && got.n === i) answered++; } catch (e) {}
      }
      return answered;"""
    # A host that stays connected still talks both ways, and goes when the port is let go.
    talk = """
      const port = chrome.runtime.connectNative("dev.copper.fdleak.talk");
      const heard = [];
      const three = new Promise((done) => {
        port.onMessage.addListener((m) => { heard.push(m.n); if (heard.length === 3) done(); });
        setTimeout(done, 5000);
      });
      await new Promise((r) => setTimeout(r, 300));
      for (const n of [1, 2, 3]) port.postMessage({ n });
      await three;
      port.disconnect();
      return heard.join(",");"""
    heard = bench("ext-worker", ext, talk).stdout.strip()
    check(heard == "1,2,3", "a connected host hears the port and is heard back", heard[:200])
    for _ in range(40):
        left = subprocess.run(["pgrep", "-f", os.path.join(hosts, "talk")], capture_output=True, text=True).stdout.split()
        if not left:
            break
        time.sleep(0.25)
    check(not left, "and it is stopped when the port disconnects", " ".join(left))

    def worker(js):
        """The number a batch in the worker returns. WebKit unloads an idle worker now and then
        and the bench then has no answer ("a result of an unsupported type"): asked once more."""
        for _ in range(2):
            got = bench("ext-worker", ext, js).stdout.strip()
            if got.isdigit():
                return int(got)
        return 0

    was = settled()
    ended, answered, batch = 0, 0, 25
    for start in range(0, connects, batch):
        count = str(min(batch, connects - start))
        ended += worker(connect.replace("COUNT", count))
    mid = settled()
    print(f"  connectNative ×{connects} to a host that exits at once ({ended} ended)  pipes {was} → {mid}  ({mid - was:+d}; {pipes()[1]} open in all)", flush=True)
    for start in range(0, connects, batch):
        count = str(min(batch, connects - start))
        answered += worker(send.replace("COUNT", count))
    now = settled()
    print(f"  sendNativeMessage ×{connects} ({answered} answered)  pipes {mid} → {now}  ({now - mid:+d})", flush=True)
    check(ended == connects and answered == connects, "every host ran, ended and answered", f"{ended} ended, {answered} answered of {connects}")
    check(copper_pid() == probe and health(), "Copper is still up after messages to hosts that had exited", f"pid {probe} → {copper_pid()}")
    check(abs(now - was) <= slack, f"{2 * connects} native hosts leave the pipe count flat (±{slack})", f"{was} → {now}")
    check(abs(now - before) <= slack, f"the pipe count is where it started (±{slack})", f"{before} → {now}")

    # 2b. content scripts registered anew, one by one, the way Bitwarden's worker does at every start:
    # each time the store was empty in between, WebKit left its database's three files open.
    def scriptdb():
        out = subprocess.run(["lsof", "-p", str(copper_pid())], capture_output=True, text=True).stdout
        return sum(1 for line in out.splitlines() if "RegisteredContentScripts.db" in line)

    def job(name, count=0):
        """What the worker itself answers; asked again while it is starting."""
        for _ in range(5):
            got = bench("ext-worker", ext, """
              const channel = new BroadcastChannel("fdleak");
              return await new Promise((done) => {
                channel.onmessage = ({ data }) => { if ("answer" in data) { channel.close(); done(String(data.answer)); } };
                channel.postMessage({ job: "%s", count: %d });
                setTimeout(() => done(""), 15000);
              });""" % (name, count)).stdout.strip()
            if got:
                return got
        return ""

    job("swap", 1)
    was = scriptdb()
    swapped = job("swap", 30)
    time.sleep(1)
    now = scriptdb()
    print(f"  content script registered anew ×{swapped}  script store files open {was} → {now}  ({now - was:+d})", flush=True)
    check(swapped == "30" and 0 < was and now <= was + slack, f"registering a content script anew leaves the script store's files flat (±{slack})", f"{was} → {now}")
    seen = job("rules")
    check(seen == "fixture error none error a,b 0", "the extension sees and removes only its own scripts", seen[:200])

    # 3. out of file handles is not "isn't running". The line is the pulse's own shape
    # (Breadcrumbs.swift), written into this throwaway world's trail; stopped, the probe is as
    # deaf as a Copper with no descriptor left to accept a connection with.
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
    with open(os.path.join(folder, "logs", "trail.log"), "a") as f:
        f.write(f"{stamp} {copper_pid()} pulse mem=1MB tabs=1 views=1 web=0MB top=- fds=4860 limit=4864 pipes=4800\n")
    os.kill(copper_pid(), signal.SIGSTOP)
    try:
        said = copper("tabs", timeout=30)
    finally:
        os.kill(copper_pid(), signal.SIGCONT)
    words = said.stderr + said.stdout
    check(said.returncode != 0 and "out of file handles (4860 of 4864 open)" in words and "isn't running" not in words,
          "a Copper at its limit is said to be out of file handles", words.strip()[:200])
    back = copper("tabs")
    check(back.returncode == 0, "and it answers again once it can", (back.stderr or back.stdout)[:200])
finally:
    cleanup()
    server.shutdown()

print(f"{len(failures)} failed: {', '.join(failures)}" if failures else "all passed")
sys.exit(1 if failures else 0)
