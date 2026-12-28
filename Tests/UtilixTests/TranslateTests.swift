import Foundation
import NaturalLanguage
#if DEBUG
@testable import UtilixCore

// Translate prompt/language logic. No AX, no network, no keychain ,
// NLLanguageRecognizer runs on-device and is headless-safe.
func runTranslateTests() {

    T.run("prompt wraps result-only instructions per mode") {
        let t = TranslateEngine.build(text: "Hello", source: .english,
                                      target: .spanish, mode: .translate)
        T.expect(t.system.contains("Spanish"))
        T.expect(t.user.contains("Hello"))
        T.expect(t.user.contains("Only reply the result"))
        let p = TranslateEngine.build(text: "Hello", source: nil,
                                      target: .french, mode: .polish)
        T.expect(p.system.contains("clarity"))
        let s = TranslateEngine.build(text: "Hello", source: .english,
                                      target: .german, mode: .summarize)
        T.expect(s.user.contains("German"))
    }

    T.run("target avoids same-language no-ops") {
        T.expectEqual(TranslateEngine.pickTarget(source: .french, preferred: .spanish), .spanish)
        T.expectEqual(TranslateEngine.pickTarget(source: .spanish, preferred: .spanish), .english)
        T.expectEqual(TranslateEngine.pickTarget(source: .english, preferred: .english), .spanish)
        T.expectEqual(TranslateEngine.pickTarget(source: nil, preferred: .japanese), .japanese)
    }

    T.run("on-device detection finds English and French") {
        T.expectEqual(TranslateEngine.detect("The quick brown fox jumps over the lazy dog near the river bank"), .english)
        T.expectEqual(TranslateEngine.detect("Le renard brun rapide saute par-dessus le chien paresseux près de la rivière"), .french)
        T.expectNil(TranslateEngine.detect("   "))
    }

    T.run("language matching covers the supported set") {
        T.expectEqual(TranslateLanguage.match(.german), .german)
        T.expectEqual(TranslateLanguage.match(.simplifiedChinese), .chineseSimplified)
        T.expectEqual(TranslateLanguage.match(.traditionalChinese), .chineseTraditional)
        T.expectEqual(TranslateLanguage.match(.korean), .korean)
    }

    T.run("empty grab blames permission when denied, selection when trusted") {
        // Denied used to masquerade as "select text first" on the hotkey
        // path; pane and hotkey now share this decision (paste tail differs
        // by surface only).
        let denied = TranslateEngine.emptyGrabMessage(trusted: false, pasteHint: "here")
        T.expect(denied.contains("Accessibility"), "denied names the permission")
        T.expect(denied.contains("Settings"), "denied offers the fix")
        T.expect(denied.contains("here"), "denied keeps the paste hint")
        let empty = TranslateEngine.emptyGrabMessage(trusted: true, pasteHint: "above")
        T.expect(empty.contains("Select text"), "trusted blames the selection")
        T.expectFalse(empty.contains("Accessibility"), "trusted never mentions permission")
        T.expect(empty.contains("above"), "pane tail preserved")
    }

    T.run("history caps, dedupes re-runs, skips empty + oversized") {
        var records: [TranslationRecord] = []
        let rec = TranslationRecord(date: Date(), source: "hello", target: "Spanish",
                                    mode: "translate", result: "hola")
        records = TranslationHistory.append(records, rec)
        T.expectEqual(records.count, 1)
        // Same input re-run refreshes in place, no duplicate.
        records = TranslationHistory.append(records, rec)
        T.expectEqual(records.count, 1)
        // Empty results never record.
        var empty = rec
        empty.result = "   "
        records = TranslationHistory.append(records, empty)
        T.expectEqual(records.count, 1)
        // Oversized pairs skip (never truncated).
        let big = String(repeating: "x", count: TranslationHistory.maxBytes)
        var fat = rec
        fat.source = big
        T.expectFalse(TranslationHistory.fits(source: big, result: "y"))
        records = TranslationHistory.append(records, fat)
        T.expectEqual(records.count, 1)
        // Cap holds at maxRecords.
        for i in 0..<(TranslationHistory.maxRecords + 5) {
            var r = rec
            r.source = "s\(i)"
            records = TranslationHistory.append(records, r)
        }
        T.expectEqual(records.count, TranslationHistory.maxRecords)
        T.expectEqual(records.last?.source, "s\(TranslationHistory.maxRecords + 4)")
    }

    T.run("history key is Tier-3 registered") {
        T.expect(PersistenceService.userDefaultsAllowlist.contains("utilix.translate.history"))
    }
}
#endif
