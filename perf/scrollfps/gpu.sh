#!/bin/zsh
# gpu.sh LABEL PID WID X Y: GPU residency + WindowServer/app CPU while cua-driver scrolls PID's window at X,Y (window-local) for ~6 s
L=$1 P=$2 WID=$3 X=$4 Y=$5
caffeinate -d -u -t 60 >/dev/null 2>&1 </dev/null &
cua-driver call bring_to_front "{\"pid\": $P, \"window_id\": $WID}" >/dev/null 2>&1; sleep 1
rm -f ~/src/copper-scroll/perf/scrollfps/reports.jsonl
sudo -n powermetrics --samplers gpu_power,tasks --show-process-gpu -n 1 -i 6000 > /tmp/pm.txt 2>&1 &
PM=$!
sleep 0.3
for i in 1 2 3; do
  cua-driver call scroll "{\"pid\": $P, \"window_id\": $WID, \"x\": $X, \"y\": $Y, \"direction\": \"down\", \"amount\": 25}" >/dev/null 2>&1; sleep 0.9
  cua-driver call scroll "{\"pid\": $P, \"window_id\": $WID, \"x\": $X, \"y\": $Y, \"direction\": \"up\", \"amount\": 25}" >/dev/null 2>&1; sleep 0.9
done
wait $PM
echo "== $L"
grep -E "GPU HW active residency|GPU Power" /tmp/pm.txt | cut -c1-40
grep -E "^(Name|WindowServer|Copper|Safari|com.apple.WebKit)" /tmp/pm.txt | head -8 | cut -c1-140
(cd ~/src/copper-scroll/perf/scrollfps; python3 stats.py 60 2>/dev/null | head -6)
