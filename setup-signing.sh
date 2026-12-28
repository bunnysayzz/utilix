#!/bin/bash
#
# Utilix stable signing identity (one-time setup per Mac).
#
# Why this exists:
#   macOS TCC (Accessibility / Screen Recording / Full Disk Access) keys
#   grants to the app's code-signing identity. install.sh used to sign with
#   `codesign --sign -` (ad-hoc), whose designated requirement collapses to
#   the binary's cdhash, a hash that changes on EVERY rebuild. So each
#   rebuild looked like a brand-new app and all permissions had to be
#   removed and re-granted (the 1st/2nd/3rd-launch permission dance).
#
#   This script creates ONE persistent self-signed certificate
#   ("Utilix Local Signing") in the login keychain. install.sh,
#   package_release.sh and build_dmg.sh all sign with it, so the identity
#   (and therefore every TCC grant) survives all future rebuilds and even
#   Sparkle updates. Same fix the test build already uses
#   (test/run_test.sh, identity "Utilix Test Development").
#
#   Free forever: no Apple Developer account needed. The tradeoff vs a paid
#   Developer ID is first-launch UX on OTHER Macs only (right-click → Open
#   once); permissions themselves are equally stable. See RELEASING.md.
#
# Usage:
#   ./setup-signing.sh          # create (or verify) the identity
#
# The certificate's SHA-1 hash is printed on success for scripts to sign by.
#
set -euo pipefail

IDENTITY="${UTILIX_SIGN_IDENTITY:-Utilix Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

identity_hash() {
    security find-certificate -Z -c "$IDENTITY" "$KEYCHAIN" 2>/dev/null \
        | awk '/SHA-1 hash/{print $3; exit}'
}

# Deletes duplicates, keeping the first: two certs with the same name make
# `codesign --sign "<name>"` ambiguous, so everything signs by hash.
dedupe_identities() {
    local keep=""
    local h
    for h in $(security find-certificate -Z -c "$IDENTITY" "$KEYCHAIN" 2>/dev/null \
               | awk '/SHA-1 hash/{print $3}'); do
        if [ -z "$keep" ]; then
            keep="$h"
        else
            security delete-certificate -Z "$h" "$KEYCHAIN" > /dev/null 2>&1 || true
            echo "🧹 Removed duplicate signing certificate $h"
        fi
    done
}

existing="$(identity_hash || true)"
if [ -n "$existing" ]; then
    dedupe_identities
    echo "✅ Stable signing identity \"$IDENTITY\" already exists ($existing)"
    echo "$existing"
    exit 0
fi

command -v openssl > /dev/null 2>&1 || {
    echo "❌ openssl not found, install Xcode Command Line Tools first." >&2
    exit 1
}

echo "🔐 Creating stable signing identity \"$IDENTITY\"..."
echo "   (one-time; macOS may ask you to unlock your login keychain)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Self-signed leaf, 10 years, valid for code signing. Long-lived on purpose:
# the certificate's hash is what pins the TCC identity, so it must not churn.
openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
    -subj "/CN=$IDENTITY/O=Utilix" \
    -keyout "$TMP_DIR/key.pem" -out "$TMP_DIR/cert.pem" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=codeSigning" \
    > /dev/null 2>&1 || { echo "❌ Certificate generation failed." >&2; exit 1; }

    # -legacy: OpenSSL 3.x defaults to AES-256-CBC PBE, which macOS
    # `security import` rejects ("MAC verification failed"). Legacy
    # PBE-SHA1-3DES is what the keychain reads.
    # Ephemeral export password, generated per run and never stored:
    # the .p12 only exists in the temp dir long enough to import.
    P12_PASS="$(openssl rand -hex 24)"
    openssl pkcs12 -export -legacy \
        -out "$TMP_DIR/identity.p12" \
    -inkey "$TMP_DIR/key.pem" -in "$TMP_DIR/cert.pem" \
    -passout pass:"$P12_PASS" > /dev/null 2>&1 \
    || { echo "❌ PKCS12 export failed." >&2; exit 1; }

security import "$TMP_DIR/identity.p12" \
    -k "$KEYCHAIN" \
    -P "$P12_PASS" \
    -T /usr/bin/codesign \
    > /dev/null 2>&1 || {
    echo "❌ Keychain import failed, unlock your login keychain and retry." >&2
    exit 1
}
unset P12_PASS

HASH="$(identity_hash || true)"
if [ -z "$HASH" ]; then
    echo "❌ Signing certificate not found after import." >&2
    exit 1
fi

echo "✅ Stable signing identity \"$IDENTITY\" ready ($HASH)"
echo "   If codesign ever prompts for keychain access, choose Always Allow."
echo "   After switching from ad-hoc builds, grant permissions ONE more time:"
echo "   ./reset-permissions.sh"
echo "$HASH"
