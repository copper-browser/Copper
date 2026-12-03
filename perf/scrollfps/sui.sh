#!/bin/zsh
# sui.sh DIR WORLD AT OUT: SwiftUI trace of two wheel flicks; prints the views whose body ran most
D=$1 W=$2 AT=$3 OUT=$4
caffeinate -d -u -t 200 >/dev/null 2>&1 </dev/null &
cd ~/src/$D
open -n -a "$PWD/build/Copper.app" --env SEARCH_PROBE=$W --env SEARCH_MEASURE=1; sleep 8
P=$(pgrep -f "src/$D/build/Copper.app")
for i in $(seq 30); do WID=$(cua-driver call list_windows "{\"pid\": $P}" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print([w["window_id"] for w in d["windows"] if w["is_on_screen"] and w["bounds"]["height"]>500][0])' 2>/dev/null); [ -n "$WID" ] && break; sleep 1; done; sleep 8
cua-driver call bring_to_front "{\"pid\": $P, \"window_id\": $WID}" >/dev/null 2>&1; sleep 2
rm -rf $OUT.trace
xctrace record --template SwiftUI --attach $P --time-limit 6s --output $OUT.trace >/dev/null 2>&1 &
sleep 2.5
./bench --world $W wheel 1500 --steps 90 --hz 60 ${=AT} >/dev/null; ./bench --world $W wheel -1500 --steps 90 --hz 60 ${=AT} >/dev/null
wait; kill $P; sleep 2
timeout 170 xctrace export --input $OUT.trace --xpath '/trace-toc/run[@number="1"]/data/table[@schema="swiftui-updates"]' > $OUT.xml 2>/dev/null
python3 - $OUT.xml <<'PY'
import xml.etree.ElementTree as ET, collections, sys
root=ET.parse(sys.argv[1]).getroot()
cols=[c.findtext('mnemonic') for c in root.iter('col')]
ids={}; cnt=collections.Counter(); dur=collections.Counter()
for row in root.iter('row'):
    vals=[]
    for el in row:
        if 'ref' in el.attrib: el=ids.get(el.attrib['ref'], el)
        elif 'id' in el.attrib: ids[el.attrib['id']]=el
        vals.append(el)
    d=dict(zip(cols, vals)); e=d.get('description'); k=(e.attrib.get('fmt') or e.text or '') if e is not None else ''
    if not k.startswith('DynamicBody') and not k.startswith('StaticBody'): continue
    try: ms=int(d['duration'].text)/1e6
    except: ms=0
    cnt[k]+=1; dur[k]+=ms
print('total body ms', round(sum(dur.values()),1), 'bodies', sum(cnt.values()))
for k,v in dur.most_common(12): print(' ', round(v,1),'ms', cnt[k], k.replace('DynamicBody<','').replace(', MainThreadFlags>','')[:90])
PY
