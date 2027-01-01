# Releasing Utilix

Utilix has two release lanes. Only one of them produces an official
update that installed copies will accept. The other is a test build.
The official lane can run in GitHub Actions with maintainer approval,
or locally on the maintainer's Mac. Both sign with the same identity
and the same Sparkle key, and both must pass the same gates.

## Lane A: CI draft build (test only)

The GitHub Actions workflow `.github/workflows/release.yml` builds a
test DMG in CI:

- Trigger: pushing a `v*` tag, or running the workflow manually
  (`workflow_dispatch`) with a version input, for example `1.0.71` or
  a clearly-test version like `0.0.0-test.1`.
- It uses **no secrets**. There is no signing identity and no Sparkle
  key in CI, by design. The only token is the built-in `GITHUB_TOKEN`.
- It runs the test suite, builds the Universal app (arm64 + x86_64,
  verified with `lipo`), packages an **ad-hoc signed** DMG, computes a
  SHA256 checksum for it, records a build-provenance attestation for
  the DMG, and attaches DMG plus checksum to a **draft** GitHub
  release whose notes start with a plain warning that it is a CI test
  build. It refuses to run if a release for that tag already exists,
  so a published release can never be clobbered from this lane.
- It **never touches `appcast.xml`**, the Sparkle feed installed apps
  poll. Nothing built in CI can reach existing users as an update.
- A draft from this lane is **not an official release**. It is for
  checking that a tagged tree builds and packages cleanly. Do not
  publish the draft as-is and do not point anyone at it as the real
  download; the official download is always the latest published
  release from Lane B.

Because the DMG is ad-hoc signed, macOS treats it like any other
unsigned download: first launch needs the Open Anyway steps in
[`docs/install.md`](docs/install.md), and permission grants will not
carry over from an official install.

## Lane B: official release (GitHub Actions, approval required)

The workflow `.github/workflows/release-official.yml` cuts a real
release. It is manual only (`workflow_dispatch`), never runs on push,
tag, or pull request, and the publishing job sits behind the
`official-release` GitHub Environment, so the maintainer must approve
the run before anything with secrets executes. It fails closed: if a
secret is missing, the version is not newer than the feed, a release
for the tag already exists, tests fail, the Sparkle signature does
not verify against `SUPublicEDKey` in `Info.plist`, or the appcast
does not validate, nothing is published.

Inputs: `version` (for example `1.0.71`), `mode` (`dry-run` builds
and tests only and publishes nothing; `release` publishes), and
`confirm` (must be `RELEASE` to publish).

What a release run does, in order: real test suite on a macOS runner,
version stamp, signing cert imported into a temporary keychain that
is deleted afterwards, signed Universal DMG plus Install Guide PDF
plus SHA256 checksum, UI smoke sweep, Sparkle signing with the
signature verified against the public key inside the app, draft
release created first, `appcast.xml` updated and validated (XML,
enclosure signature, version newer than the feed top), release
published, appcast and version stamp committed to `main`, then a
post-publish check downloads the published DMG and verifies size and
Sparkle signature again. The asset goes live before the feed points
at it, so the feed never points at a missing file.

### Secrets the maintainer adds once

Add these at
https://github.com/bunnysayzz/utilix/settings/secrets/actions
(names only here, values never go in chat, code, or logs):

| Secret name | What it is |
|---|---|
| `UTILIX_SIGNING_P12` | Base64 of the exported "Utilix Local Signing" identity (.p12) |
| `UTILIX_SIGNING_PASSWORD` | Password chosen when exporting that .p12 |
| `SPARKLE_ED_KEY` | Sparkle EdDSA private key, one base64 line |

Export them on the maintainer's Mac:

```bash
# Signing identity: Keychain Access, My Certificates,
# "Utilix Local Signing", Export, .p12, set a password, then:
base64 -i ~/Desktop/Utilix-Signing.p12 | tr -d '\n' | pbcopy
# Paste into UTILIX_SIGNING_P12. Put the export password in
# UTILIX_SIGNING_PASSWORD. Delete the .p12 file after.

# Sparkle key (account ed25519). Copy straight to the clipboard,
# paste into SPARKLE_ED_KEY, never into chat:
security find-generic-password -a ed25519 -w | tr -d '\n' | pbcopy
pbcopy < /dev/null
```

GitHub encrypts secrets, never shows them again, and does not expose
them to forks or pull requests. The honest risk: a key in GitHub
secrets is one more copy than a key only on the maintainer's Mac. If
the Sparkle key ever leaked, someone could sign a fake update that
installed copies would trust, and rotating it means shipping a new
public key that existing installs only get by manual download. That
is why the workflow is manual, approval-gated, and fail-closed, and
why old unused secret copies elsewhere (Codemagic) must be deleted.

Codemagic note: the Codemagic app still points at the old private
`utilix-v2` repo and holds stale secret copies from November. Do not
release from it as-is; it would build old private code. Delete those
copies. GitHub Actions is the release route: public repo macOS
minutes are unlimited, PR tests already run there, and secrets stay
in one place.

### Local fallback

The maintainer's Mac can still cut a release the old way:

```bash
./scripts/release.sh            # auto-bumps the version
./scripts/release.sh 1.0.71     # or an explicit version
```

That feed URL
(`https://raw.githubusercontent.com/bunnysayzz/utilix/main/appcast.xml`)
is what installed copies poll, so it must never move or break.

## Secrets inventory (names only)

No secret values live in this repository. What exists, and where it
lives:

| Item | Where it lives | Used by |
|---|---|---|
| Code-signing identity "Utilix Local Signing" (certificate + private key) | Maintainer's Mac login keychain, plus `UTILIX_SIGNING_P12` GitHub secret | Lane B packaging, so permission grants stay stable across updates |
| Sparkle EdDSA private key (keychain account `ed25519`) | Maintainer's Mac login keychain, plus `SPARKLE_ED_KEY` GitHub secret | Lane B, signing the DMG so installed copies accept it as an update |
| GitHub authentication for `bunnysayzz` | Maintainer's Mac (`gh` CLI login) | Lane B, publishing the release and the `appcast.xml` update |
| `UTILIX_RELEASE_API_KEY` (optional, release-notes drafting) | Gitignored `.env` on the maintainer's Mac | Lane B only; the release still ships without it |

The Sparkle **public** key in `Info.plist` and the signatures in
`appcast.xml` are public by design. If you are setting up a fork, generate your own
signing identity (`./setup-signing.sh`) and your own Sparkle key pair,
and point your build at your own update feed.

## Building as a contributor

You need a Mac with **full Xcode** installed and selected
(`xcode-select -p` should point inside Xcode.app). The Command Line
Tools alone cannot build Utilix: SwiftUI's macro-backed property
wrappers need the SwiftUIMacros plugin that ships with Xcode.

```bash
git clone https://github.com/bunnysayzz/utilix.git
cd utilix
swift build
swift run utilix-tests   # self-contained test suite, no XCTest needed
```

For a runnable test app (ad-hoc signed):

```bash
UTILIX_ALLOW_ADHOC=1 ./scripts/package_release.sh <version>
```

Ad-hoc builds need the right-click, Open dance and fresh permission
grants, because macOS ties grants to the signing identity. For a
stable local identity across rebuilds, run `./setup-signing.sh` once;
it creates a self-signed certificate in your login keychain. See
[`CONTRIBUTING.md`](CONTRIBUTING.md) for the full contributor flow.

## Rollback

- **CI draft (Lane A):** delete the draft release and, if the tag was
  only for the test, delete the tag. Nothing user-facing happened:
  `appcast.xml` was never touched, so no installed copy saw it.
- **Official release not yet in the feed:** if the DMG is published
  but the `appcast.xml` entry has not landed, delete the GitHub
  release and the tag, fix the problem, and re-run Lane B. Users were
  never offered the build.
- **Official release already in the feed:** do not edit or remove the
  published `appcast.xml` entry to "unship" it. Copies that already
  updated cannot be rolled back by the feed, and a feed that goes
  backwards breaks update checks. Instead, fix forward: cut a new
  patch release through Lane B with a higher version, so every
  installed copy is offered the fix as a normal update.
- **Bad feed commit:** if an `appcast.xml` commit itself is malformed,
  restore the previous known-good `appcast.xml` in a new commit on
  `main` (never force-push `main`), then verify the raw feed URL
  serves valid XML with the latest good version first. The feed URL
  must keep working throughout; installed apps poll it.
