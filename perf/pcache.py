import sys, time, json
sys.path.insert(0, '.')
import perf, family
W = 'p1204'
def unowned():
    f = family.family(perf.pid_of(W))
    heat = perf.ask(W, {"do": "heat"}).get("tabs", [])
    pids = {t.get("pid") for t in heat}
    return [(p['pid'], p['mb']) for p in f['procs'] if p['kind'] == 'WebContent' and p['pid'] not in pids], f['total_mb']
print('start', unowned())
t = perf.ask(W, {"do": "open", "url": "https://en.wikipedia.org/wiki/Copper"})
perf.ask(W, {"do": "wait", "id": t["id"], "seconds": 20}, timeout=30); time.sleep(3)
print('wiki loaded', unowned())
for u in ["https://www.bbc.com/news", "https://github.com/copper-browser/Copper", "https://news.ycombinator.com/"]:
    perf.ask(W, {"do": "go", "id": t["id"], "url": u})
    perf.ask(W, {"do": "wait", "id": t["id"], "seconds": 20}, timeout=30); time.sleep(4)
    print('went', u, unowned())
time.sleep(20)
print('+20s', unowned())
perf.ask(W, {"do": "close", "id": t["id"]}); time.sleep(10)
print('closed+10s', unowned())
