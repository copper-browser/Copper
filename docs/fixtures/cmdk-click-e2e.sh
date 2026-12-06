#!/bin/bash
# A click on a ⌘K row does what ↩ on it does, end to end in a headless probe world:
# another space's tab is switched to, and a command row (Split View) runs.
# Before the fix the tab's address loaded into the tab you were on, and the command did nothing.
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="cmdkclick-$$"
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
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4736}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

printf '<meta charset="utf-8"><title>Here</title><p>here' > "$tmp/here.html"
printf '<meta charset="utf-8"><title>Elsewhere quarterly notes</title><p>there' > "$tmp/there.html"
url() { bench stage | jq -r '.windows[0].active.url'; }
row() { bench summon "$1" | jq -r --arg k "$2" '[.rows[] | select(.key | startswith($k))][0].index'; }

bench spaces new Second >/dev/null; bench spaces select 1 >/dev/null
there="$(bench open "file://$tmp/there.html")"; bench wait "$there" 10 >/dev/null
bench spaces select 0 >/dev/null
here="$(bench open "file://$tmp/here.html")"; bench wait "$here" 10 >/dev/null; bench select "$here" >/dev/null; sleep 0.5

# 1. another space's tab
n="$(row "Elsewhere quarterly" "Elsewhere quarterly")"; [ "$n" != null ] || fail "⌘K has no row for the other space's tab"
bench summon "Elsewhere quarterly" --click "$n" >/dev/null; sleep 0.8
[ "$(url)" = "file://$tmp/there.html" ] || fail "a click on another space's tab left $(url) in front"
[ "$(bench stage | jq -r '.windows[0].active.tab')" = "$there" ] || fail "the click opened the address in another tab instead of switching to $there"
ok "a click on another space's tab switches to it"

# 2. a command row
bench spaces select 0 >/dev/null; bench select "$here" >/dev/null; sleep 0.5
n="$(row "split view" "Split View")"; [ "$n" != null ] || fail "⌘K has no Split View row"
bench summon "split view" --click "$n" >/dev/null; sleep 0.8
[ "$(bench probe | jq -r '.panes.split')" = true ] || fail "a click on Split View did not split the window (front: $(url))"
ok "a click on a command row runs it (Split View on)"
