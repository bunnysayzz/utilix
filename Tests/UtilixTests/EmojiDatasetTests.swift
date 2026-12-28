import Foundation

#if DEBUG
@testable import UtilixCore

// Emoji picker: the Unicode dataset behind it (audit phase 5). The old catalog
// was 386 hand-written entries with no tone metadata; coverage and tones now
// come from emoji-test.txt. Parsing and tone composition are pure, so they are
// pinned here; the last cases read the real bundled resource, which is what
// proves the file shipped and that coverage is what the audit claimed.
func runEmojiDatasetTests() {

    // A slice of the real file, including the shapes that must be dropped.
    let fixture = """
    # group: Smileys & Emotion

    # subgroup: face-smiling
    1F600                                                  ; fully-qualified     # 😀 E1.0 grinning face
    1F601                                                  ; fully-qualified     # 😁 E1.0 beaming face with smiling eyes
    1F603                                                  ; minimally-qualified # 😃 E0.6 grinning face with big eyes
    1F3FB                                                  ; component           # 🏻 E1.0 light skin tone

    # group: People & Body

    # subgroup: hand-fingers-open
    1F44B                                                  ; fully-qualified     # 👋 E0.6 waving hand
    1F44B 1F3FB                                            ; fully-qualified     # 👋🏻 E1.0 waving hand: light skin tone
    1F44B 1F3FD                                            ; fully-qualified     # 👋🏽 E1.0 waving hand: medium skin tone
    1F469 200D 1F4BB                                       ; fully-qualified     # 👩‍💻 E4.0 woman technologist
    1F469 1F3FD 200D 1F4BB                                 ; fully-qualified     # 👩🏽‍💻 E4.0 woman technologist: medium skin tone
    """

    T.run("dataset keeps the real emoji, drops variants, components and unqualified lines") {
        let records = EmojiDataset.parse(fixture)
        T.expectEqual(records.count, 4)
        T.expectEqual(records.map(\.char), ["😀", "😁", "👋", "👩‍💻"])
        T.expectEqual(records.map(\.name), ["grinning face",
                                            "beaming face with smiling eyes",
                                            "waving hand",
                                            "woman technologist"])
    }

    T.run("groups come from the file, not the last group seen") {
        let records = EmojiDataset.parse(fixture)
        T.expectEqual(records.first?.group, "Smileys & Emotion")
        T.expectEqual(records.last?.group, "People & Body")
    }

    T.run("a tone variant marks its base toneable and nothing else") {
        let records = EmojiDataset.parse(fixture)
        let byCodepoints = Dictionary(uniqueKeysWithValues: records.map { ($0.codepoints, $0) })
        T.expectEqual(byCodepoints["1F44B"]?.toneable, true)
        // ZWJ sequences tone too (the modifier precedes the joiner).
        T.expectEqual(byCodepoints["1F469 200D 1F4BB"]?.toneable, true)
        T.expectEqual(byCodepoints["1F600"]?.toneable, false)
        T.expectEqual(byCodepoints["1F601"]?.toneable, false)
    }

    T.run("tone composition puts the modifier after the first code point") {
        T.expectEqual(EmojiDataset.apply(tone: .medium, to: "1F44B"), "👋🏽")
        T.expectEqual(EmojiDataset.apply(tone: .light, to: "1F44B"), "👋🏻")
        // ZWJ: modifier first, then the joiner, or the sequence is invalid.
        T.expectEqual(EmojiDataset.apply(tone: .medium, to: "1F469 200D 1F4BB"), "👩🏽‍💻")
        // None is a no-op, never an appended modifier.
        T.expectEqual(EmojiDataset.apply(tone: .none, to: "1F44B"), "👋")
        T.expectEqual(EmojiDataset.apply(tone: .dark, to: "1F44B"),
                      "👋\u{1F3FF}")
        // Garbage in, empty out (no crash, no half-sequence).
        T.expectEqual(EmojiDataset.apply(tone: .dark, to: "ZZZZ"), "")
    }

    T.run("tone previews are six distinct glyphs") {
        let previews = EmojiTone.allCases.map(\.preview)
        T.expectEqual(previews.count, 6)
        T.expectEqual(Set(previews).count, 6)
        T.expectEqual(previews.first, "👋")
        T.expectEqual(previews.last, "👋🏿")
        T.expectEqual(previews[3], "👋🏽")
    }

    T.run("only toneable emoji change under a tone") {
        let toned = EmojiRecord(codepoints: "1F44B", char: "👋", name: "waving hand",
                                group: "People & Body", toneable: true)
        let plain = EmojiRecord(codepoints: "1F600", char: "😀", name: "grinning face",
                                group: "Smileys & Emotion", toneable: false)
        T.expectEqual(EmojiDataset.char(for: toned, tone: .dark), "👋🏿")
        T.expectEqual(EmojiDataset.char(for: plain, tone: .dark), "😀")
    }

    T.run("keywords add intent words without losing the Unicode name words") {
        let words = EmojiDataset.keywords(for: "grinning face")
        T.expect(words.contains("grinning"))
        T.expect(words.contains("face"))
        T.expect(words.contains("happy"))
        T.expect(words.contains("smile"))
        // Deduplicated, and capped so a long name cannot match everything.
        T.expectEqual(Set(words).count, words.count)
        T.expect(EmojiDataset.keywords(for: "woman technologist").count <= 14)
        T.expectEqual(EmojiDataset.keywords(for: "flag in the wind", cap: 2).count, 2)
    }

    T.run("group presentation maps the Unicode groups, never to an empty icon") {
        T.expectEqual(EmojiDataset.groupPresentation("Smileys & Emotion").icon, "face.smiling")
        T.expectEqual(EmojiDataset.groupPresentation("Flags").title, "Flags")
        T.expectEqual(EmojiDataset.groupPresentation("Something New").title, "Something New")
        T.expectEqual(EmojiDataset.groupPresentation("Something New").icon, "square.grid.2x2")
    }

    T.run("the dataset is reachable from this build, not just from the source tree") {
        // The picker reads the file at runtime. install.sh and test/run_test.sh
        // copy it flat into Contents/Resources (SwiftPM never embeds its
        // generated resource bundle into the .app), so the loader has to find
        // it in both places; this fails if either copy goes missing.
        let text = try! T.unwrap(EmojiDataset.bundledText())
        T.expect(text.contains("fully-qualified"))
        T.expect(text.count > 100_000)
    }

    T.run("the shipped dataset is the Unicode one, not the old 386-entry list") {
        // The file holds 3,784 fully-qualified sequences; folding the skin-tone
        // variants into their bases (the grid shows "waving hand" once, not six
        // times) leaves the pickable set, which is what this counts.
        let all = EmojiCatalog.search("", tone: .none)
        T.expect(all.count > 1800, "coverage is still shallow: \(all.count) emoji")
        T.expect(EmojiCatalog.count == all.count)
        T.expect(all.contains { $0.codepoints == "1F600" })
        // Every group the file defines gets a section, and no section is empty.
        let sections = EmojiCatalog.sections(for: .none)
        T.expect(sections.count >= 9, "only \(sections.count) groups")
        T.expect(sections.allSatisfy { !$0.items.isEmpty })
        T.expect(Set(sections.map(\.title)).count == sections.count)
    }

    T.run("search finds emoji by Unicode name and by intent") {
        let byName = EmojiCatalog.search("waving hand", tone: .none)
        T.expect(byName.contains { $0.codepoints == "1F44B" })
        // "happy" is not in any CLDR name for the grinning face.
        let byIntent = EmojiCatalog.search("happy", tone: .none)
        T.expect(byIntent.contains { $0.codepoints == "1F600" })
        T.expect(EmojiCatalog.search("zzzznotanemoji", tone: .none).isEmpty)
    }

    T.run("the picker's tone reaches the character that gets copied") {
        let medium = EmojiCatalog.search("waving hand", tone: .medium)
        let wave = try! T.unwrap(medium.first { $0.codepoints == "1F44B" })
        T.expectEqual(wave.char, "👋🏽")
        T.expect(wave.name.contains("medium"), "the label must name the tone: \(wave.name)")
        // A non-toneable match is untouched by the tone.
        let grinning = try! T.unwrap(EmojiCatalog.search("grinning face", tone: .medium)
            .first { $0.codepoints == "1F600" })
        T.expectEqual(grinning.char, "😀")
        T.expectEqual(grinning.name, "grinning face")
    }

    T.run("the shortcode form is a usable colon code, not the raw name") {
        T.expectEqual(EmojiDataset.shortcode(for: "grinning face"), ":grinning_face:")
        T.expectEqual(EmojiDataset.shortcode(for: "flag: United States"), ":flag_united_states:")
        T.expectEqual(EmojiDataset.shortcode(for: "keycap: 1"), ":keycap_1:")
        T.expectEqual(EmojiDataset.shortcode(for: "face with tears of joy"),
                      ":face_with_tears_of_joy:")
        // No leading, trailing or doubled separators whatever the name holds.
        let messy = EmojiDataset.shortcode(for: "  hand — waving  ")
        T.expect(!messy.contains("__"), messy)
        T.expectEqual(messy, ":hand_waving:")
    }

    T.run("the codepoint label describes the glyph that would be copied") {
        T.expectEqual(EmojiDataset.codepointLabel(for: "😀"), "U+1F600")
        // A toned pick carries the modifier, so the label must too.
        T.expectEqual(EmojiDataset.codepointLabel(for: "👋🏽"), "U+1F44B U+1F3FD")
        T.expectEqual(EmojiDataset.codepointLabel(for: ""), "")
    }

    T.run("every dataset name yields a non-empty shortcode") {
        for name in ["grinning face", "waving hand", "flag: Japan", "1st place medal"] {
            let code = EmojiDataset.shortcode(for: name)
            T.expect(code.count > 2, "\(name) produced \(code)")
            T.expect(code.hasPrefix(":") && code.hasSuffix(":"))
        }
    }

    T.run("the fallback catalog stays big enough to be a usable picker") {
        // Shown only when the resource cannot be read; without it the pane would
        // be empty, which is the silent failure the audit forbids.
        T.expect(EmojiCatalog.fallbackSections.count >= 7)
        T.expect(EmojiCatalog.fallbackSections.reduce(0) { $0 + $1.items.count } >= 300)
        T.expect(EmojiCatalog.fallbackSections.allSatisfy { !$0.items.isEmpty })
    }

    // 1.0.49 shipped a crash the suite could not see: the app bundle holds no
    // SwiftPM resource bundle, `Bundle.module` calls fatalError when its bundle
    // is missing, and `swift run` puts that bundle next to the test binary, so
    // every test passed while the palette died on first open. These cases pin
    // the trap-free contract with fixtures instead of the live bundle layout.

    // A minimal bundle that `Bundle(url:)` accepts as a resource carrier.
    func makeFixtureBundle(root: URL, name: String, body: String) -> URL {
        let bundle = root.appendingPathComponent("\(name).bundle")
        let resources = bundle.appendingPathComponent("Contents/Resources")
        try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>com.utilix.test.fixture</string>
        <key>CFBundlePackageType</key><string>BNDL</string>
        </dict></plist>
        """
        try? plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"),
                         atomically: true, encoding: .utf8)
        try? body.write(to: resources.appendingPathComponent("emoji-test.txt"),
                        atomically: true, encoding: .utf8)
        return bundle
    }

    func makeTempDirectory(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("utilix-emoji-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    T.run("a missing dataset resolves to nil instead of trapping") {
        // The shipped .app is exactly this: no flat copy, no resource bundle to
        // scan. The old code trapped here (resource_bundle_accessor.swift:44).
        let empty = makeTempDirectory("absent")
        defer { try? FileManager.default.removeItem(at: empty) }
        T.expect(EmojiDataset.datasetURL(flatResource: nil, searchDirectories: [empty]) == nil)
        // A flat path that does not exist is not a candidate either.
        let ghost = empty.appendingPathComponent("emoji-test.txt")
        T.expect(EmojiDataset.datasetURL(flatResource: ghost, searchDirectories: [empty]) == nil)
        // A directory that cannot be listed is skipped, not fatal.
        let missingDir = empty.appendingPathComponent("not-there")
        T.expect(EmojiDataset.datasetURL(flatResource: nil, searchDirectories: [missingDir]) == nil)
    }

    T.run("the flat Resources copy wins over a resource bundle") {
        let root = makeTempDirectory("flat")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = makeFixtureBundle(root: root, name: "Utilix_UtilixCore", body: "1F601 ; fully-qualified # 😁 E1.0 beaming\n")
        let flat = root.appendingPathComponent("emoji-test.txt")
        try? "1F600 ; fully-qualified # 😀 E1.0 grinning face\n".write(to: flat, atomically: true, encoding: .utf8)
        let resolved = EmojiDataset.datasetURL(flatResource: flat, searchDirectories: [root])
        T.expectEqual(resolved?.path, flat.path)
        // And the precedence is real: the same scan without the flat copy finds
        // the bundle, so the assertion above is not passing by accident.
        let fromBundle = EmojiDataset.datasetURL(flatResource: nil, searchDirectories: [root])
        T.expect(fromBundle != nil, "the bundle scan must still find the resource")
        T.expectEqual(fromBundle?.lastPathComponent, "emoji-test.txt")
        T.expect(fromBundle?.path.contains("Utilix_UtilixCore.bundle") == true,
                 "resolved the wrong carrier: \(fromBundle?.path ?? "nil")")
    }

    T.run("the scan resolves through a symlinked directory") {
        // `.build/debug` is a symlink to `out/Products/Debug`, and release.sh
        // runs the test binary by that path while day-to-day runs go through
        // `swift run`. The URL-based directory listing fails with ENOTDIR
        // through a symlink, so that one difference turned a green `swift run`
        // into a red release gate. This pins the path-based scan that follows
        // the link.
        let root = makeTempDirectory("symlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real-products")
        try? FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        _ = makeFixtureBundle(root: real, name: "Utilix_UtilixCore", body: "1F600 ; fully-qualified # 😀 E1.0 grinning face\n")
        let link = root.appendingPathComponent("debug")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let resolved = EmojiDataset.datasetURL(flatResource: nil, searchDirectories: [link])
        T.expect(resolved != nil, "a symlinked directory must still be scanned")
        T.expectEqual(resolved?.lastPathComponent, "emoji-test.txt")
    }

    T.run("this process resolves the dataset without Bundle.module") {
        // The dev/test path must keep working now that the trapping accessor is
        // gone: `swift run` has no flat copy, so this goes through the scan.
        T.expect(EmojiDataset.bundledText() != nil,
                 "no dataset in this process; searched \(EmojiDataset.searchDirectories())")
    }
}
#endif
