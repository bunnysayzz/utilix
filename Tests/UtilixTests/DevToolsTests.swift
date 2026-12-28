import Foundation
#if DEBUG
@testable import UtilixCore

// Generator + cron tools: pure, offline, no keychain/clipboard involved.
func runDevToolsTests() {

    func tool(_ id: String) -> DevTool {
        guard let t = DevTools.tools.first(where: { $0.id == id }) else {
            fatalError("missing tool \(id)")
        }
        return t
    }

    T.run("password defaults to 20 chars, honors length and nosym") {
        let def = try! tool("password").run("")
        T.expectEqual(def.count, 20)
        let long = try! tool("password").run("32")
        T.expectEqual(long.count, 32)
        let plain = try! tool("password").run("16 nosym")
        T.expectEqual(plain.count, 16)
        T.expectFalse(plain.contains(where: { "!@#$%^&*()-_=+[]{};:,.<>?".contains($0) }))
        // No ambiguous glyphs by design (0O1lI excluded).
        T.expectFalse(def.contains(where: { "0O1lI".contains($0) }))
        do {
            _ = try tool("password").run("4")
            T.expect(false, "length 4 must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("uuid4 format, uuid7 version bits and ordering") {
        let v4 = try! tool("uuid4").run("")
        T.expectEqual(v4.count, 36)
        T.expectEqual(v4, v4.lowercased())
        let a = try! tool("uuid7").run("")
        let b = try! tool("uuid7").run("")
        for id in [a, b] {
            let parts = id.split(separator: "-")
            T.expectEqual(parts.count, 5)
            T.expect(parts[2].hasPrefix("7"), "v7 version nibble: \(id)")
            T.expect("89ab".contains(parts[3].first!), "v7 variant bits: \(id)")
        }
        T.expect(a < b || a.prefix(13) == b.prefix(13), "v7 time-prefixes non-decreasing")
        T.expect(a != b)
    }

    T.run("cron explains common schedules") {        T.expectEqual(try! tool("cron").run("* * * * *"), "every minute every day")
        T.expectEqual(try! tool("cron").run("30 9 * * 1-5"), "at 09:30 on Mon, Tue, Wed, Thu, Fri")
        T.expectEqual(try! tool("cron").run("0 0 1 * *"), "at 00:00 on day 1 of the month")
        T.expectEqual(try! tool("cron").run("*/15 * * * *"), "every 15 minutes every day")
        do {
            _ = try tool("cron").run("not a cron")
            T.expect(false, "garbage must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("cron").run("61 * * * *")
            T.expect(false, "minute 61 must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("diff marks changes, additions, and removals") {
        let out = try! tool("diff").run("same\nold line here\nbye\n---\nsame\nnew line here\nbye\nextra")
        let lines = out.components(separatedBy: "\n")
        T.expect(lines.contains("  same"))
        T.expect(lines.contains(where: { $0.hasPrefix("~ ") && $0.contains("[-old-]")
            && $0.contains("{+new+}") }), "changed line folds inline:\n\(out)")
        T.expect(lines.contains("+ extra"))
        T.expect(!lines.contains(where: { $0.hasPrefix("- ") }), "nothing purely removed")
        let removed = try! tool("diff").run("keep\ngone\n---\nkeep")
        T.expect(removed.components(separatedBy: "\n").contains("- gone"))
    }

    T.run("diff rejects missing separator and empty sides") {
        do {
            _ = try tool("diff").run("no separator here")
            T.expect(false, "missing --- must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("diff").run("---\nsomething")
            T.expect(false, "empty A must throw")
        } catch {
            T.expect(true)
        }
        let identical = try! tool("diff").run("a\nb\n---\na\nb")
        T.expect(!identical.contains("~") && !identical.contains("+ "))
    }

    T.run("unicode inspector names points and flags hidden chars") {
        let out = try! tool("unicode_inspect").run("é")
        T.expect(out.contains("U+00E9"), "code point:\n\(out)")
        T.expect(out.contains("LATIN SMALL LETTER E WITH ACUTE"), "name:\n\(out)")
        T.expect(out.contains("UTF-8: C3 A9"), "bytes:\n\(out)")
        let hidden = try! tool("unicode_inspect").run("a\u{200B}b")
        T.expect(hidden.contains("U+200B") && hidden.contains("HIDDEN"), "tripwire:\n\(hidden)")
        do {
            _ = try tool("unicode_inspect").run("   ")
            T.expect(false, "blank must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("csv to json honors quotes, rejects shapeless input") {
        let out = try! tool("csv_to_json").run("name,age\n\"Doe, Jane\",30\nBob,25")
        T.expect(out.contains("\"Doe, Jane\"") && out.contains("\"age\""), "quoted comma:\n\(out)")
        do {
            _ = try tool("csv_to_json").run("onlyheaders")
            T.expect(false, "header-only must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("csv_to_json").run("a,b\n\"unclosed,1")
            T.expect(false, "unclosed quote must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("json to csv handles arrays and single objects") {
        let out = try! tool("json_to_csv").run("[{\"a\":1,\"b\":\"x,y\"},{\"a\":2}]")
        let lines = out.components(separatedBy: "\n")
        T.expectEqual(lines.count, 3)
        T.expect(lines[1].contains("\"x,y\""), "quoting:\n\(out)")
        let single = try! tool("json_to_csv").run("{\"a\":1}")
        T.expectEqual(single.components(separatedBy: "\n").count, 2)
        do {
            _ = try tool("json_to_csv").run("[1,2]")
            T.expect(false, "non-objects must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("markdown table pads csv and tsv") {
        let out = try! tool("markdown_table").run("name,age\nBob,25")
        let lines = out.components(separatedBy: "\n")
        T.expectEqual(lines.count, 3)
        T.expect(lines[0].hasPrefix("| ") && lines[1].contains("---"), "shape:\n\(out)")
        let tsv = try! tool("markdown_table").run("a\tbb\nccc\td")
        T.expect(tsv.contains("|"), "tsv detected:\n\(tsv)")
    }

    T.run("xml formats, garbage throws honestly") {
        let out = try! tool("xml_format").run("<a><b>x</b></a>")
        T.expect(out.contains("<b>"), "kept:\n\(out)")
        do {
            _ = try tool("xml_format").run("<a><b>")
            T.expect(false, "broken xml must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("yaml converts both ways, anchors survive, garbage throws") {
        let toJSON = try! tool("yaml_to_json").run("name: Ada\nscores: [10, 20]\nadmin: true")
        T.expect(toJSON.contains("\"Ada\"") && toJSON.contains("\"scores\""), "mapping:\n\(toJSON)")
        let anchored = try! tool("yaml_to_json").run("base: &b\n  x: 1\ncopy:\n  <<: *b")
        T.expect(anchored.contains("\"x\""), "merge key:\n\(anchored)")
        let toYAML = try! tool("json_to_yaml").run("{\"a\": 1, \"b\": [true, null]}")
        T.expect(toYAML.contains("a:") && toYAML.contains("- true"), "dump:\n\(toYAML)")
        // Round-trip stability (Yams renders 1 as 1e+0 — library style,
        // values survive exactly).
        let back = try! tool("yaml_to_json").run(toYAML)
        T.expect(back.contains("\"a\""))
        guard let data = back.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let a = obj["a"] as? Double else {
            T.fail("round-trip must decode")
            return
        }
        T.expectEqual(a, 1)
        do {
            _ = try tool("yaml_to_json").run("just a string")
            T.expect(false, "bare scalar must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("yaml_to_json").run("a: [unclosed")
            T.expect(false, "broken yaml must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("json_to_yaml").run("{oops")
            T.expect(false, "broken json must throw")
        } catch {
            T.expect(true)
        }
    }
    T.run("totp matches RFC 6238 vectors, parses secrets and URIs") {
        // RFC 6238 Appendix B: SHA1 secret "12345678901234567890".
        let b32 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let secret = try! TotpEngine.parse(b32).secret
        T.expectEqual(TotpEngine.code(secret: secret, date: Date(timeIntervalSince1970: 59)), "287082")
        T.expectEqual(TotpEngine.code(secret: secret, date: Date(timeIntervalSince1970: 1111111109)), "081804")
        T.expectEqual(TotpEngine.code(secret: secret, date: Date(timeIntervalSince1970: 2000000000)), "279037")
        // otpauth URI with params.
        let parsed = try! TotpEngine.parse("otpauth://totp/Acme:bob?secret=\(b32)&issuer=Acme")
        T.expectEqual(parsed.digits, 6)
        // Registry path renders code + countdown (shape only: the code
        // depends on wall-clock time).
        let rendered = try! tool("totp").run(b32)
        T.expect(rendered.prefix(6).allSatisfy(\.isNumber), "6 digits: \(rendered)")
        T.expect(rendered.contains("s left)"), "countdown: \(rendered)")
        do {
            _ = try tool("totp").run("not valid base32 !!!")
            T.expect(false, "garbage must throw")
        } catch {
            T.expect(true)
        }
    }

    T.run("file hash streams honestly, paths resolve, errors stay plain") {
        let dir = FileManager.default.temporaryDirectory
        let file = dir.appendingPathComponent("utilix-devtools-hashtest.txt")
        try! "abc".write(to: file, atomically: true, encoding: .utf8)
        let out = try! tool("file_hash").run(file.path)
        T.expect(out.contains("SHA-256: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
                  "known vector:\n\(out)")
        T.expect(out.contains("SHA-1:") && out.contains("MD5:"))
        // Quoted + file:// forms resolve to the same bytes.
        let quoted = try! tool("file_hash").run("\"\(file.path)\"")
        T.expectEqual(quoted, out)
        T.expectEqual(FileHashEngine.resolvePath("~/x"), (ProcessInfo.processInfo.environment["HOME"] ?? "~") + "/x")
        do {
            _ = try tool("file_hash").run("/definitely/not/here-12345.txt")
            T.expect(false, "missing must throw")
        } catch {
            T.expect(true)
        }
        do {
            _ = try tool("file_hash").run(dir.path)
            T.expect(false, "directory must throw")
        } catch {
            T.expect(true)
        }
        try? FileManager.default.removeItem(at: file)
    }
}
#endif
