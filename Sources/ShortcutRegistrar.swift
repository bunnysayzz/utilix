import Cocoa
import Carbon.HIToolbox

// MARK: - One registrar for every global key
//
// Plan: audit/13-dynamic-shortcuts.md, section H.
//
// Before this file the app registered hotkeys from three places with three
// Carbon id spaces: AppDelegate owned ids 2/3/4 (Mac Vision, Translate,
// Screenshot), 10-20 (Window Snap) and CommandHotkeys owned 21+ assigned over
// sorted command ids, while CommandPaletteController registered the summon with
// its own signature and its own handler. Each family also had its own idea of
// whether it was registered, so only the snap keys could report a conflict.
//
// Now one object takes the resolved registry table, unregisters everything, and
// registers what should be live in one pass, recording per-entry status. The
// ids are positional over the table (registration is always unregister-all then
// register, so a table that grows or shrinks can never re-point a live id), and
// one Carbon handler resolves the id back to a registry id instead of guessing
// a family from a numeric range.
//
// Registration is idempotent and cheap enough to run on every change: the
// callers are the launch, any shortcut write, the master switch, a utility
// being switched on or off, and the palette controller's first-activation
// retry.

final class ShortcutRegistrar {
    static let shared = ShortcutRegistrar()

    /// One signature for all of our hotkeys: the handler ignores anything else
    /// on the application event target, so another Carbon user cannot be
    /// mistaken for one of ours.
    static let signature: OSType = 0x5554_4C58 // "UTLX"

    /// Set once, by AppDelegate. Receives a registry id (`palette.summon`,
    /// `snap.leftHalf`, `command.keep_awake`, …).
    var action: ((String) -> Void)?

    /// Per-entry result of the last pass, for the Settings rows and the log.
    private(set) var statuses: [String: ShortcutStatus] = [:]

    /// Registry id → the Carbon id it was registered under, for the dispatcher.
    private var assigned: [UInt32: String] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    /// What each live entry actually holds, so a caller can ask "is this combo
    /// already registered?" instead of tearing the table down to find out.
    private(set) var combos: [String: PaletteHotkey] = [:]
    private var handler: EventHandlerRef?
    /// Last line written to the log, so an unchanged pass stays quiet.
    private var lastReport = ""

    /// Static hook: a Carbon event handler is a C function pointer and cannot
    /// capture `self`.
    private static var dispatch: ((UInt32) -> Void)?

    // MARK: - Seams

    /// The only place the system call lives, so a test can drive a pass without
    /// touching the machine's real hotkeys (and can make one fail on purpose to
    /// check what the row would say).
    static let systemRegister: (PaletteHotkey, UInt32) -> (OSStatus, EventHotKeyRef?) = { combo, carbonID in
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(combo.keyCode),
            combo.modifiers,
            EventHotKeyID(signature: ShortcutRegistrar.signature, id: carbonID),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return (status, ref)
    }

    var registerFn: (PaletteHotkey, UInt32) -> (OSStatus, EventHotKeyRef?) = ShortcutRegistrar.systemRegister
    var unregisterFn: (EventHotKeyRef) -> Void = { UnregisterEventHotKey($0) }

    /// Production uses `shared`. Tests build their own instance so they can
    /// inject `registerFn` without touching the machine's real hotkeys.
    init() {}

    // MARK: - One pass

    /// Registers what should be live right now and publishes the result.
    /// Main-thread only: it mutates `Utilities`' published status.
    func apply(utilities: Utilities) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.apply(utilities: utilities) }
            return
        }
        unregisterAll()

        let resolved = ShortcutRegistry.resolvedAll(utilities: utilities)
        var table: [String: ShortcutStatus] = [:]
        var registered = 0

        for (index, entry) in resolved.enumerated() {
            let id = entry.definition.id
            let carbonID = Self.carbonID(atIndex: index)
            guard shouldRegister(entry, utilities: utilities) else {
                // A key that is bound but gated (master switch off, or the
                // utility it belongs to is off) reads as off: reporting it
                // "active" would promise a key nothing actually holds.
                table[id] = entry.isBound ? .off : entry.status
                continue
            }
            if let combo = entry.combo {
                let outcome = register(combo, carbonID: carbonID, id: id)
                table[id] = outcome
                if outcome == .active {
                    registered += 1
                    combos[id] = combo
                }
            } else {
                table[id] = entry.status
            }
        }

        statuses = table
        utilities.shortcutStatus = table

        // Registration truth for the snap family, which Settings shows as
        // "7 of 12 registered" instead of a promise.
        let snapIDs = resolved.filter { $0.definition.id.hasPrefix("snap.") }.map { $0.definition.id }
        utilities.snapHotkeysExpected = snapIDs.count
        utilities.snapHotkeysRegistered = snapIDs.filter { table[$0] == .active }.count

        // One line per pass: which entries are live, and which could not be
        // claimed. This is the line a bug report needs, and it replaces the
        // console-only prints the three old registration paths emitted.
        let live = resolved.filter { $0.isBound }.count
        let names = table.filter { $0.value == .active }.keys.sorted().joined(separator: ",")
        let blocked = blockedIDs().map { "\($0.key)=\($0.value)" }.sorted()
        let report = "shortcuts registered \(registered)/\(live)"
            + " live: \(names.isEmpty ? "none" : names)"
            + (blocked.isEmpty ? "" : " blocked: " + blocked.joined(separator: ","))
        if report != lastReport {
            lastReport = report
            AppLog.append(report)
        }
    }

    /// The gate, in one place. A key is registered only when it can mean
    /// something: the master switch is on, the entry is bound, and the utility
    /// that owns it is enabled.
    func shouldRegister(_ entry: ResolvedShortcut, utilities: Utilities) -> Bool {
        guard entry.isBound else { return false }
        switch entry.definition.owner {
        case .palette:
            // Never gated by the global-shortcuts master switch: the summon is
            // how the app is reached at all (and the menu-bar icon is the only
            // other way in). It follows the palette on/off mode instead.
            return utilities.interfaceMode.isPaletteEnabled
        case .utility(let section):
            return utilities.shortcutsEnabled && utilities.isUtilityEnabled(section)
        case .popover, .ai, .about:
            // The app-surface pages: gated by the master switch only, since
            // none of them belongs to a utility that can be switched off.
            return utilities.shortcutsEnabled
        }
    }

    /// The Carbon id an entry registers under: positional over the table. A
    /// removal shifts the ids after it, which is why every pass unregisters
    /// everything first (no live id is ever re-pointed).
    static func carbonID(atIndex index: Int) -> UInt32 { UInt32(index) + 1 }

    /// Registers one combo, translating the Carbon refusal into a status the
    /// row can show. `eventHotKeyExistsErr` means another app (or an older copy
    /// of us, after an update swap) holds it; anything else is a plain failure.
    private func register(_ combo: PaletteHotkey, carbonID: UInt32, id: String) -> ShortcutStatus {
        let (status, ref) = registerFn(combo, carbonID)
        guard status == noErr, let ref else {
            return Self.outcome(for: status)
        }
        // Installed only once something is actually registered: with no live key
        // there is nothing for the handler to receive.
        ensureHandler()
        refs[carbonID] = ref
        assigned[carbonID] = id
        return .active
    }

    /// What a failed registration means, in the terms the row shows.
    /// `eventHotKeyExistsErr` is the real arbiter: it means another app (or an
    /// older copy of ours mid-update) already owns the combo.
    static func outcome(for status: OSStatus) -> ShortcutStatus {
        status == OSStatus(eventHotKeyExistsErr) ? .taken : .failed(status)
    }

    /// Tears down every registration. Idempotent, and always run before a pass
    /// so a combo that is live and one that is not can never both be true.
    func unregisterAll() {
        for (_, ref) in refs { unregisterFn(ref) }
        refs = [:]
        assigned = [:]
        combos = [:]
    }

    /// The combo one live entry holds, nil when it is not registered.
    func registeredCombo(of id: String) -> PaletteHotkey? { combos[id] }

    // MARK: - Dispatch

    private func ensureHandler() {
        guard handler == nil else { return }
        ShortcutRegistrar.dispatch = { [weak self] carbonID in
            DispatchQueue.main.async { self?.fire(carbonID: carbonID) }
        }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, _) -> OSStatus in
                var hkID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard err == noErr, hkID.signature == ShortcutRegistrar.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                ShortcutRegistrar.dispatch?(hkID.id)
                return noErr
            },
            1,
            &eventType,
            nil,
            &handler
        )
        if status != noErr {
            AppLog.append("shortcuts handler failed \(status)")
        }
    }

    private func fire(carbonID: UInt32) {
        guard let id = assigned[carbonID] else { return }
        AppLog.append("shortcut fired \(id)")
        action?(id)
    }

    // MARK: - Reading the pass

    /// The status of one entry, or its un-registered status when the last pass
    /// never considered it.
    func status(of id: String) -> ShortcutStatus? {
        statuses[id]
    }

    /// Entry ids that failed to claim their combo in the last pass, with the
    /// reason. Used by the diagnostics row and by the Mac Vision fallback.
    func blockedIDs() -> [String: ShortcutStatus] {
        statuses.filter {
            switch $0.value {
            case .taken, .failed: return true
            case .active, .off, .unbound, .waiting: return false
            }
        }
    }
}

extension ShortcutStatus: CustomStringConvertible {
    var description: String {
        switch self {
        case .active: return "active"
        case .off: return "off"
        case .unbound: return "unbound"
        case .waiting(let what): return "waiting(\(what))"
        case .taken: return "taken"
        case .failed(let code): return "failed(\(code))"
        }
    }
}
