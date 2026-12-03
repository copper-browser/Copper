#!/bin/zsh
# measure.sh DIR WORLD LABEL: launch DIR/build/Copper.app in WORLD, scroll the page and the column with
# `bench wheel` (in-app trackpad events), print main-thread pacing and busy time (`bench pace`) and the page's rAF.
# NOWATCH=1 skips the two-watches check (it spins a build without the PageMic fix for good).
D=$1 W=$2 L=$3
caffeinate -d -u -t 200 >/dev/null 2>&1 </dev/null &
cd ~/src/$D
open -n -a "$PWD/build/Copper.app" --env SEARCH_PROBE=$W --env SEARCH_MEASURE=1
sleep 8
P=$(pgrep -f "src/$D/build/Copper.app")
for i in $(seq 30); do WID=$(cua-driver call list_windows "{\"pid\": $P}" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print([w["window_id"] for w in d["windows"] if w["is_on_screen"] and w["bounds"]["height"]>500][0])' 2>/dev/null); [ -n "$WID" ] && break; sleep 1; done; sleep 8
cua-driver call bring_to_front "{\"pid\": $P, \"window_id\": $WID}" >/dev/null 2>&1; sleep 2
j() { python3 -c 'import json,sys; d=json.load(sys.stdin); f=lambda v: {k:round(x,1) for k,x in v.items()} if isinstance(v,dict) else (round(v,1) if isinstance(v,float) else v); print("  ", {k:f(v) for k,v in d.items() if k in sys.argv[1].split(",")})' $1; }
B="./bench --world $W"
run() { # NAME AT
  rm -f ~/src/copper-scroll/perf/scrollfps/reports.jsonl
  $=B pace reset >/dev/null; $=B scrollfps start >/dev/null
  for i in 1 2 3; do $=B wheel 2000 --steps 90 --hz 60 ${=2} >/dev/null; sleep 0.4; $=B wheel -2000 --steps 90 --hz 60 ${=2} >/dev/null; sleep 0.4; done
  echo " $1 main-thread frames:"; $=B scrollfps stop | j frame_ms,dropped_pct
  echo " $1 main busy:"; $=B pace | j busy,passes,longest
}
echo "== $L ($W)"
$=B pace reset >/dev/null; sleep 5; echo " idle 5 s:"; $=B pace | j busy,passes,longest
# Two microphone watches from one page (what YouTube and claude.ai pins ended up with): how often they are answered in 2 s.
[ "$NOWATCH" = 1 ] || { TAB=$($=B stage | python3 -c 'import json,sys; print(json.load(sys.stdin)["windows"][0]["active"]["tab"])')
$=B eval $TAB "(() => { window.__n = 0; const w = () => webkit.messageHandlers.copperMic.postMessage({op: 'watch', busy: false}).then(a => { if (a && typeof a.busy === 'boolean') { window.__n++; w(); } }, () => {}); w(); w(); return 'two watches'; })()" >/dev/null
$=B pace reset >/dev/null; sleep 2; echo " two watches, 2 s: answers $($=B eval $TAB 'window.__n')"; $=B pace | j busy,passes,longest; }
run page ""
[ -s ~/src/copper-scroll/perf/scrollfps/reports.jsonl ] && (cd ~/src/copper-scroll/perf/scrollfps; python3 stats.py 60 | sed 's/^/  /' | head -6)
run column "--at 120,600"
$=B backdrop | grep -m1 '"mode"'
kill $P; sleep 2
