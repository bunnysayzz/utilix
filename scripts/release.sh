#!/bin/bash
#
# Utilix release script.
#
# One command cuts a release: ./scripts/release.sh        (auto-bump)
#                      or: ./scripts/release.sh 1.0.05     (explicit override)
#
# Auto-version: reads the latest v1.0.* tag, bumps the last segment
# preserving zero-pad (1.0.01 -> 1.0.02, 1.0.09 -> 1.0.10). No tags yet ->
# 1.0.01. The resolved version is STAMPED into the root Info.plist
# (CFBundleShortVersionString + CFBundleVersion) and committed with the
# release, so the repo, the app's About box, and every later build always
# show the real version, nobody ever edits a version by hand.
# Release notes are GENERATED from git commits since the previous tag
# (same text goes to the GitHub release AND the in-app Sparkle dialog),
# so the changelog writes itself every run.
# Push as often as you like; users are only prompted when you run
# this script, never per-push.
#
# NON-INTRUSIVE GUARANTEE: this script only writes build-release/ (fresh
# DMG), appcast.xml + Info.plist (committed), git tags, and the public
# repo. It NEVER touches /Applications, NEVER opens the DMG for install,
# NEVER launches or quits your running app, a start/end fingerprint of
# /Applications/Utilix.app below proves it. You update your own copy via
# the app itself (Check for Updates…). The temporary Finder windows you
# see are just the DMG artwork being styled; they close themselves.
#
# Two-repo layout (Sparkle cannot read a private repo anonymously, and
# shipping a token in the app would expose the whole repo, see RELEASING.md):
#   - bunnysayzz/utilix-v2 (private): source of truth. Appcast is committed
#     here, tags live here.
#   - bunnysayzz/utilix (public, community repo): update host ONLY. This
#     script mirrors appcast.xml to its root and publishes the DMG as a
#     Release there. No source, no keys, no workflows, nothing existing in
#     the public repo is touched.
#
# Zero GitHub Actions minutes: everything runs on this Mac with the existing
# gh auth (bunnysayzz). No PATs, no secrets, no workflows involved.
#
# Environment: requires gh authenticated as bunnysayzz. The DMG itself is
# produced by package_release.sh (shared with CI) so the artifact shipped
# locally and from GitHub Actions is built identically.
#   UTILIX_SKIP_TESTS=1  skip the pre-release test gate (not recommended).
#   UTILIX_AI_NOTES=0    force raw git-log notes even when .env has a key.
#   itch.io mirror (step 12, fail-open): BUTLER_API_KEY + ITCH_CHANNEL in the
#     gitignored .env. Either missing (or butler missing) skips the mirror
#     with a loud note; the release still ships everywhere else.
set -euo pipefail

if [ $# -gt 1 ]; then
    echo "usage: $0 [version e.g. 1.0.02]" >&2
    exit 1
fi
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

log() { echo "==> $*"; }
warn() { echo "warning: $*" >&2; }
die() { echo "error: $*" >&2; exit 1; }

# Files this script mutates in the working tree. Every one of them is FULLY
# regenerated on each run (Info.plist: 2-line version stamp; WhatsNew.swift:
# banner case stamp; appcast.xml: entry insert), so restoring them to HEAD
# before the release commit is always safe, and is what makes a failed run
# retryable instead of leaving a dirty tree that kills every later run at
# the clean-tree gate (the 1.0.06 failure mode).
RELEASE_OWNED_FILES="Info.plist Sources/WhatsNew.swift appcast.xml"
ROLLBACK_ARMED=0
RELEASE_COMMITTED=0
rollback_release_files() {
    if [ "$ROLLBACK_ARMED" = "1" ] && [ "$RELEASE_COMMITTED" != "1" ]; then
        # Armed only AFTER the clean-tree gate passes (so pre-existing user
        # work is never touched); disarmed the moment the release commits.
        # reset first: `git add` stages files, checkout alone would not
        # unstage them.
        # shellcheck disable=SC2086
        git reset -q HEAD -- $RELEASE_OWNED_FILES 2>/dev/null || true
        # shellcheck disable=SC2086
        git checkout -- $RELEASE_OWNED_FILES 2>/dev/null || true
    fi
}

# Local secrets (release AI key etc.): auto-load .env so plain
# ./scripts/release.sh is fully automatic, no exports, no flags.
# .env is gitignored + chmod 600; only KEY=value lines, no `export`,
# no spaces around `=`. Values are never printed or logged.
if [ -f "$ROOT/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    . "$ROOT/.env"
    set +a
    log "Loaded local .env secrets"
fi

PUBLIC_REPO="bunnysayzz/utilix"
PUBLIC_FEED_URL="https://raw.githubusercontent.com/bunnysayzz/utilix/main/appcast.xml"

# Abort safety: an interrupted run (Ctrl-C) must never leave a mounted
# Utilix volume behind popping Finder windows, temp note files around, or a
# half-stamped tree behind. Detach our mountpoints only (never anything
# else) on ANY exit path; roll back owned files unless already committed.
cleanup_mounts() {
    for mnt in /tmp/utilix-dmg-verify-* /tmp/utilix-dmg-layout-*; do
        [ -e "$mnt" ] || continue
        hdiutil detach "$mnt" > /dev/null 2>&1 || hdiutil detach -force "$mnt" > /dev/null 2>&1 || true
        rmdir "$mnt" 2>/dev/null || true
    done
}
on_exit() {
    # Temp files only exist after section 4; :- guards keep `set -u` happy
    # on early exits.
    # One directory holds the notes draft, the subject list and the generated
    # banner case (see NOTES_DIR below for why they are not three mktemp files).
    rm -rf "${NOTES_DIR:-}" 2>/dev/null || true
    # The guide builds in the BACKGROUND while packaging runs, so an early exit
    # has to remove its directory too: left behind, it is the only one of these
    # temps that used to survive a failed run (releasing 1.0.53 died on the next
    # attempt because of exactly that).
    rm -rf "${GUIDE_DIR:-}" 2>/dev/null || true
    # Fetched from the public feed and checked for up to five minutes: a kill in
    # that window used to leave it behind for good.
    rm -f "${EDGE_FEED:-}" 2>/dev/null || true
    rollback_release_files
    cleanup_mounts
}
trap on_exit EXIT

# Non-intrusive proof: fingerprint the installed app binary SIZE (if any).
# Size, not mtime, macOS bumps mtimes on launch. Verified unchanged at
# the end; the release never touches your running copy.
INSTALLED_APP="/Applications/Utilix.app"
INSTALLED_BEFORE=""
if [ -d "$INSTALLED_APP" ]; then
    INSTALLED_BEFORE="$(stat -f "%z" "$INSTALLED_APP/Contents/MacOS/Utilix" 2>/dev/null || echo missing)"
fi

# --- 1. Verify we are on the intended private repo --------------------------
REMOTE_URL="$(git config --get remote.origin.url)"
if [[ "$REMOTE_URL" != *"bunnysayzz/utilix-v2"* ]]; then
    die "origin is $REMOTE_URL, expected bunnysayzz/utilix-v2"
fi
BRANCH="$(git branch --show-current)"
if [[ "$BRANCH" != "main" ]]; then
    die "must release from main (on $BRANCH)"
fi

# --- 2. Resolve version -------------------------------------------------------
# Auto-bump: latest v1.0.* tag + 1, zero-pad preserved. Explicit arg wins.
if [ $# -eq 1 ]; then
    VERSION="$1"
    [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad version '$VERSION' (want 1.0.02 style)"
    # Explicit mode reuses an existing tag (CI hand-off: rebuild + sign +
    # mirror without bumping). A brand-new explicit version just proceeds.
    EXPLICIT_TAG_EXISTS=0
    if git rev-parse "v$VERSION" >/dev/null 2>&1; then
        EXPLICIT_TAG_EXISTS=1
        log "Tag v$VERSION exists, reusing it (no bump)"
    fi
else
    LATEST_TAG="$(git tag --list "v1.0.*" | sort -V | tail -n 1 || true)"
    if [ -z "$LATEST_TAG" ]; then
        VERSION="1.0.01"
    else
        BASE="${LATEST_TAG#v}"
        PREFIX="${BASE%.*}"
        LAST="${BASE##*.}"
        WIDTH="${#LAST}"
        NEXT=$((10#$LAST + 1))
        VERSION="${PREFIX}.$(printf "%0${WIDTH}d" "$NEXT")"
    fi
    EXPLICIT_TAG_EXISTS=0
fi
if [ "$EXPLICIT_TAG_EXISTS" != "1" ] && git rev-parse "v$VERSION" >/dev/null 2>&1; then
    die "tag v$VERSION already exists, nothing to do"
fi

# --- 3. Clean tree ------------------------------------------------------------
# UTILIX_RESUME=1 auto-discards leftover release-script files (only the
# three owned files above) from an interrupted run and continues. Anything
# else dirty still refuses, real work is never auto-discarded.
if [ "${UTILIX_RESUME:-0}" = "1" ]; then
    # shellcheck disable=SC2086
    git checkout -- $RELEASE_OWNED_FILES 2>/dev/null || true
    log "UTILIX_RESUME=1: discarded leftover release files, rechecking tree"
fi
if [ -n "$(git status --porcelain)" ]; then
    echo "error: working tree is dirty, releases must start from a clean main. Dirty files:" >&2
    git status --porcelain >&2
    if git status --porcelain | awk '{print $2}' | grep -qvE '^(Info\.plist|Sources/WhatsNew\.swift|appcast\.xml)$'; then
        echo "error: ^ that is real work, commit or stash first (releases must be traceable to a clean main)" >&2
    else
        echo "error: ^ all release-script leftovers from an interrupted run (nothing of yours)." >&2
        echo "error: recover with: git checkout -- Info.plist Sources/WhatsNew.swift appcast.xml" >&2
        echo "error: (or re-run with UTILIX_RESUME=1 to auto-discard them and continue)" >&2
    fi
    exit 1
fi
# Tree is clean: every later modification to the owned files is ours, so a
# failure anywhere below rolls them back (on_exit) and the next run starts
# clean instead of dying at the gate above.
ROLLBACK_ARMED=1

# --- 3b. Parallel lanes: debug build + AI notes at the same time --------------
# The old pipeline ran build, then tests, then AI polish, then stamped, then
# built + tested AGAIN (~4min of serial compile). New shape: ONE debug build
# and the AI network call overlap (they touch disjoint state: .build/ vs
# temp files), then stamping lands, then ONE gate checks the final tree.
# No parallel writes to owned files, ever: the AI lane writes temp files
# only; the tree stamp happens at the JOIN below after the purity gate.
if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi
if [ "${UTILIX_SKIP_TESTS:-0}" != "1" ]; then
    log "LANE A: debug build (AI notes run alongside)"
    swift build > /tmp/utilix-lane-build.log 2>&1 &
    LANE_BUILD_PID=$!
else
    LANE_BUILD_PID=""
    log "Skipping test gate (UTILIX_SKIP_TESTS=1)"
fi

# Build number must strictly increase for Sparkle to offer the update.
BUILD_NUMBER="$(date +%Y%m%d%H%M)"

# Raw draft prep (fast, local): everything merged since the previous tag.
# The SAME file feeds the GitHub release body AND the Sparkle item's
# <description>, so users see the changelog in-app AND on the web.
PREV_TAG="$(git tag --list "v1.0.*" | sort -V | tail -n 1 || true)"
# One temp DIRECTORY with fixed names inside it, then read back by fixed name.
# BSD mktemp substitutes only a TRAILING run of X's, so
# `/tmp/utilix-release-notes.XXXXXX.md` was used LITERALLY: a run created files
# with X's in their names, and because a killed or crashed run never reaches
# the EXIT trap (the guide temps learned this first, see GUIDE_DIR), the next
# release died at once with "mktemp: mkstemp failed on
# /tmp/utilix-release-notes.XXXXXX.md: File exists". Hit cutting 1.0.59, where
# an interrupted first attempt left those three literal files behind.
NOTES_DIR="$(mktemp -d /tmp/utilix-release-notes.XXXXXX)"
NOTES_FILE="$NOTES_DIR/notes.md"
SUBJECTS_FILE="$NOTES_DIR/subjects.txt"
WHATSNEW_CASE="$NOTES_DIR/case.swift"
if [ -n "$PREV_TAG" ] && [ "$EXPLICIT_TAG_EXISTS" != "1" ]; then
    RANGE="$PREV_TAG..HEAD"
elif [ -n "$PREV_TAG" ]; then
    RANGE="$PREV_TAG..HEAD"
else
    RANGE="HEAD"
fi
git log "$RANGE" --reverse --format="%s" --no-merges 2>/dev/null \
    | grep -viE "appcast|release\.sh|package_release|settle|hdiutil|detach|convert|attach|layout|flake" \
    | head -n 40 > "$SUBJECTS_FILE" || true
if [ ! -s "$SUBJECTS_FILE" ]; then
    # Fallback so the feed/GitHub never get an empty body.
    echo "Maintenance and stability improvements." > "$SUBJECTS_FILE"
fi
{
    echo "## What's new in $VERSION"
    echo ""
    sed 's/^/- /' "$SUBJECTS_FILE"
} > "$NOTES_FILE"

# --- LANE B (background): AI polish + public sha prefetch --------------------
# AI rewrites the draft as user-facing bullets AND a banner `case` for
# Sources/WhatsNew.swift. Missing key / offline / AI-flake all fall through
# to the raw draft, the release NEVER dies because AI flaked
# (ai_release_notes.py exits 2/3 by design; only exit 0 rewrites).
# The key lives in .env (gitignored, chmod 600): never printed, never
# logged, never committed (grep the log to confirm). UTILIX_AI_NOTES=0
# forces the raw draft even when a key is present.
# The public appcast sha (needed for the mirror in section 11) is a pure
# READ, safe to prefetch now instead of after publish.
WHATSNEW_STAMPED=0
AI_LANE_PID=""
AI_LANE_RC_FILE="/tmp/utilix-ai-lane-rc-$$"
if [ "${UTILIX_AI_NOTES:-1}" = "1" ]; then
    (
        if python3 scripts/ai_release_notes.py "$VERSION" "$SUBJECTS_FILE" "$NOTES_FILE" > "$WHATSNEW_CASE" 2>/tmp/utilix-ai-notes-err.log; then
            echo 0 > "$AI_LANE_RC_FILE"
        else
            echo $? > "$AI_LANE_RC_FILE"
        fi
    ) &
    AI_LANE_PID=$!
else
    log "AI notes disabled (UTILIX_AI_NOTES=0), raw draft kept"
fi
if [ -n "${AI_LANE_PID:-}" ]; then
    CUR_SHA_PREFETCH="$(gh api "repos/$PUBLIC_REPO/contents/appcast.xml" --jq '.sha' 2>/dev/null || true)"
    wait "$AI_LANE_PID"
    AI_RC="$(cat "$AI_LANE_RC_FILE" 2>/dev/null || echo 3)"
    rm -f "$AI_LANE_RC_FILE"
    if [ "$AI_RC" = "0" ]; then
        log "AI-polishing release notes (AgentRouter)"
        # Purity gate: stdout is stamped VERBATIM into Sources/WhatsNew.swift,
        # so any non-Swift log line there breaks the build red (1.0.06 stamped
        # "AI notes polished…" as code). The .py must print the case block to
        # stdout and ALL logs to stderr; refuse to stamp anything else.
        if ! head -n 1 "$WHATSNEW_CASE" | grep -q "case \"$VERSION\":" \
            || grep -qvE '^\s*(case "[0-9.]+":|return \[|WhatsNewEntry\(icon: "[^"]*", text: ".*"\),?|][,;]?)\s*$' "$WHATSNEW_CASE"; then
            echo "error: banner case file has non-Swift lines, refusing to stamp:" >&2
            cat "$WHATSNEW_CASE" >&2
            echo "error: fix scripts/ai_release_notes.py stdout, restore the tree, and re-run" >&2
            exit 1
        fi
        WHATSNEW_STAMPED=1
        log "AI notes polished + banner case generated"
    elif [ "$AI_RC" = "2" ]; then
        log "AI notes skipped (no UTILIX_RELEASE_API_KEY), raw draft kept"
    else
        warn "AI notes failed (see /tmp/utilix-ai-notes-err.log), raw draft kept"
    fi
else
    # No AI lane: still prefetch the sha (cheap read, saves a round trip).
    CUR_SHA_PREFETCH="$(gh api "repos/$PUBLIC_REPO/contents/appcast.xml" --jq '.sha' 2>/dev/null || true)"
fi

# --- JOIN: LANE A must be green before anything stamps -----------------------
if [ -n "${LANE_BUILD_PID:-}" ]; then
    if wait "$LANE_BUILD_PID"; then
        log "LANE A green: debug build passed"
    else
        echo "error: debug build red, refusing to release (see /tmp/utilix-lane-build.log)" >&2
        tail -n 20 /tmp/utilix-lane-build.log >&2 || true
        exit 1
    fi
fi

# --- 4. Version stamp + release notes FIRST, then build from final tree -----
# The DMG, the EdDSA signature, and the appcast entry must ALL describe the
# exact tree that ships (version stamp + banner case included). The old
# order built the DMG BEFORE the banner was stamped, then compile-checked
# afterwards, so a bad banner meant a wasted ~3min DMG build, a validly
# signed DMG of the WRONG tree, and a red tree that blocked every retry.
log "Stamping Info.plist to $VERSION ($BUILD_NUMBER)"
python3 - "$VERSION" "$BUILD_NUMBER" <<'PYEOF'
import re, sys
version, build = sys.argv[1], sys.argv[2]
p = 'Info.plist'
s = open(p).read()
s = re.sub(r'(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*', r'\g<1>' + version, s, count=1)
s = re.sub(r'(<key>CFBundleVersion</key>\s*<string>)[^<]*', r'\g<1>' + build, s, count=1)
open(p, 'w').write(s)
PYEOF
# Fail loudly if the stamp itself dirtied anything unexpected. Balanced
# 1-2 line changes only: a fresh stamp touches both version lines (2/2),
# an explicit re-run only bumps the build number (1/1, short already
# stamped — the 1.0.42 retry tripped the old exactly-2 rule). Anything
# else (whitespace churn, unbalanced edits) dies here; value correctness
# is re-verified by PlistBuddy at the pre-commit check.
STAMP_DIFF="$(git diff --numstat -- Info.plist)"
if [ -n "$STAMP_DIFF" ]; then
    ADDED="$(echo "$STAMP_DIFF" | awk '{print $1}')"
    DELETED="$(echo "$STAMP_DIFF" | awk '{print $2}')"
    if [ "$ADDED" != "$DELETED" ] || { [ "$ADDED" != "1" ] && [ "$ADDED" != "2" ]; }; then
        echo "error: Info.plist stamp touched $ADDED+/$DELETED- lines (want a balanced 1- or 2-line version stamp)" >&2
        git diff -- Info.plist >&2 | head -n 30
        exit 1
    fi
fi

# --- 5. Release notes: raw draft first, AI polish second --------------------
# Raw draft prep + AI background lane both ran up in section 3b (overlapping
# the debug build). WHATSNEW_STAMPED/NOTES_FILE are already final here.
# This section only stamps the banner case into the tree.
if [ "$WHATSNEW_STAMPED" = "1" ]; then
    log "Stamping WhatsNew.swift banner for $VERSION"
    python3 - "$VERSION" "$WHATSNEW_CASE" <<'PYEOF'
import re, sys
version, case_path = sys.argv[1], sys.argv[2]
case_block = open(case_path).read()
p = 'Sources/WhatsNew.swift'
s = open(p).read()
anchor = "        default:\n            return featureTour"
assert case_block.strip().startswith(f'case "{version}":'), "banner case version mismatch"
assert anchor in s, "WhatsNew.swift anchor moved, stamp by hand"
if f'case "{version}":' in s:
    print(f"banner case for {version} already present, leaving it", flush=True)
else:
    s = s.replace(anchor, case_block.rstrip("\n") + "\n" + anchor, 1)
    open(p, 'w').write(s)
    print(f"banner case for {version} stamped", flush=True)
PYEOF
fi
log "Notes preview:"
sed 's/^/    /' "$NOTES_FILE"

# --- 6. Full-tree gate: the stamped tree (version + banner) must be green --
# This is the ONLY green check that matters: it compiles + tests the exact
# sources the DMG will be built from. Incremental after LANE A (only the
# stamp + banner changed), so this reuses the warm .build/ instead of a
# full rebuild. Tests run by EXECUTING the built binary directly: `swift
# run` would recompile the identical tree and fight the .build lock (the
# PID-5789 serialization in the 1.0.10 log). Fails BEFORE any artifact
# exists, so a bad banner can never waste a DMG build or leave a
# signed-but-wrong DMG behind.
log "Verifying stamped tree: build + tests"
export SDKROOT="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
if [ "${UTILIX_SKIP_TESTS:-0}" != "1" ]; then
    swift build > /tmp/utilix-gate-build.log 2>&1 \
        || { tail -n 20 /tmp/utilix-gate-build.log >&2; die "build red after stamping, fix Sources/WhatsNew.swift or the stamp, tree rolled back on exit"; }
    TEST_BIN=".build/debug/utilix-tests"
    [ -x "$TEST_BIN" ] || die "test binary missing at $TEST_BIN after build, tree rolled back on exit"
    "$TEST_BIN" || die "tests red after stamping, fix and re-run, tree rolled back on exit"
else
    swift build || die "build red after stamping, tree rolled back on exit"
fi

# --- 7. Build, assemble and package the DMG (shared with CI) ----------------
# NOTE: styled layout is written programmatically (dmgbuild): no Finder
# windows open at any point. Nothing is installed, /Applications is finger-
# printed below and the run FAILS if your installed copy ever changed.
# You update your own copy later via the app itself (Check for Updates…).
log "Building Utilix $VERSION ($BUILD_NUMBER)"
# Styled DMG by default (drag-to-Applications background + frozen layout):
# the plain hdiutil window is CI/headless fallback only. Opt out with
# UTILIX_STYLED_DMG=0 in the environment (prereqs fail loudly instead of
# silently shipping plain; styled needs no Finder session).
: "${UTILIX_STYLED_DMG:=1}"
export UTILIX_STYLED_DMG
# Install guide PDF builds in the BACKGROUND while packaging runs below:
# it needs only docs-assets + $VERSION (ready now), takes ~30-60s, and
# gh release create (section 10) joins it before uploading. Output is
# captured (log stays readable); failure still dies loudly at the join.
GUIDE="$ROOT/build-release/Utilix-$VERSION-Install-Guide.pdf"
DMGBUILD_VENV="$HOME/.local/share/utilix-build-venv"
if [ ! -x "$DMGBUILD_VENV/bin/python" ]; then
    die "release venv missing ($DMGBUILD_VENV) — package_release.sh should have bootstrapped it"
fi
# Background target is /tmp, NOT build-release: package_release.sh wipes
# build-release/ mid-run (1.0.42 postmortem: the guide finished first and
# the wipe ate it). The join below moves the finished PDF into place.
# One temp DIRECTORY, then fixed names inside it: BSD mktemp only substitutes a
# trailing XXXXXX run, so `/tmp/utilix-guide.XXXXXX.pdf` was used literally and
# created a file with X's in its name. The first release run left those behind
# and the next one died with "File exists" (hit releasing 1.0.53), which is a
# failure that looks like the tool's fault and is ours.
GUIDE_DIR="$(mktemp -d /tmp/utilix-guide.XXXXXX)"
GUIDE_TMP="$GUIDE_DIR/Utilix-$VERSION-Install-Guide.pdf"
GUIDE_BUILD_LOG="$GUIDE_DIR/build.log"
"$DMGBUILD_VENV/bin/python" scripts/make_install_guide.py "$VERSION" "$GUIDE_TMP" \
    > "$GUIDE_BUILD_LOG" 2>&1 &
GUIDE_BUILD_PID=$!
log "Guide PDF building in background (joins before publish)"
./scripts/package_release.sh "$VERSION" "$BUILD_NUMBER"
DMG="$ROOT/build-release/Utilix-$VERSION.dmg"

# --- 7b. Artifact smoke: the assembled bundle must render its whole UI --------
# 1.0.49 shipped a bundle that launched perfectly and crashed the instant the
# Command Palette rendered: resolution of a runtime resource differed between
# the dev layout the unit suite runs in and the .app users get, so every test
# passed and the app died on the first palette open. Nothing launched the
# artifact, so nothing could notice. This launches THIS bundle, the one just
# packaged, and drives every palette pane; a crash or a pane that draws no
# palette fails the release while it is still abortable. Needs a logged-in
# desktop, so UTILIX_SKIP_SMOKE=1 is the explicit escape for headless lanes and
# it warns loudly, because skipping it means the shipped bundle was never run.
if [ "${UTILIX_SKIP_SMOKE:-0}" = "1" ]; then
    warn "artifact smoke test SKIPPED (UTILIX_SKIP_SMOKE=1): this bundle was never launched"
else
    log "Smoke-testing the assembled bundle (every palette pane)"
    ./scripts/smoke_test_app.sh "$ROOT/build-release/Utilix.app" \
        || die "artifact smoke test failed: this bundle does not render, refusing to publish"
fi

# --- 8. Sign the DMG for Sparkle ----------------------------------------------
# Sparkle's own EdDSA signature (separate from Apple code signing) protects
# the update. The public half is baked into Info.plist as SUPublicEDKey; the
# private half lives in the login keychain. ACCOUNT MUST BE "ed25519": an
# account named "com.utilix.menubar" holds a DIFFERENT keypair whose pubkey
# (/VHUysBvfh/...) does NOT match the plist (sbR1ti8x...), signing with it
# produced 1.0.01/1.0.02 feeds that failed in-app validation ("improperly
# signed"). The verify step below refuses any key/DMG mismatch loudly.
# Cached once per run: the .build/artifacts scan + keychain hash lookup are
# repeated nowhere else below.
SPARKLE_KEY_ACCOUNT="ed25519"
log "Signing DMG for Sparkle (keychain account: $SPARKLE_KEY_ACCOUNT)"
SIGN_UPDATE="$(find .build/artifacts -iname sign_update -path '*bin*' -type f 2>/dev/null | head -1)"
if [ -z "$SIGN_UPDATE" ]; then
    die "sign_update tool not found (run 'swift package resolve')."
fi
SIGN_UPDATE_BIN="$SIGN_UPDATE"
SIGN_OUTPUT="$("$SIGN_UPDATE_BIN" --account "$SPARKLE_KEY_ACCOUNT" "$DMG")"
ED_SIGNATURE="$(echo "$SIGN_OUTPUT" | grep -oE 'sparkle:edSignature="[^"]+"' | cut -d'"' -f2)"
DMG_LENGTH="$(echo "$SIGN_OUTPUT" | grep -oE 'length="[^"]+"' | cut -d'"' -f2)"
if [ -z "$ED_SIGNATURE" ] || [ -z "$DMG_LENGTH" ]; then
    echo "error: sign_update did not produce a signature:" >&2
    echo "$SIGN_OUTPUT" >&2
    exit 1
fi
# Verify the signature against the SAME key the app will use (SUPublicEDKey
# from the root Info.plist, package_release.sh ships this file verbatim).
# This is exactly what Sparkle checks in-app; a mismatch fails HERE with a
# loud message instead of shipping another uninstallable update.
log "Verifying EdDSA signature against Info.plist SUPublicEDKey"
VERIFY_OUT="$("$SIGN_UPDATE_BIN" --account "$SPARKLE_KEY_ACCOUNT" --verify "$DMG" "$ED_SIGNATURE" 2>&1)" || {
    echo "error: fresh signature FAILED self-verify, key/DMG mismatch, refusing to ship" >&2
    echo "$VERIFY_OUT" >&2
    exit 1
}
if ! ./scripts/verify-sparkle-key.py; then
    echo "error: keychain account $SPARKLE_KEY_ACCOUNT does not match Info.plist SUPublicEDKey, refusing to ship" >&2
    exit 1
fi
log "Signature valid, key matches app (ship-safe)"
# DMG byte size sanity: the feed's length must be the file's real size
# (a truncated DMG with a valid signature of other bytes is exactly the
# offered-but-broken-update class). Fail-closed.
DMG_BYTES="$(stat -f%z "$DMG" 2>/dev/null || echo 0)"
if [ "$DMG_BYTES" != "$DMG_LENGTH" ]; then
    echo "error: DMG is $DMG_BYTES bytes but signature says $DMG_LENGTH, refusing to ship" >&2
    exit 1
fi
# Built-app contract (build-release ONLY — never /Applications, which this
# script must not even read for config): the shipping bundle must point at
# this feed, carry this pubkey, and wear this stamp. Otherwise Sparkle
# checks the wrong feed, fails validation, or reports the wrong version.
BUILT_PLIST="$ROOT/build-release/Utilix.app/Contents/Info.plist"
BUILT_FEED="$(/usr/libexec/PlistBuddy -c 'Print SUFeedURL' "$BUILT_PLIST" 2>/dev/null || echo MISSING)"
BUILT_KEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$BUILT_PLIST" 2>/dev/null || echo MISSING)"
BUILT_SHORT="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$BUILT_PLIST" 2>/dev/null || echo MISSING)"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$BUILT_PLIST" 2>/dev/null || echo MISSING)"
BUILT_INTERVAL="$(/usr/libexec/PlistBuddy -c 'Print SUScheduledCheckInterval' "$BUILT_PLIST" 2>/dev/null || echo MISSING)"
REPO_KEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' Info.plist 2>/dev/null || echo MISSING)"
if [ "$BUILT_FEED" != "$PUBLIC_FEED_URL" ] || [ "$BUILT_KEY" != "$REPO_KEY" ] \
    || [ "$BUILT_SHORT" != "$VERSION" ] || [ "$BUILT_BUILD" != "$BUILD_NUMBER" ] \
    || [ "$BUILT_INTERVAL" != "21600" ]; then
    echo "error: built app Info.plist disagrees (feed=$BUILT_FEED key-match=$([ "$BUILT_KEY" = "$REPO_KEY" ] && echo yes || echo NO) short=$BUILT_SHORT build=$BUILT_BUILD interval=$BUILT_INTERVAL, want 21600), refusing to ship" >&2
    exit 1
fi
log "Built app points at this feed with this key ($BUILT_SHORT $BUILT_BUILD, 6h checks)"

# --- 9. Update private appcast.xml (source of truth) ---------------------------
log "Updating appcast.xml"
# update-appcast.py reads the raw notes file itself and converts to HTML
# once (escape + <br/>). Passing pre-escaped HTML through ElementTree
# would double-escape entities (&amp;#x27;), fixed that way in 1.0.01.
APPCAST_PATH="$ROOT/appcast.xml" \
    RELEASE_VERSION="$VERSION" \
    BUILD="$BUILD_NUMBER" \
    ED_SIGNATURE="$ED_SIGNATURE" \
    LENGTH="$DMG_LENGTH" \
    DOWNLOAD_URL="https://github.com/$PUBLIC_REPO/releases/download/v$VERSION/Utilix-$VERSION.dmg" \
    CHANNEL_LINK="$PUBLIC_FEED_URL" \
    RELEASE_NOTES_FILE="$NOTES_FILE" \
    python3 scripts/update-appcast.py

# Update-path gate 1/3, private feed: the new top entry must be complete
# and name this exact version+build (mirrors UpdateFeedContract in tests).
# Fail-closed (die): a broken feed ships to zero users rather than
# bricking updates for all of them.
python3 scripts/verify-appcast-entry.py "$ROOT/appcast.xml" "$VERSION" "$BUILD_NUMBER" \
    || exit 1

# The tree is final and green (gate in section 6 ran on this exact tree):
# commit everything the script owns in ONE commit. Release note: the script
# already rolled back on any failure above, so reaching here means the
# working tree holds exactly Info.plist + appcast.xml (+ banner when AI
# polished) on top of a clean HEAD.
#
# Pre-commit verification (added after 1.0.09 shipped with a stale plist +
# missing banner case: the appcast carried the new version while Info.plist
# still said the old one, so About lied until the next release). All three
# must agree BEFORE the commit, or the release dies here with the tree
# rolled back by the EXIT trap.
STAMP_SHORT="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist 2>/dev/null || echo MISSING)"
STAMP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Info.plist 2>/dev/null || echo MISSING)"
if [ "$STAMP_SHORT" != "$VERSION" ] || [ "$STAMP_BUILD" != "$BUILD_NUMBER" ]; then
    echo "error: Info.plist stamp mismatch (short=$STAMP_SHORT want $VERSION, build=$STAMP_BUILD want $BUILD_NUMBER), refusing to ship" >&2
    exit 1
fi
if [ "$WHATSNEW_STAMPED" = "1" ] && ! grep -q "case \"$VERSION\":" Sources/WhatsNew.swift; then
    echo "error: WhatsNew.swift has no banner case for $VERSION (stamp expected one), refusing to ship" >&2
    exit 1
fi
log "Pre-commit check: Info.plist $STAMP_SHORT ($STAMP_BUILD) + banner case agree with $VERSION"
if [ "$WHATSNEW_STAMPED" = "1" ]; then
    git add Sources/WhatsNew.swift
fi
git add appcast.xml Info.plist
git commit -m "Release Utilix $VERSION (build $BUILD_NUMBER)"
RELEASE_COMMITTED=1
git push origin main

log "Tagging v$VERSION"
if [ "$EXPLICIT_TAG_EXISTS" = "1" ]; then
    log "Tag v$VERSION already exists, leaving it in place"
else
    git tag -a "v$VERSION" -m "Utilix $VERSION"
    git push origin "v$VERSION"
fi

# --- 10. Publish the DMG on the PUBLIC repo (before the feed goes live) --------
# Ordering matters: the mirrored feed points at this asset, so the asset
# must exist first. A stale feed in the gap points at the previous release,
# which still resolves, never a 404.
# Uses the SAME generated notes as the Sparkle feed (one changelog source).
# NOTE: this only uploads to GitHub, it does NOT download, open, or
# install anything on this Mac, and does NOT touch /Applications.
# Recovery: commit + tag are already pushed at this point, so a failure
# here is resumable: re-run ./scripts/release.sh $VERSION (explicit mode
# reuses the tag, rebuilds + re-signs, and update-appcast.py drops the
# stale same-version entry before inserting the fresh one).
log "Publishing DMG to $PUBLIC_REPO"
# Join the background guide build (section 7): the release needs both files.
if ! wait "$GUIDE_BUILD_PID"; then
    tail -n 20 "$GUIDE_BUILD_LOG" >&2 || true
    die "install guide PDF build failed"
fi
rm -f "$GUIDE_BUILD_LOG"
[ -f "$GUIDE_TMP" ] || die "install guide PDF missing at temp path, build produced nothing"
mv "$GUIDE_TMP" "$GUIDE"
[ -f "$GUIDE" ] || die "install guide PDF missing at $GUIDE"
{
    echo ""
    echo "---"
    echo "New here? The **Install Guide PDF** attached below walks through"
    echo "drag-install, the one-time Gatekeeper approval, first launch, and"
    echo "permissions."
} >> "$NOTES_FILE"
gh release create "v$VERSION" \
    --repo "$PUBLIC_REPO" \
    --title "Utilix $VERSION" \
    --notes-file "$NOTES_FILE" \
    "$DMG" \
    "$GUIDE"

# Update-path gate 2/3, enclosure liveness: the asset Sparkle will
# download must answer 200 with exactly the signed byte count (read-only
# HEAD, retries for upload propagation). Fail-closed: an offered update
# with a dead download is the nightmare scenario this exists to catch.
# Pure network reads — nothing here touches /Applications or any install.
ENCLOSURE_URL="https://github.com/$PUBLIC_REPO/releases/download/v$VERSION/Utilix-$VERSION.dmg"
ENCLOSURE_OK=0
for i in 1 2 3; do
    # -L: release assets answer 302 to objects.githubusercontent.com; the
    # FINAL response carries the 200 + length (verified live 2026-09-20).
    HEAD_OUT="$(curl -sIL --max-time 15 "$ENCLOSURE_URL" 2>/dev/null || true)"
    HEAD_CODE="$(echo "$HEAD_OUT" | grep -oE '^HTTP/[0-9.]+ [0-9]{3}' | tail -n 1 | grep -oE '[0-9]{3}' || true)"
    HEAD_LEN="$(echo "$HEAD_OUT" | grep -i '^content-length:' | tail -n 1 | tr -d '\r' | awk '{print $2}' || true)"
    if [ "$HEAD_CODE" = "200" ] && [ "$HEAD_LEN" = "$DMG_LENGTH" ]; then
        ENCLOSURE_OK=1
        log "Enclosure live: $DMG_LENGTH bytes at $ENCLOSURE_URL"
        break
    fi
    [ "$i" -lt 3 ] && sleep 10
done
if [ "$ENCLOSURE_OK" != "1" ]; then
    echo "error: enclosure not serving $DMG_LENGTH bytes (code=${HEAD_CODE:-unreachable}), refusing to point the feed at it" >&2
    exit 1
fi

# --- 11. Mirror appcast.xml to the public repo root -----------------------------
# ONLY appcast.xml is ever written there: the assert below refuses any other
# path, so source (*.swift), keys, and scripts can never leak to public.
# No clone/download: updated via the GitHub contents API directly (read the
# file's sha, PUT the new content). Nothing lands on this Mac except the DMG
# being uploaded.
# The sha READ was prefetched during the AI lane (section 3b, pure read,
# costs nothing off the critical path). Revalidate: if the public feed moved
# since (someone else synced), refetch so the PUT never clobbers; if the
# prefetch failed AND the refetch fails, die loudly (feed NOT mirrored, DMG
# already published, re-run to retry).
log "Mirroring appcast.xml to $PUBLIC_REPO"
APPCAST_B64="$(base64 -i "$ROOT/appcast.xml")"
CUR_SHA="${CUR_SHA_PREFETCH:-}"
if [ -n "$CUR_SHA" ]; then
    LIVE_SHA="$(gh api "repos/$PUBLIC_REPO/contents/appcast.xml" --jq '.sha' 2>/dev/null || true)"
    if [ -n "$LIVE_SHA" ] && [ "$LIVE_SHA" != "$CUR_SHA" ]; then
        warn "public feed moved during release, using fresh sha"
        CUR_SHA="$LIVE_SHA"
    fi
else
    CUR_SHA="$(gh api "repos/$PUBLIC_REPO/contents/appcast.xml" --jq '.sha' 2>/dev/null || true)"
fi
if [ -z "$CUR_SHA" ]; then
    die "cannot read public appcast.xml sha (network or auth?), feed NOT mirrored, DMG is already published, re-run ./scripts/release.sh $VERSION to retry the mirror"
fi
# Leak guard (local): the only bytes leaving this machine are appcast.xml.
if grep -qE "\.swift|SUPublicEDKey|private" "$ROOT/appcast.xml"; then
    die "public mirror content looks wrong, refusing (appcast.xml only)"
fi
gh api --method PUT "repos/$PUBLIC_REPO/contents/appcast.xml" \
    -f message="Sync appcast.xml from utilix-v2@v$VERSION" \
    -f content="$APPCAST_B64" \
    -f sha="$CUR_SHA" \
    -f branch="main" --jq '.commit.sha' > /dev/null \
    || die "public feed mirror failed, DMG is published, re-run ./scripts/release.sh $VERSION to retry"
log "Public feed live: $PUBLIC_FEED_URL"
# Update-path gate 3/3, mirrored feed: fetch what clients actually read
# and demand the same complete entry (propagation or a bad PUT that
# returned success must never silently ship a broken feed). Retries through
# the raw.githubusercontent cache window (~5 min); dies only when the edge
# never converges on a valid entry. Fail-closed.
# Trailing X run only: `...XXXXXX.xml` would be used literally, so a run
# killed during the up-to-5-minute edge wait below would leave that file
# behind and the NEXT release would die at this line (the BSD-mktemp trap the
# notes and guide temps hit before it). on_exit removes it for killed runs.
EDGE_FEED="$(mktemp /tmp/utilix-edge-feed.XXXXXX)"
EDGE_FEED_OK=0
for i in $(seq 1 20); do
    curl -s --max-time 20 "$PUBLIC_FEED_URL" -o "$EDGE_FEED" 2>/dev/null || true
    if python3 scripts/verify-appcast-entry.py "$EDGE_FEED" "$VERSION" "$BUILD_NUMBER" \
        >/dev/null 2>&1; then
        EDGE_FEED_OK=1
        log "Mirrored feed verified: valid entry for $VERSION on the edge"
        break
    fi
    sleep 15
done
rm -f "$EDGE_FEED"
if [ "$EDGE_FEED_OK" != "1" ]; then
    echo "error: mirrored feed never served a valid entry for $VERSION (stale cache or bad mirror), refusing to declare done" >&2
    exit 1
fi

# --- 11b. CDN edge verify: what the API accepted is not what clients read --
# 1.0.11 postmortem: the mirror PUT succeeded, but raw.githubusercontent.com
# kept serving the OLD feed for minutes (cache-control max-age=300 +
# propagation lag). A client checking inside that window got a clean "up
# to date" against stale data, and the verdict stuck for 12h. The script
# already confirmed the API write above; now confirm the EDGE serves the
# new top item before declaring done. Bounded poll (~10min max): success
# logs and continues, timeout warns loudly but does NOT fail (the release
# is fully shipped, the edge always converges, failing here would push a
# red tree for a CDN delay). Either way the operator sees the truth.
log "Verifying CDN edge serves $VERSION (up to ~10 min)"
EDGE_OK=0
for i in $(seq 1 40); do
    EDGE_TOP="$(curl -s --max-time 15 "$PUBLIC_FEED_URL" 2>/dev/null \
        | grep -oE 'shortVersionString="[0-9.]+"' | head -n 1 || true)"
    if [ "$EDGE_TOP" = "shortVersionString=\"$VERSION\"" ]; then
        EDGE_OK=1
        log "CDN edge confirmed: top item is $VERSION (after $((i * 15))s)"
        break
    fi
    if [ "$i" -eq 1 ]; then
        log "Edge still stale (top: ${EDGE_TOP:-unreadable}), waiting for propagation…"
    fi
    sleep 15
done
if [ "$EDGE_OK" != "1" ]; then
    warn "CDN edge did NOT serve $VERSION within ~10 min (top seen: ${EDGE_TOP:-unreadable})"
    warn "Release is shipped (API + DMG live), the edge always converges, but"
    warn "clients checking now may briefly see a stale feed. Re-check with:"
    warn "  curl -s $PUBLIC_FEED_URL | grep -oE 'shortVersionString=\"[0-9.]+\"' | head -n 3"
fi

# --- 12. Mirror static files to itch.io via butler -------------------------
# Replaces the manual dashboard upload. Two single-file pushes (DMG to the
# main channel, guide to the "-guide" channel) staged under STATIC names
# (Utilix.dmg + Utilix-Install-Guide.pdf): same name every release, so each
# push replaces the last and the page never accumulates versioned corpses.
# The version still shows on the page via --userversion (build label), just
# not in the filenames. butler reads auth straight from BUTLER_API_KEY, no
# login step (butler manual, pushing.html). --if-changed makes re-runs safe.
# Runs in BACKGROUND alongside the CDN verify above (needs only DMG+GUIDE,
# independent of the feed): logs stay clean by capturing butler's output,
# the join before the summary replays failures loudly.
# Fail-open by design: itch is a mirror, GitHub + Sparkle are the source of
# truth, so a missing binary/key/channel or a push error warns loudly but
# never fails the release. No channel is ever guessed: pushing to a wrong
# name would CREATE a stray slot on the page, so the step runs only with an
# explicit ITCH_CHANNEL (discover it once via:
# BUTLER_API_KEY=… butler status bunnysayzz/utilix).
# butler itself is NOT brew-installable (brew's `butler` is an unrelated
# Mac app): fetch the CLI from https://broth.itch.zone/butler/
# darwin-arm64/LATEST/archive/default into /opt/homebrew/bin/butler.
# Secrets: BUTLER_API_KEY + ITCH_CHANNEL come from the gitignored .env
# (auto-sourced near the top, never printed). Nothing here echoes them.
log "Mirroring itch.io downloads in background (joins before summary)"
ITCH_SKIP=""
if ! command -v butler >/dev/null 2>&1; then
    ITCH_SKIP="butler CLI not installed (see step 12 comment for the download URL)"
elif [ -z "${BUTLER_API_KEY:-}" ]; then
    ITCH_SKIP="BUTLER_API_KEY not in .env"
elif [ -z "${ITCH_CHANNEL:-}" ]; then
    ITCH_SKIP="ITCH_CHANNEL not in .env (discover via: BUTLER_API_KEY=… butler status bunnysayzz/utilix)"
fi
ITCH_PID=""
if [ -n "$ITCH_SKIP" ]; then
    warn "itch.io mirror skipped ($ITCH_SKIP)"
    warn "The page still serves the previous release until a run with both set."
    ITCH_RESULT="skipped ($ITCH_SKIP)"
else
    ITCH_RC_FILE="$(mktemp /tmp/utilix-itch-rc.XXXXXX)"
    ITCH_OUT_FILE="$(mktemp /tmp/utilix-itch-log.XXXXXX)"
    (
        RESULT="push FAILED (page still serves the previous release)"
        # Static staging names (version lives in --userversion, not the
        # filenames): identical names every run, so each push replaces.
        ITCH_STAGE="$(mktemp -d /tmp/utilix-itch-stage.XXXXXX)"
        if cp "$DMG" "$ITCH_STAGE/Utilix.dmg" && cp "$GUIDE" "$ITCH_STAGE/Utilix-Install-Guide.pdf" \
        && BUTLER_API_KEY="$BUTLER_API_KEY" butler push "$ITCH_STAGE/Utilix.dmg" \
                "bunnysayzz/utilix:$ITCH_CHANNEL" \
                --userversion "$VERSION" --if-changed >"$ITCH_OUT_FILE" 2>&1 \
        && BUTLER_API_KEY="$BUTLER_API_KEY" butler push "$ITCH_STAGE/Utilix-Install-Guide.pdf" \
                "bunnysayzz/utilix:${ITCH_CHANNEL}-guide" \
                --userversion "$VERSION" --if-changed >>"$ITCH_OUT_FILE" 2>&1; then
            RESULT="updated"
        fi
        rm -rf "$ITCH_STAGE"
        echo "$RESULT" > "$ITCH_RC_FILE"
    ) &
    ITCH_PID=$!
fi

# --- 12b. Join the background itch push ------------------------------------
# Sits right before the summary so the release never waits on itch except
# here (and only for as long as the upload itself takes). An early exit
# (die) above leaves the push running detached — harmless, it either lands
# (fail-open mirror) or fails alone.
if [ -n "${ITCH_PID:-}" ]; then
    wait "$ITCH_PID" || true
    ITCH_RESULT="$(cat "$ITCH_RC_FILE" 2>/dev/null || echo "push FAILED (no result recorded)")"
    rm -f "$ITCH_RC_FILE"
    if [ "$ITCH_RESULT" = "updated" ]; then
        log "itch.io mirror updated: https://bunnysayzz.itch.io/utilix (static files, version in label)"
    else
        warn "itch.io push failed (GitHub + Sparkle already shipped):"
        tail -n 15 "$ITCH_OUT_FILE" 2>/dev/null >&2 || true
        warn "upload $DMG + $GUIDE via the dashboard or re-run a future release."
    fi
    rm -f "$ITCH_OUT_FILE"
fi

# Temp files die with the EXIT trap (on_exit, set near the top), no rm here.

# Non-intrusive proof: the installed app binary must be byte-identical to
# before. Compares SIZE only, never mtime, macOS bumps directory mtimes
# on launch (Quarantine/xattr writes), which false-tripped this guard on
# the 1.0.01 run (same 39139840 bytes, mtime moved while the app ran).
if [ -d "$INSTALLED_APP" ]; then
    INSTALLED_AFTER="$(stat -f "%z" "$INSTALLED_APP/Contents/MacOS/Utilix" 2>/dev/null || echo missing)"
    if [ "$INSTALLED_BEFORE" != "$INSTALLED_AFTER" ]; then
        echo "error: $INSTALLED_APP changed during release (was [$INSTALLED_BEFORE], now [$INSTALLED_AFTER])" >&2
        echo "error: release.sh must never touch the installed app, investigate before continuing" >&2
        exit 1
    fi
    log "Installed app untouched (still yours to update via the app itself)"
fi

log "Done: Utilix $VERSION is live. Existing installs will be offered the update on their next check."
log "Your /Applications copy was NOT touched, update it from the app (Check for Updates…) when ready."

# Final summary: short, what was done, nothing else.
echo ""
echo "--- Utilix $VERSION ($BUILD_NUMBER) shipped ---"
echo "GitHub:  https://github.com/bunnysayzz/utilix/releases/tag/v$VERSION (DMG + guide)"
if [ "${EDGE_OK:-0}" = "1" ]; then
    echo "Sparkle: feed live, edge confirmed"
else
    echo "Sparkle: feed live, edge still converging (clients catch up shortly)"
fi
if [ "${WHATSNEW_STAMPED:-0}" = "1" ]; then
    echo "Notes:   AI-polished"
else
    echo "Notes:   raw draft (AI lane off or flaked)"
fi
echo "Update path: feed valid, asset live ($DMG_LENGTH bytes), built app points at feed"
echo "itch.io: ${ITCH_RESULT:-unknown}"
echo "/Applications: untouched"
