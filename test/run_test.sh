#!/bin/bash
#
# Utilix Test Runner
# ------------------
# Builds an isolated "Utilix Test" copy of the app and opens it for testing.
#
# Why this exists:
#   • The installed Utilix.app asks for permissions on every fresh build because
#     macOS TCC (Full Disk Access / Accessibility / Screen Recording) keys
#     grants to the code signature, and each rebuild changes it.
#   • This script signs every test build with ONE stable self-signed identity,
#     so macOS treats all builds as the same app: you grant permissions once
#     and no later build ever asks again.
#   • The test app carries a UtilixTestBuild flag → it skips the permission
#     onboarding and quit-and-reopen loop entirely.
#   • DATA SAFETY: the test app uses an ISOLATED data directory
#     (~/Library/Application Support/UtilixTest, via UTILIX_APPDATA_DIR, plus
#     a separate aiActiveProviderRaw-Test key). It NEVER touches the
#     production ~/Library/Application Support/Utilix folder. Keychain items
#     are still shared by service name (macOS has no per-app keychain
#     scoping here): adding/removing AI keys in the test app affects prod,
#     everything else is isolated.
#
# Usage:
#   ./test/run_test.sh              # build, sign, launch
#   ./test/run_test.sh --no-launch  # build + sign only (CI/quick check)
#   ./test/run_test.sh --adhoc      # skip the stable identity, sign ad-hoc
#
set -euo pipefail

# Pin the SDK the repo builds with: this CLT's MacOSX27 SDK is missing its
# SwiftUIMacros plugin (default-`swift build` fails on every @State with
# "plugin for module 'SwiftUIMacros' not found" — environmental, no source
# pattern fixes it). Respect an explicit SDKROOT, degrade gracefully if the
# pinned SDK ever vanishes after a CLT update.
if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_DIR="TestBuild/Utilix-Test.app"
INFO_PLIST="test/Info.plist"
ICON_DIR="Sources/Resources"
IDENTITY="Utilix Test Development"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
SIGN_HASH=""

LAUNCH=true
for arg in "$@"; do
    case "$arg" in
        --no-launch) LAUNCH=false ;;
        --adhoc) IDENTITY="" ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

# ─────────────────────────────────────────────────────────────────────────────
# Stable signing identity helpers.
#
# macOS hides self-signed identities from `security find-identity -p codesigning`
# (it only reports trusted chains), so we detect the certificate directly and
# sign by its SHA-1 hash, which also avoids name ambiguity.
# ─────────────────────────────────────────────────────────────────────────────

identity_hash() {
    security find-certificate -Z -c "$IDENTITY" "$KEYCHAIN" 2>/dev/null \
        | awk '/SHA-1 hash/{print $3; exit}'
}

# Deletes any duplicate certificates with our common name, keeping the first.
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

ensure_identity() {
    SIGN_HASH="$(identity_hash)"
    if [ -n "$SIGN_HASH" ]; then
        return 0
    fi

    if ! command -v openssl > /dev/null 2>&1; then
        echo "❌ openssl not found, cannot create a stable signing identity." >&2
        return 1
    fi
    echo "🔐 Creating stable signing identity \"$IDENTITY\" (one-time; may ask to unlock your keychain)..."
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' RETURN

    # Self-signed leaf certificate valid for code signing.
    openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
        -subj "/CN=$IDENTITY/O=Utilix Testing" \
        -keyout "$TMP_DIR/key.pem" -out "$TMP_DIR/cert.pem" \
        -addext "basicConstraints=critical,CA:FALSE" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=codeSigning" \
        > /dev/null 2>&1 || { echo "❌ Certificate generation failed." >&2; return 1; }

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
        || { echo "❌ PKCS12 export failed." >&2; return 1; }

    security import "$TMP_DIR/identity.p12" \
        -k "$KEYCHAIN" \
        -P "$P12_PASS" \
        -T /usr/bin/codesign \
        > /dev/null 2>&1 || { echo "❌ Keychain import failed (unlock your login keychain and retry)." >&2; return 1; }

    SIGN_HASH="$(identity_hash)"
    if [ -z "$SIGN_HASH" ]; then
        echo "❌ Signing certificate not found after import." >&2
        return 1
    fi
    echo "✅ Signing identity ready ($SIGN_HASH)"
}
unset P12_PASS

echo "=============================================="
echo "🛠️  Building Utilix Test"
echo "=============================================="

# 1. Compile (debug is fast; test builds don't need release)
swift build

# 2. Stop any PREVIOUS Utilix Test instance. The main Utilix is never touched:
#    it runs under a different process name ("Utilix") and a different bundle.
echo "🔄 Stopping previous Utilix Test instance (main Utilix untouched)..."
pkill -x UtilixTest 2>/dev/null || true
sleep 1

# 3. Assemble the app bundle
echo "📦 Assembling $APP_DIR ..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Frameworks"

cp .build/debug/Utilix "$APP_DIR/Contents/MacOS/UtilixTest"
chmod +x "$APP_DIR/Contents/MacOS/UtilixTest"
cp "$INFO_PLIST" "$APP_DIR/Contents/Info.plist"

# Sparkle.framework: UtilixCore links it, and dyld resolves the copy in
# Contents/Frameworks via the rpath in Package.swift. Without it the test app
# crashes at launch. The updater never starts in the test bundle, but the
# framework must still be present for dyld.
SPARKLE_FRAMEWORK="$(find .build/artifacts -iname 'Sparkle.framework' -path '*macos*' 2>/dev/null | head -1)"
if [ -n "$SPARKLE_FRAMEWORK" ]; then
    cp -R "$SPARKLE_FRAMEWORK" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
else
    echo "⚠️  Sparkle.framework not found, run 'swift package resolve' first." >&2
fi

for asset in Utilix.icns UtilixMenuBar.png UtilixAppIcon.png UtilixAppIcon@2x.png; do
    if [ -f "$ICON_DIR/$asset" ]; then
        cp "$ICON_DIR/$asset" "$APP_DIR/Contents/Resources/"
    fi
done

# Web Chat brand tiles (flat in Resources, same as install.sh — NSImage
# named lookup does not search subfolders). Missing dir = letter-tile
# fallback in the switcher, never a hard failure.
if [ -d "$ICON_DIR/WebChat" ]; then
    cp "$ICON_DIR"/WebChat/*.png "$APP_DIR/Contents/Resources/"
fi

# Unicode emoji dataset, flat in Resources exactly as install.sh does it: the
# picker parses it at runtime, and without this copy the test build would show
# the fallback list while the real app showed the full set.
if [ -f "$ICON_DIR/emoji-test.txt" ]; then
    cp "$ICON_DIR/emoji-test.txt" "$APP_DIR/Contents/Resources/"
fi

# 4. Code-sign with a stable identity (see header comment).
# Prod parity: sign WITH --entitlements (Utilix.entitlements), the same
# file install.sh applies. Without it the test build runs exception-free
# while prod carries hardened-runtime exceptions (AppleEvents/files), so
# Services + AppleEvents paths diverge silently between builds.
sign_ok=false
if [ -n "$IDENTITY" ]; then
    dedupe_identities
    if ensure_identity; then
        if codesign --force --sign "$SIGN_HASH" --timestamp=none --entitlements Utilix.entitlements "$APP_DIR" > /dev/null 2>&1; then
            sign_ok=true
            echo "✅ Signed with stable identity \"$IDENTITY\" (+ entitlements, prod parity), permissions persist across rebuilds"
        else
            echo "⚠️  Signing with \"$IDENTITY\" failed, falling back to ad-hoc." >&2
        fi
    fi
fi
if [ "$sign_ok" = false ]; then
    echo "⚠️  Signing ad-hoc. macOS may re-prompt for permissions on every rebuild ," >&2
    echo "   a stable identity lets you grant permissions only once." >&2
    codesign --force --sign - --entitlements Utilix.entitlements "$APP_DIR" 2>/dev/null \
        || codesign --force --sign - "$APP_DIR"
fi
codesign --verify "$APP_DIR" 2>/dev/null && echo "✅ Signature verified" || echo "⚠️  Signature verification failed"

# 5. Register with Launch Services (so `open` finds a clean copy)
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$APP_DIR"

echo ""
echo "✅ Utilix Test ready at: $APP_DIR"
echo "   (isolated data: ~/Library/Application Support/UtilixTest; Keychain still shared)"

# 6. Launch (unless --no-launch). UTILIX_APPDATA_DIR isolates file data
# from production (R8); exported so the launched app inherits it.
if [ "$LAUNCH" = true ]; then
    echo "🚀 Opening Utilix Test..."
    mkdir -p "$HOME/Library/Application Support/UtilixTest"
    UTILIX_APPDATA_DIR="$HOME/Library/Application Support/UtilixTest" open -n "$ROOT_DIR/$APP_DIR"
    sleep 2
    if pgrep -x UtilixTest > /dev/null; then
        echo "✅ Utilix Test is running (main Utilix, if running, was left alone)."
        echo "   Stop it anytime with: pkill -x UtilixTest"
    else
        echo "⚠️  Utilix Test may not have opened, check Console for UtilixTest logs." >&2
        exit 1
    fi
else
    echo "⏭️  --no-launch given; skipping launch."
fi

exit 0
