#!/bin/bash
# The keyboard's tab keys, end to end in a headless probe world:
#
#   1. Tab in a form moves between its fields and leaves the tab alone;
#      ⇧Tab goes back. ⌃Tab and ⌃⇧Tab switch tabs.
#   2. ⌘1 is the favourite, ⌘2 and ⌘3 the rows under it as drawn, ⌘9 the
#      last row, ⌘8 past the end nothing (Fork/TabNumber.swift).
#
# Keys go in at NSApp.sendEvent (`bench key --app`), through the app's key
# monitor as a real press does. Other layouts (AZERTY's ⌘& is ⌘1) are
# `swift test --filter TabNumber`: the bench types US key codes.
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="tabkeys-$$"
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
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4731}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

page="file://$root/docs/fixtures/tab-links.html"
open_tab() { local id; id="$(bench open "$page#$1")"; bench wait "$id" 10 >/dev/null; echo "$id"; }
a="$(open_tab a)"; b="$(open_tab b)"; c="$(open_tab c)"; d="$(open_tab d)"
# The page in front, by its #name.
front() { bench stage | jq -r '.windows[0].active.url' | sed 's/.*#//'; }
press() { bench key "$1" "$2" --app >/dev/null; sleep 0.4; }

# 1. Tab in a form.
bench select "$b" >/dev/null
bench eval "$b" "document.getElementById('user').focus(); 1" >/dev/null
press "$b" "⇥"
got="$(bench eval "$b" 'document.activeElement.id')"; [ "$got" = pass ] || fail "⇥ from the first field went to '$got', not the second"
[ "$(front)" = b ] || fail "⇥ in a field switched the tab to $(front)"
press "$b" "⇧⇥"
got="$(bench eval "$b" 'document.activeElement.id')"; [ "$got" = user ] || fail "⇧⇥ from the second field went to '$got', not the first"
[ "$(front)" = b ] || fail "⇧⇥ in a field switched the tab to $(front)"
ok "⇥ and ⇧⇥ walk the form's fields; the tab stays"
press "$b" "⌃⇥"; [ "$(front)" = c ] || fail "⌃⇥ from b landed on $(front), not c"
press "$c" "⌃⇧⇥"; [ "$(front)" = b ] || fail "⌃⇧⇥ from c landed on $(front), not b"
ok "⌃⇥ and ⌃⇧⇥ switch tabs"

# 2. ⌘1–⌘9: the favourite first, then the rows as drawn (Saved above Today).
bench pin "$a" >/dev/null
bench sections save "$b" >/dev/null
sleep 0.5
rows=($(bench tabs | grep -oE '^.{0,3}[0-9a-f]{8}' | grep -oE '[0-9a-f]{8}'))
[ ${#rows[@]} -ge 4 ] && [ ${#rows[@]} -lt 8 ] || fail "${#rows[@]} tabs; the check wants 4 to 7"
last="${rows[${#rows[@]}-1]}"
id() { bench stage | jq -r '.windows[0].active.tab'; }
press "$c" "⌘1"; [ "$(id)" = "$a" ] || fail "⌘1 landed on $(id), not the favourite $a"
press "$a" "⌘2"; [ "$(id)" = "${rows[1]}" ] || fail "⌘2 landed on $(id), not ${rows[1]}"
[ "${rows[1]}" = "$b" ] || fail "the second row is ${rows[1]}, not the Saved row $b"
press "$b" "⌘3"; [ "$(id)" = "${rows[2]}" ] || fail "⌘3 landed on $(id), not ${rows[2]}"
press "$b" "⌘9"; [ "$(id)" = "$last" ] || fail "⌘9 landed on $(id), not $last, the last row"
press "$b" "⌘1"; press "$a" "⌘8"; [ "$(id)" = "$a" ] || fail "⌘8 past the last row moved to $(id)"
ok "⌘1 the favourite, ⌘2 and ⌘3 the next rows, ⌘9 the last, ⌘8 past the end nothing"
echo PASS
