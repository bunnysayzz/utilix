import Foundation
import SwiftUI

// MARK: - What's New (per-version release notes data)
// Pure content model (Foundation-only, unit-tested): version → short bullet
// list shown in Settings → About's "What's new" card. Silent updates open
// nothing: no banner, no palette auto-open, no notification. The release
// script still stamps one `case` per version below (UpdateCenter falls back
// to these bullets when the feed carries no notes).

/// One What's New bullet: SF Symbol + one-line text (kept ≤ ~60 chars so
/// the banner never wraps past two lines at 200-400pt widths).
struct WhatsNewEntry: Equatable {
    let icon: String
    let text: String
}

enum WhatsNew {
    /// Public Releases page (banner's Release Notes button + fallback).
    static func releaseURL(for version: String) -> URL? {
        URL(string: "https://github.com/bunnysayzz/utilix/releases/tag/v\(version)")
    }

    /// Banner title. Fresh installs (never seen any version) get the
    /// welcome variant; updates get the versioned one.
    static func title(for version: String, isFreshInstall: Bool) -> String {
        isFreshInstall ? "Welcome to Utilix" : "What's New in \(version)"
    }

    /// Bullets for a version. Known versions carry hand-written highlights
    /// (from the release commits); unknown/future versions fall back to the
    /// short feature tour so the banner is never empty.
    static func items(for version: String, isFreshInstall: Bool = false) -> [WhatsNewEntry] {
        if isFreshInstall { return welcomeTour }
        switch version {
        case "1.0.01":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "In-app updates live in Settings → About"),
                WhatsNewEntry(icon: "calendar", text: "Calendar meetings glance with one-click join"),
                WhatsNewEntry(icon: "sparkles", text: "70+ AI providers with fast parallel key detection"),
            ]
        case "1.0.02":
            return [
                WhatsNewEntry(icon: "list.bullet", text: "Right-click menu rebuilt native, no more flicker"),
                WhatsNewEntry(icon: "xmark.circle", text: "Dismisses on outside click, Esc, or second right-click"),
            ]
        case "1.0.03":
            return [
                WhatsNewEntry(icon: "checkmark.seal", text: "Update validation fixed, installs work again"),
            ]
        case "1.0.04":
            return [
                WhatsNewEntry(icon: "list.bullet", text: "Status menu centers under the icon"),
                WhatsNewEntry(icon: "minus", text: "Separator lines between every menu group"),
            ]
        case "1.0.06":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Settings and passwords are backed up before updates"),
                WhatsNewEntry(icon: "sparkles", text: "AI notes are now on by default, no setup needed"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Updates recover automatically if something goes wrong"),
            ]
        case "1.0.07":
            return [
                WhatsNewEntry(icon: "doc.on.doc", text: "Tap a clipboard item to copy it"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Pasting only works in editable fields"),
            ]
        case "1.0.08":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Updates now live in Settings > About"),
                WhatsNewEntry(icon: "checkmark.circle", text: "No more stray backup files in Downloads"),
            ]
        case "1.0.09":
            return [
                WhatsNewEntry(icon: "list.bullet", text: "Status menu now opens centered under the icon"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Update checks now live in one place in About"),
                WhatsNewEntry(icon: "sparkles", text: "About shows the latest release notes"),
            ]
        case "1.0.10":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Check for Updates starts the check at once"),
            ]
        case "1.0.11":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Install updates with one click"),
                WhatsNewEntry(icon: "doc.on.doc", text: "Clipboard history: cleaner rows and pins"),
                WhatsNewEntry(icon: "lock.shield", text: "Saved passwords stay protected"),
            ]
        case "1.0.12":
            return [
                WhatsNewEntry(icon: "calendar", text: "7-day calendar glance with countdowns"),
                WhatsNewEntry(icon: "character.bubble", text: "Translate: formality picker and glossary"),
                WhatsNewEntry(icon: "face.smiling", text: "Emoji recents and favorites"),
            ]
        case "1.0.13":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "New encrypted vault keeps your secrets safe"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Install updates with a single press"),
                WhatsNewEntry(icon: "paintpalette", text: "Palette opens on its own after an update"),
            ]
        case "1.0.14":
            return [
                WhatsNewEntry(icon: "character.bubble", text: "Chat with AI right from your menu bar"),
                WhatsNewEntry(icon: "list.bullet", text: "Switch between chat services in one click"),
                WhatsNewEntry(icon: "lock.shield", text: "Add your keys in the new Settings section"),
            ]
        case "1.0.15":
            return [
                WhatsNewEntry(icon: "bolt", text: "Chats open faster with warm loading"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "New icon rail keeps chat tools handy"),
                WhatsNewEntry(icon: "xmark.circle", text: "Cancel a message right from its icon"),
            ]
        case "1.0.16":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Security checks stay in the WebChat window"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Fixed pages getting stuck on Loading"),
                WhatsNewEntry(icon: "star", text: "Add your own custom sites to WebChat"),
            ]
        case "1.0.17":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Updates retry on their own if they fail"),
                WhatsNewEntry(icon: "info.circle", text: "Background updates now report their result"),
            ]
        case "1.0.18":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Permission checks now run silently"),
                WhatsNewEntry(icon: "info.circle", text: "About window buttons and notes fixed"),
            ]
        case "1.0.19":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Updates install and relaunch on their own"),
                WhatsNewEntry(icon: "bolt", text: "No more manual quit before an update"),
            ]
        case "1.0.20":
            return [
                WhatsNewEntry(icon: "checkmark.circle", text: "Chat pages now confirm content loaded before showing"),
                WhatsNewEntry(icon: "xmark.circle", text: "Stopped chat loads clear the placeholder right away"),
            ]
        case "1.0.21":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Stay signed in through updates and quitting"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Downloads now save to your Mac, not as raw text"),
                WhatsNewEntry(icon: "sparkle", text: "No more flicker while using WebChat"),
            ]
        case "1.0.22":
            return [
                WhatsNewEntry(icon: "character.bubble", text: "Sign in right inside the chat panel"),
                WhatsNewEntry(icon: "bolt", text: "The plus button no longer flickers"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Chat adapts to your zoom level"),
            ]
        case "1.0.23":
            return [
                WhatsNewEntry(icon: "keyboard", text: "Choose your own shortcut to open Utilix"),
                WhatsNewEntry(icon: "list.bullet", text: "Menu bar items jump straight to the tool"),
                WhatsNewEntry(icon: "lock.shield", text: "Imports no longer wipe your data"),
            ]
        case "1.0.24":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Web chat downloads now save to your Mac"),
                WhatsNewEntry(icon: "doc.on.doc", text: "New done card with a Share button"),
                WhatsNewEntry(icon: "text.cursor", text: "Save dialogs suggest a name for you"),
            ]
        case "1.0.25":
            return [
                WhatsNewEntry(icon: "character.bubble", text: "Send feedback without leaving the app"),
                WhatsNewEntry(icon: "checkmark.seal", text: "Your reports stay anonymous"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Open your issue on GitHub after sending"),
            ]
        case "1.0.26":
            return [
                WhatsNewEntry(icon: "checkmark.circle", text: "Check Again confirms you are up to date"),
                WhatsNewEntry(icon: "character.bubble", text: "New bug button makes sending feedback easier"),
                WhatsNewEntry(icon: "info.circle", text: "About window shows updates in one popover"),
            ]
        case "1.0.27":
            return [
                WhatsNewEntry(icon: "doc.on.doc", text: "Smoother scrolling in clipboard history"),
                WhatsNewEntry(icon: "bolt", text: "Faster clipboard search results"),
            ]
        case "1.0.28":
            return [
                WhatsNewEntry(icon: "calendar", text: "Country holidays in a rolling week strip"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Updates now install themselves"),
                WhatsNewEntry(icon: "power", text: "Start Utilix automatically at login"),
            ]
        case "1.0.29":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "New downloads open in a ready-to-use window"),
                WhatsNewEntry(icon: "doc.on.doc", text: "Drag the app to Applications to install"),
            ]
        case "1.0.30":
            return [
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Desktop Switch works on every screen"),
                WhatsNewEntry(icon: "paintpalette", text: "Palette opens on launch when enabled"),
                WhatsNewEntry(icon: "lock.shield", text: "Permissions asked only when you need them"),
            ]
        case "1.0.31":
            return [
                WhatsNewEntry(icon: "power", text: "Desktop Switch is now off by default"),
                WhatsNewEntry(icon: "lock.shield", text: "Permissions tab now shows live status"),
                WhatsNewEntry(icon: "camera.viewfinder", text: "Screen OCR is sharper and cancels cleanly"),
            ]
        case "1.0.32":
            return [
                WhatsNewEntry(icon: "character.bubble", text: "Web chat is on by default for new installs"),
            ]
        case "1.0.33":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Screen recording asks once per launch"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Denying no longer looks like empty selection"),
                WhatsNewEntry(icon: "gearshape", text: "Clear steps after you deny access"),
            ]
        case "1.0.34":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Menus now open over fullscreen apps"),
                WhatsNewEntry(icon: "doc.on.doc", text: "New install guide PDF with fresh screenshots"),
            ]
        case "1.0.35":
            return [
                WhatsNewEntry(icon: "gearshape", text: "Settings swiping no longer opens Spaces"),
                WhatsNewEntry(icon: "bolt", text: "Bring-here summon works as expected"),
            ]
        case "1.0.37":
            return [
                WhatsNewEntry(icon: "gearshape", text: "Settings opens right from a full screen app"),
            ]
        case "1.0.38":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Anonymous daily count, off in Settings"),
                WhatsNewEntry(icon: "info.circle", text: "No personal info is ever sent"),
            ]
        case "1.0.39":
            return [
                WhatsNewEntry(icon: "list.bullet", text: "Settings sidebar is grouped into clear sections"),
                WhatsNewEntry(icon: "gearshape", text: "General items now live in their family tabs"),
            ]
        case "1.0.40":
            return [
                WhatsNewEntry(icon: "list.bullet", text: "Right-click files in Finder for quick actions"),
                WhatsNewEntry(icon: "camera.viewfinder", text: "Capture, mark up and pin anything on screen"),
                WhatsNewEntry(icon: "doc.on.doc", text: "Merge, split and rotate PDFs with ease"),
            ]
        case "1.0.41":
            return [
                WhatsNewEntry(icon: "camera.viewfinder", text: "Screenshots no longer crash the app"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Downloads show which version you get"),
            ]
        case "1.0.42":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "itch.io downloads come as a DMG, not a zip"),
                WhatsNewEntry(icon: "doc.on.doc", text: "The PDF guide is its own download file"),
            ]
        case "1.0.43":
            return [
                WhatsNewEntry(icon: "camera.viewfinder", text: "Take window, full, delayed, or repeat screenshots"),
                WhatsNewEntry(icon: "keyboard", text: "Give any command its own keyboard shortcut"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Drag a window to the screen edge to snap it"),
            ]
        case "1.0.44":
            return [
                WhatsNewEntry(icon: "keyboard", text: "Unassigned rows no longer show Command-Space"),
            ]
        case "1.0.45":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Scroll capture now has a panel with Stop and Discard"),
                WhatsNewEntry(icon: "camera.viewfinder", text: "Window shots now save the window you pick"),
                WhatsNewEntry(icon: "doc.on.doc", text: "Two shots in the same second are both kept"),
            ]
        case "1.0.46":
            return [
                WhatsNewEntry(icon: "camera.viewfinder", text: "Area picker shows what it will capture"),
                WhatsNewEntry(icon: "paintpalette", text: "Annotator adds a select tool and undo history"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "Long page captures scroll for you"),
            ]
        case "1.0.47":
            return [
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Zoom now goes up to 200 percent"),
                WhatsNewEntry(icon: "doc.on.doc", text: "Duplicating items works in more places"),
                WhatsNewEntry(icon: "gearshape", text: "Hidden settings now open normally"),
            ]
        case "1.0.48":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "Utilix no longer collects anonymous usage counts"),
                WhatsNewEntry(icon: "gearshape", text: "Settings opens where you click and closes the same way"),
                WhatsNewEntry(icon: "camera.viewfinder", text: "Drag the handle, release to keep the scrolling capture"),
            ]
        case "1.0.49":
            return [
                WhatsNewEntry(icon: "doc.on.doc", text: "Copy text straight out of a clipboard image"),
                WhatsNewEntry(icon: "face.smiling", text: "Emoji picker covers all Unicode and skin tones"),
                WhatsNewEntry(icon: "timer", text: "Pomodoro timers run in cycles with long breaks"),
            ]
        case "1.0.50":
            return [
                WhatsNewEntry(icon: "face.smiling", text: "Emoji search no longer crashes the app"),
            ]
        case "1.0.52":
            return [
                WhatsNewEntry(icon: "sparkle", text: "Small fixes to keep Utilix running smoothly"),
            ]
        case "1.0.53":
            return [
                WhatsNewEntry(icon: "camera.viewfinder", text: "Screenshots no longer leave fullscreen apps"),
                WhatsNewEntry(icon: "minus", text: "Utilix now lives in the menu bar only"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Your app stays in front after a capture"),
            ]
        case "1.0.54":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Pages now scroll for you, no dragging a handle"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Multi-Snap now shows on the overlay"),
            ]
        case "1.0.55":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Scrolling capture scrolls for you"),
            ]
        case "1.0.56":
            return [
                WhatsNewEntry(icon: "eyedropper", text: "Selecting an area works on your first drag"),
            ]
        case "1.0.57":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Scrolling works normally again"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "No longer grabs your whole screen"),
            ]
        case "1.0.58":
            return [
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Multi-Snap works on your screen again"),
                WhatsNewEntry(icon: "paintpalette", text: "Annotate editor fits its window"),
            ]
        case "1.0.59":
            return [
                WhatsNewEntry(icon: "camera.viewfinder", text: "Screenshots now save to your Screenshots folder"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Fullscreen apps stay fullscreen when Settings opens"),
                WhatsNewEntry(icon: "keyboard", text: "The shortcut recorder now catches the keys you press"),
            ]
        case "1.0.60":
            return [
                WhatsNewEntry(icon: "text.cursor", text: "Palette steps aside while you select text"),
                WhatsNewEntry(icon: "arrow.down.circle", text: "It returns when your selection is done"),
            ]
        case "1.0.61":
            return [
                WhatsNewEntry(icon: "gearshape", text: "Every utility now has its own settings page"),
                WhatsNewEntry(icon: "keyboard", text: "Shortcuts sit next to the utility they trigger"),
                WhatsNewEntry(icon: "list.bullet", text: "The shortcut map is now searchable"),
            ]
        case "1.0.62":
            return [
                WhatsNewEntry(icon: "keyboard", text: "Shortcuts now work on the page that uses them"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Shortcuts ready from first launch"),
            ]
        case "1.0.63":
            return [
                WhatsNewEntry(icon: "arrow.down.circle", text: "Web Chat downloads now save to your Downloads folder"),
                WhatsNewEntry(icon: "list.bullet", text: "QR and Batch Rename panes now have headers and buttons"),
                WhatsNewEntry(icon: "text.cursor", text: "Text sizes are now the same across all palette tools"),
            ]
        case "1.0.64":
            return [
                WhatsNewEntry(icon: "film", text: "GIF recorder gets capture controls and an editor"),
                WhatsNewEntry(icon: "paintpalette", text: "Annotation editor adds line, ellipse and highlight tools"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Window snap adds sixths and optional gaps"),
            ]
        case "1.0.65":
            return [
                WhatsNewEntry(icon: "gearshape", text: "Settings opens on your current desktop"),
                WhatsNewEntry(icon: "rectangle.split.2x1", text: "Snap preview shows only while dragging"),
            ]
        case "1.0.66":
            return [
                WhatsNewEntry(icon: "lock.shield", text: "The assistant cannot delete your files"),
                WhatsNewEntry(icon: "checkmark.circle", text: "Approval cards hide as soon as you click them"),
            ]
        case "1.0.68":
            return [
                WhatsNewEntry(icon: "sparkles", text: "Temporary notes appear immediately"),
            ]
        default:
            return featureTour
        }
    }

    /// True when this version carries hand-written notes (About renders the
    /// versioned popover); false → the generic tour (About labels the card
    /// "Highlights" instead of pretending they're version notes).
    /// Derived from items(), never a hardcoded list: release.sh stamps a
    /// new `case` into items() on every release but knows nothing about
    /// this function, so a list here would silently go stale (1.0.18 would
    /// have read "Highlights" despite real notes). Pure, unit-tested.
    static func hasNotes(for version: String) -> Bool {
        items(for: version) != featureTour
    }

    /// Fresh-install tour: the four things a new user should try first.
    static let welcomeTour: [WhatsNewEntry] = [
        WhatsNewEntry(icon: "command", text: "Press ⌘Space anywhere for the command palette"),
        WhatsNewEntry(icon: "calendar", text: "Calendar meetings with one-click join links"),
        WhatsNewEntry(icon: "sparkles", text: "Optional AI chat, bring your own API key"),
        WhatsNewEntry(icon: "rectangle.split.2x1", text: "Window Snap, Translate, Pomodoro and 20+ utilities"),
    ]

    /// Fallback tour for versions without hand-written notes.
    static let featureTour: [WhatsNewEntry] = [
        WhatsNewEntry(icon: "command", text: "Command palette (⌘Space) with 20+ utilities"),
        WhatsNewEntry(icon: "calendar", text: "Calendar meetings with one-click join"),
        WhatsNewEntry(icon: "sparkles", text: "Optional AI chat with your own API key"),
    ]
}
