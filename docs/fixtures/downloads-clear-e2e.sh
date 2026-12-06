#!/bin/bash
# Downloads › Clear empties the popover for good, end to end in a headless probe world:
# three downloads, Clear, one more download: the popover holds only the new one.
# Before the fix Clear only dropped the session rows; the kept list brought them back.
#
# A fresh SEARCH_PROBE world, headless; a local server on 127.0.0.1 only. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="dlclear-$$"
folder="$HOME/Library/Application Support/Copper ($world)"
domain="com.collinrijock.copper.test.$world"
tmp="$(mktemp -d)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  defaults delete "$domain" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$domain.plist"
  rm -rf "$folder" "$tmp"
}
trap cleanup EXIT
fail() { echo "FAIL $*"; exit 1; }
ok() { echo "ok   $*"; }

if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then
  (cd "$root" && ./build.sh) >"$tmp/build.log" 2>&1 || fail "build: $(grep -m 1 'error:' "$tmp/build.log" | cut -c1-240)"
fi
app="${COPPER_APP:-$root/build/Copper.app}/Contents/MacOS/Copper"
[ -x "$app" ] || fail "no Copper executable at $app"

defaults write "$domain" bench -bool true
defaults write "$domain" welcomed -bool true
bench() { "$root/bench" --world "$world" "$@"; }
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4734}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

mkdir -p "$tmp/site"; for f in one.pdf two.zip three.txt four.pdf; do head -c 2048 /dev/zero > "$tmp/site/$f"; done
port=$((20000 + $$ % 20000))
(cd "$tmp/site" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) & server=$!; disown
trap 'kill $server 2>/dev/null; cleanup' EXIT
sleep 1
t="$(bench open "http://127.0.0.1:$port/")"; bench wait "$t" 10 >/dev/null; bench select "$t" >/dev/null
for f in one.pdf two.zip three.txt; do bench downloads start "http://127.0.0.1:$port/$f" >/dev/null; done
sleep 3
kept="$(bench downloads | jq '.kept')"; [ "$kept" = 3 ] || fail "three downloads kept $kept"
bench downloads clear >/dev/null
kept="$(bench downloads | jq '.kept')"; [ "$kept" = 0 ] || fail "after Clear $kept downloads are still kept (they come back in the popover)"
bench downloads start "http://127.0.0.1:$port/four.pdf" >/dev/null; sleep 2
got="$(bench downloads | jq -r '[.items[].name] | join(",")'),kept=$(bench downloads | jq '.kept')"
[ "$got" = "four.pdf,kept=1" ] || fail "after Clear and one more download: $got"
ok "Clear empties the list; the next download is the only row"
