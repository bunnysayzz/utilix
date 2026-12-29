# Releasing Utilix

Utilix has two release lanes. Only one of them produces an official
update that installed copies will accept. The other is a test build.
Keeping them separate is deliberate: the keys that sign official updates
never leave the maintainer's Mac, and CI never holds them.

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

## Lane B: official release (maintainer's Mac only)

Official releases are built and signed on the maintainer's Mac only:

```bash
./scripts/release.sh            # auto-bumps the version
./scripts/release.sh 1.0.71     # or an explicit version
```

The script builds the Universal app, packages and signs the DMG,
publishes it to this repository's Releases, and updates `appcast.xml`
on `main`. That feed URL
(`https://raw.githubusercontent.com/bunnysayzz/utilix/main/appcast.xml`)
is what installed copies poll, so it must never move or break. A
release is only "out" once the DMG is on the Releases page and the
matching signed entry is in `appcast.xml`; the script verifies the
Sparkle signature against the public key in `Info.plist` before
publishing, and refuses to ship on a mismatch.

Nobody else can produce an official update, and that is intentional,
not a missing CI step. Contributors can build and package ad-hoc test
builds (below); those are for testing only and must be renamed if
redistributed (see the Trademark note in `README.md`).

## Secrets inventory (names only)

No secret values live in this repository or in CI. What exists, and
where it lives:

| Item | Where it lives | Used by |
|---|---|---|
| Code-signing identity "Utilix Local Signing" (certificate + private key) | Maintainer's Mac login keychain | Lane B packaging, so permission grants stay stable across updates |
| Sparkle EdDSA private key (keychain account `ed25519`) | Maintainer's Mac login keychain | Lane B, signing the DMG so installed copies accept it as an update |
| GitHub authentication for `bunnysayzz` | Maintainer's Mac (`gh` CLI login) | Lane B, publishing the release and the `appcast.xml` update |
| `UTILIX_RELEASE_API_KEY` (optional, release-notes drafting) | Gitignored `.env` on the maintainer's Mac | Lane B only; the release still ships without it |

The Sparkle **public** key in `Info.plist` and the signatures in
`appcast.xml` are public by design. Everything else above stays on
that one machine. If you are setting up a fork, generate your own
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
