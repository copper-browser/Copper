#!/bin/bash
# Delete Space's sheet: ↩ is the safe choice, end to end in a headless probe world.
# A space with a tab, its neighbour: ↩ moves the tabs; Close Tabs & Delete has no key.
# Before the fix NSAlert gave its first button, Close Tabs & Delete, the ↩.
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="delspace-$$"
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
SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4735}" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"

bench spaces new Second >/dev/null
bench spaces select 1 >/dev/null
t="$(bench open "about:blank")"; sleep 0.5
sheet="$(bench spaces delete 1)"
default="$(echo "$sheet" | jq -r '.default')"
case "$default" in
  "Move Tabs to"*) ;;
  *) fail "↩ on Delete Space is '$default' (buttons: $(echo "$sheet" | jq -c '.buttons'))" ;;
esac
bench spaces answer cancel >/dev/null
ok "↩ on Delete Space is '$default', not Close Tabs & Delete"
