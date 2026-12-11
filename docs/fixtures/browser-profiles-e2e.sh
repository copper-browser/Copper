#!/bin/bash
# Whole-browser profiles (docs/profiles.md): a new profile starts from zero —
# no cookies, site storage, passwords or history — with the same tabs, spaces,
# settings and Copper Cloud sign-in; switching back brings everything back.
# A fresh SEARCH_PROBE world, headless, with two spaces — Home (no space
# profile) and Work (space profile "Work") — each with a tab on a local "mail"
# server (BPROFILES_PORT, 4641) that signs you in with a cookie and keeps who
# you are in localStorage and IndexedDB too. The probe keychain file stands in
# for the keychain. No real Copper world, store or keychain is touched; every
# switch is the real one: Copper quits and the waiter opens it again.
#
#   1. Main: sign in (Home and Work, as different people), save a password,
#      visit a page; the structure, settings and cloud sign-in are noted.
#   2. profile new Personal → Copper restarts in it: the same spaces, tabs,
#      pins, settings and cloud sign-in; the mail server sees no cookie (it
#      asks you to sign in), no localStorage, no IndexedDB, no password, no
#      history; history sync is off; its stores, keychain labels and files are
#      its own. Then Personal signs in as someone else, saves its own password
#      and visits its own page; Work's space profile stays signed out in it.
#   3. Switch to Main through the confirmation (`profile ask` + `settings
#      confirm answer`): Main's sign-ins, storage, password and history are
#      all back, and none of Personal's.
#   4. Switch to Personal again: its own are back, Main's absent.
#   5. From Main: deleting the profile in use, Main, or a taken name is
#      refused; deleting Personal (through its confirmation) removes its
#      WebKit stores, extension storage, folder and keychain file.
#   6. `copper profile list` and `copper health` name the profile (the CLI
#      talks to the agent server; BPROFILES_CLI=0 keeps that server off and
#      skips this, for a Mac where something stops probes that listen).
#   7. Optional (BPROFILES_GMAIL=0 skips; needs the network): Gmail in a new
#      profile asks you to sign in.
#
# ./build.sh first unless COPPER_SKIP_BUILD=1. BPROFILES_MCP_PORT (4642) is
# the agent server's port. BPROFILES_SHOTS=DIR keeps
# pictures: Settings › Profiles (Main light/dark, Personal, the name field),
# the switch and delete confirmations, the window with the profile's name in
# it, and Gmail's sign-in page.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="bprofiles-$$"
folder="$HOME/Library/Application Support/Copper ($world)"
domain="com.collinrijock.copper.test.$world"
port="${BPROFILES_PORT:-4641}"
mcp_port="${BPROFILES_MCP_PORT:-4642}"
shots="${BPROFILES_SHOTS:-}"
[ -n "$shots" ] && mkdir -p "$shots"
tmp="$(mktemp -d)"
pid=""
server=""
passed=0
app_dir="${COPPER_APP:-$root/build/Copper.app}"
app="$app_dir/Contents/MacOS/Copper"

# Whoever holds the world's lock now: the first Copper is ours, each switch
# starts the next through LaunchServices.
holder() {
  local p
  p="$(head -1 "$folder/instance.lock" 2>/dev/null | tr -dc 0-9)"
  [ -n "$p" ] && ps -p "$p" -o command= 2>/dev/null | grep -qF "$app" && echo "$p"
  return 0
}
cleanup() {
  set +e
  local p
  for p in "$pid" "$(holder)"; do
    [ -n "$p" ] || continue
    kill "$p" 2>/dev/null
    for _ in {1..40}; do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
    kill -9 "$p" 2>/dev/null
  done
  if [ -n "$server" ]; then kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; fi
  # The world's WebKit stores: Main's (Store.probeStore, FNV-1a 32 of the
  # world; Work's jar, FNV-1a 64 of "world\x01Work") and every profile's
  # (BrowserProfiles.storeID: the 48-bit tag of the world and its id ends
  # each of them). WebKit's helpers outlive Copper by a moment, so twice.
  local ids patterns kit="$HOME/Library/WebKit/com.collinrijock.copper.dev" dir name pattern
  ids="$( (jq -r '.profiles[]?.id' "$folder/profiles.json" 2>/dev/null; cat "$tmp/ids" 2>/dev/null) | sort -u | tr '\n' ' ')"
  patterns="$(python3 - "$world" $ids <<'PY'
import sys
w = sys.argv[1]
h = 2166136261
for b in w.encode(): h = ((h ^ b) * 16777619) & 0xFFFFFFFF
print('5E4C%04X-%04X-*' % (h >> 16, h & 0xFFFF))
h = 14695981039346656037
for b in (w + '\x01Work').encode(): h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
print('C0FFEE0?-%04X-4000-8000-%012X' % ((h >> 48) & 0xFFFF, h & 0xFFFFFFFFFFFF))
for uid in sys.argv[2:]:
    h = 14695981039346656037
    for b in ('copper-browser-profile\x01' + w + '\x01' + uid).encode(): h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    print('B*-%012X' % (h & 0xFFFFFFFFFFFF))
PY
)"
  for _ in 1 2; do
    sleep 1
    for dir in "$kit"/WebsiteDataStore/* "$kit"/WebExtensions/*; do
      [ -d "$dir" ] || continue
      name="$(basename "$dir" | tr 'a-f' 'A-F')"
      for pattern in $patterns; do
        # shellcheck disable=SC2053 # the pattern is a glob on purpose
        [[ "$name" == $pattern ]] && rm -rf "$dir"
      done
    done
  done
  defaults delete "$domain" >/dev/null 2>&1
  rm -f "$HOME/Library/Preferences/$domain.plist"
  rm -rf "$folder" "$tmp"
}
trap cleanup EXIT
fail() {
  echo "FAIL $*"
  [ -f "$folder/logs/profiles.log" ] && tail -4 "$folder/logs/profiles.log"
  [ -f "$tmp/copper.log" ] && tail -4 "$tmp/copper.log"
  exit 1
}
ok() { passed=$((passed + 1)); echo "ok   $*"; }

if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then
  (cd "$root" && ./build.sh) >"$tmp/build.log" 2>&1 || fail "build: $(grep -m 1 'error:' "$tmp/build.log" | cut -c1-240)"
fi
[ -x "$app" ] || fail "no Copper executable at $app"
command -v jq >/dev/null || fail "needs jq"

# The "mail" server: /login?who=X signs X in (a cookie that lasts, plus
# localStorage and IndexedDB); /mail is the inbox for whoever the cookie
# says, or a sign-in page. The page reports what the browser keeps for it.
cat >"$tmp/server.py" <<'PY'
import http.server, sys, urllib.parse, html
PAGE = """<!doctype html><meta charset=utf-8><title>%(title)s</title>
<body style="font:15px -apple-system;padding:32px"><h1>%(title)s</h1><p>%(body)s</p>
<script>
const set = %(set)s;
document.documentElement.dataset.cookie = document.cookie || 'none';
if (set) localStorage.setItem('who', set);
document.documentElement.dataset.ls = localStorage.getItem('who') || 'none';
const open = indexedDB.open('copper-fixture', 1);
open.onupgradeneeded = () => open.result.createObjectStore('kv');
open.onerror = () => { document.documentElement.dataset.idb = 'error'; };
open.onsuccess = () => {
  const db = open.result;
  const done = (value) => { document.documentElement.dataset.idb = value || 'none'; };
  if (set) {
    const tx = db.transaction('kv', 'readwrite');
    tx.objectStore('kv').put(set, 'who');
    tx.oncomplete = () => done(set);
  } else {
    const get = db.transaction('kv').objectStore('kv').get('who');
    get.onsuccess = () => done(get.result);
    get.onerror = () => done('error');
  }
};
</script>"""
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(url.query)
        cookies = dict(p.strip().split('=', 1) for p in (self.headers.get('Cookie') or '').split(';') if '=' in p)
        headers = []
        if url.path == '/login':
            who = query.get('who', ['someone'])[0]
            headers.append(('Set-Cookie', 'who=%s; Path=/; Max-Age=31536000; SameSite=Lax' % who))
            page = dict(title='Signed in as ' + who, body='Welcome.', set='"%s"' % who)
        elif url.path == '/mail' or url.path.startswith('/mail/'):
            who = cookies.get('who')
            if who:
                page = dict(title='Inbox of ' + who, body='3 new messages.', set='null')
            else:
                page = dict(title='Sign in', body='Sign in to continue to Mail.', set='null')
        elif url.path == '/notes':
            page = dict(title='Notes', body='A page with nothing to keep.', set='null')
        else:
            self.send_response(404); self.end_headers(); return
        body = (PAGE % {k: (v if k == 'set' else html.escape(v)) for k, v in page.items()}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        for k, v in headers: self.send_header(k, v)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), Handler).serve_forever()
PY
python3 "$tmp/server.py" "$port" >"$tmp/server.log" 2>&1 &
server=$!
web="http://127.0.0.1:$port"
for _ in {1..40}; do curl -fs "$web/notes" >/dev/null && break; sleep 0.25; done
curl -fs "$web/notes" >/dev/null || fail "the mail server did not start on $port"

# The world: two spaces, Home with the mail and a notes page, Work (space
# profile "Work") with the mail. A Copper Cloud sign-in (to a loopback address
# nothing answers on: its state, not the server, is what is checked).
H=AAAAAAAA-0000-4000-8000-0000000000B1
W=AAAAAAAA-0000-4000-8000-0000000000B2
mkdir -p "$folder"
cat >"$folder/session.json" <<JSON
{"active":0,"space":"$H","pins":[],
 "spaces":[{"id":"$H","name":"Home","hue":0.08},{"id":"$W","name":"Work","hue":0.6,"profile":"Work"}],
 "tabs":[
  {"url":"$web/mail","title":"Mail","space":"$H","saved":true,"active":true},
  {"url":"$web/notes","title":"Notes","space":"$H","saved":true},
  {"url":"$web/mail/work","title":"Work mail","space":"$W","saved":true,"active":true}]}
JSON
device=CCCCCCCC-0000-4000-8000-0000000000C1
cat >"$folder/cloud.json" <<JSON
{"deviceId":"$device","deviceName":"profiles fixture",
 "link":{"url":"http://127.0.0.1:9","key":"fixture-key"},
 "account":{"userId":"CCCCCCCC-0000-4000-8000-0000000000C2","email":"felipe@example.test","displayName":"Felipe","deviceId":"$device"},
 "token":"fixture-token",
 "sync":{"spaces":true,"settings":true,"bookmarks":true,"history":true,"tabs":true,"on":true,"pulledSeq":0}}
JSON
chmod 600 "$folder/cloud.json"
cli_on="${BPROFILES_CLI:-1}"
[ "$cli_on" = 0 ] && agent=false || agent=true
echo "{\"enabled\":$agent,\"jev\":false}" >"$folder/agent.json"
echo '{"passwords":[],"passkeys":[]}' >"$folder/probe-keychain.json"
chmod 600 "$folder/probe-keychain.json"

defaults write "$domain" bench -bool true
defaults write "$domain" welcomed -bool true
defaults write "$domain" sidebar -bool true
defaults write "$domain" probe.keychain -string file
bench() { "$root/bench" --world "$world" "$@"; }
cli() { SEARCH_PROBE="$world" SEARCH_MCP_PORT="$mcp_port" "$app" --cli "$@"; }

SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_MCP_PORT="$mcp_port" "$app" >"$tmp/copper.log" 2>&1 &
pid=$!
for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
bench tabs >/dev/null 2>&1 || fail "headless bench did not start"

field() { bench profile list | jq -r "$1"; }
tab_at() { bench tabs | grep -F -- "$1" | tail -1 | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9a-f]{8}$/) { print $i; exit } }'; }
space() { bench spaces select "$1" >/dev/null; sleep 0.6; }
attr() { bench eval "$1" "document.documentElement.dataset.$2 || 'unset'"; }
title() { bench eval "$1" 'document.title'; }
# Goes there and waits for the page, and for its IndexedDB answer.
visit() {
  bench go "$1" "$2" >/dev/null
  bench wait "$1" 10 >/dev/null 2>&1 || true
  for _ in {1..40}; do [ "$(attr "$1" idb)" != unset ] && break; sleep 0.25; done
}
# The tab in SPACE showing an address that starts with URL.
tab_in() { space "$1"; local t; t="$(tab_at "$2")"; [ -n "$t" ] || fail "no tab at $2 in $1: $(bench tabs | head -c 400)"; echo "$t"; }
# Who the mail server, the cookie, localStorage and IndexedDB say is signed in.
signed() {
  local t="$1"
  visit "$t" "$web/mail${2:-}"
  echo "$(title "$t")|$(attr "$t" cookie)|$(attr "$t" ls)|$(attr "$t" idb)"
}
history_has() { bench spaces history "$1" | jq -e --arg k "$2" '.places | any(contains($k))' >/dev/null; }
check() { bench passwords check "$1" "$2" "$3" | jq -r '.matches'; }
logins() { bench passwords list | jq -c '[.logins[] | "\(.host):\(.user)"] | sort'; }
# Spaces (their names, space profiles and loose tabs) and the pins.
structure() {
  bench flow spaces | jq -S -c '{spaces: [.spaces[] | {name, profile, urls}], pins}'
  bench spaces | head -1
}
# Every tab back on a page that keeps nothing, before a switch: the tabs go
# with you, and the next profile should load nothing the last one visited.
settle() {
  visit "$(tab_in Work "$web/mail")" "$web/mail/work"
  visit "$(tab_in Home "$web/mail")" "$web/mail"
  structure >"$tmp/structure-before"
}
same_structure() { structure >"$tmp/structure-after"; diff -u "$tmp/structure-before" "$tmp/structure-after" >&2 || fail "the spaces, tabs or pins changed $1"; }
# The bench says "error: …" and exits non-zero for a request Copper refuses.
refused() { local out; out="$(bench "$@" 2>&1)" && return 1; grep -q "error" <<<"$out"; }
prefs() { bench settings browse prefs | jq -S -c 'del(.picture)'; }
cloud() { bench cloud status | jq -c '{linked, signedIn, email, deviceId}'; }
# Waits for the Copper that took over from OLD to answer.
switched() {
  local old="$1" out
  for _ in {1..80}; do kill -0 "$old" 2>/dev/null || break; sleep 0.25; done
  kill -0 "$old" 2>/dev/null && fail "the old Copper ($old) did not quit"
  for _ in {1..120}; do
    if out="$(bench profile list 2>/dev/null)" && [ "$(jq -r .pid <<<"$out")" != "$old" ]; then
      pid="$(jq -r .pid <<<"$out")"
      for _ in {1..40}; do [ -n "$(bench tabs 2>/dev/null | grep -F "$web")" ] && break; sleep 0.25; done
      sleep 1
      return 0
    fi
    sleep 0.5
  done
  fail "Copper did not come back after the switch"
}

# 1. Main.
[ "$(field .active)" = Main ] && [ "$(field .isMain)" = true ] || fail "the first launch is not Main: $(bench profile list | head -c 300)"
[ "$(field .historySyncs)" = true ] || fail "Main's history doesn't sync"
bench pin "$(tab_in Home "$web/notes")" >/dev/null
sleep 0.5
home=$(tab_in Home "$web/mail")
[ "$(signed "$home")" = "Sign in|none|none|none" ] || fail "Main's Home starts signed in: $(signed "$home")"
visit "$home" "$web/login?who=felipe"
[ "$(signed "$home")" = "Inbox of felipe|who=felipe|felipe|felipe" ] || fail "Main's sign-in didn't take: $(signed "$home")"
visit "$home" "$web/mail/main-only"
work=$(tab_in Work "$web/mail")
[ "$(signed "$work" '/work')" = "Sign in|none|none|none" ] || fail "Work's space profile saw Home's sign-in: $(signed "$work" '/work')"
visit "$work" "$web/login?who=work-felipe"
[ "$(signed "$work" '/work')" = "Inbox of work-felipe|who=work-felipe|work-felipe|work-felipe" ] || fail "Work didn't sign in"
space Home
bench passwords add mail.test felipe pw-main >/dev/null
[ "$(check mail.test felipe pw-main)" = true ] || fail "Main can't fill its own password"
history_has main-only main-only || fail "Main's history lacks its page"
prefs >"$tmp/prefs-main"
cloud >"$tmp/cloud-main"
grep -q '"signedIn":true' "$tmp/cloud-main" || fail "the fixture's cloud sign-in didn't load: $(cat "$tmp/cloud-main")"
main_websites=$(field .stores.websites)
main_vault=$(field .keychain.vault)
ok "1 Main: Home and Work signed in as different people, a password, a page; cloud signed in"
if [ -n "$shots" ]; then
  bench profile new Personal --stay >/dev/null
  bench settings browse picture profiles "$shots/settings-profiles-main-light.png" 720 light >/dev/null
  bench settings browse picture profiles "$shots/settings-profiles-main-dark.png" 720 dark >/dev/null
  bench profile delete Personal >/dev/null
fi

# 2. A new profile, Personal.
refused profile new main || fail "a profile named main was made"
settle
[ "$(jq -r .pins <<<"$(bench flow spaces)")" = 1 ] || fail "the pin isn't there: $(cat "$tmp/structure-before")"
old=$pid
made="$(bench profile new Personal)"
personal=$(jq -r '.created.id' <<<"$made")
[ -n "$personal" ] && [ "$personal" != null ] || fail "profile new: $made"
echo "$personal" >>"$tmp/ids"
switched "$old"
[ "$(field .active)" = Personal ] && [ "$(field .isMain)" = false ] || fail "the switch landed in $(field .active)"
[ "$(field .activeID)" = "$personal" ] || fail "running $(field .activeID), not $personal"
same_structure "in the new profile"
prefs >"$tmp/prefs-personal"
diff -u "$tmp/prefs-main" "$tmp/prefs-personal" >&2 || fail "settings changed in the new profile"
[ "$(cloud)" = "$(cat "$tmp/cloud-main")" ] || fail "cloud sign-in changed: $(cloud) vs $(cat "$tmp/cloud-main")"
ok "2a Personal: the same spaces, tabs, pins, settings and cloud sign-in"
home=$(tab_in Home "$web/mail")
[ "$(signed "$home")" = "Sign in|none|none|none" ] || fail "Personal's Home isn't signed out from zero: $(signed "$home")"
work=$(tab_in Work "$web/mail")
[ "$(signed "$work" '/work')" = "Sign in|none|none|none" ] || fail "Personal's Work isn't signed out from zero: $(signed "$work" '/work')"
space Home
[ "$(logins)" = "[]" ] || fail "Personal lists passwords: $(logins)"
[ "$(check mail.test felipe pw-main)" = false ] || fail "Personal can fill Main's password"
history_has main-only main-only && fail "Personal's history lists Main's page"
[ "$(field .historySyncs)" = false ] || fail "Personal's history would sync"
ok "2b Personal starts from zero: the mail asks to sign in; no cookie, storage, IndexedDB, password or history"
[ "$(field .stores.websites)" != "$main_websites" ] || fail "Personal uses Main's website store"
[[ "$(field .stores.websites)" == B0000001-* ]] || fail "Personal's store id: $(field .stores.websites)"
[ "$(field .keychain.vault)" = "$main_vault [$personal]" ] || fail "Personal's keychain label: $(field .keychain.vault)"
[ "$(field .files.history)" = "$folder/Profiles/$personal/history.json" ] || fail "Personal's history file: $(field .files.history)"
ok "2c its own stores, keychain labels and files ($(field .stores.websites))"
visit "$home" "$web/login?who=personal"
[ "$(signed "$home")" = "Inbox of personal|who=personal|personal|personal" ] || fail "Personal didn't sign in"
visit "$home" "$web/mail/personal-only"
bench passwords add mail.test felipe pw-personal >/dev/null
[ "$(check mail.test felipe pw-personal)" = true ] || fail "Personal can't fill its own password"
work=$(tab_in Work "$web/mail")
[ "$(signed "$work" '/work')" = "Sign in|none|none|none" ] || fail "Work's space profile in Personal saw Home's sign-in"
space Home
[ -f "$folder/Profiles/$personal/probe-keychain.json" ] || fail "Personal's password isn't in its own keychain file"
grep -q pw-personal "$folder/probe-keychain.json" && fail "Personal's password went into Main's keychain file"
ok "2d Personal signs in as someone else; Work's space profile in it stays its own"
if [ -n "$shots" ]; then
  bench settings browse picture profiles "$shots/settings-profiles-personal.png" 720 light >/dev/null
  bench window "$shots/window-personal.png" >/dev/null || true
  bench profile ui new >/dev/null; sleep 0.5
  bench settings browse picture profiles "$shots/settings-profiles-new-name.png" 720 light >/dev/null
  bench profile ui close >/dev/null
fi

# 3. Back to Main, through the confirmation.
settle
old=$pid
asked="$(bench profile ask Main)"
[ "$(jq -r '.asking.kind' <<<"$asked")" = profile-switch ] || fail "no switch confirmation: $asked"
jq -r '.asking.detail' <<<"$asked" | grep -q "sites start signed out" || fail "the confirmation says: $(jq -r .asking.detail <<<"$asked")"
if [ -n "$shots" ]; then
  bench profile picture switch Main "$shots/confirm-switch-light.png" light >/dev/null
  bench profile picture switch Main "$shots/confirm-switch-dark.png" dark >/dev/null
  bench profile picture delete Personal "$shots/confirm-delete.png" light >/dev/null
fi
bench settings confirm answer 1 >/dev/null
switched "$old"
[ "$(field .active)" = Main ] || fail "the confirmed switch landed in $(field .active)"
home=$(tab_in Home "$web/mail")
[ "$(signed "$home")" = "Inbox of felipe|who=felipe|felipe|felipe" ] || fail "Main's sign-in didn't come back: $(signed "$home")"
work=$(tab_in Work "$web/mail")
[ "$(signed "$work" '/work')" = "Inbox of work-felipe|who=work-felipe|work-felipe|work-felipe" ] || fail "Main's Work sign-in didn't come back"
space Home
[ "$(check mail.test felipe pw-main)" = true ] || fail "Main's password didn't come back"
[ "$(check mail.test felipe pw-personal)" = false ] || fail "Main can fill Personal's password"
[ "$(logins)" = '["mail.test:felipe"]' ] || fail "Main's logins: $(logins)"
history_has main-only main-only || fail "Main's history lost its page"
history_has personal-only personal-only && fail "Main's history lists Personal's page"
[ "$(field .historySyncs)" = true ] || fail "Main's history sync is off"
[ "$(cloud)" = "$(cat "$tmp/cloud-main")" ] || fail "cloud sign-in changed in Main"
same_structure "coming back to Main"
ok "3 Main again: its sign-ins, storage, password and history are back, none of Personal's"

# 4. Personal again.
settle
old=$pid
bench profile switch Personal >/dev/null
switched "$old"
[ "$(field .active)" = Personal ] || fail "landed in $(field .active)"
home=$(tab_in Home "$web/mail")
[ "$(signed "$home")" = "Inbox of personal|who=personal|personal|personal" ] || fail "Personal's sign-in didn't come back: $(signed "$home")"
[ "$(check mail.test felipe pw-personal)" = true ] || fail "Personal's password didn't come back"
[ "$(check mail.test felipe pw-main)" = false ] || fail "Personal can fill Main's password"
history_has personal-only personal-only || fail "Personal's history lost its page"
history_has main-only main-only && fail "Personal's history lists Main's page"
ok "4 Personal again: its own sign-in, password and history are back, none of Main's"

# 5. Deleting.
refused profile delete Personal || fail "the profile in use was deleted"
refused profile rename Personal main || fail "Personal was renamed to Main's name"
settle
old=$pid
bench profile switch Main >/dev/null
switched "$old"
refused profile delete Main || fail "Main was deleted"
bench profile stores >"$tmp/stores-before"
jq -e --arg id "$personal" '[.stores[] | select(.profileID == $id)] | length >= 1' "$tmp/stores-before" >/dev/null \
  || fail "Personal's stores weren't listed as its: $(head -c 400 "$tmp/stores-before")"
asked="$(bench profile delete Personal --ask)"
[ "$(jq -r '.asking.kind' <<<"$asked")" = profile-delete ] || fail "no delete confirmation: $asked"
jq -r '.asking.detail' <<<"$asked" | grep -qi "cookies" || fail "the delete confirmation says: $(jq -r .asking.detail <<<"$asked")"
bench settings confirm answer 1 >/dev/null
for _ in {1..40}; do [ "$(bench profile list | jq --arg id "$personal" '[.profiles[] | select(.id == $id)] | length')" = 0 ] && break; sleep 0.25; done
[ "$(bench profile list | jq --arg id "$personal" '[.profiles[] | select(.id == $id)] | length')" = 0 ] || fail "Personal is still listed"
sleep 1
bench profile stores >"$tmp/stores-after"
jq -e --arg id "$personal" '[.stores[] | select(.profileID == $id)] | length == 0' "$tmp/stores-after" >/dev/null || fail "Personal's stores are still there"
tag=$(python3 - "$world" "$personal" <<'PY'
import sys
h = 14695981039346656037
for b in ('copper-browser-profile\x01' + sys.argv[1] + '\x01' + sys.argv[2]).encode(): h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
print('%012X' % (h & 0xFFFFFFFFFFFF))
PY
)
jq -e --arg t "$tag" '[.stores[] | select(.id | endswith($t))] | length == 0' "$tmp/stores-after" >/dev/null || fail "a store ending $tag is left"
jq -e --arg t "$tag" '[.extensionStorage[] | select(ascii_upcase | endswith($t))] | length == 0' "$tmp/stores-after" >/dev/null || fail "extension storage ending $tag is left"
[ ! -e "$folder/Profiles/$personal" ] || fail "Personal's folder is still there: $(ls "$folder/Profiles/$personal")"
home=$(tab_in Home "$web/mail")
[ "$(signed "$home")" = "Inbox of felipe|who=felipe|felipe|felipe" ] || fail "deleting Personal touched Main's sign-in"
[ "$(check mail.test felipe pw-main)" = true ] || fail "deleting Personal touched Main's password"
echo "     stores before: $(jq -c --arg id "$personal" '[.stores[] | select(.profileID == $id) | .id]' "$tmp/stores-before")"
ok "5 refused for the profile in use, Main and a taken name; Personal deleted: stores, storage, folder and keychain file gone"

# 6. The CLI.
if [ "$cli_on" != 0 ]; then
cli profile list >"$tmp/cli-list" 2>&1 || fail "copper profile list: $(cat "$tmp/cli-list")"
grep -q "Main" "$tmp/cli-list" || fail "copper profile list: $(cat "$tmp/cli-list")"
cli --json health | jq -e '.profile == "Main"' >/dev/null || fail "copper health doesn't name the profile: $(cli --json health | head -c 300)"
ok "6 copper profile list and copper health name the profile"
else
  echo "skip 6 the CLI (BPROFILES_CLI=0: no agent server)"
fi

# 7. Gmail, from zero.
if [ "${BPROFILES_GMAIL:-1}" != 0 ]; then
  settle
  old=$pid
  bench profile new Gmail >/dev/null
  gmail_id=$(jq -r '.profiles[] | select(.name == "Gmail") | .id' "$folder/profiles.json")
  echo "$gmail_id" >>"$tmp/ids"
  switched "$old"
  [ "$(field .active)" = Gmail ] || fail "landed in $(field .active)"
  space Home
  g=$(bench open https://mail.google.com/mail/ | tr -dc '0-9a-f' | tail -c 8)
  for _ in {1..40}; do
    host=$(bench eval "$g" 'location.host' 2>/dev/null || true)
    case "$host" in accounts.google.com|workspace.google.com|www.google.com) break ;; esac
    sleep 0.5
  done
  case "${host:-}" in
    accounts.google.com|workspace.google.com)
      [ -n "$shots" ] && bench shot "$g" "$shots/gmail-new-profile.png" 1280 >/dev/null || true
      ok "7 Gmail in a new profile asks to sign in ($host)" ;;
    *) echo "skip 7 Gmail: no answer from mail.google.com (landed on '${host:-nothing}')" ;;
  esac
fi

echo "PASS ($passed checks)"
