#!/bin/bash
# Roadrunner's Copper CI (.woodpecker/ci.yaml), on the macOS agent:
#   tools/ci.sh preflight   the agent's Xcode, SDK and hdiutil work (infra, not code)
#   tools/ci.sh build       swift build
#   tools/ci.sh test        swift test (every test; none are skipped)
# Runs the same on any Mac with Xcode: `tools/ci.sh build && tools/ci.sh test`.
set -euo pipefail

fail() { printf 'ci: %s\n' "$*" >&2; exit 1; }
cd "$(dirname "$0")/.."

# The agent's tools, and the Xcode it names (as release/release-ci.sh does).
for dir in /opt/roadrunner/bin /opt/homebrew/bin; do
  case ":$PATH:" in *":$dir:"*) ;; *) [ ! -d "$dir" ] || PATH="$PATH:$dir" ;; esac
done
export PATH
if [ -n "${DEVELOPER_DIR:-}" ]; then
  [ -d "$DEVELOPER_DIR" ] || fail "infra: DEVELOPER_DIR is $DEVELOPER_DIR, which is not there"
elif [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

case "${1:-}" in
  preflight)
    echo "macOS $(sw_vers -productVersion) $(uname -m), DEVELOPER_DIR=${DEVELOPER_DIR:-(xcode-select: $(xcode-select -p))}"
    xcodebuild -version || fail "infra: no working Xcode (xcodebuild -version)"
    sdk="$(xcrun --sdk macosx --show-sdk-path)" && [ -d "$sdk" ] \
      || fail "infra: xcrun can't find the macOS SDK (the agent's Xcode or xcode-select is broken)"
    echo "sdk $sdk ($(xcrun --sdk macosx --show-sdk-version))"
    swift --version
    # The release makes disk images; a wedged hdiutil/diskimages service fails it late.
    hdiutil info > /dev/null || fail "infra: hdiutil info fails (diskimages service on the agent)"
    echo "hdiutil ok"
    free_gb=$(($(df -k . | awk 'NR == 2 { print $4 }') / 1024 / 1024))
    [ "$free_gb" -ge 10 ] || fail "infra: only $free_gb GB free for the workspace"
    echo "disk $free_gb GB free"
    ;;
  build)
    swift build
    ;;
  test)
    mkdir -p build
    # Some Xcodes keep swift-testing's macros where SwiftPM doesn't look (release/release-local.sh).
    if ! swift test 2>&1 | tee build/swift-test.log; then
      plugin="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
      grep -q TestingMacros build/swift-test.log && [ -f "$plugin" ] || fail "swift test failed"
      echo "--- swift test (with $plugin)"
      swift test -Xswiftc -load-plugin-library -Xswiftc "$plugin"
    fi
    ;;
  *) fail "usage: tools/ci.sh preflight|build|test" ;;
esac
