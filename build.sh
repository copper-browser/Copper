#!/bin/bash
# Assembles a double-clickable .app around the SwiftPM binary — and, when
# asked, the disk image people install it from and the ZIP the updater
# fetches.
#
#   ./build.sh                 debug-free release build, ad-hoc signed: runs here,
#                                as the development app (com.collinrijock.copper.dev)
#   COPPER_RELEASE=1 ./build.sh release app
#                              the same, as Copper itself (com.collinrijock.copper):
#                                what a release (docs/releasing.md) builds and then
#                                signs with Copper's Developer ID and notarizes
#   ./build.sh release dmg     + build/Copper.dmg and build/Copper.zip, signed
#                                with Developer ID if there is one in the keychain
#   ./build.sh release ship    + both notarised, the DMG stapled
#
# Same shape as the one next door: SwiftPM builds the executable, and a macOS
# app bundle is just a folder with a plist and the binary in the right place.
#
# "dmg" lays the disk image's window out with dmgbuild, installed into .build
# on first use (Python 3 and a network, once).
#
# What "ship" needs, once:
#   - a Developer ID Application certificate in the login keychain
#     (SEARCH_SIGN_IDENTITY names it; otherwise the first one found is used)
#   - a notarytool profile: xcrun notarytool store-credentials "copper"
#     (SEARCH_NOTARY_PROFILE names it; default "copper")
#
# Which app it is (docs/releasing.md). macOS files privacy grants (Full Disk
# Access, Files & Folders, Automation), the defaults domain, WebKit's data
# container and keychain access under the bundle id. A build from a worktree
# that called itself com.collinrijock.copper overwrote the installed Copper's
# grants and shared its cookies and settings, so only a release says it is
# Copper: COPPER_RELEASE=1, or the dmg and ship steps, which only exist to
# hand Copper out. Everything else is com.collinrijock.copper.dev, which Copper
# runs as a test world of its own (Store.swift) and which leaves copper://
# links to the installed app.
set -euo pipefail

cd "$(dirname "$0")"
CONFIG="${1:-release}"
STEP="${2:-app}"
APP="build/Copper.app"
NAME="Copper"
VERSION="$(tr -d '[:space:]' < VERSION)"
# A build number that only ever goes up, so the updater can tell newer from
# older without parsing version strings.
BUILD="$(date +%Y%m%d%H%M)"
# The oldest macOS this runs on, in the plist.
MINIMUM="14.0"
if [ "${COPPER_RELEASE:-}" = 1 ] || [ "$STEP" = dmg ] || [ "$STEP" = ship ]; then
  BUNDLE_ID="com.collinrijock.copper"
  # copper:// canvas links, from another app, go to the installed Copper only.
  COPPER_SCHEME='
    <dict>
      <key>CFBundleURLName</key><string>Copper link</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleURLSchemes</key>
      <array><string>copper</string></array>
    </dict>'
else
  BUNDLE_ID="com.collinrijock.copper.dev"
  COPPER_SCHEME=""
fi

# Fork (canvas): the canvas page is built next door (Canvas/, bun + Vite) to
# one self-contained file, pinned in Canvas/dist. SwiftPM bundles the copy in
# Resources, so that copy is refreshed on every build: a fresh checkout's file
# times say nothing about which page is newer.
cp Canvas/dist/canvas.html Sources/Search/Fork/Canvas/Resources/canvas.html

# Fork (ardia polish): the SDK the app is built with, stamped into the
# binary's LC_BUILD_VERSION (check: vtool -show-build). SwiftPM's linker line
# writes the oldest macOS there as the SDK too (sdk 14.0), and macOS reads
# that stamp for "linked on or after" behaviour: Translation then calls the
# languages a newer Mac already has "supported" (to download again) instead
# of installed. The oldest macOS it runs on stays $MINIMUM.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
STAMP=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MINIMUM" -Xlinker "$SDK_VERSION")
swift build -c "$CONFIG" "${STAMP[@]}"
PRODUCTS=".build/$CONFIG"
BINARY="$PRODUCTS/Search"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Resources/bin"
cp "$BINARY" "$APP/Contents/MacOS/$NAME"
cp bin/copper "$APP/Contents/Resources/bin/copper"
chmod 755 "$APP/Contents/Resources/bin/copper"
# SwiftPM's resource bundle (the animated backdrop's page and three.js),
# under the name Bundle.module and Fork/AnimatedBackdrop.swift both look for.
if [ -d "$PRODUCTS/Search_Search.bundle" ]; then
  cp -R "$PRODUCTS/Search_Search.bundle" "$APP/Contents/Resources/"
fi
find "$APP/Contents/Resources" -name canvas.html -exec cmp -s Canvas/dist/canvas.html {} \; -print | grep -q . \
  || { echo "error: the app's canvas page is not Canvas/dist/canvas.html" >&2; exit 1; }
# Fork (voice): the vendored speech runner's Apache-2.0 LICENSE and NOTICE
# travel with the binary it is compiled into (Settings › Voice credits it).
mkdir -p "$APP/Contents/Resources/phonon-coreml"
cp Sources/Search/Fork/Voice/Phonon/LICENSE Sources/Search/Fork/Voice/Phonon/NOTICE "$APP/Contents/Resources/phonon-coreml/"
# Copper's Apache-2.0 license, the retained upstream MIT terms, and their notices.
cp LICENSE LICENSE-MIT NOTICE "$APP/Contents/Resources/"
# Fork (ardia: automation): the AppleScript dictionary (Fork/Scripting.swift).
cp Sources/Search/Fork/Copper.sdef "$APP/Contents/Resources/Copper.sdef"
# Fork (bundled-bitwarden): Bitwarden's official extension inside the app,
# only when asked (COPPER_BUNDLE_BITWARDEN=1). Off by default: the Web Store
# build carries Bitwarden License v1.0 "Commercial Modules", which may not be
# redistributed without Bitwarden's written OK (docs/passwords.md › Licence);
# without it the switch downloads the extension from the Chrome Web Store.
# The CRX is pinned by hash and never committed; the store serves only its
# current version, so a pin bump goes with a check of the bridge.
BITWARDEN_VERSION=2026.11.0
BITWARDEN_SHA256=5bbfc441c6ab382a8677b133aea3fc3ff2baed7ccfe6eb1b16171b42989373f2
if [ "${COPPER_BUNDLE_BITWARDEN:-0}" = 1 ]; then
  BW_CRX="vendor/bitwarden/bitwarden-$BITWARDEN_VERSION.crx"
  if [ ! -f "$BW_CRX" ]; then
    mkdir -p vendor/bitwarden
    curl -fsSL -o "$BW_CRX.part" "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=140.0.0.0&acceptformat=crx3&x=id%3Dnngceckbapebfimnlniiiahkandclblb%26installsource%3Dondemand%26uc" && mv "$BW_CRX.part" "$BW_CRX"
  fi
  if [ -f "$BW_CRX" ] && [ "$(shasum -a 256 "$BW_CRX" | cut -d' ' -f1)" = "$BITWARDEN_SHA256" ]; then
    mkdir -p "$APP/Contents/Resources/bitwarden"
    cp "$BW_CRX" "$APP/Contents/Resources/bitwarden/"
    cp release/bitwarden/* "$APP/Contents/Resources/bitwarden/"
  else
    echo "error: Bitwarden $BITWARDEN_VERSION's CRX is missing or its hash doesn't match the pin" >&2
    rm -f "$BW_CRX"
    exit 1
  fi
fi

# Symbols stay out of the app. The linker leaves every function's name and a
# map back to the source in the binary — 15,000 entries, more than half of
# what the app weighed (6.5 MB of binary, 2.7 without them), and nothing the
# app reads while it runs. They are kept beside the build instead, as a dSYM
# that turns the addresses in a crash report back into names (Console, or
# atos -o build/Copper.app.dSYM/Contents/Resources/DWARF/Search).
if [ "$CONFIG" = "release" ]; then
  rm -rf "$APP.dSYM"
  dsymutil "$BINARY" -o "$APP.dSYM" 2>/dev/null || echo "no dSYM this time" >&2
  # COPPER_KEEP_SYMBOLS=1: names left in, for a profiler's samples (perf work).
  [ "${COPPER_KEEP_SYMBOLS:-}" = 1 ] || strip -x "$APP/Contents/MacOS/$NAME"
fi

# The icon, drawn fresh each time — it is thirty lines of Swift, not an asset
# to keep in step with anything.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift Icon/icon.swift "$ICONSET" > /dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>$MINIMUM</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>© Collin Rijock and Felipe Arce.</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Handoff: the page in front is offered to an iPhone or another Mac, and a
       page handed over lands here (Fork/PageHandoff.swift). Chrome and Arc
       declare the same type; without it macOS leaves the app out. -->
  <key>NSUserActivityTypes</key>
  <array><string>NSUserActivityTypeBrowsingWeb</string></array>
  <!-- AppleScript: windows, tabs, execute javascript (Fork/Copper.sdef). -->
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Copper.sdef</string>
  <!-- Owning http and https is what lets macOS offer this app as the default
       browser, and what sends a link clicked in Mail here. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Web address</string>
      <key>CFBundleURLSchemes</key>
      <array><string>http</string><string>https</string></array>
    </dict>$COPPER_SCHEME
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Web page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array><string>public.html</string><string>com.apple.web-internet-location</string></array>
    </dict>
  </array>
  <!-- A browser goes wherever it is pointed, including at http sites and at
       whatever is running on localhost. -->
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <!-- A browser is asked for these by the pages it shows; the microphone is
       also dictation's, in the agent pane (docs/voice.md). macOS still wants a
       sentence to put in its own prompt, and touching the APIs without one is
       a crash rather than a refusal. -->
  <key>NSCameraUsageDescription</key>
  <string>Websites you visit can ask to use your camera. Copper asks you first, every time, for each site.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Copper uses your microphone when you dictate to the agent, and when a website you allow asks for it. Speech is turned into text on this Mac.</string>
  <!-- Sharing a tab with its sound (docs/screen-sharing.md › Tab audio): a
       CoreAudio process tap on WebKit's GPU process, which plays every page's
       sound. macOS asks for "audio capture" with this sentence the first time. -->
  <key>NSAudioCaptureUsageDescription</key>
  <string>When you share a tab with its sound, Copper records the sound its pages play and sends it only to the page you share with. That is every tab's sound, not only the shared tab's.</string>
  <!-- The Calendar pin's card lists your next meetings (Fork/CalendarPeek.swift). -->
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>Copper shows your next meetings when you rest the pointer on a Google Calendar pin. They are read on this Mac and never sent anywhere.</string>
  <key>NSCalendarsUsageDescription</key>
  <string>Copper shows your next meetings when you rest the pointer on a Google Calendar pin. They are read on this Mac and never sent anywhere.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Files you download are saved to your Downloads folder.</string>
  <!-- A link from another app is handed to the Copper already running as an
       Apple Event (Fork/LinkRelay.swift); under the hardened runtime macOS
       wants a sentence for the Automation prompt, should it ever ask. -->
  <key>NSAppleEventsUsageDescription</key>
  <string>Copper passes links you open to the Copper window that is already running.</string>
</dict>
</plist>
PLIST

# Signing. A Developer ID certificate, when there is one, with the hardened
# runtime Gatekeeper insists on for anything notarised; otherwise ad-hoc,
# which is enough for the app to run on the machine that built it — and
# which the updater refuses to swap anything in under. A release is signed
# again afterwards, with Copper's Developer ID and a designated requirement
# that stays the same from release to release, and notarized
# (release/package-app.sh).
IDENTITY="${SEARCH_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)}"
if [ -n "$IDENTITY" ]; then
  codesign --force --deep --timestamp --options runtime \
    --entitlements Copper.entitlements \
    --sign "$IDENTITY" "$APP"
  echo "signed as: $IDENTITY"
else
  codesign --force --deep --sign - "$APP" 2>/dev/null || true
  [ "$STEP" != "app" ] && echo "no Developer ID certificate found — the DMG will only open on this Mac" >&2
fi

echo "built: $APP ($VERSION, build $BUILD, $BUNDLE_ID)"
[ "$STEP" = "app" ] && exit 0

# The disk image: the app beside a shortcut to Applications, on a white
# window with an arrow between them — drawn by Installer/background.swift and
# laid out by Installer/dmg.py through dmgbuild, which writes the Finder's
# layout file itself, so no Finder is scripted and no window opens mid-build.
# dmgbuild is installed into .build the first time, and needs Python 3 and a
# network then; without it the image is the plain one it always was.
DMG="build/$NAME.dmg"
ART="build/installer"
rm -rf "$ART" "$DMG"
DMGBUILD=".build/dmgbuild/bin/dmgbuild"
if [ ! -x "$DMGBUILD" ]; then
  { python3 -m venv .build/dmgbuild && .build/dmgbuild/bin/pip install --quiet "dmgbuild==1.6.7"; } >/dev/null 2>&1 || true
fi
if [ -x "$DMGBUILD" ] \
  && swift Installer/background.swift "$ART" >/dev/null \
  && tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" >/dev/null 2>&1
then
  "$DMGBUILD" -s Installer/dmg.py \
    -D app="$APP" -D background="$ART/background.tiff" -D icon="$APP/Contents/Resources/AppIcon.icns" \
    "$NAME" "$DMG" >/dev/null
else
  echo "note: no dmgbuild — a plain disk image, without its window laid out" >&2
  STAGE="build/dmg"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
  rm -rf "$STAGE"
fi
rm -rf "$ART"
[ -n "$IDENTITY" ] && codesign --force --timestamp --sign "$IDENTITY" "$DMG"
echo "packed: $DMG"

# The ZIP, beside the disk image.
ZIP="build/$NAME.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "packed: $ZIP"
[ "$STEP" = "dmg" ] && exit 0

# Notarisation: Apple looks both over. The ticket is stapled to the image,
# so it opens on a Mac that has never seen this app and is offline; the ZIP
# is fetched by an app that already trusts it, and is left as hashed.
[ -z "$IDENTITY" ] && { echo "can't ship without a Developer ID certificate" >&2; exit 1; }
for FILE in "$DMG" "$ZIP"; do
  xcrun notarytool submit "$FILE" --keychain-profile "${SEARCH_NOTARY_PROFILE:-copper}" --wait
done
xcrun stapler staple "$DMG"
echo "shipped: $DMG and $ZIP"
