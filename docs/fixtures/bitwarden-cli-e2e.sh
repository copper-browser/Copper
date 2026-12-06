#!/bin/bash
# Copper's own Bitwarden (the `bw` CLI, Fork/Credentials/Bitwarden.swift), end to end against a
# real, throwaway Bitwarden account, in a fresh headless world (docs/passwords.md › The password
# matrix). BW_ACCT names a 0600 file with ADDR= and BWPASS= — read here, never printed. The
# account is expected to hold the seed items (docs/passwords.md lists them): two logins for
# http://localhost (alice, no code; bob, with a two-step key) and one for http://127.0.0.1 in a
# folder named Agents (agent, with a key).
#
#   1. sign in + unlock (email + master password) → unlocked, the seed logins counted
#   2. multiple accounts: both localhost logins hang from the email box; picking bob fills him
#   3. TOTP: bob's code fills the one-time-code box
#   4. a sign-in inside a cross-origin iframe gets the frame's site's Bitwarden logins
#   5. save: a new sign-in typed by hand → the save offer → kept in Bitwarden
#   6. update: the same account with a new password → the offer → Bitwarden holds the new one
#   7. agent access: only the Agents-folder login is shared; `copper bitwarden save -` from an
#      agent lands in Agents and is shared
#   8. locked: no Bitwarden rows; unlocked again: they come back
#   9. stay unlocked: a relaunch opens the vault without the password
#  10. vault timeout: the auto-lock locks an idle vault
#  11. a vault locked outside Copper (bw lock in its data) reads as locked, not as empty
# Copper runs with launchd's PATH (as from the Dock) and bw in a folder beside node, as
# npm -g / nvm put them: an npm bw is `#!/usr/bin/env node`.
# Items this run made are deleted at the end, and the world wiped.
#
#   BW_ACCT=~/bw-acct [BW_CLI=path/to/bw] COPPER_SKIP_BUILD=1 docs/fixtures/bitwarden-cli-e2e.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
[ -r "${BW_ACCT:-}" ] || { echo "BW_ACCT must name the account file"; exit 2; }
source "$BW_ACCT"
export ADDR
[ -n "${ADDR:-}" ] && [ -n "${BWPASS:-}" ] || { echo "BW_ACCT needs ADDR and BWPASS"; exit 2; }
cli="${BW_CLI:-$(command -v bw || true)}"
[ -x "$cli" ] || { echo "no bw CLI (set BW_CLI)"; exit 2; }
world="bwcli-$$"
suite="com.collinrijock.copper.test.$world"
folder="$HOME/Library/Application Support/Copper ($world)"
tmp="$(mktemp -d)"; : >"$tmp/made"
pid="" server=""
run_id="mx$(openssl rand -hex 6)"
bench() { "$root/bench" --world "$world" "$@"; }
# Our own bw, in its own data folder, to seed checks and clean up (never Copper's).
own() { BITWARDENCLI_APPDATA_DIR="$tmp/own" BW_SESSION="${own_session:-}" "$cli" "$@"; }
cleanup() {
  if [ -n "${own_session:-}" ]; then
    # Only the items this run saw itself make (holds records them), never a search's hits.
    sort -u "$tmp/made" 2>/dev/null | while read -r id; do own delete item "$id" --permanent >/dev/null 2>&1 || true; done
    own logout >/dev/null 2>&1 || true
  fi
  [ -n "$pid" ] && { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
  [ -n "$server" ] && { kill "$server" 2>/dev/null || true; }
  defaults delete "$suite" >/dev/null 2>&1 || true
  rm -rf "$folder" "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fail() { echo "FAIL $*"; exit 1; }
ok() { echo "ok $*"; }
json() { python3 -c "import json,sys; d=json.loads(sys.argv[1]); print($2)" "$1"; }

if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then (cd "$root" && ./build.sh) >"$tmp/build.log" 2>&1 || fail "build"; fi
app="$root/build/Copper.app/Contents/MacOS/Copper"
[ -x "$app" ] || fail "no Copper executable at $app"

mkdir -p "$tmp/own"
BW_PASSWORD="$BWPASS" own login "$ADDR" --passwordenv BW_PASSWORD --raw </dev/null >/dev/null 2>"$tmp/own.err" || fail "our own bw can't sign in: $(head -c 200 "$tmp/own.err")"
own_session=$(BW_PASSWORD="$BWPASS" own unlock --passwordenv BW_PASSWORD --raw </dev/null)
# Does a login for USER (unique to this run) hold the password PW? Compared in Python, never
# printed; its id goes in $tmp/made for the cleanup.
holds() { own sync >/dev/null; own list items --search "$1" | python3 -c '
import json,sys; u,pw=sys.argv[1],sys.argv[2]
hit=[i["id"] for i in json.load(sys.stdin) if (i.get("login") or {}).get("username")==u and i["login"].get("password")==pw]
print("\n".join(hit)); sys.exit(0 if hit else 1)' "$1" "$2" >>"$tmp/made"; }
# Sign in or unlock the way the headless Mac page does: the password on stdin, never in argv.
vault_login() {
  BW_PASSWORD="$BWPASS" python3 -c 'import json,os; print(json.dumps({"email": os.environ["ADDR"], "password": os.environ["BW_PASSWORD"]}))' \
    | SEARCH_PROBE="$world" SEARCH_MCP_PORT="$mcp_port" "$app" --cli bitwarden login - >"$tmp/login.json" 2>&1 || true
}

port=$(python3 -c "import socket; s = socket.socket(); s.bind(('127.0.0.1', 0)); print(s.getsockname()[1])")
(cd "$root/docs/fixtures" && exec python3 -m http.server "$port" --bind 127.0.0.1) >"$tmp/http.log" 2>&1 &
server=$!
for _ in {1..40}; do curl -fsS -o /dev/null "http://127.0.0.1:$port/login.html" 2>/dev/null && break; sleep 0.25; done

defaults write "$suite" bench -bool true
defaults write "$suite" welcomed -bool true
defaults write "$suite" probe.keychain -string file
mcp_port=$((42000 + $$ % 9000))
# As Copper opened from the Dock sees an npm-installed bw: launchd's PATH, and node beside bw.
mkdir -p "$tmp/bin"; ln -s "$cli" "$tmp/bin/bw"
node=$(command -v node || true); [ -n "$node" ] && ln -s "$node" "$tmp/bin/node"
launch() {
  SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_MCP_PORT="$mcp_port" SEARCH_BW_PATH="$tmp/bin/bw" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$app" >>"$tmp/copper.log" 2>&1 &
  pid=$!
  for _ in {1..240}; do bench tabs >/dev/null 2>&1 && return 0; sleep 0.25; done
  fail "headless bench did not start: $(tail -1 "$tmp/copper.log")"
}
state() { json "$(bench bw status)" "d['state']"; }
until_state() { # STATE TRIES(0.5 s)
  for _ in $(seq 1 "${2:-120}"); do [ "$(state)" = "$1" ] && return 0; sleep 0.5; done
  return 1
}
rows_after_focus() { # TAB JS-that-focuses
  local rows=""
  for _ in {1..30}; do
    bench eval "$1" "$2; 1" >/dev/null 2>&1 || true
    sleep 0.4
    rows=$(bench bw rows)
    [ "$(json "$rows" "len(d.get('rows', []))")" != 0 ] && break
  done
  echo "$rows"
}
focus_user='document.getElementById("username").blur(); document.getElementById("username").focus()'
value() { bench eval "$1" "document.getElementById('$2').value"; }

launch
[ "$(state)" = unauthenticated ] || fail "a fresh world isn't signed out: $(bench bw status)"

# 1. Sign in + unlock.
vault_login
until_state unlocked 180 || fail "sign-in didn't unlock: $(bench bw status)"
for _ in {1..60}; do logins=$(json "$(bench bw counts)" "d['counts']['logins']"); [ "$logins" -ge 3 ] && break; sleep 1; done
[ "$logins" -ge 3 ] || fail "only $logins logins after sign-in"
ok "signed in and unlocked ($logins logins)"

# 2. Multiple accounts on one site.
tab=$(bench open "http://localhost:$port/login.html" | grep -oE '[0-9a-f]{8}' | head -1)
bench wait "$tab" 10 >/dev/null; bench select "$tab" >/dev/null 2>&1 || true; sleep 1
rows=$(rows_after_focus "$tab" "$focus_user")
cands=$(bench bw candidates localhost)
bob=$(json "$cands" "[c['id'] for c in d['candidates'] if c['user']=='bob@example.invalid'][0]")
alice=$(json "$cands" "[c['id'] for c in d['candidates'] if c['user']=='alice@example.invalid'][0]")
for id in "$alice" "$bob"; do grep -q "$id" <<<"$rows" || fail "the list misses $id: $rows"; done
bench bw pick "$(json "$rows" "[r for r in d['rows'] if r=='$bob' or r.endswith('$bob')][0]")" >/dev/null
for _ in {1..20}; do [ "$(value "$tab" username)" = bob@example.invalid ] && break; sleep 0.25; done
[ "$(value "$tab" username)" = bob@example.invalid ] || fail "picking bob filled '$(value "$tab" username)'"
[ "$(bench eval "$tab" 'document.getElementById("password").value.length')" = 14 ] || fail "bob's password didn't fill"
ok "both localhost accounts listed; picking bob fills his name and password"

# 3. Bob's two-step code.
code=""
for _ in {1..30}; do
  code=$(value "$tab" otp)
  [[ "$code" =~ ^[0-9]{6}$ ]] && break
  crows=$(rows_after_focus "$tab" 'document.getElementById("otp").focus()')
  first=$(json "$crows" "(d.get('rows') or [''])[0]")
  [ -n "$first" ] && bench bw pick "$first" >/dev/null 2>&1 || true
  sleep 0.3
done
[[ "$code" =~ ^[0-9]{6}$ ]] || fail "no two-step code in the code box (rows: ${crows:-none})"
ok "bob's two-step code filled the one-time-code box"

# 4. A cross-origin iframe sign-in (127.0.0.1 page, localhost frame).
ftab=$(bench open "http://127.0.0.1:$port/login-frame.html" | grep -oE '[0-9a-f]{8}' | head -1)
bench wait "$ftab" 10 >/dev/null; bench select "$ftab" >/dev/null 2>&1 || true; sleep 1.5
frows=$(rows_after_focus "$ftab" 'document.querySelector("iframe").contentWindow.postMessage("focus", "*")')
[ "$(json "$frows" "d.get('host')")" = localhost ] || fail "the frame's list offers $(json "$frows" "d.get('host')")"
grep -q "$bob" <<<"$frows" || fail "the frame's list lacks the Bitwarden logins: $frows"
ok "a sign-in in a cross-origin frame lists the frame's site's Bitwarden logins"

# 5. Save a new sign-in to Bitwarden.
bench bw backend bitwarden >/dev/null
carol="carol-$run_id@example.invalid"
stab=$(bench open "http://localhost:$port/login.html" | grep -oE '[0-9a-f]{8}' | head -1)
bench wait "$stab" 10 >/dev/null; bench select "$stab" >/dev/null 2>&1 || true; sleep 1
bench type "$stab" '#username' "$carol" >/dev/null
bench type "$stab" '#password' "mx-carol-first-1" >/dev/null
bench submit "$stab" '#username' >/dev/null
kept=""
for _ in {1..40}; do bench bw offer keep >/dev/null 2>&1 && { kept=1; break; }; sleep 0.25; done
[ -n "$kept" ] || fail "no save offer after a new sign-in"
for _ in {1..60}; do holds "$carol" "mx-carol-first-1" && break; sleep 1; done
holds "$carol" "mx-carol-first-1" || fail "the kept sign-in isn't in Bitwarden"
ok "a new sign-in's save offer kept it in Bitwarden"

# 6. Update its password.
bench go "$stab" "http://localhost:$port/login.html?again" >/dev/null; bench wait "$stab" 10 >/dev/null; sleep 1
bench bw sync >/dev/null; sleep 3
bench type "$stab" '#username' "$carol" >/dev/null
bench type "$stab" '#password' "mx-carol-second-2" >/dev/null
bench submit "$stab" '#username' >/dev/null
kept=""
for _ in {1..40}; do bench bw offer keep >/dev/null 2>&1 && { kept=1; break; }; sleep 0.25; done
[ -n "$kept" ] || fail "no update offer after a changed password"
for _ in {1..60}; do holds "$carol" "mx-carol-second-2" && break; sleep 1; done
holds "$carol" "mx-carol-second-2" || fail "Bitwarden still has the old password after the update"
ok "a changed password's update offer wrote the new one to Bitwarden"

# 7. Agent access.
acands=$(bench bw candidates 127.0.0.1)
[ "$(json "$acands" "[c['agent'] for c in d['candidates'] if c['user']=='agent@example.invalid']")" = "[True]" ] || fail "the Agents-folder login isn't shared: $acands"
[ "$(json "$(bench bw candidates localhost)" "any(c['agent'] for c in d['candidates'])")" = False ] || fail "a login outside Agents is shared"
saved=$(printf '{"url":"http://127.0.0.1:%s","username":"saved-%s@example.invalid","password":"mx-agent-saved-4"}' "$port" "$run_id" \
  | SEARCH_PROBE="$world" SEARCH_MCP_PORT="$mcp_port" "$app" --cli bitwarden save - 2>&1) || fail "copper bitwarden save: $saved"
grep -q 'mx-agent-saved-4' <<<"$saved" && fail "the save answer holds the password"
for _ in {1..60}; do holds "saved-$run_id@example.invalid" "mx-agent-saved-4" && break; sleep 1; done
holds "saved-$run_id@example.invalid" "mx-agent-saved-4" || fail "the agent's save isn't in Bitwarden"
bench bw sync >/dev/null; sleep 3
[ "$(json "$(bench bw candidates 127.0.0.1)" "[c['agent'] for c in d['candidates'] if c['user']=='saved-$run_id@example.invalid']")" = "[True]" ] || fail "the agent's saved login isn't shared with agents"
ok "only the Agents login is shared; copper bitwarden save lands in Agents, shared, no secret in its answer"

# 8. Locked, then unlocked.
bench bw lock >/dev/null
until_state locked 40 || fail "lock: $(bench bw status)"
[ "$(json "$(bench bw candidates localhost)" "sum(1 for c in d['candidates'] if 'itwarden' in c['source'])")" = 0 ] || fail "Bitwarden logins listed while locked"
vault_login
until_state unlocked 120 || fail "unlock: $(bench bw status)"
grep -q "$bob" <<<"$(bench bw candidates localhost)" || fail "the logins didn't come back after unlock"
ok "locked: no Bitwarden logins; unlocked: back"

# 9. Stay unlocked across a relaunch.
kill "$pid"; wait "$pid" 2>/dev/null || true; pid=""
launch
until_state unlocked 60 || fail "a relaunch didn't reopen the vault (stay unlocked): $(bench bw status)"
t0=$SECONDS; for _ in {1..60}; do grep -q "$bob" <<<"$(bench bw candidates localhost)" && break; sleep 0.5; done
grep -q "$bob" <<<"$(bench bw candidates localhost)" || fail "no logins 30 s after the relaunch"
ok "a relaunch reopens the vault without the password (logins $((SECONDS - t0)) s after unlocked)"

# 10. Vault timeout: auto-lock after ~1 s idle (Copper checks once a minute).
defaults write "$suite" bitwarden.autolockMinutes -float 0.02
until_state locked 200 || fail "the idle vault never auto-locked: $(bench bw status)"
defaults delete "$suite" bitwarden.autolockMinutes
ok "the auto-lock locks an idle vault"

# 11. Locked outside Copper: its session key stops working.
vault_login
until_state unlocked 120 || fail "unlock again: $(bench bw status)"
BITWARDENCLI_APPDATA_DIR="$folder/bitwarden ($world)" "$cli" lock >/dev/null
bench bw sync >/dev/null; sleep 5
st=$(bench bw status)
[ "$(state)" = locked ] || fail "a vault locked outside Copper still reads as $(state): $st"
ok "a vault locked outside Copper reads as locked"

echo "ok bitwarden cli e2e"
