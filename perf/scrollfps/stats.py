# Frame-time spread of reports.jsonl: python3 stats.py [HZ] [reports.jsonl] [--since N]
import json, sys, statistics
hz = float(sys.argv[1]) if len(sys.argv) > 1 else 60
path = sys.argv[2] if len(sys.argv) > 2 else 'reports.jsonl'
period = 1000 / hz
def spread(r):
    d = [b - a for a, b in zip(r['t'], r['t'][1:])]
    if not d: return None
    s = sorted(d)
    missed = sum(max(0, round(x / period) - 1) for x in d)
    return dict(frames=len(d), p50=round(statistics.median(d), 1), p95=round(s[int(.95 * (len(s) - 1))], 1),
                max=round(s[-1], 1), dropped=round(100 * missed / (len(d) + missed), 1),
                moved=r.get('moved'), travel=r.get('travel'), long=r.get('long'))
for line in open(path):
    if not line.strip(): continue
    r = json.loads(line)
    print('rAF', r['page'], spread(r))
