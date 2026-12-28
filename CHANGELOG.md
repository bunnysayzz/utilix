# Changelog

All notable changes to Utilix are tracked here. Releases are cut from `main`
by tagging `v<version>`; see RELEASING.md for the full runbook.

## [Unreleased]

### Added
- New **Emoji** utility: a searchable, categorized emoji picker in the popover
  and the command palette (type to filter, click or ↩ to copy).
- New **Dev Tools** utility: format/validate JSON, Base64 and URL
  encode/decode, case and whitespace tools, character/word/line counts,
  MD5/SHA-1/SHA-256 hashes, and Unix timestamp conversion, acting on the
  clipboard or typed input with one-click copy of results.
- Product roadmap (ROADMAP.md) with the Phase A cut list and all waves.
- Clipboard entries are now rich items instead of bare strings: pin items so
  they stay on top and survive history trimming, automatic content type
  detection (link, email, color with live swatch, number, text) with kind
  icons and single-line previews in the popover and palette. Legacy
  string-only histories migrate transparently on first load.
- Standard macOS app menu: About, Settings… (⌘,), Hide Utilix (⌘H), Quit.
- Ranked palette search: matches are scored (exact > prefix > word-boundary
  substring > substring > subsequence) with typo tolerance, and commands
  remember usage count + recency so frequent actions float to the top.
- In-search converters in the palette: type "512 mb in gb", "100 c to f",
  "255 in hex", or "120 usd in eur" and hit ↩ to copy the answer. Covers
  data/length/mass/time/speed/volume/temperature, number bases, and currency
  with live rates (cached daily from a free endpoint) falling back to a
  clearly-labeled approximate snapshot when offline.
- Snippet expansion engine: snippets can carry an abbreviation (e.g. `;;email`)
  that expands to the snippet content in any app while you type, by
  backspacing the abbreviation and typing the content (never touches the
  clipboard). Plain-word abbreviations only expand at word boundaries;
  `;;`-style triggers expand anywhere. Per-app exclusions, a one-time
  Accessibility permission notice with a direct System Settings link, and a
  Settings card with status, exclude-current-app, and clear-exclusions.
- New **Color Picker** utility: system eyedropper samples any pixel on screen
  (no permission needed), live HEX/RGB readout with one-click copy, and a
  persistent recent-colors history shared across the popover, palette, and
  Settings.
- New **Pomodoro** utility: focus/break timer with a live progress ring,
  Start/Pause/Skip/Reset, configurable durations in Settings, a daily
  completed-session counter that resets each day, and completion
  notifications. The countdown is wall-clock based so sleep never drifts it.
- GitHub Actions CI: build and the full test suite run on every push and PR.
- Shared, CI-safe release packaging (`scripts/package_release.sh`) and a
  tag-driven release workflow that publishes the DMG as a GitHub release.
- Changelog and release runbook (RELEASING.md).

### Removed
- The redundant manual refresh button from the popover header. Live panels
  (battery, trash, network) already refresh themselves via their own monitors.
- Redundant per-pane refresh actions for battery, trash, and installed
  browsers; those values update live via their own monitors.
- The "More Apps" item from the status-item menu (self-promotion link).

### Fixed
- Clipboard text, pastes, QR contents, temp notes, and OCR screen text are no
  longer written to stdout. Log lines keep operation + type/count only.
- The "Set Up Cmd+Space for Utilix" alert now appears once per machine
  instead of on every launch while Spotlight owns Cmd+Space.
