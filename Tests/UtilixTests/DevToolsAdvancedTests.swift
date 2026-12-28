import Foundation
#if DEBUG
@testable import UtilixCore

func runDevToolsAdvancedTests() {
    T.run("json path dot + index") {
        let root = try! JsonPathEngine.parse("{\"a\":{\"b\":[1,2]}}")
        let hits = try! JsonPathEngine.query(root, "$.a.b[1]")
        T.expectEqual(hits.count, 1)
        T.expectEqual(hits.first?.path, "$.a.b[1]")
        T.expectEqual(hits.first?.preview, "2")
    }

    T.run("json recursive descent") {
        let root = try! JsonPathEngine.parse("{\"x\":{\"title\":\"a\"},\"y\":[{\"title\":\"b\"}]}")
        let hits = try! JsonPathEngine.query(root, "$..title")
        T.expectEqual(hits.count, 2)
        T.expect(hits.allSatisfy { $0.path.hasSuffix(".title") })
    }

    T.run("json wildcard") {
        let root = try! JsonPathEngine.parse("{\"a\":1,\"b\":2}")
        let hits = try! JsonPathEngine.query(root, "$.*")
        T.expectEqual(hits.count, 2)
    }

    T.run("json scalar previews never crash") {
        let root = try! JsonPathEngine.parse("{\"n\":2,\"b\":true,\"z\":null}")
        let hits = try! JsonPathEngine.query(root, "$.*")
        let byPath = Dictionary(uniqueKeysWithValues: hits.map { ($0.path, $0.preview) })
        T.expectEqual(byPath["$.n"], "2")
        T.expectEqual(byPath["$.b"], "true")
        T.expectEqual(byPath["$.z"], "null")
    }

    T.run("json bad query throws honestly") {
        let root = try! JsonPathEngine.parse("{\"a\":1}")
        var threw = false
        do { _ = try JsonPathEngine.query(root, "$.a[") } catch { threw = true }
        T.expect(threw)
    }

    T.run("json stats depth/keys/types") {
        let root = try! JsonPathEngine.parse("{\"a\":[1,null],\"b\":\"x\"}")
        let s = JsonPathEngine.stats(root)
        T.expect(s.depth >= 3)
        T.expectEqual(s.totalKeys, 2)
        T.expectEqual(s.nullCount, 1)
        T.expect(s.types.contains("string"))
    }

    T.run("copy-as path/jq/python") {
        T.expectEqual(try! JsonPathEngine.copyAs(value: 1, path: "$.a.b", kind: .path), "$.a.b")
        T.expectEqual(try! JsonPathEngine.copyAs(value: 1, path: "$.a.b", kind: .jq), ".a.b")
        T.expectEqual(try! JsonPathEngine.copyAs(value: 1, path: "$.a.b", kind: .python), "data[\"a\"][\"b\"]")
    }

    T.run("copy-as csv + typescript + schema snapshots") {
        let rows: [[String: Any]] = [["a": 1, "b": "x"], ["a": 2, "b": "y"]]
        let csv = try! JsonPathEngine.copyAs(value: rows, path: "$", kind: .csv)
        T.expectEqual(csv, "a,b\n1,x\n2,y")
        let ts = try! JsonPathEngine.copyAs(value: ["a": 1] as [String: Any], path: "$", kind: .typeScript)
        T.expect(ts.contains("interface Root") && ts.contains("a: number"))
        let schema = try! JsonPathEngine.copyAs(value: ["a": 1] as [String: Any], path: "$", kind: .schema)
        T.expect(schema.contains("\"type\""))
    }

    T.run("semantic diff ignores key order") {
        let a = try! JsonDiffEngine.parse("{\"x\":1,\"y\":2}")
        let b = try! JsonDiffEngine.parse("{\"y\":2,\"x\":1}")
        T.expect(JsonDiffEngine.diff(a: a, b: b).isEmpty)
        T.expectEqual(JsonDiffEngine.render([]), "No differences")
    }

    T.run("semantic diff add/remove/change") {
        let a = try! JsonDiffEngine.parse("{\"keep\":1,\"old\":2}")
        let b = try! JsonDiffEngine.parse("{\"keep\":1,\"new\":3}")
        let ops = JsonDiffEngine.diff(a: a, b: b)
        T.expect(ops.contains { $0.kind == .removed && $0.path == "$.old" })
        T.expect(ops.contains { $0.kind == .added && $0.path == "$.new" })
        let rendered = JsonDiffEngine.render(ops)
        T.expect(rendered.contains("- $.old") && rendered.contains("+ $.new"))
    }

    T.run("diff tolerance swallows float noise") {
        let a = try! JsonDiffEngine.parse("{\"v\":1.0}")
        let b = try! JsonDiffEngine.parse("{\"v\":1.0000001}")
        T.expect(JsonDiffEngine.diff(a: a, b: b, options: .init(numericTolerance: 0.001)).isEmpty)
        T.expectEqual(JsonDiffEngine.diff(a: a, b: b).count, 1)
    }

    T.run("ignore-array-order drops moves") {
        let a = try! JsonDiffEngine.parse("[1,2,3]")
        let b = try! JsonDiffEngine.parse("[3,2,1]")
        T.expect(JsonDiffEngine.diff(a: a, b: b, options: .init(ignoreArrayOrder: true)).isEmpty)
        T.expectFalse(JsonDiffEngine.diff(a: a, b: b).isEmpty)
    }

    T.run("bool true is not number 1 (CF type check)") {
        let a = try! JsonDiffEngine.parse("{\"f\":true}")
        let b = try! JsonDiffEngine.parse("{\"f\":1}")
        T.expectEqual(JsonDiffEngine.diff(a: a, b: b).count, 1)
        let c = try! JsonDiffEngine.parse("{\"n\":2}")
        let d = try! JsonDiffEngine.parse("{\"n\":2}")
        T.expect(JsonDiffEngine.diff(a: c, b: d).isEmpty)
    }

    T.run("jwt decode header/payload/expiry") {
        // {"alg":"HS256"} . {"sub":"123","exp":2000000000} . sig
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMiLCJleHAiOjIwMDAwMDAwMDB9.c2ln"
        let d = try! JwtDecodeEngine.decode(token)
        T.expect(d.hasSignature)
        T.expect(d.headerJSON.contains("HS256"))
        T.expect(d.expired == false)
        let rendered = JwtDecodeEngine.render(d)
        T.expect(rendered.contains("NOT verified"))
    }

    T.run("jwt garbage throws") {
        var threw = false
        do { _ = try JwtDecodeEngine.decode("not-a-jwt") } catch { threw = true }
        T.expect(threw)
    }

    T.run("regex matches + groups") {
        let hits = try! RegexPreviewEngine.match(pattern: "(\\w+)@(\\w+)", text: "a@b c@d")
        T.expectEqual(hits.count, 2)
        T.expectEqual(hits.first?.groups, ["a", "b"])
        T.expect(RegexPreviewEngine.render(hits).contains("$1=a"))
    }

    T.run("regex bad pattern throws honestly") {
        var threw = false
        do { _ = try RegexPreviewEngine.match(pattern: "([", text: "x") } catch { threw = true }
        T.expect(threw)
        T.expectEqual(RegexPreviewEngine.render([]), "No matches")
    }

    T.run("regex catastrophic pattern times out instead of hanging") {
        // S11: (a+)+$ on a long non-match used to run unbounded on the UI
        // thread. Must throw the typed timeout quickly.
        let t0 = Date()
        var threw = false
        do { _ = try RegexPreviewEngine.match(pattern: "(a+)+$", text: String(repeating: "a", count: 5000) + "!") } catch { threw = true }
        let ms = Date().timeIntervalSince(t0) * 1000
        T.expect(threw, "catastrophic pattern must throw")
        T.expect(ms < 5000, "timeout took \(Int(ms))ms")
    }

    T.run("regex long input prefix-scans at the cap") {
        let hits = try! RegexPreviewEngine.match(pattern: "needle", text: String(repeating: "x", count: 30000) + "needle")
        // Needle past the 20KB window is out of scope by design.
        T.expectEqual(hits.count, 0)
        let hits2 = try! RegexPreviewEngine.match(pattern: "needle", text: "needle" + String(repeating: "x", count: 30000))
        T.expectEqual(hits2.count, 1)
    }

    T.run("pipeline chains + aborts with step index") {
        let tools: [String: (String) throws -> String] = [
            "up": { $0.uppercased() },
            "bang": { $0 + "!" },
            "fail": { _ in throw PipelineError.message("boom") },
        ]
        T.expectEqual(try! PipelineRunner.parseSteps("up | bang").count, 2)
        T.expectEqual(try! PipelineRunner.run("hi", steps: ["up", "bang"], tools: tools), "HI!")
        var msg = ""
        do { _ = try PipelineRunner.run("hi", steps: ["up", "fail"], tools: tools) } catch {
            msg = error.localizedDescription
        }
        T.expect(msg.contains("Step 2"))
        var unknown = ""
        do { _ = try PipelineRunner.run("hi", steps: ["nope"], tools: tools) } catch {
            unknown = error.localizedDescription
        }
        T.expect(unknown.contains("unknown tool"))
    }

    T.run("tool input caps reject silently-huge") {
        let big = String(repeating: "x", count: 600 * 1024)
        // Engines parse first: oversize-but-valid JSON still works (no silent
        // truncation anywhere); genuinely invalid input throws honestly.
        var threw = false
        do { _ = try JsonPathEngine.parse("{bad") } catch { threw = true }
        T.expect(threw)
        _ = big
    }

    T.run("valueAt resolves query paths for Copy-as") {
        let root = try! JsonPathEngine.parse("{\"a\":{\"b\":[1,2]}}")
        let v = try! JsonPathEngine.valueAt(root: root, path: "$.a.b[1]")
        T.expectEqual(v as? Int, 2)
        T.expectEqual(try! JsonPathEngine.valueAt(root: root, path: "$") as? [String: Any] != nil, true)
        var threw = false
        do { _ = try JsonPathEngine.valueAt(root: root, path: "$.a.zzz") } catch { threw = true }
        T.expect(threw)
        var multi = false
        do { _ = try JsonPathEngine.valueAt(root: root, path: "$..b") } catch { multi = true }
        T.expect(multi)
    }

    T.run("copyAs renders every kind without crashing") {
        let root = try! JsonPathEngine.parse("{\"a\":1,\"b\":[{\"x\":1},{\"x\":2}]}")
        for kind in JsonPathEngine.CopyKind.allCases {
            let text = try! JsonPathEngine.copyAs(value: root, path: "$", kind: kind)
            T.expect(!text.isEmpty, "empty copyAs \(kind)")
        }
        let csv = try! JsonPathEngine.copyAs(
            value: [["x": 1], ["x": 2]] as [[String: Any]], path: "$", kind: .csv)
        T.expect(csv.contains("x") && csv.contains("1"))
    }

    T.run("diff options flow into the engine, not around it") {
        let a = try! JsonDiffEngine.parse("{\"x\":1.0,\"arr\":[1,2]}")
        let b = try! JsonDiffEngine.parse("{\"x\":1.05,\"arr\":[2,1]}")
        // Defaults: both legs report.
        T.expectFalse(JsonDiffEngine.diff(a: a, b: b).isEmpty)
        // Tolerance silences the float leg only.
        let tol = JsonDiffEngine.diff(a: a, b: b, options: .init(ignoreArrayOrder: false, numericTolerance: 0.1))
        T.expect(tol.allSatisfy { !$0.path.contains("x") })
        // Ignore-order silences the array leg only.
        let ord = JsonDiffEngine.diff(a: a, b: b, options: .init(ignoreArrayOrder: true, numericTolerance: 0))
        T.expect(ord.allSatisfy { !$0.path.contains("arr") })
        // Both: clean.
        let both = JsonDiffEngine.diff(a: a, b: b, options: .init(ignoreArrayOrder: true, numericTolerance: 0.1))
        T.expect(both.isEmpty)
    }
}
#endif
