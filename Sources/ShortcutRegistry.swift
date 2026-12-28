import Cocoa
import Carbon.HIToolbox

// MARK: - Every shortcut the app owns
//
// Plan and rationale: audit/13-dynamic-shortcuts.md.
//
// Before this file the app had three kinds of shortcut: a dynamic table for
// palette commands (bound by nobody by default), four on/off booleans whose
// combos were written into AppDelegate registration calls, and a hardcoded
// twelve-key Window Snap table in WindowSnapManager. So "the user can change it"
// was true of the family nobody used by default and false of every key a user
// actually presses.
//
// Now one definition list owns every combo: the palette summon, the utility
// keys, the snap family, the Focus bridge and every palette command. Defaults
// ship for the entries worth pressing and are chosen against the combos Apple
// documents as macOS-owned (MacOSReservedShortcuts); per-command entries stay
// unbound because 55 defaults would claim half the keyboard.
//
// Established method, credited: the registry + override model follows
// sindresorhus/KeyboardShortcuts' `Name` + `initial:` design (their README also
// argues against shipping defaults at all — the owner's call to ship them is
// recorded in the plan, with the mitigations that make it honest).

/// Who owns an entry: the page its row is drawn on, and nothing else.
///
/// There is no "nowhere" owner (audit/14, section 2 rule 4): an owner is either
/// a utility, or one of the app-surface pages the app actually has (Command
/// Palette, Popover, AI, About). The old `.command` ("Commands With No
/// Utility") and `.system` buckets are gone: every command that used to sit in
/// them now belongs to the utility it is a feature of.
enum ShortcutOwner: Hashable {
    case palette
    case utility(UtilitySection)
    case popover
    case ai
    case about

    /// The Settings page this owner's rows are drawn on.
    var title: String {
        switch self {
        case .palette: return "Command Palette"
        case .utility(let section): return section.settingsTitle
        case .popover: return "Popover"
        case .ai: return "AI"
        case .about: return "About"
        }
    }

    /// Order used wherever owners are listed: the summon, then utilities in
    /// catalog order, then the app-surface pages.
    var sortIndex: Int {
        switch self {
        case .palette: return 0
        case .utility(let section):
            return 1 + (UtilitySection.displayOrder.firstIndex(of: section) ?? UtilitySection.displayOrder.count)
        case .popover: return 100
        case .ai: return 101
        case .about: return 102
        }
    }

    /// True for the pages that are not a utility. Kept explicit so the
    /// registrar and the tests can ask "is this a utility?" without pattern
    /// matching in five places.
    var utilitySection: UtilitySection? {
        if case .utility(let section) = self { return section }
        return nil
    }
}

/// One shortcut, as declared. `defaultCombo` is the only place a shipped combo
/// is written; nothing outside this list may name a key.
struct ShortcutDefinition: Equatable {
    let id: String
    let title: String
    let owner: ShortcutOwner
    /// Nil = deliberately unbound out of the box (every palette command).
    let defaultCombo: PaletteHotkey?
    /// SF Symbol for the row. Commands pass their own; everything else falls
    /// back to what it belongs to.
    var icon: String? = nil
    /// A consequence worth stating on the row (a default that collides with
    /// something, or that also types a character). Shown verbatim, never a
    /// hidden trade-off.
    var note: String? = nil
    /// An id in `ShortcutPrerequisites.satisfied` this entry needs before it can
    /// mean anything. Such an entry is not registered until it is satisfied:
    /// a key that captures input and does nothing is worse than no key.
    var requires: String? = nil

    var rowIcon: String {
        if let icon { return icon }
        switch owner {
        case .palette: return "command.square.fill"
        case .utility(let section): return section.symbolName
        case .popover: return "menubar.rectangle"
        case .ai: return "sparkles"
        case .about: return "exclamationmark.bubble"
        }
    }
}

/// What a row can honestly say about its key.
enum ShortcutStatus: Equatable {
    /// Registered and firing.
    case active
    /// Switched off by the user (the old per-utility toggles).
    case off
    /// No combo: the user cleared it, or it ships unbound.
    case unbound
    /// Waiting on something else existing first (see `requires`).
    case waiting(String)
    /// Another app (or another instance of ours) already owns this combo.
    case taken
    /// Carbon refused the registration for some other reason.
    case failed(Int32)

    var isRegistered: Bool { self == .active }
}

/// A user's changes for one entry. Three distinct states, which is why a plain
/// combo dictionary is not enough: `enabled == false` is the off switch,
/// `cleared` is "unbound on purpose, never fall back to the default", and
/// `combo == nil` with neither set is simply "use the shipped default".
struct ShortcutOverride: Codable, Equatable {
    var combo: PaletteHotkey? = nil
    var cleared: Bool = false
    var enabled: Bool = true
}

/// A definition plus the user's changes plus the resulting key.
struct ResolvedShortcut: Equatable {
    let definition: ShortcutDefinition
    let combo: PaletteHotkey?
    /// Pre-registration status; a registration pass may downgrade it to
    /// `.taken` / `.failed`, and the row shows whatever the last pass said.
    let status: ShortcutStatus
    /// True when the combo is the shipped default (the row offers no "Reset").
    let isDefault: Bool

    var isBound: Bool { combo != nil && status.isRegistered }
}

// MARK: - Store

/// Persistence for user changes. One key, JSON, so the whole table rides the
/// existing Back Up / Restore export and survives Reset (a key a user chose is
/// a choice, not data: see the plan, section L).
enum ShortcutStore {
    static let key = "utilix.shortcuts.v2"
    static let defaultsVersionKey = "utilix.shortcuts.defaultsVersion"
    /// Bumped on every save. The registry keys its built table off this, so a
    /// change rebuilds the map exactly once and every other reader (settings
    /// rows included) reuses it.
    private(set) static var version = 0
    /// Bumped only when the shipped defaults change, so a future default can be
    /// offered to an existing install instead of applied under it.
    static let defaultsVersion = 1

    static func load(defaults: UserDefaults = .standard) -> [String: ShortcutOverride] {
        guard let data = defaults.data(forKey: key),
              let table = try? JSONDecoder().decode([String: ShortcutOverride].self, from: data) else {
            return [:]
        }
        return table
    }

    static func save(_ table: [String: ShortcutOverride], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(table) else { return }
        defaults.set(data, forKey: key)
        defaults.set(defaultsVersion, forKey: defaultsVersionKey)
        version &+= 1
    }
}

// MARK: - Prerequisites

/// Entries that need something else to exist first. Checked OFF the main
/// thread (the check runs a subprocess) and the answer triggers exactly one
/// re-registration when it lands, so the registration path itself never blocks
/// on a process spawn.
final class ShortcutPrerequisites: ObservableObject {
    static let shared = ShortcutPrerequisites()

    static let focusToggle = "shortcuts.focusToggle"

    /// Sent after `satisfied` changes, so the registrar runs one more pass.
    static let changedNotification = Notification.Name("UtilixShortcutPrerequisitesChanged")

    @Published private(set) var satisfied: Set<String> = []
    private var refreshInFlight = false

    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let focus = SystemToggles.focusShortcutExists()
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshInFlight = false
                let next: Set<String> = focus ? [Self.focusToggle] : []
                guard next != self.satisfied else { return }
                self.satisfied = next
                NotificationCenter.default.post(name: Self.changedNotification, object: nil)
            }
        }
    }
}

// MARK: - Shipped defaults

/// The combos the app ships, written down once (audit/14, section 4).
///
/// Two kinds, and only the second is computed:
///
/// - **Pinned keys.** Every default that shipped before this plan, plus the
///   per-function keys whose letters were chosen by hand because they are worth
///   remembering (⌃⌥⇧C is Copy Last Shot, so Clipboard's key is elsewhere).
/// - **Allocated keys.** One key per utility page that would otherwise own
///   none, plus the Popover and AI entries. These follow a rule instead of a
///   hand-written letter, so adding a utility cannot silently re-point a key
///   that already shipped.
///
/// The family is `⌃⌥⇧`, falling back to `⌃⌥`. Both type no character on any
/// layout (only bare `⌥` does), so a shipped default can never shadow text, and
/// neither family is on the macOS-owned list from `audit/13` section E.
enum ShortcutDefaults {
    /// Primary family for allocated keys.
    static let modifiers = UInt32(controlKey | optionKey | shiftKey)
    /// Overflow family, used once the primary family has no free key left.
    static let overflowModifiers = UInt32(controlKey | optionKey)

    /// The combos that shipped before this plan, as a table: the palette
    /// summon, the three utility keys, the Focus bridge and the snap family.
    /// The allocator avoids these, and the recorder's warning list reads them.
    static var fixedCombos: [PaletteHotkey] {
        var combos: [PaletteHotkey] = [
            .default,
            PaletteHotkey(keyCode: Int(kVK_ANSI_X), modifiers: UInt32(optionKey)),
            PaletteHotkey(keyCode: Int(kVK_ANSI_T), modifiers: UInt32(optionKey)),
            PaletteHotkey(keyCode: Int(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey)),
            PaletteHotkey(keyCode: Int(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey)),
        ]
        for action in SnapAction.allCases {
            if let key = action.carbonKey {
                combos.append(PaletteHotkey(keyCode: Int(key.keyCode), modifiers: key.modifiers))
            }
        }
        return combos
    }

    /// The allocated keys, in a fixed request order: the two app-surface
    /// entries first, then one per utility page that would otherwise own none,
    /// in catalog order. Because the order is fixed, a page added later cannot
    /// move a key that already shipped.
    static let allocatedCombos: [String: PaletteHotkey] = {
        var requests: [(id: String, name: String)] = [
            (ShortcutRegistry.popoverToggleID, "Show Menu Bar Popover"),
            (ShortcutRegistry.aiChatID, "Open AI Chat"),
        ]
        for section in UtilitySection.displayOrder where !sectionsWithKeys.contains(section) {
            // A destructive command never holds a key ("empty_trash"): the page
            // is the one that stays empty, on purpose.
            guard CommandHotkeys.isBindable(section.paletteUtilityID) else { continue }
            requests.append((ShortcutRegistry.commandID(section.paletteUtilityID), section.settingsTitle))
        }
        let taken = Set((fixedCombos + Array(pinned.values)).map(DefaultComboAllocator.identity))
        let allocated = DefaultComboAllocator.allocate(requests.map { $0.name }, avoiding: taken)
        var out: [String: PaletteHotkey] = [:]
        for request in requests {
            if let combo = allocated[request.name] { out[request.id] = combo }
        }
        return out
    }()

    /// Sections that own at least one key without the allocator: the three
    /// utility keys, the snap family, the Focus bridge, and every page a pinned
    /// per-function key lands on.
    static var sectionsWithKeys: Set<UtilitySection> {
        var sections: Set<UtilitySection> = [.macVision, .translate, .screenshot, .windowSnap, .systemMonitor]
        for id in pinned.keys {
            if let section = ShortcutRegistry.owner(forCommandID: id)?.utilitySection {
                sections.insert(section)
            }
        }
        return sections
    }

    /// Hand-picked, on top of everything that shipped before this plan.
    static let pinned: [String: PaletteHotkey] = [
        // Dev Tools' six text tools.
        "dev_format_json": .init(keyCode: Int(kVK_ANSI_J), modifiers: modifiers),
        "dev_hash": .init(keyCode: Int(kVK_ANSI_H), modifiers: modifiers),
        "dev_uuid": .init(keyCode: Int(kVK_ANSI_U), modifiers: modifiers),
        "dev_jwt": .init(keyCode: Int(kVK_ANSI_D), modifiers: modifiers),
        "dev_base64": .init(keyCode: Int(kVK_ANSI_B), modifiers: modifiers),
        "dev_totp": .init(keyCode: Int(kVK_ANSI_K), modifiers: modifiers),
        // Screenshot's five other capture shapes.
        "capture_window": .init(keyCode: Int(kVK_ANSI_W), modifiers: modifiers),
        "capture_full": .init(keyCode: Int(kVK_ANSI_F), modifiers: modifiers),
        "scroll_capture": .init(keyCode: Int(kVK_ANSI_L), modifiers: modifiers),
        "annotate_last": .init(keyCode: Int(kVK_ANSI_A), modifiers: modifiers),
        "copy_last_shot": .init(keyCode: Int(kVK_ANSI_C), modifiers: modifiers),
        // Translate's other three modes.
        "translate_clipboard": .init(keyCode: Int(kVK_ANSI_T), modifiers: modifiers),
        "summarize_clipboard": .init(keyCode: Int(kVK_ANSI_S), modifiers: modifiers),
        "polish_clipboard": .init(keyCode: Int(kVK_ANSI_P), modifiers: modifiers),
        // The timer, and snap-centre (which never had a hotkey entry before).
        "pomodoro_toggle": .init(keyCode: Int(kVK_ANSI_O), modifiers: modifiers),
        "snap_center": .init(keyCode: Int(kVK_ANSI_M), modifiers: modifiers),
    ]
}

/// Allocates the computed defaults: `⌃⌥⇧` first, `⌃⌥` once it fills up, and
/// within a family the first free letter of the entry's own name (so "Keep
/// Awake" wants K), then the rest of the alphabet, then the digits.
///
/// Deterministic by construction: same request order in, same keys out, which
/// is what stops a future addition from moving a key somebody already learned.
/// The letters come from the same translator the keycap labels use, so this is
/// the real layout's alphabet rather than a US-layout assumption.
///
/// Credited method: the "first free mnemonic key" rule is how
/// sindresorhus/KeyboardShortcuts' examples and Raycast's hotkey pickers behave;
/// the family cascade is ours, because `audit/13` section D rules out any combo
/// that types a character.
enum DefaultComboAllocator {
    private static let keysByLabel: [String: Int] = {
        var map: [String: Int] = [:]
        for code in 0...127 {
            let label = PaletteHotkey.keyLabel(for: code).lowercased()
            guard label.count == 1,
                  let first = label.first, first.isLetter || first.isNumber else { continue }
            if map[label] == nil { map[label] = code }
        }
        return map
    }()

    static func identity(_ combo: PaletteHotkey) -> String {
        "\(combo.keyCode)-\(combo.modifiers)"
    }

    /// The letter and digit keycodes of this layout, in a stable order.
    private static let orderedKeyCodes: [Int] = {
        let labels = Array(keysByLabel.keys)
        let letters = labels.filter { $0.first!.isLetter }.sorted()
        let digits = labels.filter { $0.first!.isNumber }.sorted()
        return (letters + digits).compactMap { keysByLabel[$0] }
    }()

    /// The candidate keys for one name inside one family: its own letters in
    /// order first, then everything else.
    private static func candidates(for name: String, modifiers: UInt32) -> [PaletteHotkey] {
        let own = name.lowercased().filter { $0.isLetter || $0.isNumber }.map(String.init)
        var codes: [Int] = []
        for label in own {
            if let code = keysByLabel[label], !codes.contains(code) { codes.append(code) }
        }
        for code in orderedKeyCodes where !codes.contains(code) { codes.append(code) }
        return codes.map { PaletteHotkey(keyCode: $0, modifiers: modifiers) }
    }

    /// Allocates one key per request, in order.
    static func allocate(_ requests: [String], avoiding taken: Set<String>) -> [String: PaletteHotkey] {
        var used = taken
        var out: [String: PaletteHotkey] = [:]
        for name in requests {
            let candidates = candidates(for: name, modifiers: ShortcutDefaults.modifiers)
                + candidates(for: name, modifiers: ShortcutDefaults.overflowModifiers)
            guard let pick = candidates.first(where: { !used.contains(identity($0)) }) else { continue }
            used.insert(identity(pick))
            out[name] = pick
        }
        return out
    }
}

// MARK: - Row notes

/// The one non-obvious cost of a combo, written from measurement rather than
/// memory. Only used where the cost is real on this machine.
enum ShortcutNotes {
    /// A global ⌥ key shadows the character that key types: the registered
    /// hotkey consumes the event before the text field ever sees it. Built from
    /// `PaletteHotkey.typedCharacter`, so on a layout where nothing is typed the
    /// note simply does not exist rather than lying about a character.
    static func typingShadow(_ label: String, keyCode: Int, modifiers: UInt32) -> String? {
        guard let typed = PaletteHotkey.typedCharacter(keyCode: keyCode, modifiers: modifiers) else {
            return nil
        }
        return "\(label) also types “\(typed)” in text fields while this key is active. "
            + "Record another combo if you need that character."
    }
}

// MARK: - Registry

enum ShortcutRegistry {
    static let paletteSummonID = "palette.summon"
    static let macVisionID = "macVision.capture"
    static let translateID = "translate.selection"
    static let screenshotID = "screenshot.region"
    static let focusToggleID = "system.focusToggle"
    static let popoverToggleID = "popover.toggle"
    static let aiChatID = "ai.chat"

    static func snapID(_ action: SnapAction) -> String { "snap.\(action.rawValue)" }
    static func commandID(_ commandID: String) -> String { "command.\(commandID)" }

    /// The three utility keys, by id, for the facades in Utilities.
    static let utilityKeyIDs = [macVisionID, translateID, screenshotID]

    /// Command ids whose action is already covered by a registry entry, and the
    /// entry that covers it. They stay palette commands and stop being shortcut
    /// entries, so a page cannot show two rows for one action (audit/14 §5).
    ///
    /// The migration rewrites a legacy binding of one of these ids onto the
    /// entry that covers it, so a key somebody recorded before this change
    /// keeps working instead of going quietly dead.
    static let duplicateActionIDs: [String: String] = [
        "snap_left": snapID(.leftHalf),
        "snap_right": snapID(.rightHalf),
        "snap_maximize": snapID(.maximize),
        "snap_restore": snapID(.restore),
        "capture_region": screenshotID,
        "translate_selection": translateID,
        "mac_vision_capture": macVisionID,
        // Runs the same action as the Focus entry, which ships the key.
        "toggle_focus": focusToggleID,
    ]

    /// The last built table, with the revision it was built at. The Shortcuts
    /// tab renders ~80 rows and every utility page asks for its own slice, so
    /// without this the whole table (including the command catalog) was rebuilt
    /// on each body pass (plan R: resolve once per change, not per view).
    private static var cached: (version: Int, definitions: [ShortcutDefinition])?

    /// Main-thread-only cache; off-main callers build fresh rather than touch it.
    static func definitions(utilities: Utilities) -> [ShortcutDefinition] {
        guard Thread.isMainThread else { return buildDefinitions(utilities: utilities) }
        if let cached, cached.version == ShortcutStore.version { return cached.definitions }
        let built = buildDefinitions(utilities: utilities)
        cached = (ShortcutStore.version, built)
        return built
    }

    /// Which page a palette command's row belongs on, or nil when it belongs to
    /// no page at all (a bug, and a test fails on it). One table, shared with
    /// the utility pages and the picker, so a command cannot be claimed twice.
    static func owner(forCommandID commandID: String) -> ShortcutOwner? {
        // The command that opens a utility's own pane belongs to that utility.
        if let section = UtilitySection.allCases.first(where: { $0.paletteUtilityID == commandID }) {
            return .utility(section)
        }
        if let section = PaletteCommand.utilitySection(for: commandID) {
            return .utility(section)
        }
        switch commandID {
        case "dev_format_json", "dev_hash", "dev_uuid", "dev_jwt", "dev_base64", "dev_totp":
            // Dev Tools' own text tools: they are functions of that utility.
            return .utility(.devTools)
        case "toggle_dark_mode", "toggle_desktop_icons", "toggle_hidden_files", "sleep_display":
            // The macOS toggles the palette already files under "System".
            return .utility(.systemMonitor)
        case "report_bug":
            // The one command with no utility: it is the app's bug reporter and
            // its button lives on About, so that is where its row would be.
            return .about
        default:
            return nil
        }
    }

    /// Every default this plan added, as (id, combo): the pinned per-function
    /// keys and the allocated ones. The recorder's warning list is built from
    /// this, so it can never drift from what ships (a hand-written list would).
    static func addedDefaultCombos() -> [(String, PaletteHotkey)] {
        var out: [(String, PaletteHotkey)] = ShortcutDefaults.pinned.map { ($0.key, $0.value) }
        for (id, combo) in ShortcutDefaults.allocatedCombos { out.append((id, combo)) }
        return out
    }

    /// Every shortcut, in a stable order (the registrar assigns Carbon ids off
    /// this order, and registration is always unregister-all-then-register, so a
    /// table that grows or shrinks can never re-point a live id).
    private static func buildDefinitions(utilities: Utilities) -> [ShortcutDefinition] {
        var defs: [ShortcutDefinition] = [
            ShortcutDefinition(
                id: paletteSummonID,
                title: "Show Command Palette",
                owner: .palette,
                defaultCombo: .default,
                note: "Spotlight owns ⌘Space on most Macs. If the palette will not open, free it in System Settings → Keyboard → Shortcuts, or record another combo here."),
            ShortcutDefinition(
                id: macVisionID,
                title: "Mac Vision OCR",
                owner: .utility(.macVision),
                defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_X), modifiers: UInt32(optionKey)),
                icon: "doc.text.viewfinder",
                note: ShortcutNotes.typingShadow("⌥X", keyCode: Int(kVK_ANSI_X),
                                                modifiers: UInt32(optionKey))),
            ShortcutDefinition(
                id: translateID,
                title: "Translate Selection",
                owner: .utility(.translate),
                defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_T), modifiers: UInt32(optionKey)),
                icon: "character.bubble",
                note: ShortcutNotes.typingShadow("⌥T", keyCode: Int(kVK_ANSI_T),
                                                modifiers: UInt32(optionKey))),
            ShortcutDefinition(
                id: screenshotID,
                title: "Screenshot Region",
                owner: .utility(.screenshot),
                defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey)),
                icon: "camera.viewfinder",
                note: "macOS keeps its own ⇧⌘3 / ⇧⌘4 / ⇧⌘5; this one opens Utilix's region capture."),
            ShortcutDefinition(
                id: focusToggleID,
                title: "Toggle Focus",
                // The macOS toggles' page: same utility as the dark-mode and
                // Finder toggles it sits with (audit/14 §4).
                owner: .utility(.systemMonitor),
                defaultCombo: PaletteHotkey(keyCode: Int(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey)),
                icon: "moon.zzz.fill",
                note: "Runs the macOS Shortcuts shortcut named “Toggle Focus”.",
                requires: ShortcutPrerequisites.focusToggle),
        ]

        // Window Snap: the family that used to be hardcoded in WindowSnapManager.
        for action in SnapAction.allCases {
            guard let key = action.carbonKey else { continue }
            defs.append(ShortcutDefinition(
                id: snapID(action),
                title: "Snap \(action.title)",
                owner: .utility(.windowSnap),
                defaultCombo: PaletteHotkey(keyCode: Int(key.keyCode), modifiers: key.modifiers)))
        }

        // Palette commands: the same entry shape as everything else. Ownership
        // comes from the one table above, the shipped key from the pinned table
        // or the allocator, and a duplicate action never becomes an entry at all
        // (audit/14 §5), so no page can show two rows for one action.
        let commands = PaletteCommand.allCommands(from: utilities).filter {
            CommandHotkeys.isBindable($0.id) && duplicateActionIDs[$0.id] == nil
        }
        for cmd in commands {
            guard let owner = owner(forCommandID: cmd.id) else { continue }
            defs.append(ShortcutDefinition(
                id: commandID(cmd.id),
                title: cmd.title,
                owner: owner,
                defaultCombo: ShortcutDefaults.pinned[cmd.id] ?? ShortcutDefaults.allocatedCombos[commandID(cmd.id)],
                icon: cmd.icon))
        }

        // The two app-surface entries (owner's call, 2026-09-25). Both actions
        // are new: the popover toggle, and the AI chat, which lives inside the
        // palette rather than in a window of its own.
        defs.append(ShortcutDefinition(
            id: popoverToggleID,
            title: "Show Menu Bar Popover",
            owner: .popover,
            defaultCombo: ShortcutDefaults.allocatedCombos[popoverToggleID],
            icon: "menubar.rectangle"))
        defs.append(ShortcutDefinition(
            id: aiChatID,
            title: "Open AI Chat",
            owner: .ai,
            defaultCombo: ShortcutDefaults.allocatedCombos[aiChatID],
            icon: "sparkles"))

        return defs
    }

    // MARK: - Grouping and search (pure, testable)

    /// The entries one page draws: its own keys, and only the ones that have a
    /// key. A cleared key is drawn by the page too, as a record button, so the
    /// rule is "ships a key, or the user has touched the entry" (audit/14 §2).
    static func entries(for owner: ShortcutOwner,
                        resolved: [ResolvedShortcut],
                        overrides: [String: ShortcutOverride] = ShortcutStore.load()) -> [ResolvedShortcut] {
        resolved.filter { $0.definition.owner == owner && isRenderable($0, overrides: overrides) }
    }

    /// Whether a row is drawn at all (audit/14 §2): an entry that ships a key
    /// always draws one, and a key the user added draws one while it holds a
    /// key. An entry that ships nothing and holds nothing draws nothing, which
    /// is how the empty prompts the owner objected to stop existing.
    ///
    /// Two consequences worth stating: clearing a shipped key keeps its row (as
    /// a record button), and clearing an added key removes its row, which is how
    /// an added key is undone.
    static func isRenderable(_ entry: ResolvedShortcut,
                             overrides: [String: ShortcutOverride]) -> Bool {
        if entry.definition.defaultCombo != nil { return true }
        return overrides[entry.definition.id]?.combo != nil
    }

    /// Search across the map. A query matches the title, the owner's name, or
    /// either combo (so "⌃⌥S" and "ctrl" both find the screenshot key), so 70
    /// rows stay usable without knowing which page a key lives on.
    static func filtered(_ resolved: [ResolvedShortcut], query: String) -> [ResolvedShortcut] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return resolved }
        return resolved.filter { entry in
            var haystack = [entry.definition.title.lowercased(),
                            entry.definition.owner.title.lowercased()]
            if let combo = entry.combo { haystack.append(combo.displayString.lowercased()) }
            if let fallback = entry.definition.defaultCombo {
                haystack.append(fallback.displayString.lowercased())
            }
            return haystack.contains { $0.contains(needle) }
        }
    }

    /// One definition by id, for callers that need to know the shipped default
    /// (storing a default as an override would freeze it against a future one).
    static func definition(id: String, utilities: Utilities) -> ShortcutDefinition? {
        definitions(utilities: utilities).first { $0.id == id }
    }

    /// Definitions with the user's changes applied.
    static func resolve(_ definitions: [ShortcutDefinition],
                        overrides: [String: ShortcutOverride],
                        satisfied: Set<String>) -> [ResolvedShortcut] {
        definitions.map { definition in
            let override = overrides[definition.id]
            let enabled = override?.enabled ?? true
            let isDefault: Bool
            let combo: PaletteHotkey?
            if let override {
                if override.cleared {
                    combo = nil
                    isDefault = false
                } else if let chosen = override.combo {
                    combo = chosen
                    isDefault = false
                } else {
                    combo = definition.defaultCombo
                    isDefault = true
                }
            } else {
                combo = definition.defaultCombo
                isDefault = true
            }

            let status: ShortcutStatus
            if let requires = definition.requires, !satisfied.contains(requires) {
                status = .waiting(requires)
            } else if !enabled {
                status = .off
            } else if combo == nil {
                status = .unbound
            } else {
                status = .active
            }
            return ResolvedShortcut(definition: definition, combo: combo,
                                    status: status, isDefault: isDefault)
        }
    }

    /// The whole table for the current state, the one call registration and the
    /// UI both make.
    static func resolvedAll(utilities: Utilities,
                            overrides: [String: ShortcutOverride] = ShortcutStore.load(),
                            satisfied: Set<String> = ShortcutPrerequisites.shared.satisfied) -> [ResolvedShortcut] {
        resolve(definitions(utilities: utilities), overrides: overrides, satisfied: satisfied)
    }

    /// One entry's resolved combo, for the facades and the status item tooltip.
    static func resolvedCombo(_ id: String,
                              overrides: [String: ShortcutOverride] = ShortcutStore.load()) -> PaletteHotkey? {
        guard let override = overrides[id] else { return nil }
        if override.cleared { return nil }
        return override.combo
    }
}

// MARK: - What macOS already owns

/// Combos Apple documents as system shortcuts (support.apple.com/en-us/102650,
/// updated Sep 2026), so a default never collides and a recorded combo can be
/// warned about by name instead of failing silently.
///
/// Two entries here are the reason the obvious default for the palette summon
/// is not usable: any Mac with more than one input source owns both ⌃Space and
/// ⌃⌥Space. Media keys, the Globe/Fn family and Caps Lock cannot be expressed as
/// keycode + modifiers and are covered by the recorder's own refusals.
enum MacOSReservedShortcuts {
    struct Entry {
        let label: String
        let keyCode: Int
        let modifiers: UInt32
    }

    static let all: [Entry] = [
        Entry(label: "Spotlight", keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey)),
        Entry(label: "Finder search", keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey | optionKey)),
        Entry(label: "Character Viewer", keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey | controlKey)),
        Entry(label: "select the previous input source", keyCode: Int(kVK_Space), modifiers: UInt32(controlKey)),
        Entry(label: "select the next input source", keyCode: Int(kVK_Space), modifiers: UInt32(controlKey | optionKey)),
        Entry(label: "ask Siri about the active window", keyCode: Int(kVK_Space), modifiers: UInt32(cmdKey | shiftKey)),

        Entry(label: "Mission Control", keyCode: Int(kVK_UpArrow), modifiers: UInt32(controlKey)),
        Entry(label: "show all windows of the front app", keyCode: Int(kVK_DownArrow), modifiers: UInt32(controlKey)),
        Entry(label: "move left a space", keyCode: Int(kVK_LeftArrow), modifiers: UInt32(controlKey)),
        Entry(label: "move right a space", keyCode: Int(kVK_RightArrow), modifiers: UInt32(controlKey)),

        Entry(label: "screenshot", keyCode: Int(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey)),
        Entry(label: "screenshot selection", keyCode: Int(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey)),
        Entry(label: "screenshot and recording options", keyCode: Int(kVK_ANSI_5), modifiers: UInt32(cmdKey | shiftKey)),
        Entry(label: "ask Siri about the selected area", keyCode: Int(kVK_ANSI_6), modifiers: UInt32(cmdKey | shiftKey)),

        Entry(label: "switch apps", keyCode: Int(kVK_Tab), modifiers: UInt32(cmdKey)),
        Entry(label: "cycle windows of the app", keyCode: Int(kVK_ANSI_Grave), modifiers: UInt32(cmdKey)),
        Entry(label: "force quit", keyCode: Int(kVK_Escape), modifiers: UInt32(cmdKey | optionKey)),
        Entry(label: "lock the screen", keyCode: Int(kVK_ANSI_Q), modifiers: UInt32(cmdKey | controlKey)),
        Entry(label: "log out", keyCode: Int(kVK_ANSI_Q), modifiers: UInt32(cmdKey | shiftKey)),
        Entry(label: "full screen", keyCode: Int(kVK_ANSI_F), modifiers: UInt32(cmdKey | controlKey)),

        // Keyboard-focus family (⌃F2…⌃F8), enabled per user in System Settings.
        Entry(label: "move focus to the menu bar", keyCode: Int(kVK_F2), modifiers: UInt32(controlKey)),
        Entry(label: "move focus to the Dock", keyCode: Int(kVK_F3), modifiers: UInt32(controlKey)),
        Entry(label: "move focus to the active window", keyCode: Int(kVK_F4), modifiers: UInt32(controlKey)),
        Entry(label: "move focus to the toolbar", keyCode: Int(kVK_F5), modifiers: UInt32(controlKey)),
        Entry(label: "move focus to the floating window", keyCode: Int(kVK_F6), modifiers: UInt32(controlKey)),
        Entry(label: "move focus to a window panel", keyCode: Int(kVK_F7), modifiers: UInt32(controlKey)),
        Entry(label: "change how Tab moves focus", keyCode: Int(kVK_F8), modifiers: UInt32(controlKey)),
    ]

    /// What macOS uses this combo for, if anything.
    static func owner(keyCode: Int, modifiers: UInt32) -> String? {
        all.first { $0.keyCode == keyCode && $0.modifiers == modifiers }?.label
    }

    /// True when a shipped default collides with the system. Used by a test so a
    /// future default cannot be added without noticing.
    static func collidesWithSystem(_ combo: PaletteHotkey) -> String? {
        owner(keyCode: combo.keyCode, modifiers: combo.modifiers)
    }
}

// MARK: - One-time migration

/// Moves the pre-registry storage onto the override model exactly once.
///
/// The mapping is deliberate: a toggle that was OFF becomes an explicit
/// `enabled: false` (not "use the default"), because the user turning a key off
/// must never be undone by a later default. A stored palette combo keeps its
/// value: a default change must never move a key someone is used to.
enum ShortcutMigration {
    static let doneKey = "utilix.shortcuts.migrated"

    /// The pre-registry storage. Read once, then deleted in the same pass.
    ///
    /// Not on `PersistenceService.retiredKeys` on purpose: that purge runs at
    /// launch and can land before this migration for an install that has never
    /// seen the new version, which would delete the very keys there are still
    /// keys to read. Retiring them here means the order is always read-then-remove.
    static let legacyKeys = [
        "macVisionShortcutEnabled", "translateShortcutEnabled",
        "screenshotShortcutEnabled", "windowSnapShortcutEnabled",
        "utilix.commandHotkeys", PaletteHotkey.userDefaultsKey,
    ]

    @discardableResult
    static func runIfNeeded(defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return false }

        var overrides: [String: ShortcutOverride] = [:]

        // Only an EXPLICIT choice migrates. A legacy key that was never written
        // means this install never had that toggle, and the absence of an
        // override already means "take the shipped default": inventing one from
        // a fallback would silently disarm a default on a fresh install.
        func migrateToggle(_ id: String, _ legacyKey: String) {
            guard let enabled = defaults.object(forKey: legacyKey) as? Bool, !enabled else { return }
            overrides[id] = ShortcutOverride(combo: nil, cleared: false, enabled: false)
        }

        migrateToggle(ShortcutRegistry.macVisionID, "macVisionShortcutEnabled")
        migrateToggle(ShortcutRegistry.translateID, "translateShortcutEnabled")
        migrateToggle(ShortcutRegistry.screenshotID, "screenshotShortcutEnabled")

        // The snap family's single toggle: off becomes an explicit off for every
        // member, so nobody's disabled family comes back on.
        if let snapEnabled = defaults.object(forKey: "windowSnapShortcutEnabled") as? Bool, !snapEnabled {
            for action in SnapAction.allCases where action.carbonKey != nil {
                overrides[ShortcutRegistry.snapID(action)] = ShortcutOverride(combo: nil, cleared: false, enabled: false)
            }
        }

        // A stored palette combo wins over the shipped default.
        if let data = defaults.data(forKey: PaletteHotkey.userDefaultsKey),
           let stored = try? JSONDecoder().decode(PaletteHotkey.self, from: data),
           PaletteHotkey.validationError(keyCode: stored.keyCode, modifiers: stored.modifiers) == nil,
           stored != .default {
            overrides[ShortcutRegistry.paletteSummonID] =
                ShortcutOverride(combo: stored, cleared: false, enabled: true)
        }

        // The old command table. Ids are preserved verbatim, except where a
        // duplicate action means another entry already covers it: the binding
        // moves onto that entry (`duplicateActionIDs`), so a key recorded before
        // this change keeps firing instead of going dead behind an id that is no
        // longer an entry. A toggle-off already written onto the same entry is
        // left alone: its `enabled` is kept, only the combo is set.
        for (commandID, binding) in CommandHotkeys.load(defaults: defaults) {
            let id = ShortcutRegistry.duplicateActionIDs[commandID]
                ?? ShortcutRegistry.commandID(commandID)
            var override = overrides[id] ?? ShortcutOverride()
            override.combo = PaletteHotkey(keyCode: binding.keyCode, modifiers: binding.modifiers)
            override.cleared = false
            overrides[id] = override
        }

        var merged = ShortcutStore.load(defaults: defaults)
        for (id, override) in overrides { merged[id] = override }
        ShortcutStore.save(merged, defaults: defaults)
        // Everything above has been read and carried over; the old storage goes
        // so no install keeps a dead setting the audit would report.
        for key in legacyKeys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: doneKey)
        return true
    }
}
