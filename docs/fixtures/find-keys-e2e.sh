#!/bin/bash
# The find bar's keys, end to end in a headless probe world:
#   ↩ steps to the very next match (it used to skip three), ⇧↩ back; ⌘F on an open bar selects the word, so typing replaces it.
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="findkeys-$$"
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
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4733}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

printf '<meta charset="utf-8"><title>Long</title>%s' "$(for i in $(seq 200); do printf '<p>calibration line %s</p>' "$i"; done)" > "$tmp/long.html"
t="$(bench open "file://$tmp/long.html")"; bench wait "$t" 10 >/dev/null
bench select "$t" >/dev/null; sleep 0.5
responder() { bench probe | jq -r '.firstResponder'; }
press() { bench key "$t" "$1" --app >/dev/null; sleep 0.4; }
# Which line holds the current match ("calibration line N" → N).
at() { bench eval "$t" 'String(window.getSelection().anchorNode?.parentElement?.textContent ?? "")' | grep -oE '[0-9]+$' || echo none; }

press "⌘f"; press "calibration"; first="$(at)"
press "↩"; next="$(at)"
[ "$next" = "$((first + 1))" ] || fail "↩ from line $first went to $next, not the next match"
press "⇧↩"; back="$(at)"
[ "$back" = "$first" ] || fail "⇧↩ from line $next went to $back, not back to $first"
ok "↩ goes $first → $next, ⇧↩ back to $back"

press "⌘f"; press "line 7"
got="$(bench eval "$t" 'String(window.getSelection())')"
[ "$got" = "line 7" ] || fail "⌘F then typing gave '$got' as the match, not 'line 7' (the old word kept?)"
ok "⌘F on an open bar: typing replaces the word"

# ⌘F again after a click in the page: the word is replaced, the page is not selected.
bench key "$t" "↓" >/dev/null; sleep 0.4 # without --app: the page takes the keyboard first
[ "$(bench probe | jq -r .firstResponder)" = PageView ] || fail "the page did not take the keyboard"
press "⌘f"; press "line 9"
got="$(bench eval "$t" 'String(window.getSelection())')"
[ "$got" = "line 9" ] || fail "⌘F from the page then typing gave '${got:0:40}' as the selection, not 'line 9'"
ok "⌘F from the page: typing replaces the word, the page isn't selected"
