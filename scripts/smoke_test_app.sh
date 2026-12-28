#!/bin/bash
#
# Utilix artifact smoke test.
#
# Launches a REAL assembled Utilix.app and drives every Command Palette pane,
# then asserts the process survived the whole sweep. This checks the artifact,
# not the library: it runs the same bundle layout users get, so a resource that
# resolves in the dev build but not in the .app, or a pane that crashes on
# render, fails here instead of on a user's Mac after an update.
#
# Why it must exist: 1.0.49 crashed the instant the palette rendered. The unit
# suite runs the library in the dev layout, and nothing ever launched the
# assembled bundle and asked it to draw, so the build passed every check and
# shipped. Launching proves nothing; rendering does.
#
# Usage:
#   ./scripts/smoke_test_app.sh build-release/Utilix.app
#   ./scripts/smoke_test_app.sh /Applications/Utilix.app
#   UTILIX_SMOKE_TIMEOUT=120 ./scripts/smoke_test_app.sh <app>
#
# Exit: 0 only when the whole sweep rendered and the process is still alive.
#
# Side effects, deliberately minimal: the app runs with UTILIX_APPDATA_DIR and
# UTILIX_LOG_DIR redirected to a temp dir, and with UTILIX_TEST_BUILD=1 so it
# never writes a login item and never shows a release-note banner. It is killed
# on exit. Nothing outside the temp dir and the app bundle is touched. A
# palette panel will appear on screen for a few seconds, that is the point.
set -euo pipefail

APP="${1:-}"
TIMEOUT="${UTILIX_SMOKE_TIMEOUT:-90}"

log()  { echo "==> $*"; }
die()  { echo "error: $*" >&2; exit 1; }

if [ -z "$APP" ]; then
    echo "usage: $0 <path to Utilix.app>" >&2
    exit 1
fi
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
BIN="$APP/Contents/MacOS/Utilix"
[ -d "$APP" ] || die "no such bundle: $APP"
[ -x "$BIN" ] || die "no executable at $BIN"

# The sweep drives on-screen panels, so it needs a real GUI session. In a
# headless CI lane there is nothing to render; refuse loudly instead of
# reporting a pass that proved nothing.
if [ "$(launchctl managername 2>/dev/null || echo unknown)" != "Aqua" ]; then
    die "no Aqua session (launchctl managername: $(launchctl managername 2>/dev/null || echo unknown)); the smoke sweep needs a logged-in desktop"
fi

WORK="$(mktemp -d /tmp/utilix-smoke.XXXXXX)"
APP_LOG="$WORK/app.log"
SMOKE_PID=""
cleanup() {
    if [ -n "$SMOKE_PID" ] && kill -0 "$SMOKE_PID" 2>/dev/null; then
        kill "$SMOKE_PID" 2>/dev/null || true
        wait "$SMOKE_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

log "Launching $(basename "$APP") with the palette sweep"
mkdir -p "$WORK/logs" "$WORK/data"

# Sweep a REBRANDED COPY, never the bundle in place. The app reads and writes
# UserDefaults under its own bundle identifier — the launch seen-marker for one
# — so smoking the real bundle would touch the developer's own preferences and
# could suppress a "what's new" banner in the app they actually run. A copy with
# a test identifier isolates that completely, and resource resolution, which is
# what the 1.0.49 crash depended on, reads the same bundle layout either way.
WORK_APP="$WORK/Utilix-Smoke.app"
cp -R "$APP" "$WORK_APP"
PLIST="$WORK_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.utilix.menubar.smoke" "$PLIST" \
    || die "could not rebrand the copy for the sweep"
# Same switch test/run_test.sh uses: it keeps launch-at-login and the update
# banner off, so a sweep has no side effects outside this temp directory.
/usr/libexec/PlistBuddy -c "Add :UtilixTestBuild bool true" "$PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Set :UtilixTestBuild true" "$PLIST" 2>/dev/null \
    || true
# Editing Info.plist breaks the bundle seal and macOS refuses to launch it.
# Ad-hoc is enough here: the sweep proves the bundle draws, not that TCC grants
# resolve, and the real identity is exercised by install/release signing.
if ! codesign --force --sign - "$WORK_APP" >/dev/null 2>&1; then
    echo "warning: ad-hoc re-sign of the smoke copy failed; the launch may be refused" >&2
fi
BIN="$WORK_APP/Contents/MacOS/Utilix"
# Exec the binary directly rather than `open`: env gates must reach the app, and
# Bundle.main still resolves to the .app, so resource lookup is identical to a
# normal launch. This is the exact case 1.0.49 got wrong.
UTILIX_SMOKE_PALETTE=1 \
UTILIX_TEST_BUILD=1 \
UTILIX_APPDATA_DIR="$WORK/data" \
UTILIX_LOG_DIR="$WORK/logs" \
"$BIN" >"$WORK/stdout.log" 2>&1 &
SMOKE_PID=$!
APP_LOG="$WORK/logs/app.log"

# Poll for the completion marker, watching for an early exit at the same time.
DEADLINE=$((SECONDS + TIMEOUT))
COMPLETE=0
while [ "$SECONDS" -lt "$DEADLINE" ]; do
    if [ -f "$APP_LOG" ] && grep -q "smoke complete panes=" "$APP_LOG" 2>/dev/null; then
        COMPLETE=1
        break
    fi
    if ! kill -0 "$SMOKE_PID" 2>/dev/null; then
        break
    fi
    sleep 1
done

PANE_LINES="$(grep -c "smoke pane=" "$APP_LOG" 2>/dev/null || echo 0)"
TOTAL="$(grep -o "smoke start panes=[0-9]*" "$APP_LOG" 2>/dev/null | tail -1 | grep -o "[0-9]*" || echo "?")"
LAST_PANE="$(grep "smoke pane=" "$APP_LOG" 2>/dev/null | tail -1 || true)"

if ! kill -0 "$SMOKE_PID" 2>/dev/null; then
    echo "" >&2
    echo "SMOKE FAILED: the app died during the palette sweep." >&2
    echo "  panes rendered before it died: $PANE_LINES of $TOTAL" >&2
    echo "  last pane reported: ${LAST_PANE:-none}" >&2
    echo "  the pane after that one is the crash candidate" >&2
    echo "" >&2
    echo "--- app.log ---" >&2
    cat "$APP_LOG" >&2 2>/dev/null || echo "(no app.log written)" >&2
    echo "--- stdout tail ---" >&2
    tail -30 "$WORK/stdout.log" >&2 2>/dev/null || true
    echo "--- recent Utilix crash reports ---" >&2
    ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -E "^Utilix-" | head -3 >&2 || true
    exit 1
fi

if [ "$COMPLETE" != "1" ]; then
    echo "SMOKE FAILED: the sweep never finished within ${TIMEOUT}s." >&2
    echo "  panes rendered: $PANE_LINES of $TOTAL" >&2
    echo "  last pane reported: ${LAST_PANE:-none}" >&2
    echo "--- app.log ---" >&2
    cat "$APP_LOG" >&2 2>/dev/null || echo "(no app.log written)" >&2
    exit 1
fi

# A pane that opens no palette would otherwise "pass" by not crashing, which is
# how a dead palette could hide behind a green sweep.
BLANK="$(grep "smoke pane=" "$APP_LOG" | grep -c "visible=no" || true)"
if [ "$BLANK" != "0" ]; then
    echo "SMOKE FAILED: $BLANK pane(s) reported no visible palette." >&2
    grep "smoke pane=" "$APP_LOG" | grep "visible=no" >&2
    exit 1
fi

EXPECTED="$(grep -o "smoke complete panes=[0-9]*" "$APP_LOG" | tail -1 | grep -o "[0-9]*")"
if [ "$PANE_LINES" != "$EXPECTED" ]; then
    echo "SMOKE FAILED: sweep reported $EXPECTED panes but logged $PANE_LINES pane lines." >&2
    grep "smoke pane=" "$APP_LOG" >&2
    exit 1
fi

log "Sweep rendered $PANE_LINES/$EXPECTED panes, process alive, no blank panes"
log "Smoke passed for $APP"
