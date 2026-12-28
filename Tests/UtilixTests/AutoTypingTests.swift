import Foundation
import CoreGraphics
import AppKit
#if DEBUG
@testable import UtilixCore

func runAutoTypingTests() {

    T.run("plan splits lines and counts chars plus enters") {
        let plan = AutoTypePlan(text: "ab\ncde")
        T.expectEqual(plan.lines, ["ab", "cde"])
        T.expectEqual(plan.totalChars, 2 + 3 + 1)
    }

    T.run("plan normalizes CRLF and lone CR") {
        let plan = AutoTypePlan(text: "a\r\nb\rc")
        T.expectEqual(plan.lines, ["a", "b", "c"])
    }

    T.run("plan strips trailing whitespace but keeps leading indent") {
        let plan = AutoTypePlan(text: "    if x {   \n\t\treturn 1\t \n}")
        T.expectEqual(plan.lines, ["    if x {", "        return 1", "}"])
    }

    T.run("plan expands tabs to spaces, never a Tab keypress") {
        let plan = AutoTypePlan(text: "\tindented")
        T.expectEqual(plan.lines, ["    indented"])
    }

    T.run("plan drops a single trailing newline terminator") {
        let plan = AutoTypePlan(text: "hello\n")
        T.expectEqual(plan.lines, ["hello"])
        T.expectEqual(plan.totalChars, 5)
    }

    T.run("plan keeps intentional blank lines mid-text") {
        let plan = AutoTypePlan(text: "a\n\nb")
        T.expectEqual(plan.lines, ["a", "", "b"])
        T.expectEqual(plan.totalChars, 1 + 0 + 1 + 2)
    }

    T.run("plan of empty text types nothing") {
        let plan = AutoTypePlan(text: "")
        T.expectEqual(plan.lines, [""])
        T.expectEqual(plan.totalChars, 0)
    }

    T.run("slider defaults: 12ms keys, 3s start delay") {
        let m = AutoTypingManager()
        T.expectEqual(m.keyDelayMs, 12)
        T.expectEqual(m.startDelaySec, 3)
    }

    T.run("key delay clamps to 1...50ms") {
        let m = AutoTypingManager()
        m.keyDelayMs = 0
        T.expectEqual(m.keyDelayMs, 1)
        m.keyDelayMs = 99
        T.expectEqual(m.keyDelayMs, 50)
        m.keyDelayMs = 12
        T.expectEqual(m.keyDelayMs, 12)
    }

    T.run("start delay clamps to 0...10s") {
        let m = AutoTypingManager()
        m.startDelaySec = -2
        T.expectEqual(m.startDelaySec, 0)
        m.startDelaySec = 30
        T.expectEqual(m.startDelaySec, 10)
        m.startDelaySec = 2.5
        T.expectEqual(m.startDelaySec, 2.5)
    }

    T.run("old speed tiers migrate to slider milliseconds") {
        T.expectEqual(AutoTypeSpeed.relaxed.migratedKeyDelayMs, 15)
        T.expectEqual(AutoTypeSpeed.normal.migratedKeyDelayMs, 7)
        T.expectEqual(AutoTypeSpeed.fast.migratedKeyDelayMs, 5)
    }

    T.run("migrated default stays reorder-safe (the `d ef` transposition)") {
        // Live Chromium bug: sub-5ms gaps let the browser process a space
        // after the following letter. Defaults must stay at/above 5ms.
        let m = AutoTypingManager()
        T.expect(m.keyDelayMs >= 5, "default key delay must keep >= 5ms gaps")
    }

    T.run("countdown ticks round the start delay") {
        T.expectEqual(AutoTypingManager.countdownTicks(forStartDelay: 3), 3)
        T.expectEqual(AutoTypingManager.countdownTicks(forStartDelay: 0), 0)
        T.expectEqual(AutoTypingManager.countdownTicks(forStartDelay: 2.5), 3)
        T.expectEqual(AutoTypingManager.countdownTicks(forStartDelay: -1), 0)
    }

    T.run("countdown line names the target app when known") {
        T.expectEqual(AutoTypingManager.countdownLine(count: 3, appName: "TextEdit"),
                      "Typing into TextEdit in 3…")
        T.expectEqual(AutoTypingManager.countdownLine(count: 3, appName: nil),
                      "Starting in 3…")
        T.expectEqual(AutoTypingManager.countdownLine(count: 3, appName: ""),
                      "Starting in 3…")
    }

    T.run("restore decision only fires for a real other app") {
        T.expect(AutoTypingManager.shouldRestoreTarget(capturedID: "com.apple.TextEdit",
                                                       currentID: "com.utilix.menubar",
                                                       ownID: "com.utilix.menubar"),
                 "captured editor while we're frontmost → restore")
        T.expect(!AutoTypingManager.shouldRestoreTarget(capturedID: "com.utilix.menubar",
                                                        currentID: "com.utilix.menubar",
                                                        ownID: "com.utilix.menubar"),
                 "captured ourselves → never restore")
        T.expect(!AutoTypingManager.shouldRestoreTarget(capturedID: nil,
                                                        currentID: "com.utilix.menubar",
                                                        ownID: "com.utilix.menubar"),
                 "nothing captured → never restore")
        T.expect(!AutoTypingManager.shouldRestoreTarget(capturedID: "com.apple.TextEdit",
                                                         currentID: "com.apple.TextEdit",
                                                         ownID: "com.utilix.menubar"),
                  "target already frontmost → nothing to do")
    }

    T.run("paste gate: only editable text roles receive Cmd+V") {
        T.expect(AutoTypingManager.shouldPasteIntoRole(kAXTextFieldRole as String),
                 "text field → paste")
        T.expect(AutoTypingManager.shouldPasteIntoRole(kAXTextAreaRole as String),
                 "text area → paste")
        T.expect(AutoTypingManager.shouldPasteIntoRole(kAXComboBoxRole as String),
                 "combo box → paste")
        T.expect(!AutoTypingManager.shouldPasteIntoRole(nil),
                 "unreadable AX → fail closed, copy-only")
        T.expect(!AutoTypingManager.shouldPasteIntoRole(""),
                 "empty role → fail closed, copy-only")
        T.expect(!AutoTypingManager.shouldPasteIntoRole(kAXButtonRole as String),
                 "button → never paste")
        T.expect(!AutoTypingManager.shouldPasteIntoRole("AXUnknown"),
                 "unknown role (canvas editors) → copy-only, Cmd+V by hand")
        T.expect(!AutoTypingManager.shouldPasteIntoRole(kAXMenuBarRole as String),
                 "menu bar → never paste")
    }

    T.run("utf16 units: BMP scalar is a single unit") {
        let units = autoTypeUTF16Units(for: "é".unicodeScalars.first!)
        T.expectEqual(units, [0x00E9])
    }

    T.run("utf16 units: emoji becomes a surrogate pair") {
        // U+1F600 GRINNING FACE
        let units = autoTypeUTF16Units(for: "😀".unicodeScalars.first!)
        T.expectEqual(units, [0xD83D, 0xDE00])
    }

    T.run("text always rides unicode pairs, never bare keycodes") {
        // Unicode-first contract: capitals, symbols, and emoji all travel
        // as carrier events with flags 0 (no Shift channel to reorder).
        // Only navigation/chords use real keycodes (Return/Tab/Esc/arrows).
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        let gen = m.bumpGeneration()
        let typed = drivePlan(m, AutoTypePlan(text: "A!"), gen: gen,
                              charDelay: 0, clearIndent: false)
        T.expectEqual(typed, 2)
        T.expect(rec.downs.isEmpty, "no key-downs for plain text, got: \(rec.downs)")
        T.expect(rec.actions.allSatisfy {
            if case .unicode = $0 { return true }
            return false
        }, "every action is a unicode event, got: \(rec.actions)")
        // Down/up strictly alternate per character (no overlaps).
        let dirs = rec.actions.map {
            if case let .unicode(_, down) = $0 { return down }
            return false
        }
        T.expectEqual(dirs, [true, false, true, false])
    }

    T.run("startTyping queues while a run is live") {
        let m = AutoTypingManager()
        m.isTyping = true
        m.startTyping(text: "hello")
        T.expectEqual(m.pendingJobs.count, 1)
        T.expectEqual(m.pendingJobs.first?.text, "hello")
        T.expect(m.statusMessage.contains("Queued"))
        T.expectFalse(m.showCountdown)
        m.cancelQueuedJob(id: m.pendingJobs.first!.id)
        T.expect(m.pendingJobs.isEmpty)
        for _ in 0..<AutoTypingManager.maxQueuedJobs { m.startTyping(text: "x") }
        T.expectEqual(m.pendingJobs.count, AutoTypingManager.maxQueuedJobs)
        m.startTyping(text: "overflow")
        T.expectEqual(m.pendingJobs.count, AutoTypingManager.maxQueuedJobs)
        T.expect(m.statusMessage.contains("full"))
    }

    T.run("startTyping refuses empty text") {
        let m = AutoTypingManager()
        m.startTyping(text: "")
        T.expectEqual(m.statusMessage, "Nothing to type, the text is empty.")
        T.expectFalse(m.showCountdown)
        T.expectFalse(m.isTyping)
    }

    T.run("untrusted process refuses honestly without prompting") {
        let m = AutoTypingManager()
        // prompt:false never shows the system dialog, so this is safe
        // headless. On a granted machine the branch is skipped.
        if !m.isAccessibilityTrusted(prompt: false) {
            m.startTyping(text: "hello")
            T.expect(m.statusMessage.hasPrefix("Needs Accessibility"),
                     "got: \(m.statusMessage)")
            T.expectFalse(m.isTyping)
            T.expectFalse(m.showCountdown)
        }
    }
}

// MARK: - Firing tests: the full run loop against a recording sink.
// Production posts to the HID tap; these record, so key order, Enters,
// indent wipes, unicode payloads, and cancellation are proven headlessly
// without ever touching the focused app.

final class RecordingSink: AutoTypeEventSink {
    enum Action: Equatable {
        case key(keyCode: UInt32, flags: UInt64, down: Bool)
        case unicode([UInt16], down: Bool)
    }

    private let lock = NSLock()
    private var _actions: [Action] = []

    var actions: [Action] {
        lock.lock(); defer { lock.unlock() }; return _actions
    }

    func postKey(keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool) {
        lock.lock(); defer { lock.unlock() }
        _actions.append(.key(keyCode: UInt32(keyCode), flags: flags.rawValue, down: keyDown))
    }

    func postUnicode(_ units: [UniChar], keyDown: Bool) {
        lock.lock(); defer { lock.unlock() }
        _actions.append(.unicode(units.map { UInt16($0) }, down: keyDown))
    }

    /// Keycodes of key-down events in posted order.
    var downs: [UInt32] {
        actions.compactMap {
            if case let .key(code, _, true) = $0 { return code }
            return nil
        }
    }
}

final class IntBox { var value: Int = -1 }

/// Drives typePlanLines off-main (progress blocks target main) and blocks
/// until it returns, pumping the runloop so main-async blocks drain.
@discardableResult
private func drivePlan(_ m: AutoTypingManager, _ plan: AutoTypePlan, gen: Int,
                       charDelay: Double, clearIndent: Bool) -> Int {
    let box = IntBox()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        box.value = m.typePlanLines(plan, generation: gen, charDelay: charDelay, clearIndent: clearIndent)
        done.signal()
    }
    var spins = 0
    while done.wait(timeout: .now()) == .timedOut, spins < 200 {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        spins += 1
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    return box.value
}

private func pumpUntil(_ done: DispatchSemaphore, seconds: Double) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while done.wait(timeout: .now()) == .timedOut {
        if Date() > deadline { return false }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    return true
}

func runAutoTypingFiringTests() {

    T.run("firing types chars in order with Enter between lines") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        let gen = m.bumpGeneration()
        let typed = drivePlan(m, AutoTypePlan(text: "ab\ncd"), gen: gen,
                              charDelay: 0, clearIndent: false)
        T.expectEqual(typed, 5)
        // a b as unicode pairs, Shift+Return newline, c d as unicode ,
        // no indent wipe with the toggle off.
        T.expectEqual(rec.downs, [0x24])
        T.expectEqual(rec.actions.count, 10) // every down has its up
        // The newline is Shift+Return, never a bare Enter (bare Enter
        // submits in chats and single-line fields).
        let newline = rec.actions.first {
            if case let .key(code, _, down) = $0 { return code == 0x24 && down }
            return false
        }
        guard case let .key(_, flags, _) = newline else {
            T.expect(false, "expected a newline action")
            return
        }
        T.expectEqual(flags, CGEventFlags.maskShift.rawValue)
    }

    T.run("firing wipes auto-indent with Cmd+Backspace after Enter") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        let gen = m.bumpGeneration()
        let typed = drivePlan(m, AutoTypePlan(text: "a\nb"), gen: gen,
                              charDelay: 0, clearIndent: true)
        T.expectEqual(typed, 3)
        // a (unicode), Enter, bracketed Cmd+Backspace wipe, b (unicode).
        T.expectEqual(rec.downs, [0x24, 0x37, 0x33]) // Enter, Cmd, wipe
        // Chord order: Cmd-down, key-down, key-up, Cmd-up (Voicebox rule).
        let chord = rec.actions.filter {
            if case let .key(code, _, _) = $0 { return code == 0x37 || code == 0x33 }
            return false
        }
        T.expectEqual(chord.map {
            if case let .key(code, _, down) = $0 { return "\(code)\(down ? "d" : "u")" }
            return "?"
        }, ["55d", "51d", "51u", "55u"])
        let wipe = rec.actions.first {
            if case let .key(code, _, down) = $0 { return code == 0x33 && down }
            return false
        }
        guard case let .key(_, flags, _) = wipe else {
            T.expect(false, "expected a Cmd+Backspace wipe after Enter")
            return
        }
        T.expectEqual(flags, CGEventFlags.maskCommand.rawValue)
    }

    T.run("firing sends capitals and emoji as unicode pairs") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        let gen = m.bumpGeneration()
        let typed = drivePlan(m, AutoTypePlan(text: "A😀"), gen: gen,
                              charDelay: 0, clearIndent: false)
        T.expectEqual(typed, 2)
        T.expect(rec.downs.isEmpty, "no key-downs at all, got: \(rec.downs)")
        // A as single unit, emoji as surrogate pair, down/up each.
        T.expectEqual(rec.actions, [
            .unicode([0x0041], down: true), .unicode([0x0041], down: false),
            .unicode([0xD83D, 0xDE00], down: true), .unicode([0xD83D, 0xDE00], down: false),
        ])
    }

    T.run("firing aborts before the first key when the mouse is cornered") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { true }
        let gen = m.bumpGeneration()
        let typed = drivePlan(m, AutoTypePlan(text: "hello"), gen: gen,
                              charDelay: 0, clearIndent: false)
        T.expectEqual(typed, 0)
        T.expect(rec.actions.isEmpty, "no key may fire after a corner abort")
    }

    T.run("stopTyping cancels a live run") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        let gen = m.bumpGeneration()
        let plan = AutoTypePlan(text: String(repeating: "a", count: 60))
        let box = IntBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            box.value = m.typePlanLines(plan, generation: gen,
                                        charDelay: 0.02, clearIndent: false)
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.15) // let a few chars land
        m.stopTyping()
        T.expect(pumpUntil(done, seconds: 10), "cancelled run must return")
        T.expect(box.value < 60, "run must stop early, typed \(box.value)/60")
        T.expectFalse(m.isCurrent(gen))
    }

    T.run("expandSnippet backspaces the trigger then types") {
        let m = AutoTypingManager()
        let rec = RecordingSink()
        m.eventSink = rec
        m.mouseCornerCheck = { false }
        // Headless CI has no Accessibility grant; stub trust so the
        // expansion path itself is exercised, not the trust gate.
        m.accessibilityTrustCheck = { true }
        let done = DispatchSemaphore(value: 0)
        m.expandSnippet(backspaceCount: 2, text: "hi") { done.signal() }
        T.expect(pumpUntil(done, seconds: 8), "expansion must finish")
        // Two plain backspaces, then h i as unicode pairs, no indent
        // wipe, no Enters.
        T.expectEqual(rec.downs, [0x33, 0x33])
        T.expectEqual(rec.actions.count, 8)
        T.expectEqual(m.statusMessage, "Done, 2 characters in 1 lines.")
    }
}

func runMacVisionClipboardTests() {

    T.run("replace mode overwrites the clipboard") {
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: "old stuff", newText: "fresh", append: false),
                      "fresh")
    }

    T.run("replace mode with empty clipboard") {
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: nil, newText: "fresh", append: false),
                      "fresh")
    }

    T.run("append mode stacks with a blank line between") {
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: "first", newText: "second", append: true),
                      "first\n\nsecond")
    }

    T.run("append mode with empty clipboard just sets the text") {
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: "   ", newText: "fresh", append: true),
                      "fresh")
    }

    T.run("append trims padding off the existing text") {
        T.expectEqual(Utilities.macVisionCombineClipboard(existing: "first  \n", newText: "second", append: true),
                      "first\n\nsecond")
    }

    T.run("write path replaces board contents exactly") {
        let board = NSPasteboard(name: NSPasteboard.Name("utilix-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("stale tabs text", forType: .string)
        Utilities.writeMacVisionResult("fresh OCR", to: board)
        T.expectEqual(board.string(forType: .string), "fresh OCR")
        board.clearContents()
    }

    T.run("appended delivery stacks onto existing board text") {
        let board = NSPasteboard(name: NSPasteboard.Name("utilix-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("first", forType: .string)
        let combined = Utilities.macVisionCombineClipboard(existing: board.string(forType: .string),
                                                           newText: "second", append: true)
        Utilities.writeMacVisionResult(combined, to: board)
        T.expectEqual(board.string(forType: .string), "first\n\nsecond")
        board.clearContents()
    }
}
#endif
