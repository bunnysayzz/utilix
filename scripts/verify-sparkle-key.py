#!/bin/bash
#
# Verifies the Sparkle EdDSA keychain account matches the app's SUPublicEDKey.
#
# Why this exists: release.sh once signed with a keychain account whose pubkey
# did NOT match Info.plist, sign_update --verify PASSED (same wrong key both
# sides) while every shipped update failed in-app validation ("improperly
# signed"). This script closes that hole: it signs a proof with the keychain
# account and verifies via nacl against the plist key, the same math the app
# performs. Exit 0 = ship-safe, non-zero = refuse.
#
# Usage: ./scripts/verify-sparkle-key.py [account]   (default: ed25519)
set -euo pipefail

ACCOUNT="${1:-ed25519}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PLIST_PUBKEY="$(/usr/libexec/PlistBuddy -c "Print SUPublicEDKey" Info.plist)"
SIGN_UPDATE="$(find .build/artifacts -iname sign_update -path '*bin*' -type f 2>/dev/null | head -1)"
if [ -z "$SIGN_UPDATE" ]; then
    echo "error: sign_update tool not found (run 'swift package resolve')." >&2
    exit 1
fi

PROOF="$(mktemp /tmp/utilix-key-proof.XXXXXX)"
trap 'rm -f "$PROOF"' EXIT
printf "sparkle-key-proof %s %s" "$ACCOUNT" "$(date +%s)" > "$PROOF"

PROOF_SIG="$("$SIGN_UPDATE" --account "$ACCOUNT" -p "$PROOF")"

/Library/Frameworks/Python.framework/Versions/3.11/bin/python3 - "$PLIST_PUBKEY" "$PROOF_SIG" "$PROOF" <<'PYEOF'
import base64, sys
from nacl.signing import VerifyKey
plist_pub, proof_sig_b64, proof_path = sys.argv[1], sys.argv[2], sys.argv[3]
vk = VerifyKey(base64.b64decode(plist_pub))
sig = base64.b64decode(proof_sig_b64)
data = open(proof_path, 'rb').read()
try:
    out = vk.verify(sig + data)
    assert out == data
    print(f"KEY MATCH: keychain account signs, Info.plist SUPublicEDKey verifies")
except Exception as e:
    print(f"KEY MISMATCH: keychain account does NOT match Info.plist SUPublicEDKey ({type(e).__name__})")
    sys.exit(1)
PYEOF
