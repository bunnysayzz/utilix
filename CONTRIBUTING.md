# Contributing to Utilix

Thanks for your interest. Utilix is source-available under the PolyForm
Noncommercial License 1.0.0 (see `LICENSE.md`), so please read the
contribution grant below before opening a pull request.

## Contribution grant (CLA-lite)

By opening a pull request or otherwise submitting a contribution, you grant
the maintainer (MD Azharuddin) a perpetual, worldwide, royalty-free right
to use, modify, and relicense your contribution, including under commercial
terms, as part of Utilix. You keep your own copyright and may use your
contribution elsewhere however you like. This grant is what lets the
project offer commercial licenses alongside the noncommercial public
license; without it, merged contributions would block that. If you cannot
agree to this, please open an issue to discuss instead of a PR.

Only submit code you wrote or have the right to submit under these terms.
Do not paste in code from other projects unless its license allows it and
you note the source and license in the PR.

## Building and testing

You need a Mac with full Xcode installed and selected; the Command Line
Tools alone cannot build Utilix (SwiftUI macros).

```bash
swift build
swift run utilix-tests
```

The test suite is a plain executable, not XCTest. It must pass before and
after your change; add tests for behavior you change, in the matching file
under `Tests/UtilixTests/`.

For a runnable test app:

```bash
UTILIX_ALLOW_ADHOC=1 ./scripts/package_release.sh <version>
# or, for iterating with stable permission grants:
./test/run_test.sh
```

Official releases are signed on the maintainer's Mac only. PRs should not
try to add release signing, notarization, or update-feed publishing to CI.

## Secrets

Never commit secrets: no API keys, tokens, certificates, `.p12`/`.pem`/
`.key` files, or `.env` files. CI runs a gitleaks scan; run it locally
before pushing if you touched scripts or config:

```bash
gitleaks detect --no-git --source .
```

Test fixtures must use obviously fake values and generic paths
(`/Users/example/...`), never real names, emails, or machine paths.

## Pull requests

- Keep changes small and focused; one topic per PR.
- Say what changed and how you tested it (`swift run utilix-tests` output
  is enough for most changes).
- Match the surrounding code style. Comments explain why, not what.
- The CI god-store gate counts `utilities.` references in `Sources/*.swift`
  and only ratchets down. If your change adds new direct couplings, route
  through a slice store or Core instead; do not raise the baseline to make
  CI pass.
- Docs changes go in `docs/`; keep feature descriptions and privacy
  wording accurate. In particular, never claim data "never leaves the
  Mac" or that keys are "stored in the Keychain"; see `SECURITY.md` for
  the honest wording.

## Issues

Use the bug report / feature request templates. Include macOS version,
chip (Intel/Apple Silicon), and Utilix version. For security issues, follow
`SECURITY.md` instead of opening a public issue.

## Code of conduct

By participating, you agree to follow `CODE_OF_CONDUCT.md`.
