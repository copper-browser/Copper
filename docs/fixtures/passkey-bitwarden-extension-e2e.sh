#!/bin/zsh
# Bitwarden passkeys through Bitwarden's own extension, end to end, in a fresh
# headless test world on a Mac (Fork/Passkeys/BitwardenExtensionPasskeys.swift,
# docs/passkeys.md › Bitwarden passkeys through Bitwarden's extension). The
# real extension, downloaded from the Chrome Web Store into the world by the
# switch; a throwaway account: BW_ACCT names a 0600 file with ADDR=<email>,
# BWPASS=<master password> and, for a self-hosted server such as a local
# Vaultwarden, BWSERVER=<its address> (read here, the password never printed).
#
#   1. switch on: the extension installed and enabled, Copper's Bitwarden left
#      alone, Bitwarden's own passkey setting on
#   2. one sign-in, in Bitwarden's popup; Bitwarden registers its page hook
#      with Copper's authenticator first (search-passkeys.js leads its js)
#   3. a localhost relying party creates a passkey: Bitwarden's window opens
#      (a popup window of its own, not a tab), the passkey is saved in the
#      vault, the window closes; Copper's store is untouched
#   4. the site signs in with it: the assertion verifies (WebCrypto ES256 over
#      authenticatorData || SHA-256(clientDataJSON), RP id hash, UP flag)
#   5. a request sent elsewhere in Bitwarden's window ("Use your device or
#      hardware key › Just once") falls through to Copper's authenticator
#   6. switch off: Bitwarden's setting off, its hook unregistered and gone from
#      new pages, no window; Copper's authenticator creates and signs (verified)
#
#   BW_ACCT=/tmp/acct [W=bwpk] [KEEP=1] [COPPER_SHOTS=DIR] [COPPER_SKIP_BUILD=1] docs/fixtures/passkey-bitwarden-extension-e2e.sh
#
# Test-world deviations, never in a person's Copper: the passkey store is the
# probe file (no keychain), Copper's Touch ID sheet answers yes, and with
# BWSERVER on plain http the world's copy of Bitwarden has its one
# "https only" guard (`isDev(){return!1}`, which only gates that check and
# logging) turned on, as the CLI recipe for a local Vaultwarden does — a
# store build refuses http servers. Nothing on the fido2 path reads it.
# Headless, no window takes focus back when Bitwarden's closes, so the page
# Bitwarden hands back to Copper is sent the focus event a person's return
# would give it.
set -u
root="$(cd "$(dirname "$0")/../.." && pwd)"
W="${W:-bwpk}"; W="${W:l}"
X=nngceckbapebfimnlniiiahkandclblb
mcp="${SEARCH_MCP_PORT:-4763}"
folder="$HOME/Library/Application Support/Copper ($W)"
suite="com.collinrijock.copper.test.$W"
tmp="$(mktemp -d)"
[ -r "${BW_ACCT:-}" ] || { echo "BW_ACCT must name the account file"; exit 2; }
source "$BW_ACCT"
[ -n "${ADDR:-}" ] && [ -n "${BWPASS:-}" ] || { echo "BW_ACCT needs ADDR and BWPASS"; exit 2; }
B64=$(printf %s "$BWPASS" | base64)
SERVER="${BWSERVER:-}"

b() { timeout 90 "$root/bench" --world "$W" "$@"; }
j() { python3 -c "import json,sys; d=json.loads(sys.argv[1]); print($2)" "$1" 2>/dev/null; }
fail() { echo "FAIL $*"; tail -5 "$tmp/copper.log" 2>/dev/null; exit 1; }
pass() { echo "PASS $*"; }
shot() { [ -n "${COPPER_SHOTS:-}" ] && b window "$COPPER_SHOTS/$1.png" >/dev/null; true; }
H='window.__fill=(s,v)=>{const e=document.querySelector(s);if(!e)return 0;Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(e,v);e.dispatchEvent(new Event("input",{bubbles:true}));e.dispatchEvent(new Event("change",{bubbles:true}));return 1};window.__btn=t=>{const x=[...document.querySelectorAll("button,a")].find(x=>x.innerText.trim()==t);x&&x.click();return !!x};window.__txt=()=>location.hash.slice(0,40)+" :: "+document.body.innerText.replace(/\s+/g," ").slice(0,400);'
# The extension's newest popup window (Bitwarden's passkey window), else its toolbar popup.
pop() { b ext-popup $X "$H $1"; }
pk() { b bw passkeys; }
until_pk() { # PY-CONDITION TRIES
  local s
  for _ in $(seq 1 "${2:-60}"); do s=$(pk); [ "$(j "$s" "$1")" = True ] && { echo "$s"; return 0; }; sleep 1; done
  echo "$s"; return 1
}
windows() { j "$(b extensions)" "[u for e in d['extensions'] if e['id']=='$X' for u in e.get('windows',[])]"; }
until_window() { # TRIES: Bitwarden's passkey window is up
  for _ in $(seq 1 "${1:-40}"); do case "$(windows)" in *fido2*) return 0;; esac; sleep 0.5; done; return 1
}
until_no_window() { for _ in $(seq 1 "${1:-20}"); do [ "$(windows)" = "[]" ] && return 0; sleep 0.5; done; return 1; }
# The page's running ceremony (window.__r), once it is done.
until_done() { # TAB TRIES [FOCUS]
  local r
  for i in $(seq 1 "${2:-120}"); do
    r=$(b eval "$1" 'JSON.stringify(window.__r||{})')
    [ "$(j "$r" "d.get('running') is False")" = True ] && { echo "$r"; return 0; }
    [ -n "${3:-}" ] && [ $((i % 6)) = 0 ] && b eval "$1" "window.dispatchEvent(new Event('focus')); 1" >/dev/null
    sleep 0.5
  done
  echo "$r"; return 1
}
registered() { b ext-worker $X "return (await chrome.scripting.getRegisteredContentScripts()).map(s => ({id: s.id, world: s.world, js: s.js}))"; }
copper_count() { j "$(b passkeys count)" "d['count']"; }
stop_world() {
  for p in $(pgrep -f "$root/build/Copper.app" 2>/dev/null); do
    ps eww -o command= -p "$p" 2>/dev/null | grep -qE "SEARCH_PROBE=$W( |$)" && kill "$p" 2>/dev/null
  done; true
}
stores() { # the world's WebKit stores (Store.probeStore): pages' (kind 1), extensions' (kind 2)
  for kind in 1 2; do
    id=$(python3 -c "
h=2166136261
for c in '$W'.encode(): h=((h^c)*16777619)&0xffffffff
print('5E4C%04X-%04X-4000-8000-%012X' % (h>>16, h&0xffff, $kind))")
    rm -rf "$HOME/Library/WebKit/com.collinrijock.copper.dev/WebExtensions/$id" "$HOME/Library/WebKit/com.collinrijock.copper.dev/WebsiteDataStore/${id:l}"
  done
}
cleanup() {
  [ -n "${server:-}" ] && kill "$server" 2>/dev/null
  if [ "${KEEP:-0}" != 1 ]; then
    stop_world; sleep 1
    rm -rf "$folder"; defaults delete "$suite" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$suite.plist"; stores
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then (cd "$root" && SEARCH_SIGN_IDENTITY=- ./build.sh) || fail "build"; fi
[ -x "$root/build/Copper.app/Contents/MacOS/Copper" ] || fail "build the dev app first"
[ -z "$SERVER" ] || curl -fsS "$SERVER/alive" >/dev/null || fail "the Bitwarden server at $SERVER doesn't answer"

# --- a fresh world, and a relying party on localhost --------------------------
stop_world; sleep 2
rm -rf "$folder"; defaults delete "$suite" >/dev/null 2>&1; stores
defaults write "$suite" bench -bool true
defaults write "$suite" welcomed -bool true
defaults write "$suite" probe.keychain -string file
python3 - "$tmp/port" <<'PY' >/dev/null 2>&1 &
import http.server, pathlib, socket, sys
socket.getfqdn = lambda name="": name or "localhost"
class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        data = b'<!doctype html><meta charset="utf-8"><title>Copper passkey RP</title><p>A test relying party. No real credentials.</p>'
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers(); self.wfile.write(data)
    def log_message(self, *args): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
pathlib.Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
PY
server=$!
for _ in {1..40}; do [ -s "$tmp/port" ] && break; sleep 0.1; done
[ -s "$tmp/port" ] || fail "localhost server"
RP="http://localhost:$(<"$tmp/port")/"
launch() { # (again) this world's Copper, headless
  stop_world
  for _ in {1..20}; do b tabs >/dev/null 2>&1 || break; sleep 0.5; done
  open -n -g --stderr "$tmp/copper.log" --env SEARCH_PROBE="$W" --env SEARCH_HEADLESS=1 --env SEARCH_HEADLESS_SIZE=1440x900 --env SEARCH_MCP_PORT="$mcp" "$root/build/Copper.app"
  for _ in {1..60}; do b tabs >/dev/null 2>&1 && break; sleep 0.5; done
  b tabs >/dev/null 2>&1 || fail "headless bench"
  b passkeys answer yes >/dev/null
  b ext-answer yes >/dev/null
}
launch
s=$(pk)
[ "$(j "$s" "d['on'] is False and d['state'] == 'missing'")" = True ] || fail "a fresh world starts with Bitwarden passkeys off and no extension: $s"
[ "$(copper_count)" = 0 ] || fail "Copper's passkey store isn't empty"
pass "fresh world: Bitwarden passkeys off, no Bitwarden extension, Copper's store empty"

# --- 1. on ---------------------------------------------------------------------
b bw passkeys on >/dev/null
s=$(until_pk "d['on'] and not d['busy'] and d['state'] in ('signedOut','locked','ready')" 180) || fail "switch on: $s"
e=$(b bw extension)
[ "$(j "$e" "d['installed'] and d['enabled'] and d['on'] is False")" = True ] || fail "the extension, and Copper's Bitwarden left as it was: $e"
[ "$(j "$(b op status)" "d['backend']")" = keychain ] || fail "new saves moved off the keychain: $(b op status)"
pass "switch on: Bitwarden $(j "$(b extensions)" "[x['version'] for x in d['extensions'] if x['id']=='$X'][0]") installed from the Web Store and enabled; Copper's Bitwarden still off, saves still to the keychain; state $(j "$s" "d['state']")"
if [ "${SERVER#http://}" != "$SERVER" ]; then
  # The world's copy only (see the top): Bitwarden's store build refuses an http server.
  for f in background.js assets/popup/app.js offscreen-document/offscreen-document.js; do
    [ -f "$folder/Extensions/$X/$f" ] && sed -i '' 's/isDev(){return!1}/isDev(){return!0}/g' "$folder/Extensions/$X/$f"
  done
  # WebKit keeps the worker's script for the life of the process: a relaunch reads the files again.
  launch
fi
s=$(until_pk "d['bitwardenPasskeys'] is True" 40) || fail "Bitwarden's own passkey setting isn't on: $s"
pass "Bitwarden's own 'Ask to save and use passkeys' is on"

# --- 2. one sign-in, in Bitwarden's popup -------------------------------------
b ext-press $X >/dev/null; sleep 6
if [ "$(j "$(pk)" "d['state']")" != ready ]; then
  pop '__btn("Skip"); 1' >/dev/null; sleep 2
  pop '__btn("Log in"); 1' >/dev/null; sleep 3
  if [ -n "$SERVER" ]; then # Accessing: bitwarden.com ▾ › self-hosted › Server URL
    pop '__btn("bitwarden.com")' | grep -q true || fail "no server choice in Bitwarden's popup: $(pop '__txt()')"; sleep 1
    pop '__btn("self-hosted")' | grep -q true || fail "no self-hosted choice: $(pop '__txt()')"; sleep 2
    pop "__fill('input[formcontrolname=baseUrl]','$SERVER') && __btn('Save')" | grep -q true || fail "the self-hosted dialog: $(pop '__txt()')"; sleep 3
  fi
  pop "__fill('input[formcontrolname=email]','$ADDR'); __btn('Continue')" >/dev/null; sleep 4
  pop "__fill('input[formcontrolname=masterPassword]', atob('$B64')); __btn('Log in with master password') || __btn('Log in') || __btn('Unlock')" >/dev/null; sleep 12
fi
s=$(until_pk "d['state'] == 'ready'" 40) || fail "after the popup sign-in: $s :: $(pop '__txt()')"
pass "signed in in Bitwarden's popup ($(j "$s" "d['email']")${SERVER:+ on $SERVER})"
# Bitwarden registers its passkey hook once someone is signed in.
for _ in {1..20}; do reg=$(registered); [ "$(j "$reg" "any(s['id']=='fido2-page-script-registration' for s in d)")" = True ] && break; sleep 1; done
[ "$(j "$reg" "[s['js'][0].lstrip('/') for s in d if s['id']=='fido2-page-script-registration' and s['world'].upper()=='MAIN'] == ['search-passkeys.js'] and any(s['id']=='fido2-content-script-registration' for s in d)")" = True ] \
  || fail "Bitwarden's page hook isn't registered with Copper's authenticator first: $reg"
pass "Bitwarden's MAIN-world hook registered as $(j "$reg" "[s['js'] for s in d if s['id']=='fido2-page-script-registration'][0]") (Copper's authenticator first)"

# --- 3. a site creates a passkey: Bitwarden's window ------------------------------
t=$(b open "$RP"); sleep 3; b select "$t" >/dev/null
hook=$(b eval "$t" "navigator.credentials.create.name + '/' + !!window.__copperPasskeys")
[ "$hook" = "createWebAuthnCredential/true" ] || fail "Bitwarden's hook (over Copper's authenticator) isn't in the page: $hook"
USER_ID=$(python3 -c "import secrets; print(secrets.token_hex(16))"); NAME="bwpk-$$@copper.test"
CEREMONY='
window.__hex = h => new Uint8Array(h.match(/../g).map(x => parseInt(x, 16)));
window.__verify = async (spki, assertion, rp) => {
  const der = new Uint8Array(assertion.response.signature), raw = new Uint8Array(64); let o = 2;
  if (der[0] !== 0x30) throw new Error("signature is not DER");
  for (let c = 0; c < 2; c++) { if (der[o++] !== 2) throw new Error("bad DER integer"); const n = der[o++]; let v = der.slice(o, o + n); o += n;
    if (v[0] === 0) v = v.slice(1); raw.set(v, c * 32 + 32 - v.length); }
  const key = await crypto.subtle.importKey("spki", spki, {name: "ECDSA", namedCurve: "P-256"}, false, ["verify"]);
  const auth = new Uint8Array(assertion.response.authenticatorData);
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", assertion.response.clientDataJSON));
  const signed = new Uint8Array(auth.length + hash.length); signed.set(auth); signed.set(hash, auth.length);
  const rpHash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(rp)));
  const client = JSON.parse(new TextDecoder().decode(assertion.response.clientDataJSON));
  return { verified: await crypto.subtle.verify({name: "ECDSA", hash: "SHA-256"}, key, raw, signed),
    rpHash: rpHash.every((v, i) => v === auth[i]), up: !!(auth[32] & 1), uv: !!(auth[32] & 4),
    type: client.type, origin: client.origin };
};
window.__create = (user, name) => { window.__r = {running: true}; (async () => {
  try {
    const c = await navigator.credentials.create({publicKey: {challenge: crypto.getRandomValues(new Uint8Array(32)),
      rp: {id: "localhost", name: "Copper passkey RP"}, user: {id: __hex(user), name, displayName: name},
      pubKeyCredParams: [{type: "public-key", alg: -7}], authenticatorSelection: {residentKey: "required", userVerification: "preferred"}, timeout: 180000}});
    const auth = new Uint8Array(c.response.getAuthenticatorData());
    const rpHash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode("localhost")));
    window.__made = c;
    window.__r = {running: false, id: c.id, attestation: c.response instanceof AuthenticatorAttestationResponse,
      rpHash: rpHash.every((v, i) => v === auth[i]), at: !!(auth[32] & 64), alg: c.response.getPublicKeyAlgorithm(), transports: c.response.getTransports()};
  } catch (e) { window.__r = {running: false, error: e.name, message: String(e.message).slice(0, 200)}; }
})(); return "started"; };
window.__get = (user) => { window.__r = {running: true}; (async () => {
  try {
    const made = window.__made, spki = made.response.getPublicKey();
    const a = await navigator.credentials.get({publicKey: {challenge: crypto.getRandomValues(new Uint8Array(32)), rpId: "localhost",
      allowCredentials: [{type: "public-key", id: made.rawId}], userVerification: "preferred", timeout: 180000}});
    const v = await __verify(spki, a, "localhost");
    const handle = a.response.userHandle ? [...new Uint8Array(a.response.userHandle)].map(x => x.toString(16).padStart(2, "0")).join("") : "";
    window.__r = Object.assign({running: false, same: a.id === made.id, userHandle: handle === user}, v);
  } catch (e) { window.__r = {running: false, error: e.name, message: String(e.message).slice(0, 200)}; }
})(); return "started"; };
1'
b eval "$t" "$CEREMONY" >/dev/null
b eval "$t" "__create('$USER_ID', '$NAME')" >/dev/null
until_window 60 || fail "Bitwarden's passkey window didn't open: windows $(windows), page $(b eval "$t" 'JSON.stringify(window.__r)'), tabs $(b tabs | head -c 400)"
b tabs | grep -q "popup/index.html" && fail "Bitwarden's window became a tab: $(b tabs)"
sleep 3; shot bitwarden-save
seen=$(pop '__txt()')
if pop '!!document.querySelector("app-fido2-cipher-row button")' | grep -q true; then
  pop 'document.querySelector("app-fido2-cipher-row button").click(); 1' >/dev/null; how="into an existing localhost login"
else
  pop '__btn("Save passkey as new login")' | grep -q true || fail "nothing to save the passkey with in Bitwarden's window: $seen"; how="as a new login"
fi
r=$(until_done "$t" 60) || fail "the create didn't finish: $r :: $(pop '__txt()')"
[ "$(j "$r" "d.get('attestation') and d['rpHash'] and d['at'] and d['alg'] == -7")" = True ] || fail "the created passkey: $r"
CRED=$(j "$r" "d['id']")
until_no_window 20 || fail "Bitwarden's window stayed open after the save: $(windows)"
[ "$(copper_count)" = 0 ] || fail "Copper's own store took the passkey"
pass "a site's create opened Bitwarden's window (its own popup window: '${seen:0:60}…'), saved $how, window closed; attestation for localhost (AT, ES256); Copper's store untouched"
if command -v bw >/dev/null && [ -n "$SERVER" ]; then
  export BITWARDENCLI_APPDATA_DIR="$tmp/bwcli"
  bw config server "$SERVER" >/dev/null 2>&1
  BW_SESSION=$(BWPASS_ENV="$BWPASS" bw login "$ADDR" --passwordenv BWPASS_ENV --raw 2>/dev/null)
  items=$(BW_SESSION="$BW_SESSION" bw list items 2>/dev/null)
  [ "$(j "$items" "any(f.get('rpId')=='localhost' and f.get('userName')=='$NAME' for i in d for f in ((i.get('login') or {}).get('fido2Credentials') or []))")" = True ] \
    || fail "the vault on the server doesn't hold the passkey: ${items:0:300}"
  BW_SESSION="$BW_SESSION" bw logout >/dev/null 2>&1
  pass "the server's vault holds it (read back with the bw CLI: a login with a localhost passkey for $NAME)"
fi

# --- 4. the site signs in with it -------------------------------------------------
b eval "$t" "__get('$USER_ID')" >/dev/null
for _ in {1..30}; do
  case "$(windows)" in *fido2*) sleep 2; pop 'document.querySelector("app-fido2-cipher-row button") && document.querySelector("app-fido2-cipher-row button").click(); 1' >/dev/null; break;; esac
  [ "$(j "$(b eval "$t" 'JSON.stringify(window.__r||{})')" "d.get('running') is False")" = True ] && break
  sleep 0.5
done
r=$(until_done "$t" 60) || fail "the sign-in didn't finish: $r :: $(pop '__txt()')"
[ "$(j "$r" "d.get('same') and d['verified'] and d['rpHash'] and d['up'] and d['userHandle'] and d['type']=='webauthn.get' and d['origin']=='${RP%/}'")" = True ] || fail "the assertion: $r"
until_no_window 20 || fail "Bitwarden's window stayed open after the sign-in: $(windows)"
pass "signed in with it through Bitwarden: same credential, user handle, ES256 signature verified over authData||SHA-256(clientData), RP hash, UP (UV $(j "$r" "d['uv']"))"

# --- 5. sent elsewhere in Bitwarden's window: Copper's authenticator --------------
b eval "$t" "__create('$(python3 -c "import secrets; print(secrets.token_hex(16))")', 'bwpk-other-$$@copper.test')" >/dev/null
until_window 60 || fail "Bitwarden's window didn't open for the second create"
sleep 3
pop '__btn("Use your device or hardware key")' | grep -q true || fail "no 'Use your device or hardware key' in Bitwarden's window: $(pop '__txt()')"
sleep 1
pop '__btn("Just once")' | grep -q true || fail "no 'Just once': $(pop '__txt()')"
r=$(until_done "$t" 90 focus) || fail "the request handed back didn't finish: $r"
[ "$(j "$r" "d.get('attestation') and d['rpHash'] and d['transports'] == ['internal']")" = True ] || fail "Copper's answer: $r"
[ "$(copper_count)" = 1 ] || fail "Copper's store has $(copper_count) passkeys, not 1"
until_no_window 20 || fail "Bitwarden's window stayed open: $(windows)"
pass "'Use your device or hardware key › Just once' in Bitwarden's window: Bitwarden's window closed and Copper's authenticator made the passkey (internal transport, in Copper's store)"

# --- 6. off ---------------------------------------------------------------------
b bw passkeys off >/dev/null
s=$(until_pk "not d['on'] and d['bitwardenPasskeys'] is False" 40) || fail "switch off: $s"
reg=$(registered)
[ "$(j "$reg" "not any(s['id'].startswith('fido2-') for s in d)")" = True ] || fail "Bitwarden's hook is still registered: $reg"
t2=$(b open "$RP"); sleep 2; b select "$t2" >/dev/null
# WebKit keeps an unregistered script for pages opened later in the same run; Bitwarden's
# hook then takes itself down as soon as its worker closes the port (passkeys off).
for _ in {1..20}; do hook=$(b eval "$t2" "navigator.credentials.create.name + '/' + !!window.__copperPasskeys"); [ "${hook%/*}" != createWebAuthnCredential ] && break; sleep 0.5; done
[ "${hook%/*}" != createWebAuthnCredential ] && [ "${hook#*/}" = true ] || fail "Bitwarden's hook is in a new page with the switch off: $hook"
b eval "$t2" "$CEREMONY" >/dev/null
U2=$(python3 -c "import secrets; print(secrets.token_hex(16))")
b eval "$t2" "__create('$U2', 'bwpk-off-$$@copper.test')" >/dev/null
r=$(until_done "$t2" 60) || fail "Copper's create with the switch off: $r"
[ "$(j "$r" "d.get('attestation') and d['transports'] == ['internal']")" = True ] || fail "Copper's create: $r"
b eval "$t2" "__get('$U2')" >/dev/null
r=$(until_done "$t2" 60) || fail "Copper's sign-in with the switch off: $r"
[ "$(j "$r" "d.get('same') and d['verified'] and d['rpHash'] and d['up'] and d['uv'] and d['userHandle']")" = True ] || fail "Copper's assertion: $r"
[ "$(windows)" = "[]" ] || fail "Bitwarden opened a window with the switch off: $(windows)"
[ "$(copper_count)" = 2 ] || fail "Copper's store has $(copper_count), not 2"
e=$(b bw extension)
[ "$(j "$e" "d['installed'] and d['enabled']")" = True ] || fail "switching passkeys off touched the extension: $e"
pass "switch off: Bitwarden's setting off, its hook unregistered and gone from new pages, no window; Copper's authenticator created and signed in (ES256 verified, RP hash, UP+UV); the extension still installed and enabled"
echo "ALL PASS"
