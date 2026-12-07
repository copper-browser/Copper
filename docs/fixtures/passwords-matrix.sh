#!/bin/bash
# Copper's password matrix on this Mac (docs/passwords.md › The password matrix): every
# password e2e and unit suite, one row each, printed as a Markdown table.
#
#   COPPER_SKIP_BUILD=1 BW_ACCT=~/bw-acct docs/fixtures/passwords-matrix.sh [ROW-FILTER]
#
# BW_ACCT names a 0600 file with ADDR= and BWPASS= of a throwaway Bitwarden account
# (never a real one); without it the Bitwarden-account rows say SKIP. ROW-FILTER is a
# grep -E pattern over the row names. Logs go to $MATRIX_LOGS (a temp dir by default).
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
logs="${MATRIX_LOGS:-$(mktemp -d)}"; mkdir -p "$logs"
if [ "${COPPER_SKIP_BUILD:-0}" != 1 ]; then ./build.sh >"$logs/build.log" 2>&1 || { echo "build failed: $logs/build.log"; exit 1; }; fi
export COPPER_SKIP_BUILD=1

# manager | what it covers | command (run from the repo root; exit 2 = its prerequisite is missing)
rows=(
  "Copper|fill, iframe (cross-origin sign-in), frame stub|docs/fixtures/autofill-frame-e2e.sh"
  "Copper|list goes away after submit|docs/fixtures/fill-list-submit-e2e.sh"
  "Copper|accounts popup: multiple accounts, frame fill, copy|docs/fixtures/vault-popup-e2e.sh"
  "Copper|passkey sign-in + TOTP code after a pick|docs/fixtures/passkey-picker-codes-e2e.sh"
  "Copper|passkeys: create + get (native relay)|docs/fixtures/passkey-native-e2e.sh"
  "Copper|passkeys beside a WebAuthn extension|docs/fixtures/passkey-extension-e2e.sh"
  "1Password+Bitwarden|new-password generate, save, read back, update with history, agent fill (op + bw mocks)|docs/fixtures/new-password-e2e.sh"
  "Bitwarden|CLI: login, fill, TOTP, save, update, lock, timeout, iframe, agent|docs/fixtures/bitwarden-cli-e2e.sh"
  "Bitwarden|extension: sign-in, fill, TOTP, save, lock|docs/fixtures/bitwarden-extension-e2e.sh"
  "all|unit: CSV, keychain, save, discovery, popup, secrets, strong password|swift test --filter PasswordCSV|CopperKeychain|BitwardenSave|BitwardenDiscovery|BitwardenExtensionVault|VaultPopup|AgentSecrets|StrongPassword|NewPassword|MCPOrigin|Signing"
)

needs_account() { case "$1" in *bitwarden-cli-e2e*|*bitwarden-extension-e2e*) return 0;; esac; return 1; }

echo "| Manager | Covers | Mac | Note |"
echo "|---|---|---|---|"
fails=0
for row in "${rows[@]}"; do
  IFS='|' read -r who what cmd rest <<<"$row"
  [ -n "${rest:-}" ] && cmd="$cmd|$rest"
  [ -n "${1:-}" ] && ! grep -qE "$1" <<<"$who $what $cmd" && continue
  name=$(basename "${cmd%% *}" .sh); [ "$name" = swift ] && name=unit
  if needs_account "$cmd" && [ ! -r "${BW_ACCT:-}" ]; then echo "| $who | $what | SKIP | no BW_ACCT |"; continue; fi
  start=$SECONDS
  if [ "$name" = unit ]; then timeout 1800 swift test --filter "${cmd#swift test --filter }" >"$logs/$name.log" 2>&1; else timeout 900 $cmd >"$logs/$name.log" 2>&1; fi
  rc=$?; took=$((SECONDS - start))s
  case $rc in
    0) echo "| $who | $what | PASS | $took |" ;;
    2) echo "| $who | $what | SKIP | $(tail -1 "$logs/$name.log" | cut -c1-120) |" ;;
    *) fails=$((fails + 1)); note=$(grep -m 1 -E '^FAIL|error:|✘' "$logs/$name.log" || tail -1 "$logs/$name.log")
       echo "| $who | $what | FAIL | $(tr '|' '/' <<<"$note" | cut -c1-160) ($took, rc $rc) |" ;;
  esac
done
echo; echo "logs: $logs"
exit $((fails > 0))
