#!/bin/bash
# The page on screen in a window nobody can see sleeps, if it is a heavy one
# (Fork: unseen).
#
# December 2026: a shop page browsed for an hour and left on screen behind
# another app held 1.3 GB; the same page opened afresh took 370 MB. The idle
# sweep passed over whatever a window was showing.
#
#   1. Heavy and in sight: it stays. Light and out of sight: it stays.
#      Heavy, out of sight, but a pin: it stays.
#   2. Heavy and out of sight past the wait: the sweep puts it to sleep.
#   3. An agent asking for it then gets the page, not an empty one.
#   4. Asleep again, and the window comes back: it is loaded, still the tab
#      the window is on.
#
# A headless window is never seen, so `bench sleep unseen SECONDS` and `sleep
# seen` say what macOS would. A fresh SEARCH_PROBE world; no network, no real
# Copper world touched.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="unseen-$$"
folder="$HOME/Library/Application Support/Copper ($world)"
domain="com.collinrijock.copper.test.$world"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  defaults delete "$domain" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$domain.plist"
  rm -rf "$folder"
}
trap cleanup EXIT
fail() { echo "FAIL $*"; exit 1; }
app="${COPPER_APP:-$root/build/Copper.app}/Contents/MacOS/Copper"
[ -x "$app" ] || fail "no Copper executable at $app (./build.sh first)"

page="file://$root/docs/fixtures/heavy.html"
mkdir -p "$folder"
cat >"$folder/session.json" <<JSON
{"active":1,"pins":[{"url":"$page?name=pin&mb=600","title":"pin","pin":"P"}],
 "tabs":[{"url":"$page?name=pin&mb=600","title":"pin","pin":"P"},
  {"url":"$page?name=light","title":"light"},{"url":"$page?name=heavy&mb=600","title":"heavy"}]}
JSON
defaults write "$domain" bench -bool true
defaults write "$domain" welcomed -bool true
defaults write "$domain" memory.trim -bool false
defaults write "$domain" sleep.heavy -int 500
defaults write "$domain" sleep.after -int 6       # the half hour; the sweep every five seconds
defaults write "$domain" agents.linger -int 2
port=$(python3 -c "import socket; s=socket.socket(); s.bind(('127.0.0.1',0)); print(s.getsockname()[1])")
token=$(python3 -c "import secrets; print(secrets.token_hex(32))")
printf '{"enabled":true,"port":%s,"token":"%s","announces":false,"jev":false}' "$port" "$token" >"$folder/agent.json"
mcp() { curl -s -m 20 -X POST "http://127.0.0.1:$port/mcp" -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}"; }
bench() { "$root/bench" --world "$world" "$@"; }
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 "$app" >/dev/null 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
id() { bench tabs | grep -E " (\[.\] )?$1  " | grep -oE '[0-9a-f]{8}' | head -1; }
on() { local tab; tab="$(id "$1")"; [ -n "$tab" ] || fail "no tab $1: $(bench tabs)"; bench sleep seen >/dev/null; bench select "$tab" >/dev/null; bench wait "$tab" 20 >/dev/null; }
loaded() { bench heat | grep -q "  $1\$"; }
total() { bench heat | tail -1 | awk '{print $1}'; }

on heavy; sleep 14
loaded heavy || fail "a heavy page in sight was put to sleep"
on light; bench sleep unseen 100 >/dev/null; sleep 14
loaded light || fail "a light page was put to sleep"
on pin; bench sleep unseen 100 >/dev/null; sleep 14
loaded pin || fail "a pin was put to sleep"
echo "ok 1 in sight, light, or a pin: it stays"

on heavy; before="$(total)"; bench sleep unseen 100 >/dev/null; sleep 14
loaded heavy && fail "the heavy page is still loaded: $(bench sleep "$(id heavy)" | tr -d '\n')"
echo "ok 2 out of sight, $before → $(total) MB"

got="$(mcp browser_evaluate '{"function":"() => document.title + \" \" + held.length"}')"
echo "$got" | grep -q 'heavy 12' || fail "the agent did not get the page: $(echo "$got" | cut -c1-300)"
echo "ok 3 an agent asking for it gets the page"

for _ in {1..12}; do sleep 3; bench sleep unseen 100 >/dev/null; loaded heavy || break; done
loaded heavy && fail "it did not sleep again after the agent was done"
bench sleep seen >/dev/null
for _ in {1..20}; do [ "$(bench eval "$(id heavy)" 'document.title' 2>/dev/null)" = heavy ] && break; sleep 0.25; done
[ "$(bench eval "$(id heavy)" 'document.title+held.length+document.visibilityState')" = heavy12visible ] || fail "the window came back to no page"
bench tabs | grep -E '^\*|^>|●' | head -1 || true
echo "ok 4 the window comes back and so does its page"
echo PASS
