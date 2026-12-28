# Releasing Utilix

Official releases are built and signed on the maintainer's Mac only, by
design. The signing identity and the Sparkle update-signing key live in
that machine's keychain and never enter this repository or CI, so nobody
else can produce a build that installed copies will accept as an update.

The release script (`scripts/release.sh`) builds the Universal app,
packages and signs the DMG, publishes it to this repository's Releases,
and mirrors `appcast.xml` (the Sparkle feed installed apps poll) to
`main`. That feed URL must never move or break.

Contributors can build and package ad-hoc test builds; see
`CONTRIBUTING.md`. Those builds are for testing only and must be renamed
if redistributed (see the Trademark note in `README.md`).
