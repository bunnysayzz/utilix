#!/bin/bash
#
# Utilix permission reset (stale-grant recovery).
#
# When to run this: System Settings shows a permission toggle ON but the
# feature still doesn't work (stale TCC row), or right after switching the
# signing identity (ad-hoc → stable), which makes macOS see a "new" app
# exactly once.
#
# What it does:
#   1. Quits Utilix (TCC caches grants per running process).
#   2. Resets Accessibility, Screen Recording and Full Disk Access ,
#      scoped to com.utilix.menubar ONLY (never a bare `tccutil reset`,
#      which would wipe those grants for every app on your Mac).
#   3. Prints the ordered re-grant walkthrough.
#
# Usage: ./reset-permissions.sh
#
set -euo pipefail

BUNDLE_ID="com.utilix.menubar"

echo "🛑 Quitting Utilix (TCC caches grants per process)..."
pkill -x Utilix 2>/dev/null || true
pkill -x UtilixTest 2>/dev/null || true
sleep 1

echo "🧹 Resetting stale grants for $BUNDLE_ID ..."
tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || echo "   (Accessibility reset needs approval, continuing)"
tccutil reset ScreenCapture "$BUNDLE_ID" 2>/dev/null || echo "   (ScreenCapture reset needs approval, continuing)"
# NOTE: Full Disk Access is deliberately NOT reset per-bundle. Proven on
# Tahoe (tccd log): resetting a granted FDA row leaves a stub record that
# keeps matching `tccutil reset` ("Successfully reset" every time) while
# suppressing all future auto-creation, the app can never get its list row
# back via trigger reads. Fresh installs (no prior row) auto-add fine, so
# the onboarding trigger stays; but once an FDA row existed, only a manual
# + add (or a full bare `tccutil reset SystemPolicyAllFiles`, which wipes
# EVERY app and needs explicit user approval) recovers it. Never automate
# either of those here.

echo ""
echo "✅ Stale entries cleared. Now re-grant, in this order:"
echo ""
echo "  1. Open /Applications/Utilix.app once (right-click → Open if"
echo "     Gatekeeper asks, self-signed builds need that handshake once)."
echo "     The setup wizard offers a drag target: drag the Utilix icon from"
echo "     the wizard (or Finder) straight into each list below, then ON."
echo "     Locked list? Click 🔒 first. Fallback is always + → /Applications"
echo "     → Utilix.app."
echo "  2. System Settings → Privacy & Security → Accessibility:"
echo "     drag Utilix in (or remove leftovers with −, add with +), ON."
echo "  3. Same pane → Screen & System Audio Recording: same drag/add."
echo "     Restart Utilix when macOS asks (Screen Recording needs it;"
echo "     fresh grants can read denied for a beat, wait, then re-check)."
echo "  4. Full Disk Access is NOT touched above (see note). If its row is"
echo "     missing or dead, drag Utilix in (or click + and add Utilix.app"
echo "     manually), then slide ON, one time only; all future rebuilds"
echo "     and updates keep it."
echo ""
echo "Direct pane links (paste into Safari address bar if needed):"
echo "  Accessibility:      x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
echo "  Screen Recording:   x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
echo "  Full Disk Access:   x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
echo ""
echo "After this one-time pass, grants survive all future rebuilds and"
echo "Sparkle updates (stable signing identity). If a toggle ever shows ON"
echo "but the feature is dead again, just re-run this script."
