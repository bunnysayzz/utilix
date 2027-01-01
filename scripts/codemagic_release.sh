#!/bin/bash
# Official Utilix release on Codemagic. Manual trigger only.
#
# The Codemagic app still points at the private utilix-v2 repo because
# that is where the signing secrets live (env group "utilix"). This
# script always runs inside a fresh clone of PUBLIC bunnysayzz/utilix
# main, so old private code can never ship as a release.
#
# Inputs (environment variables, set at trigger time):
#   RELEASE_VERSION  e.g. 1.0.71 (leading v optional)
#   RELEASE_MODE     dry-run (default, publishes nothing) or release
#   RELEASE_CONFIRM  must be RELEASE when RELEASE_MODE=release
#
# Secrets (Codemagic env group "utilix", names only):
#   UTILIX_SIGNING_P12, UTILIX_SIGNING_PASSWORD, SPARKLE_ED_KEY, GH_TOKEN
#
# Fail closed everywhere: missing secret, version not newer than the
# feed, existing release, red tests, wrong signing identity, Sparkle
# signature not verifying against SUPublicEDKey in Info.plist, or a
# bad appcast all stop the run before anything is published. The
# asset goes live before the feed points at it.
set -euo pipefail

VERSION="${RELEASE_VERSION:-1.0.71}"
VERSION="${VERSION#v}"
MODE="${RELEASE_MODE:-dry-run}"
CONFIRM="${RELEASE_CONFIRM:-}"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
REPO="bunnysayzz/utilix"
API="https://api.github.com"

fail() { echo "error: $*" >&2; exit 1; }

printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
  || fail "invalid version '$VERSION' (want e.g. 1.0.71)"
case "$MODE" in dry-run|release) ;; *) fail "invalid RELEASE_MODE '$MODE'";; esac
if [ "$MODE" = "release" ] && [ "$CONFIRM" != "RELEASE" ]; then
  fail "RELEASE_CONFIRM must be RELEASE to publish"
fi

# Must be the public repo, on main, clean.
ORIGIN="$(git remote get-url origin)"
case "$ORIGIN" in *bunnysayzz/utilix.git|*bunnysayzz/utilix) ;; *) fail "origin is not public utilix: $ORIGIN";; esac
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" = "main" ] || fail "must build public main, on $BRANCH"
HEAD_SHA="$(git rev-parse HEAD)"
echo "Building public $REPO main at $HEAD_SHA"
echo "Version $VERSION build $BUILD_NUMBER mode $MODE"

# Secrets present, names only in the error.
MISSING=""
[ -n "${UTILIX_SIGNING_P12:-}" ] || MISSING="$MISSING UTILIX_SIGNING_P12"
[ -n "${UTILIX_SIGNING_PASSWORD:-}" ] || MISSING="$MISSING UTILIX_SIGNING_PASSWORD"
[ -n "${SPARKLE_ED_KEY:-}" ] || MISSING="$MISSING SPARKLE_ED_KEY"
[ -n "${GH_TOKEN:-}" ] || MISSING="$MISSING GH_TOKEN"
[ -z "$MISSING" ] || fail "missing secrets:$MISSING (Codemagic env group utilix)"

gh_api() { # method path [json-file] -> body on stdout, fails on HTTP error
  local method="$1" path="$2" data="${3:-}"
  if [ -n "$data" ]; then
    curl -fsSL -X "$method" -H "Authorization: Bearer $GH_TOKEN" \
      -H "Accept: application/vnd.github+json" \
      -H "Content-Type: application/json" \
      --data-binary "@$data" "$API$path"
  else
    curl -fsSL -X "$method" -H "Authorization: Bearer $GH_TOKEN" \
      -H "Accept: application/vnd.github+json" "$API$path"
  fi
}

# No existing release for this version, draft or published.
if gh_api GET "/repos/$REPO/releases/tags/v$VERSION" >/dev/null 2>&1; then
  fail "release v$VERSION already exists, refusing to clobber"
fi

# Version strictly newer than the feed top item.
TOP="$(grep -oE 'sparkle:shortVersionString="[^"]+"' appcast.xml | head -n 1 | cut -d'"' -f2)"
echo "Feed top is $TOP, releasing $VERSION"
python3 - "$TOP" "$VERSION" <<'PY'
import sys
top = tuple(int(x) for x in sys.argv[1].split("."))
new = tuple(int(x) for x in sys.argv[2].split("."))
if new <= top:
    raise SystemExit(f"error: version {sys.argv[2]} is not newer than feed top {sys.argv[1]}")
PY
shasum -a 256 appcast.xml

swift --version

# Stamp version into Info.plist (committed back only on real release).
python3 - "$VERSION" "$BUILD_NUMBER" <<'PY'
import re, sys
version, build = sys.argv[1], sys.argv[2]
s = open("Info.plist").read()
s = re.sub(r"(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*", r"\g<1>" + version, s, count=1)
s = re.sub(r"(<key>CFBundleVersion</key>\s*<string>)[^<]*", r"\g<1>" + build, s, count=1)
open("Info.plist", "w").write(s)
PY

swift build

# Vision OCR end-to-end tests cannot run on Codemagic's virtualised
# Macs: VNRecognizeTextRequest accurate mode fails there with a
# generic Vision error, while the same commit passes on GitHub's
# macOS runners. So those 4 tests skip here ONLY after GitHub CI for
# this exact commit is proven fully green, where they run for real.
# Every other test runs here. No green GitHub CI, no release.
echo "Waiting for GitHub CI green on $HEAD_SHA"
for attempt in $(seq 1 40); do
  CHECKS="$(gh_api GET "/repos/$REPO/commits/$HEAD_SHA/check-runs?per_page=100" || echo '{}')"
  STATE="$(printf '%s' "$CHECKS" | python3 -c "
import json,sys
all_runs=[r for r in json.load(sys.stdin).get('check_runs',[])
          if r['name'] == 'Build & test']
runs=[max(all_runs, key=lambda r: r['id'])] if all_runs else []
if not runs: print('none')
elif any(r['status']!='completed' for r in runs): print('running')
elif all(r['conclusion'] in ('success','skipped','neutral') for r in runs): print('green')
else: print('red')
")"
  echo "GitHub checks for this commit: $STATE"
  [ "$STATE" = "green" ] && break
  [ "$STATE" = "red" ] && fail "GitHub CI is red on $HEAD_SHA, refusing to release"
  sleep 30
done
[ "$STATE" = "green" ] || fail "GitHub CI not green on $HEAD_SHA in time, refusing to release"

echo "Running real test suite, release gate"
UTILIX_SKIP_OCR_E2E=1 swift run utilix-tests

# Import signing identity into a temporary keychain, always deleted.
WORK="$(mktemp -d /tmp/utilix-release.XXXXXX)"
KEYCHAIN="$WORK/utilix-release.keychain-db"
KEYCHAIN_PASS="$(uuidgen)"
cleanup() {
  security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

printf '%s' "$UTILIX_SIGNING_P12" | tr -d '[:space:]' | base64 -D -o "$WORK/signing.p12"
test -s "$WORK/signing.p12" || fail "signing p12 did not decode"
security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
security import "$WORK/signing.p12" -k "$KEYCHAIN" \
  -P "$UTILIX_SIGNING_PASSWORD" -T /usr/bin/codesign
rm -f "$WORK/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: \
  -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
security list-keychains -d user -s "$KEYCHAIN" \
  "$HOME/Library/Keychains/login.keychain-db"

# The stored .p12 also carries old test identities. Select exactly the
# shipped identity by name and hash, never by position.
SIGN_HASH="$(security find-certificate -Z -c "Utilix Local Signing" "$KEYCHAIN" \
  | awk '/SHA-1 hash/{print $3; exit}')"
[ -n "$SIGN_HASH" ] || fail "Utilix Local Signing identity not in p12"
echo "Signing identity: Utilix Local Signing $SIGN_HASH"

# Self-signed certs are untrusted in a fresh keychain. Trust this one
# cert for code signing in the user domain, then prove codesign works
# on a dummy binary before packaging anything real.
security find-certificate -c "Utilix Local Signing" -p "$KEYCHAIN" > "$WORK/cert.pem"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem" \
  || echo "note: add-trusted-cert refused, proving codesign directly"
cp /usr/bin/true "$WORK/dummy"
codesign --force --sign "$SIGN_HASH" --keychain "$KEYCHAIN" --timestamp=none "$WORK/dummy" \
  || fail "codesign with Utilix Local Signing failed in CI keychain"
codesign --verify --strict "$WORK/dummy" || fail "dummy codesign verify failed"
echo "codesign proof passed"

python3 -c "import ds_store" 2>/dev/null \
  || python3 -m pip install -q --user ds-store \
  || python3 -m pip install -q --break-system-packages ds-store
python3 -c "import ds_store" || fail "ds-store python package missing"

export UTILIX_KEYCHAIN="$KEYCHAIN"
export UTILIX_STYLED_DMG=1
export UTILIX_ALLOW_ANY_SDK=1
export UTILIX_REQUIRE_UNIVERSAL=1
rm -rf .build
./scripts/package_release.sh "$VERSION" "$BUILD_NUMBER"

ARCHS="$(lipo -archs build-release/Utilix.app/Contents/MacOS/Utilix)"
echo "archs: $ARCHS"
case " $ARCHS " in *" arm64 "*) ;; *) fail "missing arm64 slice";; esac
case " $ARCHS " in *" x86_64 "*) ;; *) fail "missing x86_64 slice";; esac
codesign --verify --deep --strict build-release/Utilix.app
codesign -dv build-release/Utilix.app 2>&1 | grep -E 'Authority|TeamIdentifier' || true

VENV="$HOME/.local/share/utilix-build-venv"
"$VENV/bin/python" scripts/make_install_guide.py "$VERSION" \
  "build-release/Utilix-$VERSION-Install-Guide.pdf"
(cd build-release && shasum -a 256 "Utilix-$VERSION.dmg" > "Utilix-$VERSION.dmg.sha256")
cat "build-release/Utilix-$VERSION.dmg.sha256"
ls -l "build-release/Utilix-$VERSION.dmg"

# UI smoke when there is a GUI session. Codemagic Mac minis usually
# have one. No Aqua means say so plainly, GitHub UI smoke still runs
# on every PR and push.
if [ "$(launchctl managername 2>/dev/null || echo unknown)" = "Aqua" ]; then
  ./scripts/smoke_test_app.sh build-release/Utilix.app
else
  echo "note: no Aqua session on this machine, UI smoke could not run here"
fi

# Sparkle sign, then verify against the public key inside the app.
DMG="build-release/Utilix-$VERSION.dmg"
SIGN_UPDATE="$(find .build/artifacts -iname sign_update -path '*bin*' -type f 2>/dev/null | head -1)"
[ -n "$SIGN_UPDATE" ] || fail "sign_update not found, run swift package resolve"
SIGN_OUTPUT="$(printf '%s' "$SPARKLE_ED_KEY" | "$SIGN_UPDATE" --ed-key-file - "$DMG")"
ED_SIGNATURE="$(echo "$SIGN_OUTPUT" | grep -oE 'sparkle:edSignature="[^"]+"' | cut -d'"' -f2)"
DMG_LENGTH="$(echo "$SIGN_OUTPUT" | grep -oE 'length="[^"]+"' | cut -d'"' -f2)"
[ -n "$ED_SIGNATURE" ] && [ -n "$DMG_LENGTH" ] || fail "sign_update produced no signature"
[ "$(stat -f%z "$DMG")" = "$DMG_LENGTH" ] || fail "DMG size mismatch with signed length"
"$VENV/bin/pip" install -q PyNaCl
PUBKEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' Info.plist)"
"$VENV/bin/python" - "$PUBKEY" "$ED_SIGNATURE" "$DMG" <<'PY'
import base64, sys
from nacl.signing import VerifyKey
pub, sig, path = sys.argv[1], sys.argv[2], sys.argv[3]
VerifyKey(base64.b64decode(pub)).verify(base64.b64decode(sig) + open(path, "rb").read())
print("Sparkle signature verifies against Info.plist SUPublicEDKey")
PY

# Release notes from commits since the last tag.
git fetch --tags --quiet origin || true
PREV_TAG="$(git tag --list 'v[0-9]*' | sort -V | tail -n 1 || true)"
if [ -n "$PREV_TAG" ]; then RANGE="$PREV_TAG..HEAD"; else RANGE="HEAD"; fi
{
  echo "## What's new in $VERSION"
  echo ""
  git log "$RANGE" --reverse --format='%s' --no-merges \
    | grep -viE 'appcast|release\.sh|package_release|settle|hdiutil|detach|convert|attach|layout|flake' \
    | head -n 40 | sed 's/^/- /' || true
} > "$WORK/release-notes.md"
grep -q '^- ' "$WORK/release-notes.md" \
  || echo "- Maintenance and stability improvements." >> "$WORK/release-notes.md"
cat "$WORK/release-notes.md"

# Build and validate the new appcast locally in both modes, so a bad
# feed is caught in dry-run, long before a real release.
cp appcast.xml "$WORK/appcast-new.xml"
APPCAST_PATH="$WORK/appcast-new.xml" \
RELEASE_VERSION="$VERSION" \
BUILD="$BUILD_NUMBER" \
ED_SIGNATURE="$ED_SIGNATURE" \
LENGTH="$DMG_LENGTH" \
DOWNLOAD_URL="https://github.com/$REPO/releases/download/v$VERSION/Utilix-$VERSION.dmg" \
CHANNEL_LINK="https://raw.githubusercontent.com/$REPO/main/appcast.xml" \
RELEASE_NOTES_FILE="$WORK/release-notes.md" \
  python3 scripts/update-appcast.py
python3 scripts/verify-appcast-entry.py "$WORK/appcast-new.xml" "$VERSION" "$BUILD_NUMBER"
python3 -c "import xml.etree.ElementTree as ET,sys; ET.parse(sys.argv[1]); print('appcast XML valid')" "$WORK/appcast-new.xml"
grep -q "sparkle:edSignature=\"$ED_SIGNATURE\"" "$WORK/appcast-new.xml" \
  || fail "appcast missing enclosure signature"

if [ "$MODE" = "dry-run" ]; then
  echo "DRY RUN OK: tests, signed universal DMG, Sparkle verify, appcast"
  echo "validation all passed. Nothing published, feed untouched."
  exit 0
fi

# Real release: draft first, asset live, then feed commit.
python3 - "$VERSION" "$HEAD_SHA" "$WORK/release-notes.md" > "$WORK/draft.json" <<'PY'
import json, sys
version, sha, notes = sys.argv[1], sys.argv[2], open(sys.argv[3]).read()
print(json.dumps({
    "tag_name": f"v{version}",
    "target_commitish": sha,
    "name": f"Utilix {version}",
    "body": notes,
    "draft": True,
}))
PY
DRAFT_JSON="$(gh_api POST "/repos/$REPO/releases" "$WORK/draft.json")"
RELEASE_ID="$(printf '%s' "$DRAFT_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")"
echo "Draft release id $RELEASE_ID created"

for asset in "Utilix-$VERSION.dmg" "Utilix-$VERSION.dmg.sha256" "Utilix-$VERSION-Install-Guide.pdf"; do
  curl -fsSL -X POST -H "Authorization: Bearer $GH_TOKEN" \
    -H "Content-Type: application/octet-stream" \
    --data-binary "@build-release/$asset" \
    "https://uploads.github.com/repos/$REPO/releases/$RELEASE_ID/assets?name=$asset" >/dev/null
  echo "Uploaded $asset"
done

printf '{"draft":false}' > "$WORK/publish.json"
gh_api PATCH "/repos/$REPO/releases/$RELEASE_ID" "$WORK/publish.json" >/dev/null
echo "Release v$VERSION published, asset live before feed commit"

# Commit appcast and version stamp to main via the contents API.
commit_file() { # repo-path local-file message
  local path="$1" file="$2" message="$3" sha
  sha="$(gh_api GET "/repos/$REPO/contents/$path?ref=main" \
    | python3 -c "import json,sys; print(json.load(sys.stdin)['sha'])")"
  python3 - "$file" "$message" "$sha" > "$WORK/commit.json" <<'PY'
import base64, json, sys
data = open(sys.argv[1], "rb").read()
print(json.dumps({
    "message": sys.argv[2],
    "content": base64.b64encode(data).decode(),
    "sha": sys.argv[3],
    "branch": "main",
}))
PY
  gh_api PUT "/repos/$REPO/contents/$path" "$WORK/commit.json" >/dev/null
  echo "Committed $path"
}
commit_file "appcast.xml" "$WORK/appcast-new.xml" "release $VERSION appcast"
commit_file "Info.plist" "Info.plist" "release $VERSION version stamp"

# Post-publish: download the live DMG, verify size and signature again.
curl -fsSL --retry 5 --retry-delay 10 -o "$WORK/published.dmg" \
  "https://github.com/$REPO/releases/download/v$VERSION/Utilix-$VERSION.dmg"
[ "$(stat -f%z "$WORK/published.dmg")" = "$DMG_LENGTH" ] \
  || fail "published DMG size mismatch"
"$VENV/bin/python" - "$PUBKEY" "$ED_SIGNATURE" "$WORK/published.dmg" <<'PY'
import base64, sys
from nacl.signing import VerifyKey
pub, sig, path = sys.argv[1], sys.argv[2], sys.argv[3]
VerifyKey(base64.b64decode(pub)).verify(base64.b64decode(sig) + open(path, "rb").read())
print("Published DMG verifies against the app public key")
PY
echo "Release v$VERSION live. Raw feed may take a few minutes (CDN cache)."
