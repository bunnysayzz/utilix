# FAQ

## Is Utilix open-source?
Utilix is source-available, not OSI open source. The source is in this repo under the PolyForm Noncommercial License 1.0.0: personal and other noncommercial use is allowed, commercial use needs prior written permission. See `../LICENSE.md`.

## Where is my data stored?
Locally on your Mac (`~/Library/Application Support/Utilix`). Utilix is local-first: clipboard history, snippets, notes, and preferences stay on your Mac unless you use a feature that talks to a provider. AI chat, Translate, and Web AI send what you give them (and, with your approval, tool results such as clipboard content) to the provider you chose, using your own API key where applicable. API keys are stored encrypted in a local database, not in the macOS Keychain; see `../SECURITY.md`. Web AI loads provider websites you choose to visit, like using them in a browser.

## Does Utilix auto-update?
Yes — silently. New versions download, verify by signature, install, and relaunch on their own. After each update, the palette shows a What's New banner once. Or download any version from [GitHub Releases](https://github.com/bunnysayzz/utilix/releases).

## What permissions are required?
None at launch. Accessibility (snap, snippets, shortcuts, automation) and Screen Recording (OCR, GIF) are asked on first use; Calendars on first calendar open; Notifications on first delivery; Full Disk Access must be flipped manually (macOS offers no prompt). See `permissions.md`.

## Which utilities are on by default?
Everything except Calendar (opt-in so macOS never prompts uninvited) — clipboard, snippets, OCR, AI chat, shortcuts, and the rest. Desktop Switch shows its row but needs explicit enabling.

## How do I uninstall?
Quit Utilix, delete it from Applications, optionally remove preferences in `~/Library/Preferences` and data in `~/Library/Application Support/Utilix`.

## Keyboard shortcut conflicts?
⌘Space needs Spotlight's shortcut disabled first (System Settings → Keyboard → Shortcuts → Spotlight), the app shows a one-time guide. Utilix hotkeys (⌥X, ⌥T, ⌃⌥ set) are on by default; conflicting apps (Rectangle-style) degrade per-key, shown in Settings → Shortcuts. Disable any set there.
