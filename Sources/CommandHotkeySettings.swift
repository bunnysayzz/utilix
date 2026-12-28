import SwiftUI

// MARK: - Shortcuts, where the thing they trigger lives
//
// Plan: audit/14-shortcuts-on-their-utility.md.
//
// A utility's keys live on that utility's page and nowhere else. The Shortcuts
// tab is gone, so there is no second place a key could be described, and the
// only central surface left is General, which owns the master switch and the
// two bulk actions. Every row is the same `ShortcutRow` fed by the registry, so
// a key recorded here is the key the registrar registers.

/// A utility's shortcuts, on that utility's page: one row per key it owns,
/// however many that is (Screenshot draws six, Window Snap twelve).
struct UtilityShortcutSettingsSection: View {
    let section: UtilitySection
    @ObservedObject var utilities: Utilities
    @ObservedObject private var store = ShortcutSettingsStore.shared
    /// The add sheet is up. It owns its own choice, so cancelling writes nothing.
    @State private var showingAdd = false

    private var overrides: [String: ShortcutOverride] { ShortcutStore.load() }

    private var entries: [ResolvedShortcut] {
        _ = store.revision
        _ = utilities.shortcutRevision
        return ShortcutRegistry.entries(for: .utility(section),
                                        resolved: ShortcutRegistry.resolvedAll(utilities: utilities),
                                        overrides: overrides)
    }

    /// What the picker may offer: this utility's commands that hold no key and
    /// draw no row, minus the ones whose action another entry already covers
    /// (audit/14 §5, so a duplicate can never be offered back).
    private var addable: [PaletteCommand] {
        _ = store.revision
        let drawn = Set(entries.map { $0.definition.id })
        return PaletteCommand.commands(for: section, utilities: utilities).filter { cmd in
            if ShortcutRegistry.duplicateActionIDs[cmd.id] != nil { return false }
            return !drawn.contains(ShortcutRegistry.commandID(cmd.id))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            HStack(spacing: UXSpacing.sm) {
                Text("Shortcuts")
                    .font(.headline)
                Spacer(minLength: 0)
                // Never a suggestion: the user picks which command gets a key,
                // and then presses the key themselves.
                if !addable.isEmpty {
                    Button("+ Add a shortcut") { showingAdd = true }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Give one of \(section.settingsTitle)'s commands a key.")
                }
            }

            if !utilities.shortcutsEnabled {
                PrefCard {
                    PrefRow(
                        icon: "keyboard",
                        tint: UXStatus.warning,
                        title: "Global shortcuts are off",
                        subtitle: "Every key here is paused until they are switched back on",
                        onTapLabel: { openGeneral() }
                    ) {
                        Button("Open General") { openGeneral() }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            if entries.isEmpty {
                Text("\(section.settingsTitle) has no shortcuts of its own.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                PrefCard {
                    ForEach(entries, id: \.definition.id) { entry in
                        ShortcutRow(
                            entry: entry,
                            status: utilities.shortcutStatus[entry.definition.id] ?? entry.status,
                            isPausedByUtility: !utilities.isUtilityEnabled(section),
                            utilities: utilities)
                    }
                }
                .disabled(!utilities.shortcutsEnabled)
                .opacity(utilities.shortcutsEnabled ? 1 : 0.55)

                // Registration truth for the snap family: a conflict with
                // Rectangle/Magnet disables individuals, and this says how many
                // landed instead of leaving the rows to claim they all did.
                if section == .windowSnap, utilities.snapHotkeysExpected > 0 {
                    Text("\(utilities.snapHotkeysRegistered) of \(utilities.snapHotkeysExpected) snap keys registered. A key held by another app is listed above as taken.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddShortcutSheet(section: section, addable: addable, utilities: utilities) {
                showingAdd = false
            }
        }
    }

    private func openGeneral() {
        utilities.selectedPreferenceTab = .general
        utilities.selectedUtilityDetail = nil
    }
}

/// Picking which of a page's keyless commands gets a key, then pressing it.
///
/// Two steps on purpose: choose the command, then record. Nothing is written
/// until a combo is committed, so cancelling leaves no half-added row behind and
/// the picker can never invent a key for anybody.
struct AddShortcutSheet: View {
    let section: UtilitySection
    let addable: [PaletteCommand]
    @ObservedObject var utilities: Utilities
    let onClose: () -> Void
    @ObservedObject private var store = ShortcutSettingsStore.shared
    @State private var chosen: PaletteCommand? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: UXSpacing.md) {
            HStack {
                Text("Add a shortcut to \(section.settingsTitle)")
                    .font(.headline)
                Spacer(minLength: 0)
                if chosen != nil {
                    Button("Back") { chosen = nil }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundColor(UXColors.ember)
                }
            }

            if let command = chosen {
                recorder(for: command)
            } else {
                Text("Pick which command gets a key. Commands already holding one are not listed.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(addable) { command in
                            PrefRow(icon: command.icon,
                                    title: command.title,
                                    subtitle: command.subtitle,
                                    showsDivider: true,
                                    onTapLabel: { chosen = command }) {
                                EmptyView()
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { chosen = command }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Add a key for \(command.title)")
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(UXSpacing.xl)
        .frame(width: 400)
    }

    private func recorder(for command: PaletteCommand) -> some View {
        let id = ShortcutRegistry.commandID(command.id)
        return VStack(alignment: .leading, spacing: UXSpacing.sm) {
            Text("Press a key for “\(command.title)”")
                .font(.system(size: 13, weight: .medium))
            Text("Escape cancels. The key works system-wide, like every other Utilix shortcut.")
                .font(.caption)
                .foregroundColor(.secondary)
            HotkeyRecorder(
                current: nil,
                onCommit: { combo in
                    store.setCombo(combo, id: id, utilities: utilities)
                    onClose()
                },
                onReject: { store.noteReject(id: id, reason: $0) },
                onWarn: { store.noteWarn(id: id, warning: $0) }
            )
            .frame(height: 28)
            .accessibilityLabel("Key for \(command.title)")

            if let reason = store.reject[id] {
                Label(reason, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(UXStatus.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
