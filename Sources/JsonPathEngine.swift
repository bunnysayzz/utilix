import Foundation

// MARK: - JsonPathEngine
// Pure JSON query engine (Foundation-only). dot-notation + bracket indices
// + `$..key` recursive descent + `*` wildcard, in the spirit of fx (`@`
// paths) and jdx (live dot-notation with bracket predicates lite).
//
// Input convention for the `json_path` tool: `QUERY\n---\nJSON`
// (mirrors the existing `diff` tool's `A\n---\nB` split).

struct JsonHit: Equatable {
    var path: String   // e.g. $.store.books[0].title
    var preview: String
    /// Resolved value for Copy-as (preview alone is lossy). Nil for hits
    /// built before valueAt existed (tests construct path+preview only).
    var value: Any? = nil

    static func == (lhs: JsonHit, rhs: JsonHit) -> Bool {
        lhs.path == rhs.path && lhs.preview == rhs.preview
    }
}

enum JsonPathEngine {
    static let separator = "\n---\n"

    /// Parses JSON text, throwing a human-readable error (never crashes on
    /// garbage; callers surface errorDescription inline like DevUtils).
    static func parse(_ text: String) throws -> Any {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw JsonPathError.message("Enter JSON to query")
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw JsonPathError.message("Input is not valid UTF-8 text")
        }
        do {
            return try JSONSerialization.jsonObject(with: data, options: [.allowFragments])
        } catch {
            throw JsonPathError.message("Invalid JSON: \(error.localizedDescription)")
        }
    }

    /// Runs `query` against a parsed value. Supported syntax:
    /// `$` (root), `.key` / `key` segments, `[n]` indices, `[*]` / `*`
    /// wildcard one level, `$..key` recursive descent. Returns hits with
    /// generalized paths (`$..key` hits carry their concrete path).
    static func query(_ root: Any, _ query: String) throws -> [JsonHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw JsonPathError.message("Enter a path query (e.g. $.store.title)") }
        if q == "$" { return [hit(path: "$", value: root)] }
        // Recursive descent: $..key
        if q.hasPrefix("$..") {
            let key = String(q.dropFirst(3))
            guard !key.isEmpty, !key.contains(".") , !key.contains("[") else {
                throw JsonPathError.message("After $.. use a single key (e.g. $..title)")
            }
            var out: [JsonHit] = []
            descend(root, key: key, base: "$", out: &out)
            return out
        }
        let stripped = q.hasPrefix("$.") ? String(q.dropFirst(2)) : (q.hasPrefix("$") ? String(q.dropFirst(1)) : q)
        let segments = try splitSegments(stripped)
        var current: [(path: String, value: Any)] = [("$", root)]
        for seg in segments {
            var next: [(path: String, value: Any)] = []
            for (path, value) in current {
                switch seg {
                case .key(let k):
                    if let dict = value as? [String: Any], let v = dict[k] {
                        next.append((path + "." + escapeKey(k), v))
                    }
                case .index(let i):
                    if let arr = value as? [Any], i >= 0, i < arr.count {
                        next.append((path + "[\(i)]", arr[i]))
                    }
                case .wildcard:
                    if let dict = value as? [String: Any] {
                        for k in dict.keys.sorted() {
                            next.append((path + "." + escapeKey(k), dict[k]!))
                        }
                    } else if let arr = value as? [Any] {
                        for (i, v) in arr.enumerated() {
                            next.append((path + "[\(i)]", v))
                        }
                    }
                }
            }
            current = next
            if current.isEmpty { break }
        }
        return current.map { hit(path: $0.path, value: $0.value) }
    }

    /// Splits `json_path` tool input into (query, json).
    static func splitToolInput(_ input: String) throws -> (query: String, json: String) {
        guard let range = input.range(of: separator) else {
            throw JsonPathError.message("Use QUERY\\n---\\nJSON (e.g. $.a.b\\n---\\n{\"a\":{\"b\":1}})")
        }
        let query = String(input[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let json = String(input[range.upperBound...])
        guard !query.isEmpty else { throw JsonPathError.message("Missing query before ---") }
        return (query, json)
    }

    // MARK: - Stats (JSON Hero insights-lite)

    struct JsonStats: Equatable {
        var depth: Int
        var totalKeys: Int
        var arrayCount: Int
        var nullCount: Int
        var types: [String]  // sorted unique type names
    }

    static func stats(_ root: Any) -> JsonStats {
        var depth = 1, keys = 0, arrays = 0, nulls = 0
        var types = Set<String>()
        walk(root, level: 1, depth: &depth, keys: &keys, arrays: &arrays, nulls: &nulls, types: &types)
        return JsonStats(depth: depth, totalKeys: keys, arrayCount: arrays,
                         nullCount: nulls, types: types.sorted())
    }

    private static func walk(_ v: Any, level: Int, depth: inout Int, keys: inout Int,
                             arrays: inout Int, nulls: inout Int, types: inout Set<String>) {
        depth = max(depth, level)
        switch v {
        case is [String: Any]:
            types.insert("object")
            guard let d = v as? [String: Any] else { return }
            keys += d.count
            for val in d.values {
                walk(val, level: level + 1, depth: &depth, keys: &keys,
                     arrays: &arrays, nulls: &nulls, types: &types)
            }
        case is [Any]:
            types.insert("array")
            arrays += 1
            guard let arr = v as? [Any] else { return }
            for val in arr {
                walk(val, level: level + 1, depth: &depth, keys: &keys,
                     arrays: &arrays, nulls: &nulls, types: &types)
            }
        case is NSNull: types.insert("null"); nulls += 1
        case is String: types.insert("string")
        // Bool before NSNumber, via CF type: `is Bool` matches plain
        // NSNumbers through bridging (see JsonDiffEngine.scalarEqual).
        case let n as NSNumber where isCFBool(n): types.insert("bool")
        case is NSNumber: types.insert("number")
        default: types.insert("value")
        }
    }

    private static func isCFBool(_ v: NSNumber) -> Bool {
        CFGetTypeID(v) == CFBooleanGetTypeID()
    }

    // MARK: - Copy-as (fx y/p/P pattern)

    enum CopyKind: String, CaseIterable {
        case path, jq, python, csv, typeScript, schema
    }

    /// Renders `value` found at `path` as the requested snippet kind.
    static func copyAs(value: Any, path: String, kind: CopyKind) throws -> String {
        switch kind {
        case .path:
            return path
        case .jq:
            return jqFilter(for: path)
        case .python:
            return "data" + pythonAccessor(for: path)
        case .csv:
            // Arrays of objects -> header + rows; anything else -> single value.
            if let rows = value as? [[String: Any]], let first = rows.first {
                let cols = first.keys.sorted()
                var lines = [cols.joined(separator: ",")]
                for row in rows {
                    lines.append(cols.map { csvCell(row[$0]) }.joined(separator: ","))
                }
                return lines.joined(separator: "\n")
            }
            return preview(value)
        case .typeScript:
            return typeScriptInterface(value: value, name: "Root")
        case .schema:
            return schemaJSON(value: value)
        }
    }

    // MARK: - Private

    private enum Segment { case key(String), index(Int), wildcard }

    private static func splitSegments(_ s: String) throws -> [Segment] {
        var out: [Segment] = []
        var current = ""
        var i = s.startIndex
        func flushKey() {
            let k = current.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out.append(k == "*" ? .wildcard : .key(k)) }
            current = ""
        }
        while i < s.endIndex {
            let c = s[i]
            if c == "." {
                flushKey()
            } else if c == "[" {
                flushKey()
                guard let close = s[i...].firstIndex(of: "]") else {
                    throw JsonPathError.message("Unclosed [ in query")
                }
                let inside = String(s[s.index(after: i)..<close]).trimmingCharacters(in: .whitespaces)
                if inside == "*" {
                    out.append(.wildcard)
                } else if let n = Int(inside) {
                    out.append(.index(n))
                } else {
                    throw JsonPathError.message("Bad index [\(inside)], use a number or *")
                }
                i = close
            } else {
                current.append(c)
            }
            i = s.index(after: i)
        }
        flushKey()
        guard !out.isEmpty else { throw JsonPathError.message("Empty path query") }
        return out
    }

    private static func descend(_ v: Any, key: String, base: String, out: inout [JsonHit]) {
        if let dict = v as? [String: Any] {
            for k in dict.keys.sorted() {
                let p = base + "." + escapeKey(k)
                if k == key { out.append(hit(path: p, value: dict[k]!)) }
                descend(dict[k]!, key: key, base: p, out: &out)
            }
        } else if let arr = v as? [Any] {
            for (i, el) in arr.enumerated() {
                descend(el, key: key, base: base + "[\(i)]", out: &out)
            }
        }
    }

    private static func hit(path: String, value: Any) -> JsonHit {
        JsonHit(path: path, preview: preview(value), value: value)
    }

    /// Resolves a generalized path (as produced by query, e.g.
    /// `$.store.books[0].title`) back to its value. Used by Copy-as, which
    /// needs the concrete value, not the preview string. Throws a
    /// human-readable error when the path no longer resolves.
    static func valueAt(root: Any, path: String) throws -> Any {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p == "$" || p.hasPrefix("$.") || p.hasPrefix("$[") else {
            throw JsonPathError.message("Bad path \(path)")
        }
        if p == "$" { return root }
        p = String(p.dropFirst())
        if p.hasPrefix(".") { p = String(p.dropFirst()) }
        let segments = try splitSegments(p)
        var current = root
        for seg in segments {
            switch seg {
            case .key(let k):
                guard let dict = current as? [String: Any], let v = dict[k] else {
                    throw JsonPathError.message("No value at \(path)")
                }
                current = v
            case .index(let i):
                guard let arr = current as? [Any], i >= 0, i < arr.count else {
                    throw JsonPathError.message("No value at \(path)")
                }
                current = arr[i]
            case .wildcard:
                throw JsonPathError.message("Copy-as needs one value, \(path) matches many")
            }
        }
        return current
    }

    static func preview(_ v: Any) -> String {
        if let s = v as? String { return s.count > 120 ? String(s.prefix(120)) + "…" : s }
        if v is NSNull { return "null" }
        // Scalars are not valid top-level JSONSerialization inputs (ObjC
        // exception, uncatchable), render directly. Bool before NSNumber:
        // Bool bridges to NSNumber and must not print as 1/0.
        if let b = v as? Bool { return b ? "true" : "false" }
        if let n = v as? NSNumber { return "\(n)" }
        if let data = try? JSONSerialization.data(
            withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed]),
           let s = String(data: data, encoding: .utf8) {
            return s.count > 200 ? String(s.prefix(200)) + "…" : s
        }
        return String(describing: v)
    }

    private static func escapeKey(_ k: String) -> String { k }

    private static func jqFilter(for path: String) -> String {
        var p = path
        if p.hasPrefix("$") { p = String(p.dropFirst()) }
        return p.isEmpty ? "." : "." + p.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func pythonAccessor(for path: String) -> String {
        // $.a.b[0] -> ["a"]["b"][0]
        var out = ""
        var p = path
        if p.hasPrefix("$") { p = String(p.dropFirst()) }
        var i = p.startIndex
        var current = ""
        while i < p.endIndex {
            let c = p[i]
            if c == "." {
                if !current.isEmpty { out += "[\"\(current)\"]"; current = "" }
            } else if c == "[" {
                if !current.isEmpty { out += "[\"\(current)\"]"; current = "" }
                if let close = p[i...].firstIndex(of: "]") {
                    out += String(p[i...close])
                    i = close
                }
            } else {
                current.append(c)
            }
            i = p.index(after: i)
        }
        if !current.isEmpty { out += "[\"\(current)\"]" }
        return out
    }

    private static func csvCell(_ v: Any?) -> String {
        guard let v else { return "" }
        let s = preview(v)
        return (s.contains(",") || s.contains("\"") || s.contains("\n"))
            ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    private static func typeScriptInterface(value: Any, name: String) -> String {
        "interface \(name) " + tsType(value, indent: "")
    }

    private static func tsType(_ v: Any, indent: String) -> String {
        let next = indent + "  "
        if let dict = v as? [String: Any] {
            if dict.isEmpty { return "{}" }
            let fields = dict.keys.sorted().map { k in
                "\(next)\(k): \(tsType(dict[k]!, indent: next));"
            }.joined(separator: "\n")
            return "{\n\(fields)\n\(indent)}"
        }
        if let arr = v as? [Any] {
            return arr.first.map { tsType($0, indent: indent) + "[]" } ?? "unknown[]"
        }
        if v is String { return "string" }
        if v is Bool { return "boolean" }
        if v is NSNumber { return "number" }
        if v is NSNull { return "null" }
        return "unknown"
    }

    private static func schemaJSON(value: Any) -> String {
        let schema = schemaNode(value)
        guard let data = try? JSONSerialization.data(
            withJSONObject: schema, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    private static func schemaNode(_ v: Any) -> [String: Any] {
        if let dict = v as? [String: Any] {
            var props: [String: Any] = [:]
            for k in dict.keys.sorted() { props[k] = schemaNode(dict[k]!) }
            return ["type": "object", "properties": props, "required": dict.keys.sorted()]
        }
        if let arr = v as? [Any] {
            return ["type": "array", "items": arr.first.map { schemaNode($0) } ?? [:]]
        }
        if v is String { return ["type": "string"] }
        if v is Bool { return ["type": "boolean"] }
        if v is NSNumber { return ["type": "number"] }
        if v is NSNull { return ["type": "null"] }
        return ["type": "string"]
    }
}

enum JsonPathError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
