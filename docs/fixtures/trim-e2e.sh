#!/bin/bash
# A heavy page that never sleeps gives back what it only cached (Fork: trim).
#
# December 2026: on a 16 GB Mac the heaviest page was past a gigabyte in more
# than half of the minutes of two weeks, nearly always one the idle sweep may
# not touch: a pin, or the page on screen.
#
#   1. A page on screen that has gone through 700 MB of garbage is heavy.
#   2. Nobody asks: the sweep trims it within its minute (ten seconds here).
#      It weighs at least 100 MB less, and is the same page: not reloaded,
#      scrolled where it was, what was typed still there.
#   3. A page gone to from it is trimmed too, and Back still finds the first
#      as it was left. (`org.WebKit.lowMemory`, the first way tried, lost it.)
#
# A fresh SEARCH_PROBE world, headless; no network, no real Copper world
# touched. `memory.trim` off as the first argument shows the page without it.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="trim-$$"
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

mkdir -p "$folder"
cat >"$folder/session.json" <<JSON
{"active":0,"tabs":[{"url":"file://$root/docs/fixtures/leftovers.html?mb=700","title":"page"}]}
JSON
defaults write "$domain" bench -bool true
defaults write "$domain" welcomed -bool true
defaults write "$domain" sleep.heavy -int 300
defaults write "$domain" sleep.after -int 40      # the sweep every ten seconds
[ "${1:-}" = off ] && defaults write "$domain" memory.trim -bool false
bench() { "$root/bench" --world "$world" "$@"; }
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 "$app" >/dev/null 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
tab="$(bench tabs | grep -oE '[0-9a-f]{8}' | head -1)"
[ -n "$tab" ] || fail "headless bench did not start"
bench select "$tab" >/dev/null
weight() { bench heat | awk '/ pid /{print $1; exit}'; }
look() { bench eval "$tab" 'document.title+" "+kept+" "+scrollY+" "+typed.textContent'; }
for _ in {1..60}; do look 2>/dev/null | grep -q ready && break; sleep 0.25; done
page="$(look)"; before="$(weight)"
[ "$before" -ge 300 ] || fail "the page is not heavy: $before MB"
echo "ok 1 $before MB, on screen"
sleep 25
after="$(weight)"
[ "$(look)" = "$page" ] || fail "not the same page: $page → $(look)"
grep -h ' trim ' "$folder"/logs/trail*.log || fail "no trim in the trail ($before → $after MB)"
[ $((before - after)) -ge 100 ] || fail "only $((before - after)) MB came back ($before → $after)"
echo "ok 2 $before → $after MB, the same page: $page"
bench eval "$tab" "location.href='heavy.html?name=next'; 1" >/dev/null; sleep 2
[ "$(bench eval "$tab" 'document.title')" = next ] || fail "did not reach the next page"
bench sleep "$tab" trim | grep -q afterMB || fail "the next page was not trimmed"
bench eval "$tab" 'history.back(); 1' >/dev/null; sleep 2
[ "$(look)" = "$page" ] || fail "Back lost the page: $page → $(look)"
echo "ok 3 Back after a trim finds the page as it was left"
echo PASS
