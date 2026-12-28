import Foundation
#if DEBUG
@testable import UtilixCore

func runQRBuilderTests() {
    T.run("url adds scheme to bare domains") {
        T.expectEqual(QRTypedBuilders.url("example.com"), "https://example.com")
        T.expectEqual(QRTypedBuilders.url("https://example.com/x"), "https://example.com/x")
        T.expect(QRTypedBuilders.url("   ") == nil)
    }

    T.run("vCard 3.0 shape") {
        let v = QRTypedBuilders.vCard(QRContact(name: "Ada Lovelace", phone: "+1000", email: "a@b.c"))!
        T.expect(v.contains("BEGIN:VCARD") && v.contains("VERSION:3.0"))
        T.expect(v.contains("FN:Ada Lovelace") && v.contains("TEL:+1000"))
        T.expect(QRTypedBuilders.vCard(QRContact(name: "  ")) == nil)
    }

    T.run("email/sms/phone/location schemes") {
        T.expectEqual(QRTypedBuilders.email(to: "a@b.c", subject: "Hi", body: "yo"),
                      "mailto:a@b.c?subject=Hi&body=yo")
        T.expectEqual(QRTypedBuilders.sms(number: "+1000"), "sms:+1000")
        T.expect(QRTypedBuilders.sms(number: "+1000", body: "hi")!.hasPrefix("sms:+1000?body="))
        T.expectEqual(QRTypedBuilders.phone("+1000"), "tel:+1000")
        T.expectEqual(QRTypedBuilders.location(lat: 51.5, lon: -0.12), "geo:51.5,-0.12")
        T.expect(QRTypedBuilders.location(lat: 99, lon: 0) == nil)
    }

    T.run("event shape") {
        let e = QRTypedBuilders.event(QREvent(title: "Standup", startUTC: "20260913T090000Z"))!
        T.expect(e.contains("BEGIN:VEVENT") && e.contains("SUMMARY:Standup"))
        T.expect(QRTypedBuilders.event(QREvent(title: "", startUTC: "x")) == nil)
    }

    T.run("wifi delegates to WiFiQR") {
        let payload = QRTypedBuilders.wifi(WiFiQR(ssid: "Home", password: "secret12", auth: .wpa, hidden: false))!
        T.expect(payload.hasPrefix("WIFI:") && WiFiQR.parse(payload) != nil)
    }

    T.run("readiness blocks over-capacity, warns dense") {
        T.expect(QRReadiness.check(String(repeating: "x", count: 100)).isEmpty)
        let dense = QRReadiness.check(String(repeating: "x", count: 600))
        T.expect(dense.contains { $0.level == .warn })
        let blocked = QRReadiness.check(String(repeating: "x", count: 3000))
        T.expect(blocked.contains { $0.level == .block })
        T.expectEqual(QRReadiness.suggestedECC(payloadChars: 10, forPrint: false), "M")
        T.expectEqual(QRReadiness.suggestedECC(payloadChars: 10, forPrint: true), "H")
    }
}

func runCompressorEngineTests() {
    T.run("pickSmallest keeps smallest, never grows") {
        let orig = Data(repeating: 0, count: 100)
        let smaller = Data(repeating: 0, count: 60)
        let bigger = Data(repeating: 0, count: 200)
        T.expectEqual(CompressorEngine.pickSmallest(original: orig, candidates: [bigger, smaller]).count, 60)
        T.expectEqual(CompressorEngine.pickSmallest(original: orig, candidates: [bigger]).count, 100)
        T.expectEqual(CompressorEngine.pickSmallest(original: orig, candidates: []).count, 100)
    }

    T.run("built-ins valid, garbage rejected with reason") {
        let formats = ["jpeg", "png", "tiff", "heic", "webp"]
        for p in CompressPreset.builtIn {
            T.expect(CompressorEngine.validate(p, knownFormats: formats) == nil, p.id)
        }
        let bad = CompressPreset(id: "x", name: "x", format: "avif", quality: 80, maxLongEdge: nil)
        T.expect(CompressorEngine.validate(bad, knownFormats: formats) != nil)
        let badQ = CompressPreset(id: "x", name: "x", format: "jpeg", quality: 0, maxLongEdge: nil)
        T.expect(CompressorEngine.validate(badQ, knownFormats: formats) != nil)
    }
}

func runRenameTokenTests() {
    T.run("basic tokens") {
        let out = RenameTokens.render(template: "{orig}_v2.{ext}", orig: "photo", ext: "jpg", index: 0)!
        T.expectEqual(out, "photo_v2.jpg")
    }

    T.run("counter with start/pad") {
        T.expectEqual(RenameTokens.render(template: "{counter:1:03}", orig: "a", ext: "", index: 0), "001")
        T.expectEqual(RenameTokens.render(template: "{counter:1:03}", orig: "a", ext: "", index: 9), "010")
        T.expectEqual(RenameTokens.render(template: "{counter}", orig: "a", ext: "", index: 0), "001")
    }

    T.run("upper/lower/date tokens") {
        T.expectEqual(RenameTokens.render(template: "{upper:ab}", orig: "", ext: "", index: 0), "AB")
        T.expectEqual(RenameTokens.render(template: "{lower:AB}", orig: "", ext: "", index: 0), "ab")
        let d = RenameTokens.render(template: "{date:yyyy}", orig: "", ext: "", index: 0)!
        T.expectEqual(d.count, 4)
    }

    T.run("exif required: nil without date, renders with date") {
        T.expect(RenameTokens.render(template: "{exif:yyyy}", orig: "a", ext: "", index: 0, exifDate: nil) == nil)
        let date = Date(timeIntervalSince1970: 0)
        T.expectEqual(
            RenameTokens.render(template: "{exif:yyyy}", orig: "a", ext: "", index: 0, exifDate: date), "1970")
    }

    T.run("unknown tokens verbatim") {
        T.expectEqual(RenameTokens.render(template: "{bogus}", orig: "a", ext: "", index: 0), "{bogus}")
    }

    T.run("sanitize SMB-safe") {
        T.expectEqual(RenameTokens.sanitizeFileName("a/b"), "a-b")
        T.expectEqual(RenameTokens.sanitizeFileName("trailing...   "), "trailing")
        T.expect(RenameTokens.sanitizeFileName("   ") == nil)
    }

    T.run("template rule end-to-end in planner") {
        let files = [URL(fileURLWithPath: "/tmp/IMG_001.jpg"), URL(fileURLWithPath: "/tmp/IMG_002.jpg")]
        let plan = buildRenamePlan(files: files, rules: [.template("P_{counter:1:02}")],
                                   exifDateFor: { _ in nil }, fileDateFor: { _ in nil },
                                   exists: { _ in false })
        T.expectEqual(plan.map(\.newName), ["P_01.jpg", "P_02.jpg"])
        T.expect(plan.allSatisfy { $0.status == .ok })
    }

    T.run("template with exif falls back to file date, both missing blocks") {
        let files = [URL(fileURLWithPath: "/tmp/IMG_001.jpg")]
        let neither = buildRenamePlan(files: files, rules: [.template("{exif:yyyy}")],
                                      exifDateFor: { _ in nil }, fileDateFor: { _ in nil },
                                      exists: { _ in false })
        if case .blocked = neither.first?.status {
            T.expect(true)
        } else {
            T.expect(false, "expected blocked without any date")
        }
        let fallback = buildRenamePlan(files: files, rules: [.template("{exif:yyyy}")],
                                       exifDateFor: { _ in nil },
                                       fileDateFor: { _ in Date(timeIntervalSince1970: 1_700_000_000) },
                                       exists: { _ in false })
        T.expectEqual(fallback.first?.status, .ok)
        T.expectEqual(fallback.first?.dateSource, .fileDate)
    }

    T.run("draft maps template kind") {
        var draft = RenameRuleDraft()
        draft.kind = .template
        draft.text1 = "P_{counter:1:02}"
        T.expect(draft.toRule() == .template("P_{counter:1:02}"))
        draft.text1 = ""
        T.expect(draft.toRule() == nil)
    }
}
#endif
