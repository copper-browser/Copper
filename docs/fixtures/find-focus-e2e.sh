#!/bin/bash
# The find bar hands the keyboard back, end to end in a headless probe world:
# ⌘F, type, ⎋ — then the page has the keys again (Space scrolls it).
# Before the fix ⎋ left the window as first responder and Space did nothing.
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="findfocus-$$"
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
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4732}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

printf '<meta charset="utf-8"><title>Long</title>%s' "$(for i in $(seq 200); do printf '<p>calibration line %s</p>' "$i"; done)" > "$tmp/long.html"
t="$(bench open "file://$tmp/long.html")"; bench wait "$t" 10 >/dev/null
bench select "$t" >/dev/null; sleep 0.5
responder() { bench probe | jq -r '.firstResponder'; }
press() { bench key "$t" "$1" --app >/dev/null; sleep 0.4; }

press "⌘f"; press "calibration"
[ "$(responder)" != PageView ] || fail "⌘F did not take the keyboard"
press "⎋"
[ "$(responder)" = PageView ] || fail "after ⎋ the keyboard is with $(responder), not the page"
press " "; sleep 0.4
y="$(bench eval "$t" 'window.scrollY')"; [ "${y%.*}" -gt 0 ] || fail "Space after ⎋ did not scroll the page (scrollY $y)"
ok "⎋ on the find bar gives the page its keys back (Space scrolled to $y)"

# The address field open over the find bar keeps the keyboard when ⎋ closes find.
press "⌘f"; press "calibration"; press "⌘l"
press "⎋"
[ "$(responder)" != PageView ] || fail "⎋ with ⌘L open over find moved the keyboard to the page behind the field"
ok "⌘L's field keeps the keyboard when ⎋ closes find ($(responder))"
