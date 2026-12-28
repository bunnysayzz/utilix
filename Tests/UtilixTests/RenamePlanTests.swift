import Foundation
#if DEBUG
@testable import UtilixCore

// Pure-engine tests for batch rename: no filesystem, no EXIF library ,
// dates and existence are injected fakes.
func runRenamePlanTests() {

    func file(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/" + name)
    }
    let noEXIF: (URL) -> Date? = { _ in nil }
    let nothingExists: (URL) -> Bool = { _ in false }

    T.run("counter pads and sequences in order") {
        let plan = buildRenamePlan(
            files: [file("a.png"), file("b.png"), file("c.png")],
            rules: [.counter(start: 1, pad: 3, separator: "_")],
            exifDateFor: noEXIF, exists: nothingExists)
        T.expectEqual(plan.map(\.newName), ["a_001.png", "b_002.png", "c_003.png"])
        T.expect(plan.allSatisfy { $0.status == .ok })
    }

    T.run("regex capture groups rewrite names") {
        let plan = buildRenamePlan(
            files: [file("IMG_2024_v2.jpg")],
            rules: [.replace(find: "IMG_(\\d+)_v(\\d+)", isRegex: true, replacement: "photo-$1-$2")],
            exifDateFor: noEXIF, exists: nothingExists)
        T.expectEqual(plan.first?.newName, "photo-2024-2.jpg")
    }

    T.run("bad regex blocks with a reason, plain replace passes through") {
        let bad = buildRenamePlan(files: [file("a.txt")],
                                  rules: [.replace(find: "([", isRegex: true, replacement: "x")],
                                  exifDateFor: noEXIF, exists: nothingExists)
        if case .blocked(let reason) = bad.first?.status {
            T.expect(reason.contains("Bad regex"))
        } else {
            T.expect(false, "bad regex must block")
        }
        let plain = buildRenamePlan(files: [file("hello world.txt")],
                                    rules: [.replace(find: " ", isRegex: false, replacement: "-")],
                                    exifDateFor: noEXIF, exists: nothingExists)
        T.expectEqual(plain.first?.newName, "hello-world.txt")
    }

    T.run("duplicate targets block, pre-existing targets block") {
        let dupes = buildRenamePlan(files: [file("a.txt"), file("b.txt")],
                                    rules: [.replace(find: "a|b", isRegex: true, replacement: "same")],
                                    exifDateFor: noEXIF, exists: nothingExists)
        // First claims "same.txt", second collides with it.
        T.expect(dupes[0].status == .ok)
        if case .blocked(let reason) = dupes[1].status {
            T.expect(reason.contains("would become"))
        } else {
            T.expect(false, "duplicate target must block")
        }
        let taken: (URL) -> Bool = { $0.lastPathComponent == "taken.txt" }
        let clash = buildRenamePlan(files: [file("a.txt")],
                                    rules: [.replace(find: "a", isRegex: false, replacement: "taken")],
                                    exifDateFor: noEXIF, exists: taken)
        if case .blocked(let reason) = clash.first?.status {
            T.expect(reason.contains("already exists"))
        } else {
            T.expect(false, "pre-existing target must block")
        }
    }

    T.run("unchanged and blank results block") {
        let same = buildRenamePlan(files: [file("a.txt")], rules: [.trim],
                                   exifDateFor: noEXIF, exists: nothingExists)
        if case .blocked(let reason) = same.first?.status {
            T.expectEqual(reason, "Unchanged")
        } else {
            T.expect(false, "unchanged must block")
        }
        let blank = buildRenamePlan(files: [file("x")],
                                    rules: [.replace(find: "x", isRegex: false, replacement: " ")],
                                    exifDateFor: noEXIF, exists: nothingExists)
        if case .blocked = blank.first?.status {
            T.expect(true)
        } else {
            T.expect(false, "blank result must block")
        }
    }

    T.run("case-only change warns and flags the temp hop") {
        let plan = buildRenamePlan(files: [file("photo.png")],
                                   rules: [.upperCase],
                                   exifDateFor: noEXIF, exists: nothingExists)
        T.expectEqual(plan.first?.newName, "PHOTO.png")
        T.expectEqual(plan.first?.needsTempHop, true)
        if case .warning = plan.first?.status {
            T.expect(true)
        } else {
            T.expect(false, "case-only must warn, not block")
        }
    }

    T.run("extension is preserved, rules stack in order") {
        let plan = buildRenamePlan(files: [file("  mixed case .JPG")],
                                   rules: [.trim, .lowerCase, .addPrefix("img_")],
                                   exifDateFor: noEXIF, exists: nothingExists)
        // Trim eats the stray space before the extension; extension kept.
        T.expectEqual(plan.first?.newName, "img_mixed case.JPG")
    }

    T.run("missing EXIF falls back to file date, both missing blocks") {
        // C6: screenshots/downloads have no EXIF; the file date saves the
        // row (source named), only a doubly-dateless file blocks.
        let noFile: (URL) -> Date? = { _ in nil }
        let missing = buildRenamePlan(files: [file("scan.png")],
                                      rules: [.exifDate(format: "yyyy-MM-dd")],
                                      exifDateFor: noEXIF, fileDateFor: noFile,
                                      exists: nothingExists)
        if case .blocked(let reason) = missing.first?.status {
            T.expect(reason.contains("scan.png"))
        } else {
            T.expect(false, "doubly-dateless must block")
        }
        let fallback: (URL) -> Date? = { _ in Date(timeIntervalSince1970: 1_700_000_000) }
        let ok = buildRenamePlan(files: [file("scan.png")],
                                 rules: [.exifDate(format: "yyyy-MM-dd")],
                                 exifDateFor: noEXIF, fileDateFor: fallback,
                                 exists: nothingExists)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        T.expectEqual(ok.first?.newName,
                      formatter.string(from: Date(timeIntervalSince1970: 1_700_000_000)) + ".png")
        T.expectEqual(ok.first?.dateSource, .fileDate)
        let dated: (URL) -> Date? = { _ in Date(timeIntervalSince1970: 1_700_000_000) }
        let exif = buildRenamePlan(files: [file("scan.png")],
                                   rules: [.exifDate(format: "yyyy-MM-dd")],
                                   exifDateFor: dated, fileDateFor: fallback,
                                   exists: nothingExists)
        // Timezone-independent: same formatter, same instant.
        T.expectEqual(exif.first?.newName,
                      formatter.string(from: Date(timeIntervalSince1970: 1_700_000_000)) + ".png")
        T.expectEqual(exif.first?.dateSource, .exif)
    }
}
#endif
