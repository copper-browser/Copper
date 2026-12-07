#!/bin/bash
# Cross-device sync, two real Macs: a change on one, timed until the other has it.
# Copper Cloud legs (both ways, deletes, a conflict, a sleeping Mac, offline then
# back, two pins on one site, a new device by pairing code) and, with
# ICLOUD=1, the same basics through iCloud Drive (docs/icloud-sync.md).
#
#   docs/fixtures/sync-devices.sh "<link code of a TEST copper-cloud>"
#
# Run it from any machine that can ssh to both Macs. Never touches anyone's own
# Copper: every Copper here is a headless probe world (sdva/sdvb/sdvc), with
# a fresh account on the test instance, and is stopped at the end.
#
#   HA, HB      ssh hosts of the two Macs (mac-mini, personal-laptop)
#   APP_A/APP_B Copper.app on each, path on that Mac ($HOME/hc/sync/Copper.app)
#   BENCH_DIR   folder on each Mac holding this repo's ./bench (hc/sync)
#   DOWN, UP    commands that take the test cloud off the network and back
#               (e.g. kill / start copper-cloud); unset = the offline leg is skipped
#   ICLOUD=1    also the iCloud Drive leg (a test folder in iCloud Drive)
#   WAIT        seconds a change may take (90; iCloud legs 300)
#
# Prints one line per check with how long it took; exits 1 if any failed.
set -uo pipefail
LINK=${1:?link code of a test copper-cloud}
HOSTPORT=$(python3 -c 'import sys; from urllib.parse import urlparse; print(urlparse(sys.argv[1]).netloc)' "$LINK")
HA=${HA:-mac-mini}; HB=${HB:-personal-laptop}
APP_A=${APP_A:-'$HOME/hc/sync/Copper.app'}; APP_B=${APP_B:-'$HOME/hc/sync/Copper.app'}
BENCH_DIR=${BENCH_DIR:-hc/sync}; WAIT=${WAIT:-90}
case "$APP_A$APP_B" in */Applications/*) echo "APP_A/APP_B must be a test copy, not an installed Copper"; exit 1 ;; esac
S=$(date +%s); EMAIL="sync-$S@example.com"; PW="correct-horse-battery"
PASS=0; FAIL=0; FAILED=()

on() { local host=$1 world=$2; shift 2; timeout 60 ssh -o BatchMode=yes "$host" "cd ~/$BENCH_DIR && ./bench --world $world $(printf '%q ' "$@")"; }
A() { on "$HA" sdva "$@"; }; B() { on "$HB" sdvb "$@"; }; C() { on "$HA" sdvc "$@"; }
E() { on "$HA" sdve "$@"; }; F() { on "$HB" sdvf "$@"; }
j() { python3 -c "import sys,json; d=json.load(sys.stdin); print($1)"; }

APPS=()  # host world app, for stop
launch() { # host world port app [keep: relaunch on its own data]
  [ -n "${5:-}" ] || APPS+=("$1 $2 $4")
  timeout 60 ssh -o BatchMode=yes "$1" "
    [ -n '${5:-}' ] || { rm -rf ~/Library/Application\ Support/Copper\ \($2\); defaults delete com.collinrijock.copper.test.$2 2>/dev/null; }
    defaults write com.collinrijock.copper.test.$2 bench -bool true
    defaults write com.collinrijock.copper.test.$2 welcomed -bool true
    SEARCH_PROBE=$2 SEARCH_HEADLESS=1 SEARCH_MCP_PORT=$3 nohup $4/Contents/MacOS/Copper > /tmp/copper-sync-$S-$2.log 2>&1 &
    echo \$! > /tmp/copper-sync-$S-$2.pid"
  for _ in $(seq 1 60); do on "$1" "$2" tabs >/dev/null 2>&1 && return 0; sleep 1; done
  echo "bench never answered in $2 on $1"; exit 1
}
# sig HOST WORLD APP SIGNAL: only to the Copper this run started there, at that exact path
sig() { timeout 20 ssh -o BatchMode=yes "$1" "pid=\$(cat /tmp/copper-sync-$S-$2.pid 2>/dev/null) && [ \"\$(ps -p \$pid -o command= 2>/dev/null)\" = \"$3/Contents/MacOS/Copper\" ] && kill -$4 \$pid"; }
stop() { # host world app [keep]: only the Copper this run started, at that exact path, resumed if stopped, gone before its files go
  timeout 60 ssh -o BatchMode=yes "$1" "f=/tmp/copper-sync-$S-$2.pid; pid=\$(cat \$f 2>/dev/null) || exit 0
    if [ \"\$(ps -p \$pid -o command= 2>/dev/null)\" = \"$3/Contents/MacOS/Copper\" ]; then
      kill -CONT \$pid; kill \$pid; for _ in 1 2 3 4 5 6 7 8 9 10; do ps -p \$pid >/dev/null || break; sleep 1; done
      ps -p \$pid >/dev/null && { echo 'probe $2 would not quit; its files stay'; exit 1; }
    fi
    rm -f \$f; [ -n '${4:-}' ] && exit 0; rm -rf ~/Library/Application\\ Support/Copper\\ \\($2\\); defaults delete com.collinrijock.copper.test.$2 2>/dev/null; true"; }

# until NAME CONDITION [SECONDS]: no "sync now" — the time the real path takes.
until_() {
  local what=$1 test=$2 n=${3:-$WAIT} t0; t0=$(date +%s.%N); local end=$(( $(date +%s) + n ))
  while [ "$(date +%s)" -lt $end ]; do
    if eval "$test" >/dev/null 2>&1; then PASS=$((PASS+1)); printf '  ok   %-52s %6.1f s\n' "$what" "$(python3 -c "import time; print(time.time() - $t0)")"; return 0; fi
    sleep 1
  done
  FAIL=$((FAIL+1)); FAILED+=("$what"); printf '  FAIL %-52s (>%s s)\n' "$what" "$n"; return 1
}
# pin_id WORLD URL-PART: the tab id of that pin (the active pin's line starts with ●)
# need NAME CMD…: a leg's precondition; failing it fails the run and skips the leg
need() { local what=$1; shift; "$@" && return 0; FAIL=$((FAIL+1)); FAILED+=("precondition: $what"); echo "  FAIL precondition: $what"; return 1; }
pin_id() { local id; id=$("$1" pins | awk -v u="$2" 'index($0,u){for(i=1;i<=NF;i++) if ($i ~ /^[0-9a-f]{8}$/) {print $i; exit}}'); [ -n "$id" ] && echo "$id"; }
# lacks PATTERN CMD…: CMD answered, and without PATTERN (a failed read is never a pass)
lacks() { local pat=$1 out; shift; out=$("$@") || return 1; [ -n "$out" ] && ! grep -q -- "$pat" <<<"$out"; }
look() { "$1" cloud doc settings | grep -o '"look": "[a-z]*"'; }
cleanup() { for a in "${APPS[@]}"; do stop $a; done; }
trap cleanup EXIT

echo "== two Macs on one account: $HA (A), $HB (B)"
launch "$HA" sdva 4631 "$APP_A"; launch "$HB" sdvb 4632 "$APP_B"
A cloud link "$LINK" >/dev/null; B cloud link "$LINK" >/dev/null
A cloud signup "$EMAIL" "$PW" Sync | j 'd.get("signedIn")' | grep -q True || { echo "signup failed"; exit 1; }
B cloud signin "$EMAIL" "$PW" >/dev/null
A cloud sync on all >/dev/null; B cloud sync on all >/dev/null; sleep 5

echo "== a change on one Mac reaches the other"
A cloud bookmark "https://example.com/bm-$S" "A's bookmark" >/dev/null
until_ "bookmark A → B" "B cloud doc bookmarks | grep -q bm-$S"
B cloud bookmark "https://example.com/bmb-$S" "B's bookmark" >/dev/null
until_ "bookmark B → A" "A cloud doc bookmarks | grep -q bmb-$S"
A cloud pin "https://example.org/pin-$S" >/dev/null
until_ "pin A → B" "B pins | grep -q pin-$S"
A icloud setting look dark >/dev/null
until_ "setting (look) A → B" "B cloud doc settings | grep -q '\"look\": \"dark\"'"
A cloud open "https://example.net/open-$S" >/dev/null
until_ "A's open tab listed on B" "B cloud devices | grep -q open-$S"
until_ "history A → B" "B spaces history open-$S | grep -q open-$S"

echo "== deletes"
A icloud unbookmark "https://example.com/bm-$S" >/dev/null
until_ "bookmark deleted on A, gone on B" "lacks bm-$S B cloud doc bookmarks"
A cloud pin "https://www.iana.org/unpin-$S" >/dev/null
until_ "second pin A → B" "B pins | grep -q unpin-$S"
A unpin "$(pin_id A unpin-$S)" >/dev/null
until_ "unpinned on A, gone on B" "lacks unpin-$S B pins"

echo "== conflict: the same pin filed in two folders at once"
A groups new FA >/dev/null; B groups new FB >/dev/null; sleep 5
A groups assign "$(pin_id A pin-$S)" FA >/dev/null & B groups assign "$(pin_id B pin-$S)" FB >/dev/null; wait
folder() { "$1" groups | j '",".join(g["name"] for g in d["groups"] if g["tabs"])'; }
until_ "both Macs agree on the pin's folder" '[ -n "$(folder A)" ] && [ "$(folder A)" = "$(folder B)" ]' 30

echo "== two pins on one site (two accounts): both sync, through a relaunch, and go one at a time"
count() { "$1" pins | grep -c "$2"; }
A cloud pin "https://example.org/a-$S" >/dev/null
until_ "A's second example.org pin → B" "B pins | grep -q example.org/a-$S"
until_ "A keeps both example.org pins" "[ \"\$(count A example.org/)\" = 2 ]" 5
sleep 15
until_ "no copies: B has exactly two example.org pins" "[ \"\$(count B example.org/)\" = 2 ]" 5
need "A quit" stop "$HA" sdva "$APP_A" keep && launch "$HA" sdva 4631 "$APP_A" keep; sleep 20
until_ "after A relaunches, still two on each Mac" "[ \"\$(count A example.org/)\" = 2 ] && [ \"\$(count B example.org/)\" = 2 ]" 30
B unpin "$(pin_id B example.org/a-$S)" >/dev/null
until_ "B unpins the second, A loses it" "lacks example.org/a-$S A pins"
until_ "and A keeps the first" "A pins | grep -q example.org/pin-$S" 5
A cloud pin "https://example.org/a-$S" >/dev/null
until_ "pinned again on A → B" "B pins | grep -q example.org/a-$S"

echo "== B asleep (SIGSTOP) while A changes things"
if need "B stopped" sig "$HB" sdvb "$APP_B" STOP; then
  A cloud bookmark "https://example.com/slept-$S" "while B slept" >/dev/null; sleep 20
  need "B resumed" sig "$HB" sdvb "$APP_B" CONT && until_ "B has it after waking" "B cloud doc bookmarks | grep -q slept-$S"
fi

if [ -n "${DOWN:-}" ] && [ -n "${UP:-}" ]; then
  echo "== offline: the cloud goes away, both Macs change things, it comes back"
  eval "$DOWN"
  # really gone, or every "offline" check below would pass through ordinary sync
  if need "the cloud went away" sh -c "! curl -sk --max-time 5 https://$HOSTPORT/healthz >/dev/null"; then
  A cloud bookmark "https://example.com/offA-$S" "offline A" >/dev/null
  B cloud bookmark "https://example.com/offB-$S" "offline B" >/dev/null
  A cloud pin "https://github.com/offA-$S" >/dev/null
  B icloud setting look light >/dev/null
  B icloud unbookmark "https://example.com/bmb-$S" >/dev/null
  sleep 15; eval "$UP"
  need "the cloud came back" sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do curl -sk --max-time 5 https://$HOSTPORT/healthz >/dev/null && exit 0; sleep 1; done; exit 1"
  until_ "offline bookmark A → B" "B cloud doc bookmarks | grep -q offA-$S" 120
  until_ "offline bookmark B → A" "A cloud doc bookmarks | grep -q offB-$S" 120
  until_ "offline pin A → B" "B pins | grep -qi offA-$S" 120
  until_ "offline setting B → A" "A cloud doc settings | grep -q '\"look\": \"light\"'" 120
  until_ "offline delete B → A" "lacks bmb-$S A cloud doc bookmarks" 120
  fi
else
  echo "== offline leg skipped (set DOWN and UP)"
fi

echo "== a new device joins with a pairing code"
launch "$HA" sdvc 4633 "$APP_A"
C cloud bookmark "https://example.com/c-own-$S" "C's own" >/dev/null
C cloud pair "$(A cloud pairing-code | j 'd.get("link") or d.get("code")')" >/dev/null
until_ "C has A's pins" "C pins | grep -q pin-$S"
until_ "C has both example.org pins" "[ \"\$(count C example.org/)\" = 2 ]" 30
until_ "C has the bookmarks" "C cloud doc bookmarks | grep -q slept-$S"
until_ "C's own bookmark reaches A" "A cloud doc bookmarks | grep -q c-own-$S"
until_ "C took the account's look, not its own default" "a=\$(look A) && [ -n \"\$a\" ] && [ \"\$(look C)\" = \"\$a\" ]" 30

if [ -n "${ICLOUD:-}" ]; then
  echo "== iCloud Drive: two other worlds through a test folder"
  T="Copper Sync Test $S"; ID="Library/Mobile Documents/com~apple~CloudDocs/$T"
  for h in "$HA" "$HB"; do timeout 30 ssh "$h" "mkdir -p ~/'$ID'; ln -sfn ~/'$ID' ~/$BENCH_DIR/icloud-$S"; done
  launch "$HA" sdve 4635 "$APP_A"; launch "$HB" sdvf 4636 "$APP_B"
  E icloud folder "~/$BENCH_DIR/icloud-$S" >/dev/null
  E cloud bookmark "https://example.com/ic-a-$S" "iCloud A" >/dev/null
  PHRASE=$(E icloud on | j 'd.get("phrase","")')
  until_ "the sealed folder reached $HB" "F icloud folder '~/$BENCH_DIR/icloud-$S' | grep -q '\"holdsData\": true'" 300
  F icloud join $PHRASE >/dev/null
  until_ "bookmark A → B (iCloud)" "F cloud doc bookmarks | grep -q ic-a-$S" 300
  F cloud bookmark "https://example.com/ic-b-$S" "iCloud B" >/dev/null
  until_ "bookmark B → A (iCloud)" "E cloud doc bookmarks | grep -q ic-b-$S" 300
  E cloud pin "https://example.org/ic-pin-$S" >/dev/null
  until_ "pin A → B (iCloud)" "F pins | grep -q ic-pin-$S" 300
  E icloud unbookmark "https://example.com/ic-a-$S" >/dev/null
  until_ "delete A → B (iCloud)" "lacks ic-a-$S F cloud doc bookmarks" 300
  E icloud off delete >/dev/null 2>&1
  for h in "$HA" "$HB"; do timeout 30 ssh "$h" "rm -rf ~/'$ID' ~/$BENCH_DIR/icloud-$S"; done
fi

echo "== $PASS passed, $FAIL failed"
for f in "${FAILED[@]}"; do echo "   failed: $f"; done
[ "$FAIL" -eq 0 ]
