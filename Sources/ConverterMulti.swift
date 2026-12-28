import Foundation

// MARK: - ConverterMulti
// Pure multi-target conversion + history + swap (Foundation-only). The
// single-pair engine stays untouched: this wrapper splits `100 USD to
// EUR,JPY` on commas BEFORE ConverterEngine.normalize strips them, runs
// one conversion per target, and reports typed errors (incompatible
// dimensions with a suggestion) instead of vanishing to nil.
//
// Frankfurter multi-quote + pint toBest patterns, adapted to the local
// unit tables via the ConverterEngine.kind/units accessors.

enum ConverterMulti {
    /// Splits `VALUE FROM in T1,T2` into head (`value from`) + targets.
    /// Returns nil when there is no connector or no targets.
    static func split(_ rawQuery: String) -> (head: String, targets: [String])? {
        var s = rawQuery.lowercased()
        s = s.replacingOccurrences(of: "->", with: " to ")
        s = s.replacingOccurrences(of: "→", with: " to ")
        s = s.replacingOccurrences(of: "=", with: " to ")
        // First connector occurrence separates head from target list.
        let connectors = [" in ", " to ", " as "]
        guard let range = connectors.compactMap({ s.range(of: $0) })
            .min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let head = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let tail = String(s[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        let targets = tail.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !head.isEmpty, !targets.isEmpty else { return nil }
        return (head, targets)
    }

    /// Runs one conversion per target (`head to <target>` each). Results
    /// preserve target order; unconvertible targets are skipped (the
    /// caller shows singleConvert for the first target's error context).
    static func convertAll(_ rawQuery: String, fxRates: [String: Double]? = nil) -> [ConverterResult] {
        guard let (head, targets) = split(rawQuery) else { return [] }
        return targets.compactMap { ConverterEngine.convert("\(head) to \($0)", fxRates: fxRates) }
    }

    /// Honest failure reason when a conversion yields nil: unknown units
    /// vs incompatible dimensions (with the from-kind named). Nil when
    /// both sides are simply unrecognized (caller stays quiet, the query
    /// was not a conversion at all).
    static func failureReason(head: String, target: String) -> String? {
        let fromWords = head.components(separatedBy: .whitespaces)
        guard fromWords.count >= 2 else { return nil }
        // Head is "value from-unit…": drop the leading number.
        let fromName = fromWords.dropFirst().joined(separator: " ")
        let fromKind = ConverterEngine.kind(of: fromName)
            ?? ConverterEngine.currencyCode(of: fromName).map { _ in ConverterEngine.Kind.currency }
        let toKind = ConverterEngine.kind(of: target)
            ?? ConverterEngine.currencyCode(of: target).map { _ in ConverterEngine.Kind.currency }
        switch (fromKind, toKind) {
        case (.some(let a), .some(let b)) where a != b:
            return "Can't convert \(describe(a)) to \(describe(b)), pick one kind."
        case (.some, .some):
            return nil  // same kind but engine refused (e.g. temperature edge)
        case (nil, .some), (.some, nil):
            return "Unknown unit, check the spelling."
        case (nil, nil):
            return nil  // not a conversion query at all
        }
    }

    /// Swaps from/to around the connector (`5 ft to cm` → `5 cm to ft`).
    /// Multi-target lists swap to the head's single from-unit only when
    /// there is exactly one target (else ambiguous, returns nil).
    static func swap(_ rawQuery: String) -> String? {
        guard let (head, targets) = split(rawQuery), targets.count == 1 else { return nil }
        let parts = head.components(separatedBy: .whitespaces)
        guard parts.count >= 2 else { return nil }
        let value = parts[0]
        let from = parts.dropFirst().joined(separator: " ")
        return "\(value) \(targets[0]) to \(from)"
    }

    /// Auto-scale: largest unit of the same kind with a converted value in
    /// [1, 1000) (pint toBest pattern). Nil when the unit is unknown.
    static func toBest(value: Double, unit: String) -> (display: String, converted: Double)? {
        guard let kind = ConverterEngine.kind(of: unit),
              kind != .temperature, kind != .currency, kind != .base else { return nil }
        let cands = ConverterEngine.units(of: kind)
        guard let fromFactor = cands.first(where: {
            $0.key == unit.lowercased() || $0.display.lowercased() == unit.lowercased()
        })?.factor else { return nil }
        let baseValue = value * fromFactor
        for u in cands {
            let v = baseValue / u.factor
            if v >= 1, v < 1000 { return (u.display, v) }
        }
        // Extremes: return the smallest/largest available.
        if let smallest = cands.last {
            return (smallest.display, baseValue / smallest.factor)
        }
        return nil
    }

    private static func describe(_ kind: ConverterEngine.Kind) -> String {
        switch kind {
        case .data: return "data"
        case .length: return "length"
        case .mass: return "mass"
        case .time: return "time"
        case .speed: return "speed"
        case .volume: return "volume"
        case .temperature: return "temperature"
        case .currency: return "currency"
        case .base: return "number bases"
        }
    }
}

// MARK: - ConverterHistory
// Last-N conversion queries (Frankfurter UX: ↑↓ history + copy-all).
// Pure value + UserDefaults persistence; cap 10, dedupes, newest first.

struct ConverterHistory: Equatable {
    static let maxEntries = 10
    static let defaultsKey = "utilix_converter_history"

    var queries: [String] = []

    mutating func record(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        queries.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        queries.insert(q, at: 0)
        if queries.count > Self.maxEntries {
            queries = Array(queries.prefix(Self.maxEntries))
        }
    }

    static func load() -> ConverterHistory {
        let saved = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        return ConverterHistory(queries: Array(saved.prefix(maxEntries)))
    }

    func save() {
        UserDefaults.standard.set(queries, forKey: Self.defaultsKey)
    }
}
