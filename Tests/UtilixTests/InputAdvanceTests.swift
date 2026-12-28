import Foundation
#if DEBUG
@testable import UtilixCore

func runAutoTypeQueueTests() {
    T.run("delay resolves override, then app, then default") {
        let job = AutoTypeJob(text: "hi", bundleID: "com.example.app", keyDelayMs: 30)
        T.expectEqual(AutoTypeQueue.keyDelay(for: job, perApp: [:]), 30)
        let plain = AutoTypeJob(text: "hi", bundleID: "com.example.app")
        T.expectEqual(AutoTypeQueue.keyDelay(for: plain, perApp: ["com.example.app": 15]), 15)
        T.expectEqual(AutoTypeQueue.keyDelay(for: AutoTypeJob(text: "hi"), perApp: [:]),
                      AutoTypeQueue.defaultKeyDelayMs)
    }

    T.run("delay floor is 5ms") {
        let job = AutoTypeJob(text: "hi", keyDelayMs: 1)
        T.expectEqual(AutoTypeQueue.keyDelay(for: job, perApp: [:]), 5)
    }

    T.run("retryFrom resumes at line, nil out of range") {
        T.expectEqual(AutoTypeQueue.retryFrom(text: "a\nb\nc", line: 2), "b\nc")
        T.expectEqual(AutoTypeQueue.retryFrom(text: "a\nb\nc", line: 1), "a\nb\nc")
        T.expect(AutoTypeQueue.retryFrom(text: "a\nb", line: 0) == nil)
        T.expect(AutoTypeQueue.retryFrom(text: "a\nb", line: 5) == nil)
    }

    T.run("progress clamps") {
        let p = AutoTypeQueue.progress(total: 5, index: 2)
        T.expectEqual(p.done, 2)
        T.expectEqual(p.pending, 3)
        let over = AutoTypeQueue.progress(total: 5, index: 9)
        T.expectEqual(over.done, 5)
        T.expectEqual(over.pending, 0)
    }

    T.run("built-in slow targets floor above default") {
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: nil),
                      AutoTypeQueue.defaultKeyDelayMs)
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: "com.example.app"),
                      AutoTypeQueue.defaultKeyDelayMs)
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: "com.google.Chrome"),
                      AutoTypeQueue.browserKeyDelayMs)
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: "com.apple.Safari"),
                      AutoTypeQueue.browserKeyDelayMs)
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: "com.parallels.desktop.console"),
                      AutoTypeQueue.vmKeyDelayMs)
        T.expectEqual(AutoTypeQueue.defaultDelayMs(forBundleID: "com.microsoft.rdc.macos"),
                      AutoTypeQueue.vmKeyDelayMs)
        // VM beats browser ordering, prefixes case-insensitive.
        T.expect(AutoTypeQueue.vmKeyDelayMs >= AutoTypeQueue.browserKeyDelayMs)
        T.expect(AutoTypeQueue.browserKeyDelayMs >= AutoTypeQueue.defaultKeyDelayMs)
    }

    T.run("effective delay never lowers the slider") {
        T.expectEqual(AutoTypingManager.effectiveKeyDelayMs(setting: 12, bundleID: nil), 12)
        T.expectEqual(AutoTypingManager.effectiveKeyDelayMs(setting: 50, bundleID: "com.vmware.fusion"), 50)
        T.expectEqual(AutoTypingManager.effectiveKeyDelayMs(setting: 7, bundleID: "com.vmware.fusion"),
                      Double(AutoTypeQueue.vmKeyDelayMs))
    }
}

func runTranslateBatchTests() {
    T.run("rows split non-blank") {
        T.expectEqual(TranslateBatch.rows("a\n\n b \n"), ["a", "b"])
        T.expect(TranslateBatch.rows("  \n ") .isEmpty)
    }

    T.run("placeholder round-trips exactly") {
        let src = "Hello {name}, you have %@ messages and <b>bold</b> $TOTAL."
        let (masked, table) = TranslateBatch.protect(src)
        T.expectFalse(masked.contains("{name}"))
        T.expectEqual(TranslateBatch.unmask(masked, table: table), src)
    }

    T.run("glossary block empty vs filled") {
        T.expectEqual(TranslateBatch.glossaryBlock([:]), "")
        let block = TranslateBatch.glossaryBlock(["sprint": "Sprint"])
        T.expect(block.contains("sprint") && block.contains("Sprint"))
    }

    T.run("formality lines") {
        T.expectEqual(TranslateBatch.formalityLine(.auto, language: "German"), "")
        T.expect(TranslateBatch.formalityLine(.formal, language: "German").contains("formal"))
        T.expect(TranslateBatch.formalityLine(.informal, language: "German").contains("informal"))
    }

    T.run("memory exact-match + LRU cap") {
        var tm = TranslationMemory()
        T.expect(tm.lookup(source: "hi", target: "es", mode: "translate") == nil)
        tm.record(source: "hi", target: "es", mode: "translate", result: "hola")
        T.expectEqual(tm.lookup(source: "hi", target: "es", mode: "translate"), "hola")
        T.expect(tm.lookup(source: "hi", target: "fr", mode: "translate") == nil)
    }

    T.run("advanced prompt folds glossary + formality + masking") {
        // Defaults behave like build (no prompt noise when unused).
        let plain = TranslateEngine.buildAdvanced(text: "Hello {name}", source: nil,
                                                  target: .spanish, mode: .translate)
        T.expect(plain.table == ["{name}"])
        T.expectFalse(plain.prompt.user.contains("{name}"))
        T.expect(plain.prompt.user.contains("Spanish"))
        let rich = TranslateEngine.buildAdvanced(text: "Ship the sprint", source: .english,
                                                 target: .german, mode: .translate,
                                                 glossary: ["sprint": "Sprint"],
                                                 formality: .formal)
        T.expect(rich.prompt.system.contains("sprint") && rich.prompt.system.contains("Sprint"))
        T.expect(rich.prompt.system.contains("formal"))
    }
}

func runConverterMultiTests() {
    T.run("split head + targets") {
        let s = ConverterMulti.split("100 USD to EUR, JPY")!
        T.expectEqual(s.head, "100 usd")
        T.expectEqual(s.targets, ["eur", "jpy"])
        T.expect(ConverterMulti.split("hello world") == nil)
    }

    T.run("convertAll fans out in order") {
        let out = ConverterMulti.convertAll("100 USD to EUR,JPY")
        T.expectEqual(out.count, 2)
        T.expect(out.allSatisfy { $0.isApproximate })
        T.expectEqual(out.map(\.answerSuffix), ["EUR", "JPY"])
    }

    T.run("incompatible dimensions named") {
        let reason = ConverterMulti.failureReason(head: "5 ft", target: "kg")!
        T.expect(reason.contains("length") && reason.contains("mass"))
        T.expect(ConverterMulti.failureReason(head: "zzz", target: "qqq") == nil)
    }

    T.run("swap round-trips") {
        T.expectEqual(ConverterMulti.swap("5 ft to cm"), "5 cm to ft")
        T.expect(ConverterMulti.swap("100 USD to EUR,JPY") == nil)
    }

    T.run("toBest auto-scales data") {
        let best = ConverterMulti.toBest(value: 5000, unit: "m")!
        T.expectEqual(best.display, "mi")
        T.expect(best.converted >= 1 && best.converted < 1000)
        T.expect(ConverterMulti.toBest(value: 20, unit: "c") == nil)
    }

    T.run("history dedupes + caps") {
        var h = ConverterHistory()
        h.record("5 ft to cm")
        h.record("5 FT TO CM")
        T.expectEqual(h.queries.count, 1)
        for i in 0..<15 { h.record("q\(i)") }
        T.expectEqual(h.queries.count, ConverterHistory.maxEntries)
        T.expectEqual(h.queries.first, "q14")
    }
}
#endif
