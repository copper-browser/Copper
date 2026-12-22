#!/bin/bash
# Ardia parity polish, end to end:
#
#   1. Mini player: a tab playing sound that you leave gets the sidebar's
#      strip — the page's Now Playing title, artist and artwork, play/pause,
#      ±15 s — and ✕ puts it away.
#   2. Picture in picture: on by default, switching tabs in the window lifts
#      a known video site's video into the floating window and coming back
#      to its tab lands it; Copper going to the back or its window being
#      covered (AppKit's resign-active and occlusion notes, posted in the
#      app so nobody's focus moves) floats nothing, and coming back active
#      leaves a floating video out; a muted video on another site stays put;
#      `player automatic off` floats nothing on a switch; Float Video
#      (⇧⌘P, the command bar, `player float`) lifts and lands by hand.
#   3. What's New: the card on a newer version's first launch, not on a
#      relaunch of the same one.
#   4. Translate offer: a French page (the Mac reads English) gets the
#      banner, once a site; Translate starts translating; an English page
#      gets none.
#   5. Pages opened in Little Copper and in Peek go into History.
#
# A fresh SEARCH_PROBE world, headless; a local page server, no network. The
# real Copper is never touched. ./build.sh first unless COPPER_SKIP_BUILD=1
# (COPPER_APP=… picks a built app); SHOTS=DIR keeps pictures there (the
# strip, the card, the banner, the onboarding's look page). PIP_ONLY=1 runs
# section 2 alone.
#
# Silent by construction, safe on a laptop: the film has no audio track and
# is muted at volume 0 (checked in the page before the test goes on), and the
# mini player's track is digital silence (every sample 0, checked before it
# is served). Nothing touches the Mac's own output.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
world="polish-$$"
folder="$HOME/Library/Application Support/Copper ($world)"
domain="com.collinrijock.copper.test.$world"
tmp="$(mktemp -d)"
pid="" server=""
cleanup() {
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  [ -n "$server" ] && kill "$server" 2>/dev/null || true
  defaults delete "$domain" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$domain.plist"
  rm -rf "$folder" "$tmp"
}
trap cleanup EXIT
trap 'echo "FAIL line $LINENO: $BASH_COMMAND"' ERR
fail() { echo "FAIL $*"; exit 1; }

if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then
  (cd "$root" && ./build.sh) >"$tmp/build.log" 2>&1 || fail "build: $(grep -m 1 'error:' "$tmp/build.log" | cut -c1-240)"
fi
bundle="${COPPER_APP:-$root/build/Copper.app}"
app="$bundle/Contents/MacOS/Copper"
[ -x "$app" ] || fail "no Copper executable at $app"
shots="${SHOTS:-}"
[ -n "$shots" ] && mkdir -p "$shots"

# The pages. 60 s of silence (an audio track WebKit counts as playing, with
# nothing in it); a film drawn on a canvas with no sound at all (no video
# file needed); a French page and an English one.
web_port="${POLISH_WEB_PORT:-$((20000 + $$ % 20000))}"
mkdir -p "$tmp/site"
python3 - "$tmp/site" <<'PY'
import math, struct, sys, wave, zlib
site = sys.argv[1]
with wave.open(f"{site}/tone.wav", "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
    w.writeframes(b"\0\0" * (8000 * 60))
with wave.open(f"{site}/tone.wav", "rb") as w:  # silence before any media: every sample 0
    if any(w.readframes(w.getnframes())): sys.exit("tone.wav is not silent")
def png(path, rgb, n=64):
    raw = b"".join(b"\0" + bytes(rgb) * n for _ in range(n))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
png(f"{site}/art.png", (214, 110, 60))
PY
cat >"$tmp/site/player.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>Tone radio</title><body style="font:16px -apple-system;padding:40px">
<h1>Tone radio</h1><audio id="a" src="tone.wav" loop controls></audio><!-- digital silence -->
<script>
navigator.mediaSession.metadata = new MediaMetadata({ title: 'A Quiet Tone', artist: 'Copper Fixtures', album: 'Polish', artwork: [{ src: 'art.png', sizes: '64x64', type: 'image/png' }] });
</script></body>
HTML
cat >"$tmp/site/film.html" <<'HTML'
<!doctype html><title>Film</title><body style="margin:0;background:#111">
<video id="v" width="640" height="360" playsinline></video><canvas id="c" width="320" height="180" style="display:none"></canvas>
<script>
var c = document.getElementById('c'), g = c.getContext('2d'), n = 0;
setInterval(function () { n++; g.fillStyle = 'hsl(' + (n * 7 % 360) + ',60%,50%)'; g.fillRect(0, 0, 320, 180); }, 40);
// No sound anywhere: a picture-only stream, muted, at volume 0.
function start() {
  var v = document.getElementById('v');
  v.muted = true; v.defaultMuted = true; v.volume = 0;
  v.srcObject = c.captureStream(25);
  var p = v.play(); if (p && p.catch) p.catch(function () {});
  return 'started';
}
function silent() {
  var v = document.getElementById('v'), s = v.srcObject;
  return v.muted && v.volume === 0 && (!s || s.getAudioTracks().length === 0) ? 'silent' : 'AUDIBLE';
}
function playing() { var v = document.getElementById('v'); return !v.paused && v.readyState >= 2 ? 'playing' : 'not playing'; }
</script></body>
HTML
cat >"$tmp/site/fr.html" <<'HTML'
<!doctype html><html lang="fr"><meta charset="utf-8"><title>Le Jardin des Plantes</title><body style="font:16px Georgia;padding:40px;max-width:640px">
<h1>Le Jardin des Plantes</h1>
<p>Le Jardin des Plantes est le principal jardin botanique de France. Il a été créé en 1635 par Guy de La Brosse, médecin du roi Louis XIII, pour y cultiver des plantes médicinales.</p>
<p>Ouvert au public en 1640, il abrite aujourd'hui des serres, une ménagerie, des galeries d'histoire naturelle et des milliers d'espèces venues du monde entier. Les promeneurs y viennent en toute saison.</p>
</body></html>
HTML
cat >"$tmp/site/en.html" <<'HTML'
<!doctype html><html lang="en"><meta charset="utf-8"><title>The Botanical Garden</title><body style="font:16px Georgia;padding:40px;max-width:640px">
<h1>The Botanical Garden</h1>
<p>The garden was founded in 1635 to grow medicinal plants, and it opened to the public a few years later. Today it holds glasshouses, a small zoo and natural history galleries.</p>
<p>Visitors come in every season to walk among thousands of species gathered from all over the world.</p>
</body></html>
HTML
for page in little peek; do printf '<!doctype html><title>%s page</title><body><h1>Opened in %s</h1></body>' "$page" "$page" >"$tmp/site/$page.html"; done
(cd "$tmp/site" && exec python3 -m http.server "$web_port" --bind 127.0.0.1) >"$tmp/server.log" 2>&1 &
server=$!
site="http://127.0.0.1:$web_port"
other="http://localhost:$web_port"

defaults write "$domain" bench -bool true
defaults write "$domain" welcomed -bool true
bench() { "$root/bench" --world "$world" "$@"; }
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
launch() {
  COPPER_MAIN_WORLD="$world" SEARCH_PROBE="$world" SEARCH_HEADLESS=1 SEARCH_MCP_PORT="${SEARCH_MCP_PORT:-4616}" "$app" >>"$tmp/copper.log" 2>&1 &
  pid=$!
  for _ in {1..60}; do bench tabs >/dev/null 2>&1 && break; sleep 0.5; done
  bench tabs >/dev/null 2>&1 || fail "headless bench did not start (log: $(tail -1 "$tmp/copper.log"))"
}
launch
curl -fsS "$site/player.html" >/dev/null || fail "page server did not start"
bench ui sidebar on >/dev/null # the player and the card live in the column

# A page as a person's tab (not the bench's), in front; its id once loaded.
visit() {
  bench windows open 0 "$1" >/dev/null
  local id=""
  for _ in {1..40}; do
    id="$(bench windows | json "next((i for i, u in zip(d['windows'][0]['tabIDs'], d['windows'][0]['tabs']) if u == '$1'), '')")"
    [ -n "$id" ] && break; sleep 0.25
  done
  [ -n "$id" ] || fail "no tab for $1: $(bench windows)"
  bench wait "$id" 15 >/dev/null
  echo "$id"
}
player() { bench player "$@"; }
shot() { [ -n "$shots" ] && bench canvas picture "$shots/$1.png" >/dev/null 2>&1 || true; }

# 2. Picture in picture (first: PIP_ONLY=1 stops after it).
silent() { [ "$(bench eval "$1" "silent()")" = silent ] || fail "the film on $1 is not silent: $(bench eval "$1" "silent()")"; }
plays() {
  for _ in {1..40}; do [ "$(bench eval "$1" "playing()")" = playing ] && return 0; sleep 0.25; done
  fail "the film on $1 is not playing: $(bench eval "$1" "playing()")"
}
# Until it is true (or the time is up), then the answer must say so.
await() {
  for _ in {1..40}; do [ "$(player | json "$1")" = True ] && return 0; sleep 0.25; done
  fail "$2: $(player)"
}
# Still false after the old 0.4 s second look and then some.
stays() { sleep 1.5; [ "$(player | json "$1")" = False ] || fail "$2: $(player)"; }
front() { bench windows select 0 "$1" >/dev/null; }

[ "$(player | json 'd["automatic"]')" = True ] || fail "automatic picture in picture is not on by default: $(player)"
film="$(visit "$site/film.html")"
bench eval "$film" "start()" >/dev/null
silent "$film"; plays "$film"
player known-site >/dev/null # test worlds: this tab follows a known video site's policy
[ "$(player notify resign | json 'd["posted"]')" = resign ] || fail "player notify resign posted nothing"
[ "$(player notify occlusion | json 'd["posted"]')" = occlusion ] || fail "player notify occlusion posted nothing"
stays 'd["floatingAny"]' "Copper going to the back or its window covered floated the video"
echo "ok pip: resign-active and occlusion float nothing"
en="$(visit "$site/en.html")"
await 'd["floatingAny"] and not d["floating"]' "switching tabs did not float the video"
echo "ok pip: switching tabs floats the video (on by default)"
sleep 0.5; shot pip-floating
[ "$(player notify active | json 'd["posted"]')" = active ] || fail "player notify active posted nothing"
sleep 1.5
[ "$(player | json 'd["floatingAny"]')" = True ] || fail "becoming active landed the floating video: $(player)"
echo "ok pip: becoming active leaves it floating"
front "$film"
await 'not d["floatingAny"] and not d["floating"]' "coming back to the tab did not land it"
plays "$film"
echo "ok pip: back to its tab → it lands, still playing"
bench eval "$film" "document.getElementById('v').pause(), 'ok'" >/dev/null # or leaving it floats it again

# The same silent film on another site, not marked: muted, so it stays put
# (the strict rule); Float Video still lifts it by hand.
muted="$(visit "$other/film.html")"
bench eval "$muted" "start()" >/dev/null
silent "$muted"; plays "$muted"
front "$en"
stays 'd["floatingAny"]' "a muted video on a site that is no video site floated"
front "$muted"
player float >/dev/null
await 'd["floating"]' "Float Video did not lift the muted video"
player float >/dev/null
await 'not d["floatingAny"]' "Float Video again did not land it"
echo "ok pip: a muted video elsewhere stays put; Float Video lifts and lands it by hand"
bench eval "$muted" "document.getElementById('v').pause(), 'ok'" >/dev/null

# Off in Settings (its search result's switch): a switch floats nothing;
# Float Video still does.
bench settings open tabs >/dev/null
n=""
for _ in {1..20}; do
  n="$(bench settings search "Automatic Picture-in-Picture" | json 'next((i + 1 for i, t in enumerate(d["order"]) if t == "Automatic Picture-in-Picture"), "")')"
  [ -n "$n" ] && break; sleep 0.25
done
[ -n "$n" ] || fail "Settings search has no Automatic Picture-in-Picture: $(bench settings search "Automatic Picture-in-Picture")"
t="$(bench settings toggle "$n")"
[ "$(echo "$t" | json 'd.get("title") == "Automatic Picture-in-Picture" and d["before"] and not d["after"]')" = True ] || fail "Settings switch: $t"
bench settings close >/dev/null
[ "$(player | json 'd["automatic"]')" = False ] || fail "the switch in Settings did not turn it off: $(player)"
front "$film"
bench eval "$film" "document.getElementById('v').play(), 'ok'" >/dev/null
silent "$film"; plays "$film"
front "$en"
stays 'd["floatingAny"]' "switching tabs floated the video with automatic picture in picture off"
front "$film"
player float >/dev/null
await 'd["floating"]' "Float Video did not lift the video with automatic off"
player float >/dev/null
await 'not d["floatingAny"]' "Float Video again did not land it"
echo "ok pip: off in Settings → a switch floats nothing; Float Video lifts and lands by hand"
bench eval "$film" "document.getElementById('v').pause(), 'ok'" >/dev/null

# Off is kept: Copper quits (a SIGTERM is ⌘Q headless) and comes back off.
relaunched() {
  kill "$pid"
  for _ in {1..40}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null || true; sleep 0.5; fi
  [ "$(defaults read "$domain" tabs.automaticPictureInPicture 2>/dev/null)" = 0 ] || fail "off is not in the world's settings"
  launch
  [ "$(player | json 'd["automatic"]')" = False ] || fail "automatic picture in picture came back on after a relaunch: $(player)"
  echo "ok pip: off is kept across a relaunch"
}
if [ "${PIP_ONLY:-0}" = 1 ]; then relaunched; echo PASS; exit 0; fi

# 1. The mini player.
radio="$(visit "$site/player.html")"
bench eval "$radio" "document.getElementById('a').play(), 'ok'" >/dev/null
for _ in {1..40}; do [ "$(player | json 'd["tab"] != ""')" = True ] && break; sleep 0.25; done
[ "$(player | json 'd["shown"]')" = False ] || fail "the strip shows for the tab in front: $(player)"
visit "$site/en.html" >/dev/null
for _ in {1..40}; do [ "$(player | json 'd["shown"] and d["title"] == "A Quiet Tone"')" = True ] && break; sleep 0.25; done
p="$(player)"
[ "$(echo "$p" | json 'd["shown"] and d["playing"]')" = True ] || fail "no strip for the tab left playing: $p"
[ "$(echo "$p" | json 'd["artist"]')" = "Copper Fixtures" ] || fail "artist: $p"
echo "$p" | json 'd["artwork"]' | grep -q "/art.png$" || fail "artwork: $p"
echo "ok mini player: $(echo "$p" | json '"%s — %s, playing %s, %.0f/%.0f s" % (d["title"], d["artist"], d["playing"], d["at"], d["length"])')"
sleep 1; shot mini-player
at="$(player | json 'd["at"]')"
player skip 15 >/dev/null; sleep 1.2
after="$(player | json 'd["at"]')"
python3 -c "import sys; sys.exit(0 if $after - $at >= 14 else 1)" || fail "+15 s moved $at → $after"
player toggle >/dev/null
for _ in {1..20}; do [ "$(player | json 'd["playing"]')" = False ] && break; sleep 0.25; done
[ "$(player | json 'd["playing"]')" = False ] || fail "pause: $(player)"
bench eval "$radio" "document.getElementById('a').paused" | grep -qE '^(true|1)$' || fail "the page's audio did not pause"
player toggle >/dev/null
for _ in {1..20}; do [ "$(player | json 'd["playing"]')" = True ] && break; sleep 0.25; done
[ "$(player | json 'd["playing"]')" = True ] || fail "play: $(player)"
echo "ok mini player: +15 s ($at → $after s), pause and play reach the page"
player hide >/dev/null
[ "$(player | json 'd["shown"]')" = False ] || fail "✕ left the strip up"
bench eval "$radio" "document.getElementById('a').pause(), 'ok'" >/dev/null
echo "ok mini player: ✕ puts it away"

# 3. What's New, once, after an update.
w="$(bench updates whatsnew launch 0.9)"
[ "$(echo "$w" | json 'd["showing"]')" = True ] || fail "no card after 0.9 → current: $w"
bench updates whatsnew show 1.0.20261125.140 "Little Copper and Peek pages go into History, and the sidebar has a mini player for the tab you left playing." >/dev/null
sleep 1; shot whats-new
if [ -n "$shots" ]; then bench ui sidebar off >/dev/null; sleep 1; shot whats-new-tabstrip; bench ui sidebar on >/dev/null; fi
w="$(bench updates whatsnew launch "$(echo "$w" | json 'd["current"]')")"
[ "$(echo "$w" | json 'd["showing"]')" = False ] || fail "a card on a relaunch of the same version: $w"
echo "ok what's new: shown after 0.9 → $(echo "$w" | json 'd["current"]'), not on a relaunch"

# 4. Translate: offered on a French page, once a site; none on an English one.
bench page offer reset >/dev/null
visit "$site/en.html" >/dev/null; sleep 2
[ "$(bench page offer | json 'd["showing"]')" = False ] || fail "an offer on an English page: $(bench page offer)"
fr="$(visit "$other/fr.html")"
for _ in {1..40}; do [ "$(bench page offer | json 'd["showing"]')" = True ] && break; sleep 0.25; done
o="$(bench page offer)"
[ "$(echo "$o" | json 'd["showing"] and d["offer"]["from"]')" = French ] || fail "no offer on the French page: $o"
sleep 0.5; shot translate-offer
echo "ok translate: offered on $other/fr.html (from French), none on the English page"
bench page offer no >/dev/null
bench go "$fr" "$other/fr.html?again" >/dev/null 2>&1 || bench windows open 0 "$other/fr.html?again" >/dev/null
sleep 2.5
[ "$(bench page offer | json 'd["showing"]')" = False ] || fail "offered twice on one site: $(bench page offer)"
bench page offer reset >/dev/null
fr="$(visit "$other/fr.html?third")"
for _ in {1..40}; do [ "$(bench page offer | json 'd["showing"]')" = True ] && break; sleep 0.25; done
bench page offer yes >/dev/null
sleep 1
s="$(bench page state)"
[ "$(echo "$s" | json 'd["translated"] or d.get("state") in ("preparing", "translating", "done", "waiting", "failed")')" = True ] || fail "Translate did not start: $s"
echo "ok translate: not offered again on the site; Translate → $(echo "$s" | json 'd.get("state", "")') ($(echo "$s" | json 'd.get("languages", "")'))"

# 5. Little Copper and Peek go into History.
bench little open "$site/little.html" >/dev/null
bench peek open "$site/peek.html" >/dev/null
for _ in {1..40}; do
  grep -q "peek.html" "$folder/history.json" 2>/dev/null && grep -q "little.html" "$folder/history.json" && break; sleep 0.25
done
grep -q "little.html" "$folder/history.json" || fail "Little Copper's page is not in History"
grep -q "peek.html" "$folder/history.json" || fail "Peek's page is not in History"
echo "ok history: Little Copper's and Peek's pages are in History"
bench peek close >/dev/null; bench little close >/dev/null

# The onboarding's look page, as a picture.
if [ -n "$shots" ]; then
  bench ui welcomepage 2 >/dev/null; sleep 1.5; shot welcome-look; bench ui welcome off >/dev/null
fi
relaunched
echo PASS
