import Foundation

// MARK: - JsonDiffEngine
// Pure semantic JSON diff (Foundation-only). Unlike the textual `diff`
// tool, this sorts keys and compares values: reorder noise never shows.
// Flags mirror the `json-diff` npm package (--ignore-array-order) plus
// json-semantic-diff numeric tolerance for float comparisons.
//
// Input convention: `A\n---\nB` (same split as the `diff` tool).

struct JsonDiffOp: Equatable {
    enum Kind: String { case added, removed, changed }
    var kind: Kind
    var path: String
    var oldPreview: String?
    var newPreview: String?
}

enum JsonDiffEngine {
    struct Options {
        var ignoreArrayOrder: Bool = false
        var numericTolerance: Double = 0
        var excludeKeys: Set<String> = []
    }

    static let separator = "\n---\n"

    static func splitToolInput(_ input: String) throws -> (a: String, b: String) {
        guard let range = input.range(of: separator) else {
            throw JsonDiffError.message("Use A\\n---\\nB (JSON on both sides)")
        }
        return (String(input[..<range.lowerBound]), String(input[range.upperBound...]))
    }

    static func diff(a: Any, b: Any, options: Options = Options()) -> [JsonDiffOp] {
        var out: [JsonDiffOp] = []
        walk(a: a, b: b, path: "$", options: options, out: &out)
        return out
    }

    static func render(_ ops: [JsonDiffOp]) -> String {
        guard !ops.isEmpty else { return "No differences" }
        return ops.map { op in
            switch op.kind {
            case .added: return "+ \(op.path): \(op.newPreview ?? "")"
            case .removed: return "- \(op.path): \(op.oldPreview ?? "")"
            case .changed: return "~ \(op.path): \(op.oldPreview ?? "") → \(op.newPreview ?? "")"
            }
        }.joined(separator: "\n")
    }

    static func parse(_ text: String) throws -> Any {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw JsonDiffError.message("Both sides need JSON") }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else {
            throw JsonDiffError.message("Invalid JSON on one side")
        }
        return obj
    }

    // MARK: - Private

    private static func walk(a: Any, b: Any, path: String, options: Options, out: inout [JsonDiffOp]) {
        if let da = a as? [String: Any], let db = b as? [String: Any] {
            for k in da.keys.sorted() where !options.excludeKeys.contains(k) {
                let p = path + "." + k
                if let vb = db[k] {
                    walk(a: da[k]!, b: vb, path: p, options: options, out: &out)
                } else {
                    out.append(JsonDiffOp(kind: .removed, path: p,
                                          oldPreview: JsonPathEngine.preview(da[k]!), newPreview: nil))
                }
            }
            for k in db.keys.sorted() where da[k] == nil && !options.excludeKeys.contains(k) {
                out.append(JsonDiffOp(kind: .added, path: path + "." + k,
                                      oldPreview: nil, newPreview: JsonPathEngine.preview(db[k]!)))
            }
            return
        }
        if let aa = a as? [Any], let ab = b as? [Any] {
            if options.ignoreArrayOrder {
                // Multiset match on normalized signatures: moved items vanish.
                var remaining = ab
                var missing: [(Int, Any)] = []
                for (i, el) in aa.enumerated() {
                    if let j = remaining.firstIndex(where: { normalizedEqual($0, el, options: options) }) {
                        remaining.remove(at: j)
                    } else {
                        missing.append((i, el))
                    }
                }
                for (i, el) in missing {
                    out.append(JsonDiffOp(kind: .removed, path: "\(path)[\(i)]",
                                          oldPreview: JsonPathEngine.preview(el), newPreview: nil))
                }
                for el in remaining {
                    out.append(JsonDiffOp(kind: .added, path: path + "[+]",
                                          oldPreview: nil, newPreview: JsonPathEngine.preview(el)))
                }
            } else if aa.count == ab.count {
                for (i, el) in aa.enumerated() {
                    walk(a: el, b: ab[i], path: "\(path)[\(i)]", options: options, out: &out)
                }
            } else {
                out.append(JsonDiffOp(kind: .changed, path: path,
                                      oldPreview: JsonPathEngine.preview(aa),
                                      newPreview: JsonPathEngine.preview(ab)))
            }
            return
        }
        if !scalarEqual(a, b, tolerance: options.numericTolerance) {
            out.append(JsonDiffOp(kind: .changed, path: path,
                                  oldPreview: JsonPathEngine.preview(a),
                                  newPreview: JsonPathEngine.preview(b)))
        }
    }

    private static func scalarEqual(_ a: Any, _ b: Any, tolerance: Double) -> Bool {
        if a is NSNull, b is NSNull { return true }
        // `is Bool` / `as? Bool` lie for NSNumber (1.0 reports as Bool):
        // ask CoreFoundation for the true type. __NSCFBoolean only.
        let aBool = isJSONBool(a), bBool = isJSONBool(b)
        if aBool || bBool {
            guard aBool, bBool,
                  let x = a as? Bool, let y = b as? Bool else { return false }
            return x == y
        }
        if let x = (a as? NSNumber)?.doubleValue, let y = (b as? NSNumber)?.doubleValue {
            return abs(x - y) <= tolerance
        }
        if let x = a as? String, let y = b as? String { return x == y }
        return false
    }

    private static func isJSONBool(_ v: Any) -> Bool {
        guard let obj = v as? NSObject else { return false }
        return CFGetTypeID(obj) == CFBooleanGetTypeID()
    }

    private static func normalizedEqual(_ a: Any, _ b: Any, options: Options) -> Bool {
        var probe: [JsonDiffOp] = []
        walk(a: a, b: b, path: "$", options: options, out: &probe)
        return probe.isEmpty
    }
}

enum JsonDiffError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
