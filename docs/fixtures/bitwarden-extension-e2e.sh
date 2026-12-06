#!/bin/zsh
# Bitwarden's own extension as Copper's vault, end to end, in a fresh
# headless dev world on a Mac (Fork/Credentials/BitwardenExtensionVault.swift,
# docs/passwords.md › The Bitwarden extension). Needs a real, throwaway
# Bitwarden account: BW_ACCT names a 0600 file with ADDR=<email> and
# BWPASS=<master password>, read here and never printed.
#
#   1. the switch on: Bitwarden installed from the Chrome Web Store, enabled
#   2. one sign-in, in Bitwarden's own popup → Copper's source says unlocked
#   3. a login with a two-step key on this page's site, made in Bitwarden
#   4. Copper's picker on 127.0.0.1 lists it; a pick fills user + password;
#      the code row fills the current code
#   5. a new sign-in sent on localhost → Copper's save offer → kept in
#      Bitwarden (read back through the extension, and in its popup)
#   6. Bitwarden's inline menu and save bar off, none of their elements in
#      the pages
#   7. locked in the extension's popup → Copper's source says locked, no
#      rows; unlocked there again → Copper's source unlocked
#   8. the switch off → the extension disabled, its data kept
#
#   BW_ACCT=/tmp/bw-acct [W=b] [KEEP=1] [COPPER_SHOTS=DIR] docs/fixtures/bitwarden-extension-e2e.sh
# The app must be built (./build.sh). W's world is wiped first; KEEP=1
# leaves it (and Copper running) afterwards.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
W="${W:-b}"; W="${W:l}"
X=nngceckbapebfimnlniiiahkandclblb
port="${PORT:-8765}"
mcp="${SEARCH_MCP_PORT:-4761}"
folder="$HOME/Library/Application Support/Copper ($W)"
suite="com.collinrijock.copper.test.$W"
[ -r "${BW_ACCT:-}" ] || { echo "BW_ACCT must name the account file"; exit 2; }
source "$BW_ACCT"
[ -n "${ADDR:-}" ] && [ -n "${BWPASS:-}" ] || { echo "BW_ACCT needs ADDR and BWPASS"; exit 2; }
B64=$(printf %s "$BWPASS" | base64)
FILL_PW="copper-e2e-Fill-7q"   # the test login's password (a made-up one)
SAVE_USER="saved-$$@copper.test"; SAVE_PW="copper-e2e-Save-$$"
TOTP_KEY=JBSWY3DPEHPK3PXP

b() { timeout 60 "$root/bench" --world "$W" "$@"; }
j() { python3 -c "import json,sys; d=json.loads(sys.argv[1]); print($2)" "$1" 2>/dev/null; }
fail() { echo "FAIL $*"; exit 1; }
pass() { echo "PASS $*"; }
shot() { [ -n "${COPPER_SHOTS:-}" ] && b window "$COPPER_SHOTS/$1.png" >/dev/null; true; }
# Settings › Passwords scrolled to the Bitwarden switch, the window and the card alone.
shot_settings() {
  [ -n "${COPPER_SHOTS:-}" ] || return 0
  b settings open passwords >/dev/null; sleep 1
  b settings search "bitwarden extension" >/dev/null; b settings pick 1 >/dev/null; sleep 1.5
  shot "$1"; b render bitwarden "$COPPER_SHOTS/$1-card.png" >/dev/null
  b settings close >/dev/null; sleep 0.5
}
H='window.__fill=(s,v)=>{const e=document.querySelector(s);if(!e)return 0;Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(e,v);e.dispatchEvent(new Event("input",{bubbles:true}));e.dispatchEvent(new Event("change",{bubbles:true}));return 1};window.__btn=t=>{const x=[...document.querySelectorAll("button,a")].find(x=>x.innerText.trim()==t);x&&x.click();return !!x};window.__txt=()=>location.hash+" :: "+document.body.innerText.replace(/\s+/g," ").slice(0,400);'
pop() { b ext-popup $X "$H $1"; }
# One bridge question from the worker's host page, as Copper asks it.
ask() { local args="${2:-}"; [ -n "$args" ] || args='{}'
  b ext-worker $X "const c=new BroadcastChannel('copper-bitwarden-vault'),id=crypto.randomUUID();return await new Promise(r=>{const t=setTimeout(()=>{c.close();r({timeout:true})},8000);c.onmessage=e=>{if(e.data&&e.data.re===id){clearTimeout(t);c.close();r(e.data)}};c.postMessage({ask:id,op:'$1',args:$args})})"; }
ext() { b bw extension; }
until_ext() { # PY-CONDITION TRIES
  local s
  for _ in $(seq 1 "${2:-60}"); do s=$(ext); [ "$(j "$s" "$1")" = True ] && { echo "$s"; return 0; }; sleep 1; done
  echo "$s"; return 1
}
# Only this world's Copper (other worlds may be running from the same build).
stop_world() {
  for p in $(pgrep -f "$root/build/Copper.app" 2>/dev/null); do
    ps eww -o command= -p "$p" 2>/dev/null | grep -qE "SEARCH_PROBE=$W( |$)" && kill "$p" 2>/dev/null
  done; true
}
cleanup() {
  [ -n "${server:-}" ] && kill "$server" 2>/dev/null
  [ "${KEEP:-0}" = 1 ] && return
  stop_world
}
trap cleanup EXIT

# --- a fresh world ---------------------------------------------------------
stop_world; sleep 2
rm -rf "$folder"; defaults delete "$suite" >/dev/null 2>&1
# The world's WebKit stores too (Store.probeStore): extensions' storage (kind 2), pages' (kind 1).
for kind in 1 2; do
  id=$(python3 -c "
h=2166136261
for c in '$W'.encode(): h=((h^c)*16777619)&0xffffffff
print('5E4C%04X-%04X-4000-8000-%012X' % (h>>16, h&0xffff, $kind))")
  rm -rf "$HOME/Library/WebKit/com.collinrijock.copper.dev/WebExtensions/$id" "$HOME/Library/WebKit/com.collinrijock.copper.dev/WebsiteDataStore/${id:l}"
done
defaults write "$suite" bench -bool true
defaults write "$suite" welcomed -bool true
(cd "$root/docs/fixtures" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) & server=$!
open -n -g --stderr "/tmp/copper-bwext-$W.log" --env SEARCH_PROBE="$W" --env SEARCH_HEADLESS=1 --env SEARCH_HEADLESS_SIZE=1440x900 --env SEARCH_MCP_PORT="$mcp" "$root/build/Copper.app"
for _ in {1..60}; do b tabs >/dev/null 2>&1 && break; sleep 0.5; done
s=$(ext)
[ "$(j "$s" "d['on'] is False and d['installed'] is False")" = True ] || fail "a fresh world starts with the switch off and no Bitwarden: $s"
pass "fresh world: switch off, Bitwarden not installed"

# --- 1. on -----------------------------------------------------------------
b bw extension on >/dev/null
s=$(until_ext "d['on'] and d['installed'] and d['enabled'] and d['state'] in ('signedOut','locked','unlocked')" 120) || fail "switch on: $s"
[ "$(j "$(b op status)" "d['backend']")" = bitwarden ] || fail "new saves don't go to Bitwarden: $(b op status)"
pass "switch on: Bitwarden $(j "$s" "d['version']") installed (bundled: $(j "$s" "d['bundled']")), enabled, saves to Bitwarden, state $(j "$s" "d['state']")"

# --- 2. one sign-in, in the extension's popup ------------------------------
b ext-press $X >/dev/null; sleep 6
if [ "$(j "$(ext)" "d['state']")" != unlocked ]; then
  pop '__btn("Skip"); 1' >/dev/null; sleep 2
  pop '__btn("Log in"); 1' >/dev/null; sleep 3
  pop "__fill('input[formcontrolname=email]','$ADDR'); __btn('Continue')" >/dev/null; sleep 4
  pop "__fill('input[formcontrolname=masterPassword]', atob('$B64')); __btn('Log in') || __btn('Unlock')" >/dev/null; sleep 12
fi
s=$(until_ext "d['state'] == 'unlocked'" 30) || fail "Copper's source after the popup sign-in: $s :: $(pop '__txt()')"
pass "signed in once in Bitwarden's popup → Copper's source unlocked ($(j "$s" "d['logins']") logins)"
shot_settings settings-unlocked

# --- 3. the test login, in Bitwarden ---------------------------------------
list=$(ask list)
if [ "$(j "$list" "any(i['username']=='fill@copper.test' for i in d['value']['items'])")" != True ]; then
  pop 'location.hash="#/add-cipher?type=1"; 1' >/dev/null; sleep 4
  pop "__fill('input[formcontrolname=name]','Copper E2E'); __fill('input[formcontrolname=username]','fill@copper.test'); __fill('input[formcontrolname=password]','$FILL_PW'); __fill('input[formcontrolname=totp]','$TOTP_KEY'); __fill('input[formcontrolname=uri]','http://127.0.0.1:$port'); __btn('Save')" >/dev/null
  sleep 6
fi
b bw sync >/dev/null; sleep 3
c=$(b bw candidates 127.0.0.1)
id=$(j "$c" "[x['id'] for x in d['candidates'] if x['user']=='fill@copper.test'][0]") || fail "Copper doesn't list the test login: $c"
[ "$(j "$c" "[x['source'] for x in d['candidates'] if x['user']=='fill@copper.test'][0]")" = bitwarden ] || fail "source: $c"
pass "the test login (with a two-step key) is in Bitwarden and in Copper's candidates for 127.0.0.1"

# --- 4. the picker fills it ------------------------------------------------
t=$(b open "http://127.0.0.1:$port/login.html"); sleep 3
b select "$t" >/dev/null
b eval "$t" "document.querySelector('#username').blur(); document.querySelector('#username').focus(); 1" >/dev/null; sleep 1
rows=$(b bw rows)
[ "$(j "$rows" "'$id' in d['rows']")" = True ] || fail "the picker doesn't list it: $rows"
shot picker
b bw pick "$id" >/dev/null; sleep 2
[ "$(b eval "$t" "document.querySelector('#username').value === 'fill@copper.test' && document.querySelector('#password').value === '$FILL_PW'")" = true ] || fail "the pick didn't fill user + password"
pass "Copper's picker lists the Bitwarden login; a pick fills user + password"
b eval "$t" "document.querySelector('#otp').focus(); 1" >/dev/null; sleep 1
rows=$(b bw rows)
[ "$(j "$rows" "'code:$id' in d['rows']")" = True ] || fail "no code row: $rows"
b bw pick "code:$id" >/dev/null; sleep 2
want=$(python3 -c "import hmac,hashlib,struct,time,base64;k=base64.b32decode('$TOTP_KEY');h=hmac.new(k,struct.pack('>Q',int(time.time())//30),hashlib.sha1).digest();o=h[-1]&15;print('%06d'%((struct.unpack('>I',h[o:o+4])[0]&0x7fffffff)%1000000))")
got=$(b eval "$t" "document.querySelector('#otp').value")
[ "$got" = "$want" ] || fail "the code row filled $got, the code now is $want"
pass "the two-step code row fills the current code (Bitwarden computed it)"
[ "$(b eval "$t" "[...document.querySelectorAll('*')].filter(e => e.tagName.includes('-') || /^bit-/.test(e.id)).length")" = 0 ] || fail "a Bitwarden element is in the sign-in page"

# --- 5. Copper's save offer writes to Bitwarden -----------------------------
t2=$(b open "http://localhost:$port/login.html"); sleep 3
b select "$t2" >/dev/null
b eval "$t2" "const f=(s,v)=>{const e=document.querySelector(s);e.focus();Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,v);e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}))}; f('#username','$SAVE_USER'); f('#password','$SAVE_PW'); document.querySelector('#login').requestSubmit(); 1" >/dev/null
offer='{}'
for _ in {1..30}; do offer=$(b op offer); [ "$(j "$offer" "d['offer'] is not None")" = True ] && break; sleep 0.5; done
[ "$(j "$offer" "d['offer']['user']")" = "$SAVE_USER" ] || fail "no save offer for the new sign-in: $offer"
shot offer
b bw offer keep
for _ in {1..30}; do list=$(ask list); [ "$(j "$list" "any(i['username']=='$SAVE_USER' for i in d['value']['items'])")" = True ] && break; echo "  (not yet: ${list:0:160})"; sleep 1; done
[ "$(j "$list" "any(i['username']=='$SAVE_USER' and any('localhost' in u['uri'] for u in i['uris']) for i in d['value']['items'])")" = True ] || fail "the kept login isn't in Bitwarden: $list"
sid=$(j "$list" "[i['id'] for i in d['value']['items'] if i['username']=='$SAVE_USER'][0]")
[ "$(j "$(ask password "{id:'$sid'}")" "d['value'] == '$SAVE_PW'")" = True ] || fail "Bitwarden holds another password for it"
b ext-press $X >/dev/null; sleep 5
pop 'location.hash="#/tabs/vault"; 1' >/dev/null; sleep 3
pop '__txt()' | grep -q "localhost" || fail "the extension's vault doesn't show it: $(pop '__txt()')"
b ext-shot $X "${COPPER_SHOTS:-/tmp}/bitwarden-vault.png" >/dev/null 2>&1
pass "Copper's save offer kept the new sign-in in Bitwarden (read back through the extension; its popup lists it)"

# --- 6. Bitwarden's own menu and save bar stay off --------------------------
s=$(ext)
[ "$(j "$s" "d['bitwardenOwn'] == {'inlineMenu': 0, 'addPrompt': False, 'changePrompt': False}")" = True ] || fail "Bitwarden's own settings: $s"
[ "$(b eval "$t2" "[...document.querySelectorAll('*')].filter(e => e.tagName.includes('-') || /^bit-/.test(e.id)).length")" = 0 ] || fail "a Bitwarden element is in the saved page"
pass "Bitwarden's inline menu off (0), its add/change prompts off; no Bitwarden element in either page"

# --- 7. lock in the extension ----------------------------------------------
# The popup's own Lock (its account switcher), as a person locks it.
b ext-press $X >/dev/null; sleep 4
pop 'location.hash="#/account-switcher"; 1' >/dev/null; sleep 3
pop '__btn("Lock") || __btn("Lock now")' | grep -q true || fail "no Lock in the popup: $(pop '__txt()')"
s=$(until_ext "d['state'] == 'locked'" 20) || fail "Copper's source after the lock: $s"
[ "$(j "$(b bw candidates 127.0.0.1)" "len([x for x in d['candidates'] if x['source']=='bitwarden'])")" = 0 ] || fail "Bitwarden rows while locked"
pass "locked in the extension → Copper's source locked, no Bitwarden rows"
shot_settings settings-locked
# Unlocked again in the popup (after Bitwarden restarted itself on lock).
b ext-press $X >/dev/null; sleep 6
pop "__fill('input[formcontrolname=masterPassword]', atob('$B64')); __btn('Unlock')" >/dev/null
s=$(until_ext "d['state'] == 'unlocked' and d['logins'] > 0" 40) || fail "Copper's source after the popup unlock: $s :: $(pop '__txt()')"
pass "unlocked again in the popup → Copper's source unlocked ($(j "$s" "d['logins']") logins)"

# --- 8. off ----------------------------------------------------------------
b bw extension off >/dev/null; sleep 2
s=$(ext)
[ "$(j "$s" "d['on'] is False and d['installed'] and d['enabled'] is False")" = True ] || fail "switch off: $s"
[ -d "$folder/Extensions/$X" ] || fail "its files went"
pass "switch off: the extension disabled, its files and data kept"
echo "ALL PASS"
