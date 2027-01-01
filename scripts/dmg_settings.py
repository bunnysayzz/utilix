# dmgbuild settings for Utilix release DMGs — headless, zero Finder/AppleScript.
#
# Why this exists: Finder AppleScript view-setting verbs (`set bounds`,
# `set toolbar visible`, icon positions) silently no-op on this machine's
# macOS 26.6.2 (osascript exits 0, .DS_Store lands skeleton-only), which
# deterministically failed the create-dmg + freeze pipeline's own layout
# gate. dmgbuild writes the same .DS_Store records programmatically
# (ds_store + mac_alias), so no window ever opens during a release.
#
# Layout constants mirror scripts/package_release.sh: 920x440 window at
# (200,120), 128px icons, Utilix.app @(170,200), Applications @(490,200),
# dotted black-chrome background. scripts/verify_dmg_layout.py gates the
# output identically (builder-agnostic).
#
# Paths are repo-root-relative (release.sh runs from the root).

volume_name = "Utilix"
format = "UDZO"
filesystem = "HFS+"
size = None

files = ["build-release/dmg-stage/Utilix.app"]
symlinks = {"Applications": "/Applications"}

icon = "Sources/Resources/Utilix.icns"
background = "Sources/Resources/dmg-background.png"

# Empty on purpose: dotfiles are hidden by name in Finder, and
# dmgbuild's SetFile step fails on CI Macs where some of these
# paths do not exist in the mounted volume.
hide = []

icon_size = 128
text_size = 12
window_rect = ((200, 120), (920, 440))
icon_locations = {
    "Utilix.app": (170, 200),
    "Applications": (490, 200),
}

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
