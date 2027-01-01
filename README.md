<p align="center">
  <img src="Sources/Resources/UtilixAppIcon.png" alt="Utilix icon" width="128">
</p>

<h1 align="center">Utilix</h1>

<p align="center">
  A lightweight macOS menu-bar app: one command palette for 25+ everyday
  utilities, from clipboard history and OCR to window snap and AI chat.
</p>

<p align="center">
  <a href="https://github.com/bunnysayzz/utilix/actions/workflows/ci.yml"><img src="https://github.com/bunnysayzz/utilix/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/bunnysayzz/utilix/releases/latest"><img src="https://img.shields.io/github/v/release/bunnysayzz/utilix" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Universal-Apple%20Silicon%20%2B%20Intel-blue" alt="Universal: Apple Silicon and Intel">
  <a href="LICENSE.md"><img src="https://img.shields.io/badge/source--available-PolyForm%20Noncommercial-orange" alt="Source-available: PolyForm Noncommercial"></a>
</p>

Utilix bundles everyday utilities into one place: a ⌘Space command
palette, a menu-bar dropdown, and a right-click status menu, with Web AI
built in (no API key needed), optional API chat (bring your own key), and
automatic updates.

This repository holds the app source, the documentation, and the releases.
Utilix is **source-available**, not OSI open source: see
[License](#license) below.

## Download

**[Download the latest release](https://github.com/bunnysayzz/utilix/releases/latest)**

- **Requires macOS 13 or later.**
- One **Universal** build for Apple Silicon and Intel Macs.
- Each release ships a `.dmg` plus an Install Guide PDF beside it.

### Install

1. Download the latest `.dmg` from the
   [latest release](https://github.com/bunnysayzz/utilix/releases/latest).
2. Open the `.dmg` and drag Utilix to `Applications`.
3. Double-click Utilix. macOS blocks the first launch ("Not Opened")
   because Utilix is directly distributed and not notarized: click **Done**
   (not Move to Bin), open **System Settings → Privacy & Security**, click
   **Open Anyway** next to the Utilix notice, launch again, confirm
   **Open Anyway**, and approve with Touch ID or password. One time only.
4. Full walkthrough with screenshots: [`docs/install.md`](docs/install.md).

Updates are automatic and silent: new versions download, verify by
signature (Sparkle EdDSA), install, and relaunch on their own. There is
currently no opt-out toggle; see [`SECURITY.md`](SECURITY.md).

## Features

- Command Palette (⌘Space): search commands, apps, and settings from anywhere
- Keep Awake: prevent system sleep on demand (10 min / 30 min / 1 hour / forever)
- Clipboard History: track and reuse clipboard entries (text, images, files, links).
  Picking an entry pastes it into the app you came from; Option+click or
  Option+Enter copies only
- Snippets: save reusable text and image snippets, expandable while typing.
  Picking a snippet pastes it (tokens like {date} and {cursor} resolved);
  Option+click copies only
- QR Generator: create QR codes quickly (text, URL, Wi-Fi, vCard, events) + scan
- File Compressor: compress images and PDFs from the menu bar
- Batch Rename: rename files by pattern, with undo
- Temp Note: jot down quick temporary notes
- Auto Typing: type clipboard content automatically, with adjustable speed
- Emoji: search and copy from 386 symbols
- Mac Vision (OCR): capture text from the screen anywhere on macOS (⌥X)
- Translate: translate, polish, and summarize text (⌥T)
- Window Snap: tile windows into halves and thirds (⌃⌥ arrow keys)
- Calendar Meetings: upcoming meetings with one-click join links (opt-in)
- Pomodoro: focus timer with menu-bar countdown
- GIF Recorder: silent short screen captures
- Dev Tools: format and transform text (JSON, Base64, URL, cases, hashes)
- Color Picker: pick and track screen colors
- Battery Health, Network Monitor, Public IP, Speed Test
- Default Browser, Empty Trash, Desktop Switch (clickable glowing edges to
  switch macOS desktops; enable explicitly, needs Accessibility)
- AI Chat: optional assistant with tools (bring your own API key)
- Web AI: ChatGPT, Gemini, Grok & more inside the app, no API key needed

Almost everything is on out of the box. Only Calendar stays opt-in (so macOS
never prompts for calendar access uninvited).

## Screenshots

![Command palette with utilities](assets/screenshots/palette.png)

*The ⌘Space command palette: search commands, apps, and settings from anywhere.*

![AI chat](assets/screenshots/ai-chat.png)

*AI chat with tools, using your own API key.*

![Web AI, provider sites in-app, no API key](assets/screenshots/web-ai.png)

*Web AI: provider sites inside the app, no API key needed.*

![Menu-bar dropdown](assets/screenshots/popover.png)

*The menu-bar dropdown with the everyday utilities.*

![Preferences](assets/screenshots/preferences.png)

*Preferences: utilities, shortcuts, permissions, and AI settings in one place.*

## Permissions

Nothing is asked at launch. Each permission appears the first time its
feature runs: Accessibility (window snap, snippets, shortcuts, auto-typing,
Desktop Switch, and pasting a picked clipboard item or snippet back into
the app you came from, which posts a synthetic Cmd+V), Screen Recording
(Mac Vision OCR, GIF recording),
Calendars (opt-in), Notifications, and Full Disk Access (manual, via the
in-app Fix button). Manage everything in Settings → Permissions. See
[`docs/permissions.md`](docs/permissions.md).

## Privacy, honestly

Utilix is local-first. Clipboard history, snippets, notes, and preferences
are stored on your Mac and are not sent anywhere by themselves.

Data does leave your Mac when you use the AI features, because that is what
they are: AI chat and Translate send what you type or select (and, only
after you approve the tool call, tool results such as clipboard content) to
the provider you configured, using your own API key. Web AI loads the
provider websites you choose to visit inside the app, with persistent
sessions, like a browser. If you never open those features, nothing is sent
to any AI provider. The update check contacts GitHub for `appcast.xml`.

One more thing leaves your Mac by default: once a day the app sends an
anonymous usage pulse (a random install ID, the app version, and your Mac
type) so installs and active users can be counted. The server stores only a
hash of the ID, never the ID itself, and never your IP address or any of
your content. Turn it off any time in Settings, About, Privacy. Sending
feedback from inside the app also includes that same random ID, only when
you press Send.

API keys are stored encrypted (AES-GCM) in a local database on your Mac.
They are **not** stored in the macOS Keychain. What that does and does not
protect against is spelled out in [`SECURITY.md`](SECURITY.md).

## Build from source

You need a Mac with **full Xcode** installed and selected
(`xcode-select -p` should point inside Xcode.app). The Command Line Tools
alone cannot build Utilix: SwiftUI's macro-backed property wrappers need
the SwiftUIMacros plugin that ships with Xcode.

```bash
git clone https://github.com/bunnysayzz/utilix.git
cd utilix
swift build
swift run utilix-tests   # self-contained test suite, no XCTest needed
```

To package a runnable test app (ad-hoc signed):

```bash
UTILIX_ALLOW_ADHOC=1 ./scripts/package_release.sh <version>
```

Ad-hoc builds need the right-click → Open dance and fresh permission
grants, because macOS ties grants to the signing identity. For a stable
local identity across rebuilds, run `./setup-signing.sh` once; it creates a
self-signed certificate in your login keychain.

Official releases are built and signed on the maintainer's Mac only, by
design: the signing identity and the Sparkle update key never leave that
machine, so a build from this source cannot produce an official update.
That is intentional, not a missing CI step. See
[`RELEASING.md`](RELEASING.md).

## License

Utilix is source-available under the
[PolyForm Noncommercial License 1.0.0](LICENSE.md). In plain words: use,
study, modify, and share it for noncommercial purposes (personal, hobby,
study, research; charities and schools included), keeping the license
notices. Any commercial use needs prior written permission from the
maintainer: open an issue or contact the maintainer through GitHub.

Dependencies (Sparkle, Yams, ZIPFoundation) stay under their own licenses;
see [`THIRD_PARTY_LICENSES`](THIRD_PARTY_LICENSES).

## Trademark

The PolyForm license grants no rights to the name "Utilix" or the Utilix
icon. If you fork or redistribute a modified build, rename the app, use
your own icon, and point it at your own update feed. Do not ship a build
that presents itself as the official Utilix or that polls the official
`appcast.xml`.

## Contributing and support

- Code and docs contributions: read [`CONTRIBUTING.md`](CONTRIBUTING.md).
- Bugs and feature requests: use the issue templates, or the bug icon in
  the app.
- Security reports: see [`SECURITY.md`](SECURITY.md). Please do not file
  vulnerabilities as public issues.
- Docs: [`docs/`](docs/), starting at
  [`docs/getting-started.md`](docs/getting-started.md).
