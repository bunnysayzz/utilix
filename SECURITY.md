# Security Policy

## Supported versions

Report issues against the latest release on the Releases page. Older
versions are not patched; updates are automatic, so most installs are
already current.

## Reporting a vulnerability

Please do not open a public issue for a vulnerability.

- Preferred: GitHub private vulnerability reporting for this repository
  (Security tab → "Report a vulnerability"), if it is enabled.
- Otherwise, contact the maintainer privately through GitHub and ask for a
  private channel before sending details.

Include a description, steps to reproduce, affected macOS and Utilix
versions, and any proof of concept. You should get an acknowledgment
within a few days. Confirmed issues are fixed in a subsequent release;
reporters are credited in release notes if they want to be.

## Honest security notes

Utilix is a power tool, and some of its design choices trade sandboxing for
capability. Stated plainly so you can decide:

- **Not notarized, self-signed.** Official builds are signed with a
  self-signed identity on the maintainer's Mac, not an Apple Developer ID,
  so Gatekeeper blocks the first launch and you approve it manually
  (Open Anyway). Updates are verified with a separate Sparkle EdDSA
  signature before installing. A build you compile yourself is ad-hoc or
  signed with your own local identity and cannot produce official updates.
- **Unsandboxed, with agent tools.** Utilix is not sandboxed. The optional
  AI chat can call tools on your Mac, including reading files, listing
  directories, capturing screen text, running shell commands, and running
  AppleScript. Destructive tools (shell, AppleScript, emptying Trash)
  always require explicit approval, clipboard/snippet reads ask first
  because their results go to your AI provider, and each tool's autonomy
  (Always/Ask/Never) is configurable in Settings → AI. A deletion denylist
  guards shell commands, but there is no read-path allowlist: an approved
  tool call can read what your user account can read. Review approval
  cards, and set tools you do not want to Never.
- **Automatic updates, no opt-out.** New versions download, verify,
  install, and relaunch silently. There is currently no setting to disable
  this or to pin a version; that is a known limitation, disclosed here
  rather than hidden in code.
- **API key storage.** Keys you add for AI chat are stored encrypted
  (AES-GCM) in a local SQLite database under Application Support. They are
  **not** stored in the macOS Keychain. The encryption key material is
  derived from a sidecar file next to the database plus data compiled into
  the app, and the source is public, so treat this as protection against
  casual snooping and accidental sharing of the database file, not against
  an attacker who already has your user account or your unlocked Mac. Use
  provider keys with spend limits, and revoke a key at the provider if you
  think it leaked. Moving the key-encryption key into the Keychain is
  planned; until it ships, this paragraph is the accurate description.
- **Provider probing.** When you paste an API key, Utilix may test it
  against a small number of known provider endpoints to detect which
  provider it belongs to. If that matters to you, add keys only for
  providers you intend to use.
- **Web AI sessions.** Web AI keeps persistent signed-in sessions for the
  provider sites you visit, like a browser profile. There is no
  sign-out-everywhere button yet; sign out on each site, or clear app data,
  to end sessions.
- **Synthetic paste.** Picking a clipboard item or snippet pastes it
  into the app you came from by posting a synthetic Cmd+V keystroke.
  That needs the event-post access macOS lists under Accessibility.
  Utilix checks before posting: without the access, or while Secure
  Input is on (password fields, secure keyboard entry), it copies only
  and tells you, and it never posts into a secure field. The picked
  item stays on your clipboard either way, so a manual Cmd+V always
  works. Option+click or Option+Enter copies without pasting.
- **Privacy.** Utilix is local-first: clipboard history, snippets, notes,
  and preferences stay on your Mac unless you use AI chat, Translate, or
  Web AI, which send what you give them to the provider you chose. By
  default the app also sends one anonymous usage pulse a day (random
  install ID, app version, Mac type; only a hash is stored server-side).
  Turn it off in Settings, About, Privacy. See the README privacy section.

## Secrets in this repository

No release signing keys, update keys, or tokens live in this repo, and CI
runs a gitleaks scan to keep it that way. If you find a credential in the
source or history, report it privately as above and treat it as
compromised.
