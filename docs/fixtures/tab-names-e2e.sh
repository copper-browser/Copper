#!/bin/bash
# Renaming a tab, end to end in a headless probe world (Fork/TabNames.swift):
# a double-click on a sidebar row turns its title into a field with the
# title selected; typing and Return keeps the name; Escape leaves it; an
# empty name gives the page's title back; the name survives a relaunch.
# A double-click on the live row renames too (not the address edit a single
# click on it starts).
#
# A fresh SEARCH_PROBE world, headless; no network. ./build.sh first unless
# COPPER_SKIP_BUILD=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="tabnames-$$"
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
launch() {
  SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_HEADLESS_SIZE=1440x900 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4733}" "$app" >>"$tmp/copper.log" 2>&1 &
  pid=$!
  for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
  bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"
}
launch
bench ui sidebar on >/dev/null
bench sections seed >/dev/null
sleep 1

# Two seeded rows with a title, not the live (blank) one, laid out in the column.
rows="$(bench probe | jq -r '.layout.rows | keys | join(" ")')"
pick() { bench tabs --json | jq -r --arg rows "$rows" --argjson n "$1" '[.[] | select(.title != "" and .active == false and .pin == "" and (.id as $i | $rows | contains($i)))][$n].id'; }
a="$(pick 0)"; b="$(pick 1)"
[ -n "$a" ] && [ -n "$b" ] && [ "$a" != null ] && [ "$b" != null ] || fail "no seeded rows laid out ($rows)"
title_of() { bench tabs --json | jq -r --arg id "$1" '.[] | select(.id == $id) | .title'; }
name_of() { bench tabs --json | jq -r --arg id "$1" '.[] | select(.id == $id) | .name'; }
renaming() { bench probe | jq -r '.renaming'; }
editor() { bench probe | jq -r '.editorText // ""'; }
selection() { bench probe | jq -c '.editorSelection // []'; }
press() { bench key "$1" "$2" --app >/dev/null; sleep 0.4; }
ta="$(title_of "$a")"

# Double-click a row that is not the live one.
bench sections click "$a" double >/dev/null; sleep 2.5   # past the asleep page's wake, which takes the keyboard
[ "$(renaming)" = "$a" ] || fail "double-click on $a did not start a rename (renaming='$(renaming)', responder $(bench probe | jq -r .firstResponder))"
[ "$(editor)" = "$ta" ] || fail "the field holds '$(editor)', not the title '$ta'"
[ "$(selection)" = "[0,${#ta}]" ] || fail "the title is not selected ($(selection))"
ok "double-click on a row: its title is a field, all of it selected"

press "$a" "Renamed tab"
press "$a" "↩"
[ "$(renaming)" = "" ] || fail "Return left the field up"
[ "$(name_of "$a")" = "Renamed tab" ] || fail "name after Return is '$(name_of "$a")'"
ok "typed + Return: the tab is called 'Renamed tab'"

# Escape leaves the name as it was.
bench sections click "$a" double >/dev/null; sleep 1.5
[ "$(renaming)" = "$a" ] || fail "second double-click (live row) did not rename (renaming='$(renaming)')"
[ "$(editor)" = "Renamed tab" ] || fail "field holds '$(editor)', not the name"
press "$a" "Something else"
press "$a" "⎋"
[ "$(renaming)" = "" ] || fail "Escape left the field up"
[ "$(name_of "$a")" = "Renamed tab" ] || fail "Escape changed the name to '$(name_of "$a")'"
[ "$(bench probe | jq -r '.field')" = "false" ] || fail "the address field came up"
ok "double-click on the live row renames (no address edit); Escape keeps the old name"

# A second tab, named, then cleared back to its page's title.
bench sections click "$b" double >/dev/null; sleep 2.5
[ "$(renaming)" = "$b" ] || fail "double-click on $b did not rename"
press "$b" "Second"
press "$b" "↩"
[ "$(name_of "$b")" = "Second" ] || fail "b's name is '$(name_of "$b")'"
bench sections click "$b" double >/dev/null; sleep 1.5
press "$b" " "   # typed over the selected name: nothing but a space
press "$b" "↩"
[ "$(name_of "$b")" = "" ] || fail "an empty name left '$(name_of "$b")'"
ok "an empty name gives the page's title back"
bench sections click "$b" double >/dev/null; sleep 1.5
press "$b" "Second"; press "$b" "↩"

# A single click on a row still selects at once, and on the live row edits the address.
bench sections click "$a" >/dev/null; sleep 1.5
[ "$(bench probe | jq -r '.active')" = "$a" ] || fail "single click did not select $a"
[ "$(renaming)" = "" ] || fail "a single click started a rename"
ok "a single click still selects, no rename"

# The names survive a relaunch.
sleep 1.5
kill "$pid"; wait "$pid" 2>/dev/null || true; pid=""
grep -q '"name":"Renamed tab"' "$folder/session.json" || fail "session.json has no name for $a"
launch
sleep 1
names="$(bench tabs --json | jq -r '[.[] | select(.name != "") | .name] | sort | join(",")')"
[ "$names" = "Renamed tab,Second" ] || fail "after relaunch the names are '$names'"
ok "names kept across a relaunch ($names)"
echo "PASS tab names"
