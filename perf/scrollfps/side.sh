#!/bin/zsh
# side.sh DIR WORLD LABEL [RUNS]: launch ~/src/DIR/build/Copper.app in WORLD, scroll only the column with
# `bench wheel` (in-app trackpad events at 120 Hz) RUNS times (default 3), and print per run the main thread's
# busy ms, longest pass and passes over 4 and 8.3 ms (`bench pace` log), with the display link's pacing.
# PROFILE=OUT also records a Time Profiler trace of the first run to OUT.trace.
D=$1 W=$2 L=$3 RUNS=${4:-3}
caffeinate -d -u -t 300 >/dev/null 2>&1 </dev/null &
cd ~/src/$D
open -n -a "$PWD/build/Copper.app" --env SEARCH_PROBE=$W --env SEARCH_MEASURE=1 --env SIDE_EXP=$SIDE_EXP --env SIDE_FLOOR=${SIDE_FLOOR:-60}
sleep 8
P=$(pgrep -f "src/$D/build/Copper.app" | head -1)
for i in $(seq 30); do WID=$(cua-driver call list_windows "{\"pid\": $P}" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print([w["window_id"] for w in d["windows"] if w["is_on_screen"] and w["bounds"]["height"]>500][0])' 2>/dev/null); [ -n "$WID" ] && break; sleep 1; done; sleep 8
cua-driver call bring_to_front "{\"pid\": $P, \"window_id\": $WID}" >/dev/null 2>&1; sleep 2
B="./bench --world $W"
summ() { python3 -c '
import json,sys
p=json.load(open(sys.argv[1])); f=json.load(open(sys.argv[2]))
ms=[m for _,m in p["log"]]
print("   busy %.0f ms  passes %d  longest %.1f ms  >4ms %d  >8.3ms %d  | link frame_ms %s dropped %s%%" % (p["busy"], p["passes"], p["longest"], sum(m>4 for m in ms), sum(m>8.3 for m in ms), {k:round(v,1) for k,v in f.get("frame_ms",{}).items()}, round(f.get("dropped_pct",0),1)))
' /tmp/side-pace.json /tmp/side-fps.json; }
echo "== $L ($W) rows: $($=B sections 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len(d.get("today",[]))+len(d.get("saved",[])))' 2>/dev/null)"
for r in $(seq $RUNS); do
  [ -n "$PROFILE" ] && [ $r = 1 ] && { rm -rf $PROFILE.trace; xctrace record --template 'Time Profiler' --attach $P --time-limit 5s --output $PROFILE.trace >/dev/null 2>&1 & XP=$!; sleep 2.5; }
  $=B pace reset >/dev/null; $=B scrollfps start >/dev/null
  for i in 1 2; do $=B wheel 3000 --steps 120 --hz 120 --at ${AT:-120,600} >/dev/null; sleep 0.3; $=B wheel -3000 --steps 120 --hz 120 --at ${AT:-120,600} >/dev/null; sleep 0.3; done
  $=B scrollfps stop > /tmp/side-fps.json; $=B pace > /tmp/side-pace.json
  echo "  run $r:"; summ
  [ -n "$PROFILE" ] && [ $r = 1 ] && wait $XP
done
kill $P; sleep 2
