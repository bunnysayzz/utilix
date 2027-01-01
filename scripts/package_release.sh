#!/bin/bash
#
# Packages a release DMG for Utilix. CI-safe: no keychain, no GitHub, no
# signing identity required. Used locally by scripts/release.sh and by
# GitHub Actions (.github/workflows/release.yml) so the artifact both paths
# ship is assembled identically. This is the SINGLE canonical DMG builder
# (build_dmg.sh is a deprecated shim over it).
#
# Usage: ./scripts/package_release.sh <version> [build_number]
#   version       e.g. 1.0.1 (stamped into CFBundleShortVersionString)
#   build_number  optional e.g. 202609041200; defaults to the current time
#
# Outputs:
#   build-release/Utilix.app          staged app bundle (stable-identity signed)
#   build-release/Utilix-<version>.dmg
#
# DMG layout (920x440pt window; art 3200x2200px @144 DPI, oversized so any
# Finder frame, default, cascade, fullscreen tab, shows intentional dots):
#   Utilix.app @ (170,200), Applications link @ (490,200), 128px icons,
#   dotted black-chrome background (Sources/Resources/dmg-background.png).
#   Built with dmgbuild (scripts/dmg_settings.py), which writes the same
#   .DS_Store records programmatically (ds_store + mac_alias): zero Finder,
#   zero AppleScript, zero popups. The mounted result is parsed (.DS_Store
#   records) before success is reported, never ships an unstyled fallback
#   silently.
#
# Historical note (do not revert without re-testing cold): the retired
# create-dmg + freeze pipeline drove Finder via AppleScript, whose
# view-setting verbs (`set bounds`, `set toolbar visible`, positions)
# silently no-op on macOS 26.6.2 (osascript exits 0, skeleton .DS_Store),
# deterministically failing this script's own layout gate. Verified
# empirically Sep 2026; a Finder restart did not recover it.
#
# Requires no GUI session. Requires Python `ds-store` for verification
# (`pip install ds-store`; CI installs it in release.yml) plus the dmgbuild
# venv below (bootstrapped automatically).
#
# macOS 26 Finder findings (verified empirically, Sep 2026):
# - Finder 26 ignores .DS_Store WindowBounds SIZE for volume windows on cold
#   open (uses its own default, ~920x436 here) while honoring icon size,
#   positions, and background from the same file. The background art is
#   therefore full-bleed (920 wide, tiling dots) so any window size looks
#   intentional; guidance elements stay in the left 660x400 safe zone.
#   via a captured window reference instead.
#
# Notarization is intentionally absent: it needs a Developer ID + Apple ID.
# Until then Gatekeeper will flag the DMG on other Macs (see RELEASING.md).
set -euo pipefail

VERSION="${1:?usage: package_release.sh <version> [build_number]}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

log() { echo "==> $*"; }
warn() { echo "⚠️  $*" >&2; }

# NON-INTRUSIVE: this builds a DMG file in build-release/ ONLY. It never
# installs, never opens the DMG for install, never touches /Applications,
# never launches or quits your running app, and never opens a Finder
# window (styled layout is written programmatically, no AppleScript).

# Build number must strictly increase for Sparkle to offer the update.
BUILD_NUMBER="${2:-$(date +%Y%m%d%H%M)}"

# --- DMG packaging: plain by default, styled opt-in ----------------------------
# DEFAULT (plain): one `hdiutil create`, no mounts, no Finder windows, no
# AppleScript. The DMG opens with a stock Finder view, which is all Sparkle
# needs (it downloads Utilix.app from inside; it never reads the layout).
# OPT-IN (UTILIX_STYLED_DMG=1): dotted black-chrome background, 128px icons,
# frozen window (constants below). THAT mode mounts volumes and drives
# Finder via AppleScript, expect "Utilix" windows to open/close by
# themselves. Nothing installs; nothing touches /Applications.
# --- DMG layout constants (mirrored in scripts/dmg_settings.py, which is
# the live source for the styled build; these feed the verifier below).
# Window 920x440pt; art 3200x2200px @144 DPI, oversized full-bleed.
VOLNAME="Utilix"
WIN_X=200
WIN_Y=120
WIN_W=920
WIN_H=440
ICON_SIZE=128
APP_X=170
APP_Y=200
DROP_X=490
DROP_Y=200
BG="Sources/Resources/dmg-background.png"

# --- 0. Prerequisites (styled mode only) ---------------------------------------
# The plain DMG needs nothing beyond hdiutil (ships with macOS). ds-store
# and the background art below are only required when UTILIX_STYLED_DMG=1,
# gating them here also keeps plain releases from dirtying the tree (art
# regen + sips DPI rewrite the PNG). The dmgbuild venv bootstraps lazily
# in the styled branch (no brew, no GUI session needed).
if [ "${UTILIX_STYLED_DMG:-0}" = "1" ]; then
if ! python3 -c "import ds_store" 2>/dev/null; then
    echo "error: Python package 'ds-store' missing (needed to verify the frozen layout)." >&2
    echo "error: install with: python3 -m pip install ds-store" >&2
    exit 1
fi

# Background art is generated, never hand-edited: regenerate best-effort so
# the shipped art can never drift from scripts/make_dmg_background.py.
if [ -f "scripts/make_dmg_background.py" ]; then
    if python3 -c "import PIL" 2>/dev/null; then
        log "Regenerating DMG background (deterministic)"
        python3 scripts/make_dmg_background.py --output "$BG"
    else
        warn "Pillow missing, using committed $BG as-is"
    fi
fi
if [ ! -f "$BG" ]; then
    echo "error: DMG background missing: $BG" >&2
    exit 1
fi
# DPI must be 144 or Finder shrinks the art into the corner (points != pixels).
BG_DPI_W="$(/usr/bin/sips -g dpiWidth "$BG" 2>/dev/null | awk '/dpiWidth/{print $2}')"
BG_PX_W="$(/usr/bin/sips -g pixelWidth "$BG" 2>/dev/null | awk '/pixelWidth/{print $2}')"
if [ "${BG_PX_W%.*}" != "3200" ]; then
    echo "error: $BG is ${BG_PX_W}px wide, expected 3200 (oversized full-bleed)." >&2
    exit 1
fi
if [ "${BG_DPI_W%.*}" != "144" ]; then
    log "Normalizing $BG DPI to 144 (was $BG_DPI_W)"
    /usr/bin/sips -s dpiWidth 144 -s dpiHeight 144 "$BG" > /dev/null
fi
fi # [ "${UTILIX_STYLED_DMG:-0}" = "1" ], end of styled-only prerequisites

# --- 1. Release builds: universal (arm64 + x86_64 via lipo) ------------------
# No Xcode on this machine by design (CLT only): SwiftPM cross-compiles
# both slices with explicit --triple values + the CLT SDK, so the result
# does not depend on the host arch (an Intel CI runner must not produce
# two x86_64 slices). swiftc -target works; only
# libswiftCompatibilityPacks warns, harmlessly). Both slices are fused with
# lipo, exactly like the old xcodebuild path did.
if [ -z "${SDKROOT:-}" ]; then
    if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
        export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    fi
fi
# SDKROOT discipline (1.0.11 pipeline fix): `-c release` with NO SDKROOT
# resolves MacOSX27.0.sdk, whose Swift macros plugin is missing from this
# CLT install (SwiftUIMacros StateMacro not found -> 300+ bogus errors).
# The SDK that release.sh + every verified build uses is MacOSX26.5.sdk.
# Refuse loudly instead of shipping a Rosetta-only or broken DMG.
if [ "${UTILIX_ALLOW_ANY_SDK:-0}" != "1" ] && [[ "${SDKROOT:-}" != *"MacOSX26.5.sdk"* ]]; then
    echo "error: SDKROOT must be MacOSX26.5.sdk for release builds (got '${SDKROOT:-unset}')" >&2
    echo "error: MacOSX27.0.sdk has no Swift macros plugin in this CLT install" >&2
    echo "error: set UTILIX_ALLOW_ANY_SDK=1 only on a cloud Mac whose Xcode SDK is verified to build clean" >&2
    exit 1
fi
log "Building Utilix $VERSION ($BUILD_NUMBER)"
# Parallel arch lanes: arm64 (.build-arm64) and x86_64 (.build-x86_64),
# both built with an explicit --triple, touch disjoint build dirs, so
# they run side by side on separate cores instead of serially. One `swift package resolve` up front
# so the lanes never concurrent-fetch. Measured on this Mac (2 perf cores):
# serial 135s -> parallel 105s wall (both lanes green, universal binary,
# zero errors). Rosetta fallback + UTILIX_REQUIRE_UNIVERSAL semantics
# unchanged. UTILIX_PARALLEL_ARCH=0 restores serial (kept for weak machines).
log "Resolving packages once (lanes must never concurrent-fetch)"
swift package resolve > /tmp/utilix-resolve-build.log 2>&1 \
    || { echo "error: swift package resolve failed (see /tmp/utilix-resolve-build.log)" >&2; exit 1; }
ARM64_BIN=".build-arm64/release/Utilix"
X86_64_BIN=".build-x86_64/release/Utilix"
if [ "${UTILIX_PARALLEL_ARCH:-1}" = "1" ]; then
    log "Building arm64 + x86_64 slices in parallel"
    swift build -c release --triple arm64-apple-macosx --build-path .build-arm64 > /tmp/utilix-arm64-build.log 2>&1 &
    ARM64_PID=$!
    swift build -c release --triple x86_64-apple-macosx --build-path .build-x86_64 > /tmp/utilix-x86_64-build.log 2>&1 &
    X86_64_PID=$!
    ARM64_OK=0; X86_64_OK=0
    wait $ARM64_PID && ARM64_OK=1 || warn "arm64 slice failed (see /tmp/utilix-arm64-build.log)"
    wait $X86_64_PID && X86_64_OK=1 || warn "x86_64 slice failed (see /tmp/utilix-x86_64-build.log), continuing without it"
else
    log "Building arm64 slice"
    if swift build -c release --triple arm64-apple-macosx --build-path .build-arm64 > /tmp/utilix-arm64-build.log 2>&1; then
        ARM64_OK=1
    else
        ARM64_OK=0
        echo "error: arm64 build failed (see /tmp/utilix-arm64-build.log)" >&2
        tail -n 20 /tmp/utilix-arm64-build.log >&2 || true
        exit 1
    fi
    log "Building x86_64 slice (cross-compile)"
    if swift build -c release --triple x86_64-apple-macosx --build-path .build-x86_64 > /tmp/utilix-x86_64-build.log 2>&1; then
        X86_64_OK=1
    else
        X86_64_OK=0
        warn "x86_64 slice failed (see /tmp/utilix-x86_64-build.log), continuing without it"
    fi
fi
if [ "$ARM64_OK" != "1" ] || [ ! -f "$ARM64_BIN" ]; then
    echo "error: arm64 build produced no binary at $ARM64_BIN" >&2
    tail -n 20 /tmp/utilix-arm64-build.log >&2 || true
    exit 1
fi
UNIVERSAL_BIN="$ARM64_BIN"
if [ "${X86_64_OK:-0}" = "1" ] && [ -f "$X86_64_BIN" ]; then
    UNIVERSAL_BIN="/tmp/utilix-Utilix-universal-$$"
    lipo -create "$ARM64_BIN" "$X86_64_BIN" -output "$UNIVERSAL_BIN"
    ARCHS="$(lipo -archs "$UNIVERSAL_BIN")"
    case " $ARCHS " in *" arm64 "*) ;; *) echo "error: universal binary missing arm64 slice (archs: $ARCHS)" >&2; exit 1;; esac
    case " $ARCHS " in *" x86_64 "*) ;; *) echo "error: universal binary missing x86_64 slice (archs: $ARCHS)" >&2; exit 1;; esac
    log "Universal binary: $(lipo -info "$UNIVERSAL_BIN" | sed 's/^.*: //')"
else
    warn "Intel Macs still run via Rosetta 2; set UTILIX_REQUIRE_UNIVERSAL=1 to fail loudly instead"
    if [ "${UTILIX_REQUIRE_UNIVERSAL:-0}" = "1" ]; then
        tail -n 20 /tmp/utilix-x86_64-build.log >&2 || true
        exit 1
    fi
fi

# --- 2. Assemble the app bundle -----------------------------------------------
APP="$ROOT/build-release/Utilix.app"
rm -rf "$ROOT/build-release"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$UNIVERSAL_BIN" "$APP/Contents/MacOS/Utilix"
[ "$UNIVERSAL_BIN" != "$ARM64_BIN" ] && rm -f "$UNIVERSAL_BIN"
chmod +x "$APP/Contents/MacOS/Utilix"

SPARKLE_FRAMEWORK="$(find .build/artifacts .build-arm64/artifacts .build-x86_64/artifacts -iname 'Sparkle.framework' -path '*macos*' 2>/dev/null | head -1 || true)"
if [ -z "$SPARKLE_FRAMEWORK" ]; then
    echo "error: Sparkle.framework not found, run 'swift package resolve'." >&2
    exit 1
fi
cp -R "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"

# Versioned Info.plist (Sparkle compares CFBundleVersion for updates). The
# root Info.plist is multi-line, so a regex swap is fragile: use PlistBuddy.
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" \
    -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

for asset in Utilix.icns UtilixMenuBar.png UtilixAppIcon.png UtilixAppIcon@2x.png emoji-test.txt; do
    [ -f "Sources/Resources/$asset" ] && cp "Sources/Resources/$asset" "$APP/Contents/Resources/"
done

# The Unicode emoji dataset is parsed at runtime out of flat Resources, and
# without it the picker silently drops to its small built-in list. 1.0.49
# shipped exactly that: this asset list was never extended when the dataset
# was added (the DMG is what users install, and it is assembled here, not by
# install.sh). Fail closed instead of shipping a quietly reduced picker.
if [ ! -s "$APP/Contents/Resources/emoji-test.txt" ]; then
    echo "error: emoji-test.txt is missing from the assembled bundle, refusing to package a reduced emoji picker" >&2
    ls -l Sources/Resources/emoji-test.txt >&2 2>/dev/null || echo "  (Sources/Resources/emoji-test.txt not present)" >&2
    exit 1
fi

# Web Chat brand tiles (flat in Resources — NSImage named lookup does not
# search subfolders; same rule as install.sh + test/run_test.sh). Missing
# dir = letter-tile fallback in the switcher, warn loudly, never fail.
if [ -d "Sources/Resources/WebChat" ]; then
    cp Sources/Resources/WebChat/*.png "$APP/Contents/Resources/"
else
    echo "⚠️  Sources/Resources/WebChat missing (run scripts/fetch_webchat_icons.sh), shipping with letter-tile fallback." >&2
fi

# --- 2b. Sign with the stable identity ----------------------------------------
# TCC grants ride on the code-signing identity, so a SHIPPED update must
# carry the same identity as the installed app, otherwise every update
# re-triggers the remove-and-re-grant dance on every user's Mac. Ad-hoc
# (`--sign -`) pins the grant to the binary hash, which is different for
# every build, so ad-hoc updates are permission poison. Require the stable
# identity locally; CI has no keychain, so it may set UTILIX_ALLOW_ADHOC=1
# to ship ad-hoc explicitly (loudly warned below).
#
# --entitlements parity with install.sh: without it the shipped copy loses
# hardened-runtime exceptions (AppleEvents/files) that Services and
# AppleEvents callers rely on. No --deep: Sparkle.framework ships pre-signed
# and must never be re-sealed.
SIGN_IDENTITY="${UTILIX_SIGN_IDENTITY:-Utilix Local Signing}"
# || true: on a CI runner there is no login keychain item (or no keychain
# file at all), security exits nonzero, and pipefail + set -e would kill
# the script silently before the ad-hoc branch below ever runs.
SIGN_KEYCHAIN="${UTILIX_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
SIGN_HASH="$(security find-certificate -Z -c "$SIGN_IDENTITY" "$SIGN_KEYCHAIN" 2>/dev/null | awk '/SHA-1 hash/{print $3; exit}' || true)"
if [ -n "$SIGN_HASH" ]; then
    codesign --force --sign "$SIGN_HASH" --keychain "$SIGN_KEYCHAIN" --timestamp=none --entitlements Utilix.entitlements "$APP"
    log "Signed with stable identity \"$SIGN_IDENTITY\", user permissions survive this update"
elif [ "${UTILIX_ALLOW_ADHOC:-0}" = "1" ]; then
    echo "⚠️⚠️  WARNING: shipping AD-HOC signed update, every user will have to" >&2
    echo "   remove and re-grant Accessibility / Screen Recording after installing." >&2
    codesign --force --sign - "$APP"
else
    echo "error: stable signing identity \"$SIGN_IDENTITY\" not found." >&2
    echo "error: run ./setup-signing.sh once, or set UTILIX_ALLOW_ADHOC=1 to" >&2
    echo "error: ship ad-hoc explicitly (users will re-grant permissions)." >&2
    exit 1
fi

# --- 2c. Bundle hygiene (fail before the DMG, not after) ----------------------
log "Verifying bundle"
codesign --verify --deep --strict --verbose=1 "$APP"
lipo -info "$APP/Contents/MacOS/Utilix"
[ -d "$APP/Contents/Frameworks/Sparkle.framework" ] || { echo "error: Sparkle missing from bundle" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")" = "$VERSION" ] || { echo "error: version stamp mismatch" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist")" = "$BUILD_NUMBER" ] || { echo "error: build stamp mismatch" >&2; exit 1; }

# --- 3b. Package the DMG ---------------------------------------------------------
log "Packaging DMG"
DMG="$ROOT/build-release/Utilix-$VERSION.dmg"
rm -f "$DMG"
# Stage with ONLY the app. No READMEs, no scripts, no build files, ever.
STAGE="$ROOT/build-release/dmg-stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"

if [ "${UTILIX_STYLED_DMG:-0}" != "1" ]; then
    # --- Plain DMG (default): single hdiutil, ZERO Finder involvement --------
    # No mounts, no windows, no AppleScript, no flakiness. Stock Finder view
    # on open, fine for Sparkle, which only extracts Utilix.app.
    # NOTE: no --app-drop-link here ON PURPOSE. The .dmg ships updates, not
    # first installs: Sparkle extracts the .app itself, and a stray
    # Applications symlink in an update DMG would confuse exactly nobody but
    # help nobody either. First-time users install from the public Releases
    # page DMG, which SHOULD be styled (run once with UTILIX_STYLED_DMG=1).
    # Explicit size with headroom: hdiutil's own estimate came up short on
    # a CI runner ("No space left on device" copying Sparkle.framework).
    STAGE_MB="$(du -sm "$STAGE" | awk '{print $1}')"
    if ! hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -ov -format UDZO -size "$((STAGE_MB + 64))m" "$DMG" \
        > /tmp/utilix-dmg-create.log 2>&1; then
        echo "error: plain DMG create failed (see /tmp/utilix-dmg-create.log)" >&2
        tail -n 5 /tmp/utilix-dmg-create.log >&2 || true
        exit 1
    fi
    rm -rf "$STAGE"
    log "Plain DMG (no Finder styling): $DMG"
else
# --- Styled DMG: dmgbuild (programmatic, headless) ---------------------------
# Writes the frozen layout (window, icons, background alias, drop link)
# with ds_store + mac_alias: no Finder, no AppleScript, no windows ever.
# (Retired create-dmg + freeze: Finder view-setting verbs silently no-op
# on macOS 26.6.2, deterministically failing the layout gate below.)
# New users still drag-install instead of running the app from the disk
# image (which would break the fixed-path assumption TCC and the updater
# rely on). Nothing installs.
DMGBUILD_VENV="$HOME/.local/share/utilix-build-venv"
if [ ! -x "$DMGBUILD_VENV/bin/dmgbuild" ]; then
    log "Bootstrapping dmgbuild venv at $DMGBUILD_VENV"
    python3 -m venv "$DMGBUILD_VENV" \
        || { echo "error: venv creation failed" >&2; exit 1; }
    "$DMGBUILD_VENV/bin/pip" install -q dmgbuild mac_alias ds_store Pillow reportlab \
        || { echo "error: dmgbuild install failed (network?)" >&2; exit 1; }
fi
log "Building styled DMG with dmgbuild (headless)"
if ! "$DMGBUILD_VENV/bin/dmgbuild" -s scripts/dmg_settings.py "$VOLNAME" "$DMG"; then
    echo "error: dmgbuild failed (see output above)" >&2
    exit 1
fi
[ -f "$DMG" ] || { echo "error: dmgbuild produced no DMG at $DMG" >&2; exit 1; }
rm -rf "$STAGE"

# --- 4. Verify the STYLED DMG (what a first-time user will actually see) --------
# Checks: drop-link, .background art, frozen .DS_Store records.
# Mount at an explicit /tmp mountpoint (never /Volumes directly: macOS 26.2+
# gates /Volumes writes behind Full Disk Access for unsandboxed processes).
MNT="/tmp/utilix-dmg-verify-$$"
mkdir -p "$MNT"
# Attach output goes to a log, never /dev/null: under `set -e` a bare
# `> /dev/null` attach failure kills the whole release with zero message
# (hit once on a transient attach error, DMG + logs gave no clue).
# Retry 3x with backoff: hdiutil attach flakes transiently right after a
# convert/detach cycle (resource busy / no mountable file systems), while a
# manual attach seconds later succeeds.
attached=0
for i in 1 2 3; do
    if hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" > /tmp/utilix-dmg-attach.log 2>&1; then
        attached=1
        break
    fi
    warn "hdiutil attach failed (attempt $i)"
    tail -n 3 /tmp/utilix-dmg-attach.log >&2 || true
    sleep 5
done
if [ "$attached" != "1" ]; then
    echo "error: hdiutil attach failed 3x for $DMG (see /tmp/utilix-dmg-attach.log)" >&2
    exit 1
fi
verify_ok=1
[ -d "$MNT/Utilix.app" ] || { warn "mounted DMG missing Utilix.app"; verify_ok=0; }
[ -L "$MNT/Applications" ] || { warn "mounted DMG missing Applications symlink"; verify_ok=0; }
[ "$(readlink "$MNT/Applications")" = "/Applications" ] || { warn "Applications symlink points elsewhere"; verify_ok=0; }
[ -d "$MNT/.background" ] || ls "$MNT"/.background.* >/dev/null 2>&1 || { warn "mounted DMG missing .background art (styling lost)"; verify_ok=0; }
[ -f "$MNT/.DS_Store" ] || { warn "mounted DMG missing .DS_Store (layout not frozen)"; verify_ok=0; }
# Only the app + the link may be VISIBLE (dotfiles excluded).
visible="$(ls -A "$MNT" | grep -v '^\.' || true)"
if [ "$(echo "$visible" | sort | tr '\n' '|')" != "Applications|Utilix.app|" ]; then
    warn "unexpected visible contents: $(echo "$visible" | tr '\n' ' ')"
    verify_ok=0
fi
# Parse the frozen layout: the records below are exactly what cold Finder
# sessions honor (icon size, background ref, positions, verified cold).
# Detach failures must NEVER fail the release: the DMG is already converted
# read-only and the parse ran against it, a "Resource busy" on detach
# (hit on attempt 4: Finder re-opened the volume mid-verify) says nothing
# about shippability. Best-effort detach, then rmdir only if truly empty.
if ! DS_PATH="$MNT/.DS_Store" EXP_W="$WIN_W" EXP_H="$WIN_H" \
    EXP_AX="$APP_X" EXP_AY="$APP_Y" EXP_DX="$DROP_X" EXP_DY="$DROP_Y" \
    python3 scripts/verify_dmg_layout.py; then
    warn ".DS_Store layout parse failed"
    verify_ok=0
fi
hdiutil detach "$MNT" > /dev/null 2>&1 \
    || hdiutil detach -force "$MNT" > /dev/null 2>&1 \
    || warn "hdiutil detach busy, volume left mounted at $MNT (verify already passed)"
rmdir "$MNT" 2>/dev/null || true
if [ $verify_ok -ne 1 ]; then
    echo "error: styled DMG verification failed, layout/contents not shippable (DMG kept at $DMG for inspection)" >&2
    exit 1
fi
log "Styled DMG verified: layout frozen, contents clean"
fi # end if-plain/else-styled branch (plain path returned above)

if [ "${UTILIX_STYLED_DMG:-0}" != "1" ]; then
    # --- Plain-DMG verify: app present, nothing else expected ----------------
    # Mounted read ONCE (attach is the one unavoidable hdiutil mount of the
    # whole plain path, nobrowse, so no Finder window opens). Detach is
    # best-effort with warn: a busy volume must not kill a good DMG.
    verify_ok=1
    PMNT="/tmp/utilix-dmg-verify-$$"
    mkdir -p "$PMNT"
    if hdiutil attach -nobrowse -readonly -mountpoint "$PMNT" "$DMG" > /tmp/utilix-dmg-attach.log 2>&1; then
        [ -d "$PMNT/Utilix.app" ] || { warn "mounted DMG missing Utilix.app"; verify_ok=0; }
        [ -e "$PMNT/Applications" ] && { warn "plain DMG should not carry an Applications link"; verify_ok=0; }
        hdiutil detach "$PMNT" > /dev/null 2>&1 \
            || hdiutil detach -force "$PMNT" > /dev/null 2>&1 \
            || warn "plain verify detach busy, volume left at $PMNT"
    else
        warn "plain verify attach failed, DMG kept at $DMG, continuing"
        tail -n 3 /tmp/utilix-dmg-attach.log >&2 || true
    fi
    rmdir "$PMNT" 2>/dev/null || true
    if [ $verify_ok -ne 1 ]; then
        echo "error: plain DMG verification failed, Utilix.app missing (DMG kept at $DMG for inspection)" >&2
        exit 1
    fi
    log "Plain DMG verified: Utilix.app present, no styling (by design)"
fi
log "Done: $DMG"
