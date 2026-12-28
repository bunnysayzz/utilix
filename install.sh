#!/bin/bash

# Installation script for Utilix
APP_NAME="Utilix"
BUILD_DIR=".build/release"
APP_DIR="$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "📦 Creating Utilix.app bundle..."

# Clean previous app bundle
rm -rf "$APP_DIR"

# Create app bundle structure
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"
mkdir -p "$CONTENTS_DIR/Frameworks"

# SDKROOT discipline: same pin and same fallback as scripts/release.sh and
# scripts/package_release.sh. Without it this build fails on a Mac whose
# active CLT SDK is MacOSX27, because SwiftUI's @State is macro-backed there
# and the SwiftUIMacros plugin ships only inside Xcode. Pinning the one SDK
# the release pipeline already uses keeps install and release identical.
if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi

# Build the project first
echo "🛠️ Building project..."
swift build -c release

if [ $? -ne 0 ]; then
    echo "❌ Build failed!"
    exit 1
fi

# Copy executable
cp "$BUILD_DIR/$APP_NAME" "$MACOS_DIR/"

# Sparkle.framework (auto-updates). SwiftPM vends it as a prebuilt xcframework
# artifact but never embeds it into the bundle, so copy it by hand into
# Contents/Frameworks (the rpath in Package.swift points there). The framework
# ships pre-signed by Sparkle and is copied as-is, the codesign below
# deliberately avoids --deep so it never touches that signature.
SPARKLE_FRAMEWORK="$(find .build/artifacts -iname 'Sparkle.framework' -path '*macos*' 2>/dev/null | head -1)"
if [ -n "$SPARKLE_FRAMEWORK" ]; then
    cp -R "$SPARKLE_FRAMEWORK" "$CONTENTS_DIR/Frameworks/Sparkle.framework"
    echo "✅ Sparkle.framework embedded"
else
    echo "⚠️  Warning: Sparkle.framework not found in .build/artifacts, auto-update will be unavailable."
fi

# Copy Info.plist
cp "Info.plist" "$CONTENTS_DIR/"

# Copy icons to Resources
if [ -f "Sources/Resources/UtilixMenuBar.png" ]; then
    cp "Sources/Resources/UtilixMenuBar.png" "$RESOURCES_DIR/"
    echo "✅ Menu bar icon copied successfully!"
else
    echo "⚠️  Warning: UtilixMenuBar.png not found"
fi

# Web Chat brand tiles (Phase 0, scripts/fetch_webchat_icons.sh): the
# palette switcher + Settings chips load them via NSImage(named:). The app
# bundle keeps them FLAT in Resources (same as UtilixMenuBar.png), NOT in
# a WebChat/ subfolder — NSImage(named:) does not search subfolders.
if [ -d "Sources/Resources/WebChat" ]; then
    cp Sources/Resources/WebChat/*.png "$RESOURCES_DIR/"
    echo "✅ Web Chat brand tiles copied ($(ls "$RESOURCES_DIR" | grep -cE '^(anthropic|googlegemini|deepseek|perplexity|mistralai|openai|grok)(@2x)?\.png$') files)"
else
    echo "⚠️  Warning: Sources/Resources/WebChat missing (run scripts/fetch_webchat_icons.sh), switcher falls back to letter tiles"
fi

# Unicode emoji dataset (emoji-test.txt): the emoji picker parses it at
# runtime. Flat in Resources for the same reason as the tiles above, and
# without it the picker falls back to the small built-in list.
if [ -f "Sources/Resources/emoji-test.txt" ]; then
    cp "Sources/Resources/emoji-test.txt" "$RESOURCES_DIR/"
    echo "✅ Emoji dataset copied successfully!"
else
    echo "⚠️  Warning: Sources/Resources/emoji-test.txt not found, the emoji picker will use its fallback list"
fi

# Copy app icon (.icns file for proper macOS app icon)
if [ -f "Sources/Resources/Utilix.icns" ]; then
    cp "Sources/Resources/Utilix.icns" "$RESOURCES_DIR/"
    echo "✅ App icon (.icns) copied successfully!"
else
    echo "⚠️  Warning: Utilix.icns not found"
fi

# Copy app icon PNG for preferences window
if [ -f "Sources/Resources/UtilixAppIcon.png" ]; then
    cp "Sources/Resources/UtilixAppIcon.png" "$RESOURCES_DIR/"
    echo "✅ App icon PNG copied successfully!"
else
    echo "⚠️  Warning: UtilixAppIcon.png not found"
fi

# ...and its Retina half. NSImage(named:) picks the @2x when it sits beside the
# 1x, so without it the Preferences icon is soft on every Retina Mac. The
# release DMG copied this file and install.sh did not: exactly the assembler
# drift PipelineContractTests now fails on.
if [ -f "Sources/Resources/UtilixAppIcon@2x.png" ]; then
    cp "Sources/Resources/UtilixAppIcon@2x.png" "$RESOURCES_DIR/"
    echo "✅ App icon PNG (2x) copied successfully!"
fi

# Make executable, then sign the finished bundle with the ONE stable
# self-signed identity (setup-signing.sh). Sparkle's own EdDSA update
# signing is separate from Apple code signing, but the framework requires a
# signed host to load.
#
# Signing identity is load-bearing for permissions: macOS TCC
# (Accessibility / Screen Recording / Full Disk Access) keys grants to the
# code-signing identity. Ad-hoc (`codesign --sign -`) collapses the
# designated requirement to the binary's cdhash, which changes on EVERY
# rebuild, each rebuild then looks like a brand-new app and all permissions
# must be removed and re-granted. The stable identity keeps the DR (and every
# grant) across all future rebuilds and Sparkle updates. Never fall back to
# ad-hoc here: a silently ad-hoc production build reintroduces the dance.
SIGN_IDENTITY="${UTILIX_SIGN_IDENTITY:-Utilix Local Signing}"
SIGN_HASH="$(security find-certificate -Z -c "$SIGN_IDENTITY" "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null | awk '/SHA-1 hash/{print $3; exit}')"
if [ -z "$SIGN_HASH" ]; then
    echo "❌ Stable signing identity \"$SIGN_IDENTITY\" not found."
    echo "   Run ./setup-signing.sh once, then re-run the install."
    exit 1
fi
chmod +x "$MACOS_DIR/$APP_NAME"
# Entitlements parity with build_dmg.sh: without --entitlements the installed
# copy loses hardened-runtime exceptions (AppleEvents/files), which Services
# and AppleEvents callers rely on. Verify with: codesign -d --entitlements -.
codesign --force --sign "$SIGN_HASH" --timestamp=none --entitlements Utilix.entitlements "$APP_DIR" \
    && echo "✅ Signed with stable identity \"$SIGN_IDENTITY\", permissions persist across rebuilds"

# Deploy to /Applications as the single canonical copy.
#
# macOS Launch Services keys apps by bundle identifier. If several copies of
# Utilix.app (this build dir, DerivedData, other checkouts) are all registered,
# `open`/permission-restart can relaunch a STALE copy, and Full Disk Access,
# which is granted per bundle path, won't carry across copies. So we install to
# one fixed location, purge every other registration, and register only that.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
INSTALLED_APP="/Applications/$APP_DIR"

echo "🛑 Stopping any running Utilix instances..."
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 1

if [ -x "$LSREGISTER" ]; then
    echo "🧹 Unregistering stale Utilix copies from Launch Services..."
    # Unregister every registered com.utilix.menubar bundle that is NOT the
    # canonical /Applications copy, so the OS can never relaunch an old build.
    "$LSREGISTER" -dump 2>/dev/null \
        | grep -iE '^[[:space:]]*path:.*Utilix\.app' \
        | sed 's/^[[:space:]]*path:[[:space:]]*//; s/ (0x[0-9a-fA-F]*)$//' \
        | sort -u \
        | while IFS= read -r p; do
            [ "$p" = "$INSTALLED_APP" ] && continue
            "$LSREGISTER" -u "$p" 2>/dev/null || true
          done
fi

echo "📦 Installing to /Applications..."
rm -rf "$INSTALLED_APP"
cp -R "$APP_DIR" "$INSTALLED_APP"

# The copy invalidates the resource seal, so re-sign at the canonical path
# with the SAME stable identity. Same cert + same path = same TCC subject,
# so Accessibility / Screen Recording / Full Disk Access carry over.
codesign --force --sign "$SIGN_HASH" --timestamp=none --entitlements Utilix.entitlements "$INSTALLED_APP" \
    && echo "✅ Re-signed installed copy with stable identity"

echo "🔄 Registering the installed copy..."
touch "$INSTALLED_APP"
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$INSTALLED_APP"

echo "✅ Utilix installed to $INSTALLED_APP"
echo "🎯 To run: open -b com.utilix.menubar"
