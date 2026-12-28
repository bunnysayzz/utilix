import Carbon.HIToolbox
import Foundation
#if DEBUG
@testable import UtilixCore

// The single registrar (audit/13-dynamic-shortcuts.md, section H, phase 2).
//
// Registration itself is a system call, so the tests drive a pass through the
// injected `registerFn` seam: the real Carbon calls are never made here, and the
// handle a stub hands back is never dereferenced (the stub unregister ignores
// it). What is pinned is the contract the Settings rows and the log depend on:
// which entries a pass registers, what a refusal is called, and that a key can
// never read "active" while nothing holds it.
func runShortcutRegistrarTests() {

    /// A stand-in handle: the stub below never touched the system.
    let stubHandle = OpaquePointer(bitPattern: 8)

    T.run("carbon ids are positional, so a table change cannot re-point a live key") {
        T.expectEqual(ShortcutRegistrar.carbonID(atIndex: 0), 1)
        T.expectEqual(ShortcutRegistrar.carbonID(atIndex: 41), 42)
    }

    T.run("a refusal is named: taken when another app owns it, failed otherwise") {
        T.expectEqual(ShortcutRegistrar.outcome(for: OSStatus(eventHotKeyExistsErr)), .taken)
        T.expectEqual(ShortcutRegistrar.outcome(for: OSStatus(-1)), .failed(-1))
    }

    T.run("one pass registers the live entries and reports the refused ones") {
        let local = Utilities()
        let registrar = ShortcutRegistrar()
        var tornDown = 0
        registrar.registerFn = { _, _ in (noErr, stubHandle) }
        registrar.unregisterFn = { _ in tornDown += 1 }
        registrar.apply(utilities: local)

        // Everything the gate allows is live, and nothing else claims to be.
        let live = ShortcutRegistry.resolvedAll(utilities: local)
            .filter { registrar.shouldRegister($0, utilities: local) }
            .map { $0.definition.id }
        T.expectFalse(live.isEmpty, "the summon and its utility keys must register")
        for id in live {
            T.expectEqual(registrar.status(of: id), .active, "\(id) should be live")
        }
        for entry in ShortcutRegistry.resolvedAll(utilities: local) where !live.contains(entry.definition.id) {
            T.expect(registrar.status(of: entry.definition.id) != .active,
                     "\(entry.definition.id) was not registered and must not read active")
        }

        // The count Settings shows is the pass's own answer, never a promise.
        T.expectEqual(local.snapHotkeysExpected,
                      SnapAction.allCases.filter { $0.carbonKey != nil }.count)
        T.expectEqual(local.snapHotkeysRegistered, local.snapHotkeysExpected)

        // Clearing one key drops exactly that entry; the rest stay live.
        local.clearShortcut(ShortcutRegistry.translateID)
        registrar.apply(utilities: local)
        T.expectEqual(registrar.status(of: ShortcutRegistry.translateID), .unbound)
        T.expectEqual(registrar.status(of: ShortcutRegistry.macVisionID), .active)
        local.resetShortcut(ShortcutRegistry.translateID)

        // Every pass tears down first: that is what makes shifting ids safe.
        T.expect(tornDown > 0, "a pass must unregister what it had before it registers")
    }

    T.run("another app holding a combo is reported, never a silently dead key") {
        let local = Utilities()
        let registrar = ShortcutRegistrar()
        registrar.registerFn = { _, _ in (OSStatus(eventHotKeyExistsErr), nil) }
        registrar.unregisterFn = { _ in }
        registrar.apply(utilities: local)

        T.expectEqual(registrar.status(of: ShortcutRegistry.paletteSummonID), .taken)
        T.expectEqual(registrar.status(of: ShortcutRegistry.macVisionID), .taken)
        T.expectEqual(local.snapHotkeysRegistered, 0, "not one snap key was claimed")
        T.expectFalse(registrar.blockedIDs().isEmpty, "the blocked list is what the log names")
    }

    T.run("a utility's keys do not fire while the utility is off") {
        let local = Utilities()
        let registrar = ShortcutRegistrar()
        var attempts = 0
        registrar.registerFn = { _, _ in
            attempts += 1
            return (noErr, stubHandle)
        }
        registrar.unregisterFn = { _ in }

        // Make sure the two runs differ only by the utility's own switch.
        if !local.isMacVisionEnabled { local.toggleUtility(.macVision) }
        registrar.apply(utilities: local)
        let withUtilityOn = attempts
        let wasOn = local.isMacVisionEnabled
        local.toggleUtility(.macVision)
        registrar.apply(utilities: local)
        let withUtilityOff = attempts - withUtilityOn
        if wasOn { local.toggleUtility(.macVision) }

        T.expectEqual(registrar.status(of: ShortcutRegistry.macVisionID), .off,
                      "bound but gated must read off, never active")
        T.expectEqual(withUtilityOff, withUtilityOn - 1,
                      "the utility owns exactly one key, and it must not be offered while off")
    }

    T.run("a recorded command key goes live, and clearing it takes the key back") {
        let local = Utilities()
        let registrar = ShortcutRegistrar()
        registrar.registerFn = { _, _ in (noErr, stubHandle) }
        registrar.unregisterFn = { _ in }
        // report_bug ships no key (audit/14: only keys the app ships draw a
        // row, and this one is offered from About on request), which is the
        // case this test is about.
        let id = ShortcutRegistry.commandID("report_bug")
        local.resetShortcut(id)

        // An entry with no key is not registered at all (no key the user never set).
        registrar.apply(utilities: local)
        T.expectEqual(registrar.status(of: id), .unbound)
        T.expectNil(registrar.registeredCombo(of: id))

        local.setShortcutCombo(PaletteHotkey(keyCode: Int(kVK_ANSI_K),
                                            modifiers: UInt32(controlKey | optionKey)), id: id)
        registrar.apply(utilities: local)
        T.expectEqual(registrar.status(of: id), .active)
        T.expectEqual(registrar.registeredCombo(of: id)?.keyCode, Int(kVK_ANSI_K))

        // Clear means unbound on purpose: the key is released and stays released.
        local.clearShortcut(id)
        registrar.apply(utilities: local)
        T.expectEqual(registrar.status(of: id), .unbound)
        T.expectNil(registrar.registeredCombo(of: id))
        local.resetShortcut(id)
    }

    T.run("the master switch pauses what belongs to a feature, not the summon") {
        let local = Utilities()
        let registrar = ShortcutRegistrar()
        registrar.registerFn = { _, _ in (noErr, stubHandle) }
        registrar.unregisterFn = { _ in }
        if !local.interfaceMode.isPaletteEnabled { local.interfaceMode = .both }
        let summon = { ShortcutRegistry.resolvedAll(utilities: local)
            .first { $0.definition.id == ShortcutRegistry.paletteSummonID }! }
        let macVision = { ShortcutRegistry.resolvedAll(utilities: local)
            .first { $0.definition.id == ShortcutRegistry.macVisionID }! }

        local.toggleShortcuts()
        defer { local.toggleShortcuts() }

        T.expectFalse(local.shortcutsEnabled)
        T.expect(registrar.shouldRegister(macVision(), utilities: local) == false,
                 "a feature key is paused by the master switch")
        T.expect(registrar.shouldRegister(summon(), utilities: local),
                 "the summon is how the app is reached: it is never paused by it")

        // Palette switched off entirely: now the summon goes quiet too.
        local.interfaceMode = .menuBarOnly
        T.expectFalse(registrar.shouldRegister(summon(), utilities: local))
        local.interfaceMode = .both
    }
}
#endif
