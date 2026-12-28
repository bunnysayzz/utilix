import SwiftUI

// MARK: - One writer, one row, for every key the app owns
//
// Plan: audit/13-dynamic-shortcuts.md, sections I and J.
//
// Before this the app had two settings stores and two row components: a
// per-command table with its own recorder row, and four hardcoded toggle rows
// with the keycap typed into the label ("⌥X"), which is why changing a combo
// was impossible for the keys people actually press. Now every entry is drawn
// by `ShortcutRow` and written through `ShortcutSettingsStore`, so a row can
// never show something the registrar does not hold: the combo comes from the
// registry, the status comes from the last registration pass, and a write
// saves the store and asks for one re-registration.

extension PaletteCommand {
    /// Every bindable command that belongs on this utility's page: the command
    /// that opens its pane, plus its own action commands (snap, capture, OCR…).
    ///
    /// Ownership comes from `ShortcutRegistry.owner(forCommandID:)`, the same
    /// table the registry builds its entries from, so a page and the registry
    /// can never disagree about what belongs to it. Destructive ids are excluded
    /// here as well, so no surface can offer them.
    static func commands(for section: UtilitySection, utilities: Utilities) -> [PaletteCommand] {
        allCommands(from: utilities).filter { cmd in
            guard CommandHotkeys.isBindable(cmd.id) else { return false }
            return ShortcutRegistry.owner(forCommandID: cmd.id) == .utility(section)
        }
    }
}

/// The one place a shortcut change is written from a view.
final class ShortcutSettingsStore: ObservableObject {
    static let shared = ShortcutSettingsStore()

    /// Bumped on every write so rows re-read the resolved table.
    @Published private(set) var revision = 0
    /// Inline rejection reason (invalid, taken, or belonging to another entry).
    @Published private(set) var reject: [String: String] = [:]
    /// Amber non-blocking warning (macOS owns this, or a menu item uses it).
    @Published private(set) var warn: [String: String] = [:]

    /// The store the app writes to. The parameter exists so a test can write to
    /// its own suite instead of the user's real one.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The combo the table holds for one entry: what the rows show and what the
    /// registrar registers, with no cached mirror in between.
    static func storedCombo(_ id: String, defaults: UserDefaults = .standard) -> PaletteHotkey? {
        guard let override = ShortcutStore.load(defaults: defaults)[id], !override.cleared else {
            return nil
        }
        return override.combo
    }

    // MARK: Writing

    /// Records a combo. Refused, with a reason, when the combo belongs to
    /// something else: two entries firing on one key is the one state that must
    /// never exist, because the loser would be a key that silently does nothing.
    func setCombo(_ combo: PaletteHotkey, id: String, utilities: Utilities) {
        reject.removeValue(forKey: id)
        guard PaletteHotkey.validationError(keyCode: combo.keyCode,
                                            modifiers: combo.modifiers) == nil else { return }
        if combo == .default && id != ShortcutRegistry.paletteSummonID {
            reject[id] = "⌘Space opens the command palette. Record another key."
            return
        }
        if let owner = ShortcutRegistry.resolvedAll(utilities: utilities)
            .first(where: { $0.definition.id != id && $0.combo == combo }) {
            reject[id] = "\(owner.definition.title) already uses \(combo.displayString)."
            return
        }
        var table = ShortcutStore.load(defaults: defaults)
        var override = table[id] ?? ShortcutOverride()
        // The shipped default keeps no override: storing it would freeze
        // today's default against a future one.
        override.combo = combo == ShortcutRegistry.definition(id: id, utilities: utilities)?.defaultCombo ? nil : combo
        override.cleared = false
        override.enabled = true
        table[id] = override
        save(table)
    }

    /// Explicitly unbound: never re-armed by a later default or migration.
    func clear(id: String) {
        reject.removeValue(forKey: id)
        warn.removeValue(forKey: id)
        var table = ShortcutStore.load(defaults: defaults)
        var override = table[id] ?? ShortcutOverride()
        override.combo = nil
        override.cleared = true
        table[id] = override
        save(table)
    }

    /// Back to the shipped default (drops the entry's override entirely).
    func reset(id: String) {
        reject.removeValue(forKey: id)
        warn.removeValue(forKey: id)
        var table = ShortcutStore.load(defaults: defaults)
        table.removeValue(forKey: id)
        save(table)
    }

    /// The old per-key switch: paused entries stay remembered but unregistered.
    func setEnabled(_ enabled: Bool, id: String) {
        var table = ShortcutStore.load(defaults: defaults)
        var override = table[id] ?? ShortcutOverride()
        override.enabled = enabled
        table[id] = override
        save(table)
    }

    // MARK: Bulk

    /// Every entry back to what it shipped with.
    func resetAll() {
        reject.removeAll()
        warn.removeAll()
        save([:])
    }

    /// Unbind everything without forgetting which entries exist: each keeps its
    /// enabled state, none keeps a combo. The menu-bar icon is still a way in,
    /// so this can never strand the user.
    func clearAll() {
        reject.removeAll()
        warn.removeAll()
        var next: [String: ShortcutOverride] = [:]
        for (id, override) in ShortcutStore.load(defaults: defaults) {
            next[id] = ShortcutOverride(combo: nil, cleared: true, enabled: override.enabled)
        }
        save(next)
    }

    /// The same, for one owner (a utility's page resets only its own keys).
    func reset(ids: [String]) {
        var table = ShortcutStore.load(defaults: defaults)
        for id in ids {
            table.removeValue(forKey: id)
            reject.removeValue(forKey: id)
            warn.removeValue(forKey: id)
        }
        save(table)
    }

    func clear(ids: [String]) {
        var table = ShortcutStore.load(defaults: defaults)
        for id in ids {
            var override = table[id] ?? ShortcutOverride()
            override.combo = nil
            override.cleared = true
            table[id] = override
        }
        save(table)
    }

    // MARK: Recorder feedback

    func noteReject(id: String, reason: String) {
        reject[id] = reason
        warn.removeValue(forKey: id)
    }

    func noteWarn(id: String, warning: String?) {
        warn[id] = warning
        if warning == nil { reject.removeValue(forKey: id) }
    }

    private func save(_ table: [String: ShortcutOverride]) {
        ShortcutStore.save(table, defaults: defaults)
        revision &+= 1
        // One registration pass, everywhere: AppDelegate observes this.
        FeatureRouter.post(.shortcutSettingsChanged)
    }
}

// MARK: - Status copy

extension ShortcutStatus {
    /// Colour for the single explainer line a row can carry. There is no badge
    /// any more (audit/14 §3): a key drawn on the row means it is active, so
    /// printing "Active" was noise. These five states are the ones that earn a
    /// line of their own.
    var tint: Color {
        switch self {
        case .active: return UXStatus.active
        case .taken, .failed: return UXStatus.danger
        case .waiting: return UXStatus.warning
        case .off, .unbound: return Color(NSColor.secondaryLabelColor)
        }
    }

    var explainer: String? {
        switch self {
        case .active, .off, .unbound: return nil
        case .waiting(let what):
            return what == ShortcutPrerequisites.focusToggle
                ? "Needs a macOS Shortcuts shortcut named “Toggle Focus”. The key is left free until it exists."
                : "Waiting on something it needs first. The key is left free until then."
        case .taken:
            return "Another app already owns this combo, so Utilix left it alone. Record a different one."
        case .failed(let code):
            return "macOS refused the registration (\(code)). Record a different combo."
        }
    }
}

// MARK: - The row

/// One shortcut: its live combo, its registration truth, and the three things a
/// user can do to it. Used by the Shortcuts tab and by every utility page, so
/// the two can never describe the same key differently.
struct ShortcutRow: View {
    let entry: ResolvedShortcut
    /// The last registration pass's answer. Falls back to the resolved state
    /// (unbound / off / waiting) when the pass never considered the entry.
    let status: ShortcutStatus
    let isPausedByUtility: Bool
    @ObservedObject var utilities: Utilities
    @ObservedObject private var store = ShortcutSettingsStore.shared
    var scale: CGFloat = 1

    private var id: String { entry.definition.id }

    /// The master switch pauses every entry except the summon, so the row is
    /// disabled (and says why) exactly when its key cannot fire.
    private var isPausedByMasterSwitch: Bool {
        guard !utilities.shortcutsEnabled else { return false }
        if case .palette = entry.definition.owner { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PrefRow(
                icon: entry.definition.rowIcon,
                title: entry.definition.title,
                subtitle: nil,
                showsDivider: true,
                onTapLabel: { beginRecordingHint() }
            ) {
                // Two controls, always, and nothing else (audit/14 §3): the key,
                // and Clear. The key control shows the combo that fires; once
                // the key is cleared it is the record button, which is the only
                // way an empty key button can appear.
                HStack(spacing: UXSpacing.sm) {
                    HotkeyRecorder(
                        current: entry.combo,
                        onCommit: { store.setCombo($0, id: id, utilities: utilities) },
                        onReject: { store.noteReject(id: id, reason: $0) },
                        onWarn: { store.noteWarn(id: id, warning: $0) }
                    )
                    .frame(height: 24)
                    .help(shippedKeyHelp)
                    .accessibilityLabel("\(entry.definition.title) shortcut")

                    Button("Clear") { store.clear(id: id) }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundColor(entry.combo == nil
                                         ? Color(NSColor.tertiaryLabelColor)
                                         : UXColors.ember)
                        .disabled(entry.combo == nil)
                        .help(entry.combo == nil
                              ? "Already cleared. Click the record button to set a key."
                              : "Releases this key. The record button stays, so you can set another.")
                        .accessibilityLabel("Clear \(entry.definition.title) shortcut")
                }
            }

            if let reason = store.reject[id] {
                feedbackLine(reason, icon: "exclamationmark.circle.fill", tint: UXStatus.danger)
            } else if let warning = store.warn[id] {
                feedbackLine(warning, icon: "exclamationmark.triangle.fill", tint: UXStatus.warning)
            } else if let explainer = status.explainer {
                feedbackLine(explainer, icon: "info.circle", tint: status.tint)
            } else if let unlabeledKeyNote {
                feedbackLine(unlabeledKeyNote, icon: "keyboard.badge.ellipsis", tint: UXStatus.warning)
            } else if isPausedByMasterSwitch {
                feedbackLine("Global shortcuts are switched off, so this key is paused.",
                             icon: "pause.circle", tint: Color(NSColor.secondaryLabelColor))
            } else if entry.isDefault, entry.combo != nil, let note = entry.definition.note {
                // The one honest cost of this default, only while it is the
                // default: once the user records their own key the note is stale.
                feedbackLine(note, icon: "info.circle", tint: Color(NSColor.secondaryLabelColor))
            }
        }
        .disabled(isPausedByMasterSwitch)
        .opacity(isPausedByMasterSwitch ? 0.55 : 1)
    }

    /// A cleared key still says what shipped, so clearing a default is not a
    /// loss of information (audit/14 §3, consequence 1).
    private var shippedKeyHelp: String {
        let base = "Click, then press a shortcut. Escape cancels, Delete clears."
        guard entry.combo == nil, let shipped = entry.definition.defaultCombo else { return base }
        return base + " Shipped key: \(shipped.displayString)."
    }

    /// A layout that cannot produce a label for the stored keycode: rare, but
    /// without this the row shows "Key 42" and reads as a bug (plan Q).
    private var unlabeledKeyNote: String? {
        guard let combo = entry.combo,
              PaletteHotkey.keyLabel(for: combo.keyCode).hasPrefix("Key ") else { return nil }
        return "This keyboard layout has no label for that key, so the keycap shows a number instead. The key itself still fires."
    }

    /// The label tap does not record (the recorder owns that); it explains the
    /// one reason a key cannot fire right now instead of being a dead hit
    /// target.
    private func beginRecordingHint() {
        guard !utilities.shortcutsEnabled else { return }
        // The summon is never paused by the master switch, so it must not claim
        // to be either.
        if case .palette = entry.definition.owner { return }
        store.noteReject(id: id,
                         reason: "Global shortcuts are switched off, so this key cannot fire yet. Turn them on in General.")
    }

    private func feedbackLine(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11 * scale))
            .foregroundColor(tint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, UXSpacing.md)
    }
}

// No central map lives here any more. The Shortcuts tab, its grouped list and
// its search were deleted with the tab itself (audit/14 §6): a key is drawn on
// the page that owns it, and the bulk actions moved to General. What replaced
// the map's job of "where did that key go?" is the Utilities grid search,
// which finds a utility by name or by the combo it holds (§7).

/// The bulk actions the map used to own, now on General: every key back to what
/// it shipped with, or every key released. Both are the same writes the rows
/// make, so there is no second code path that could disagree with a row.
struct ShortcutBulkActions: View {
    @ObservedObject var utilities: Utilities
    @ObservedObject private var store = ShortcutSettingsStore.shared
    @State private var confirmingClearAll = false

    private var modifiedCount: Int {
        _ = store.revision
        return ShortcutStore.load().count
    }

    var body: some View {
        HStack(spacing: UXSpacing.sm) {
            Button("Reset all to defaults") { store.resetAll() }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(modifiedCount == 0)
                .help(modifiedCount == 0
                      ? "Every key is already at its shipped value."
                      : "Puts every key back to the value Utilix ships with.")
            Button("Clear all") { confirmingClearAll = true }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(modifiedCount == 0)
                .help("Releases every key. Every record button stays, and the menu-bar icon still opens Utilix.")
        }
        .confirmationDialog("Release every key?",
                            isPresented: $confirmingClearAll,
                            titleVisibility: .visible) {
            Button("Clear all keys", role: .destructive) { store.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every key is released, including ⌘Space, and each one turns into a record button you can set again. The menu-bar icon still opens Utilix.")
        }
    }
}
