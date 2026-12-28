import Foundation

// MARK: - Converter Result
// One parsed "convert this" answer surfaced as a row in the palette's search
// results. id is the normalized query so results stay stable across renders.

struct ConverterResult: Identifiable, Equatable {
    let query: String
    let icon: String
    let title: String          // "512 MB in GB"
    let detail: String         // "1 MB = 0.000977 GB" / rate line / scale names
    let answer: String         // "0.5"
    let answerSuffix: String   // "GB" (empty for number bases)
    let copyText: String       // exactly what a paste should contain
    let isApproximate: Bool    // true when a fallback/offline value was used

    var id: String { query }
}

// MARK: - Converter Engine
// Pure, dependency-free query parser for the palette's in-search converter.
// Understands data/length/mass/time/speed/volume units, temperature,
// number bases (hex/bin/oct), and currency. Currency rates come from the
// caller: nil fxRates means the built-in snapshot is used and the result is
// flagged approximate. Byte units follow the binary convention (KB = 1024 B;
// KiB, MiB, GiB are accepted synonyms with their proper labels).

enum ConverterEngine {

    // MARK: Unit tables

    enum Kind: Equatable {
        case data, length, mass, time, speed, volume, temperature, currency, base
    }

    struct UnitDef {
        let kind: Kind
        let factor: Double   // relative to the category's base unit
        let display: String
    }

    static let fallbackRatesUSD: [String: Double] = [
        // Approximate snapshot (USD = 1), used only until a live fetch lands
        // in the local cache. Every currency row derived from this table is
        // flagged "approx" in the UI so it is never mistaken for a live quote.
        "usd": 1.0, "eur": 0.90, "gbp": 0.76, "jpy": 147.0, "chf": 0.85,
        "cad": 1.38, "aud": 1.52, "nzd": 1.66, "sek": 10.2, "inr": 84.5,
        "cny": 7.15, "krw": 1340.0, "sgd": 1.32, "hkd": 7.80, "brl": 5.45,
        "mxn": 18.6, "btc": 0.0000112, "eth": 0.000295,
    ]

    private static let units: [String: UnitDef] = {
        var map: [String: UnitDef] = [:]
        let binary = 1024.0
        // Data (byte base, binary convention)
        map["b"] = UnitDef(kind: .data, factor: 1, display: "B")
        map["byte"] = UnitDef(kind: .data, factor: 1, display: "B")
        map["bytes"] = UnitDef(kind: .data, factor: 1, display: "B")
        map["bit"] = UnitDef(kind: .data, factor: 0.125, display: "bit")
        map["bits"] = UnitDef(kind: .data, factor: 0.125, display: "bit")
        map["kb"] = UnitDef(kind: .data, factor: binary, display: "KB")
        map["kilobyte"] = map["kb"]!; map["kilobytes"] = map["kb"]!
        map["kib"] = UnitDef(kind: .data, factor: binary, display: "KiB")
        map["kibibyte"] = map["kib"]!; map["kibibytes"] = map["kib"]!
        map["mb"] = UnitDef(kind: .data, factor: binary * binary, display: "MB")
        map["megabyte"] = map["mb"]!; map["megabytes"] = map["mb"]!
        map["mib"] = UnitDef(kind: .data, factor: binary * binary, display: "MiB")
        map["mebibyte"] = map["mib"]!
        map["gb"] = UnitDef(kind: .data, factor: pow(binary, 3), display: "GB")
        map["gigabyte"] = map["gb"]!; map["gigabytes"] = map["gb"]!
        map["gib"] = UnitDef(kind: .data, factor: pow(binary, 3), display: "GiB")
        map["gibibyte"] = map["gib"]!
        map["tb"] = UnitDef(kind: .data, factor: pow(binary, 4), display: "TB")
        map["terabyte"] = map["tb"]!; map["terabytes"] = map["tb"]!
        map["tib"] = UnitDef(kind: .data, factor: pow(binary, 4), display: "TiB")
        map["pb"] = UnitDef(kind: .data, factor: pow(binary, 5), display: "PB")
        map["petabyte"] = map["pb"]!

        // Length (meter base)
        map["mm"] = UnitDef(kind: .length, factor: 0.001, display: "mm")
        map["millimeter"] = map["mm"]!; map["millimeters"] = map["mm"]!
        map["cm"] = UnitDef(kind: .length, factor: 0.01, display: "cm")
        map["centimeter"] = map["cm"]!; map["centimeters"] = map["cm"]!
        map["m"] = UnitDef(kind: .length, factor: 1, display: "m")
        map["meter"] = map["m"]!; map["meters"] = map["m"]!; map["metre"] = map["m"]!
        map["km"] = UnitDef(kind: .length, factor: 1000, display: "km")
        map["kilometer"] = map["km"]!; map["kilometers"] = map["km"]!
        map["in"] = UnitDef(kind: .length, factor: 0.0254, display: "in")
        map["inch"] = map["in"]!; map["inches"] = map["in"]!
        map["ft"] = UnitDef(kind: .length, factor: 0.3048, display: "ft")
        map["foot"] = map["ft"]!; map["feet"] = map["ft"]!
        map["yd"] = UnitDef(kind: .length, factor: 0.9144, display: "yd")
        map["yard"] = map["yd"]!; map["yards"] = map["yd"]!
        map["mi"] = UnitDef(kind: .length, factor: 1609.344, display: "mi")
        map["mile"] = map["mi"]!; map["miles"] = map["mi"]!

        // Mass (kilogram base)
        map["mg"] = UnitDef(kind: .mass, factor: 1e-6, display: "mg")
        map["milligram"] = map["mg"]!
        map["g"] = UnitDef(kind: .mass, factor: 0.001, display: "g")
        map["gram"] = map["g"]!; map["grams"] = map["g"]!
        map["kg"] = UnitDef(kind: .mass, factor: 1, display: "kg")
        map["kilogram"] = map["kg"]!; map["kilograms"] = map["kg"]!
        map["lb"] = UnitDef(kind: .mass, factor: 0.45359237, display: "lb")
        map["lbs"] = map["lb"]!; map["pound"] = map["lb"]!; map["pounds"] = map["lb"]!
        map["oz"] = UnitDef(kind: .mass, factor: 0.028349523125, display: "oz")
        map["ounce"] = map["oz"]!; map["ounces"] = map["oz"]!
        map["st"] = UnitDef(kind: .mass, factor: 6.35029318, display: "st")
        map["stone"] = map["st"]!; map["stones"] = map["st"]!

        // Time (second base)
        map["ms"] = UnitDef(kind: .time, factor: 0.001, display: "ms")
        map["millisecond"] = map["ms"]!; map["milliseconds"] = map["ms"]!
        map["s"] = UnitDef(kind: .time, factor: 1, display: "s")
        map["sec"] = map["s"]!; map["second"] = map["s"]!; map["seconds"] = map["s"]!
        map["min"] = UnitDef(kind: .time, factor: 60, display: "min")
        map["mins"] = map["min"]!; map["minute"] = map["min"]!; map["minutes"] = map["min"]!
        map["h"] = UnitDef(kind: .time, factor: 3600, display: "h")
        map["hr"] = map["h"]!; map["hrs"] = map["h"]!; map["hour"] = map["h"]!; map["hours"] = map["h"]!
        map["d"] = UnitDef(kind: .time, factor: 86400, display: "d")
        map["day"] = map["d"]!; map["days"] = map["d"]!
        map["wk"] = UnitDef(kind: .time, factor: 604800, display: "wk")
        map["week"] = map["wk"]!; map["weeks"] = map["wk"]!

        // Speed (m/s base)
        map["mps"] = UnitDef(kind: .speed, factor: 1, display: "m/s")
        map["m/s"] = map["mps"]!
        map["kmh"] = UnitDef(kind: .speed, factor: 1000.0 / 3600.0, display: "km/h")
        map["kph"] = map["kmh"]!; map["km/h"] = map["kmh"]!
        map["mph"] = UnitDef(kind: .speed, factor: 1609.344 / 3600.0, display: "mph")
        map["kn"] = UnitDef(kind: .speed, factor: 1852.0 / 3600.0, display: "kn")
        map["knot"] = map["kn"]!; map["knots"] = map["kn"]!

        // Volume (liter base)
        map["ml"] = UnitDef(kind: .volume, factor: 0.001, display: "ml")
        map["milliliter"] = map["ml"]!; map["milliliters"] = map["ml"]!
        map["l"] = UnitDef(kind: .volume, factor: 1, display: "L")
        map["liter"] = map["l"]!; map["liters"] = map["l"]!; map["litre"] = map["l"]!
        map["tsp"] = UnitDef(kind: .volume, factor: 0.00492892159375, display: "tsp")
        map["tbsp"] = UnitDef(kind: .volume, factor: 0.01478676478125, display: "tbsp")
        map["floz"] = UnitDef(kind: .volume, factor: 0.0295735295625, display: "fl oz")
        map["fl oz"] = map["floz"]!
        map["cup"] = UnitDef(kind: .volume, factor: 0.2365882365, display: "cup")
        map["cups"] = map["cup"]!
        map["pt"] = UnitDef(kind: .volume, factor: 0.473176473, display: "pt")
        map["pint"] = map["pt"]!; map["pints"] = map["pt"]!
        map["qt"] = UnitDef(kind: .volume, factor: 0.946352946, display: "qt")
        map["quart"] = map["qt"]!; map["quarts"] = map["qt"]!
        map["gal"] = UnitDef(kind: .volume, factor: 3.785411784, display: "gal")
        map["gallon"] = map["gal"]!; map["gallons"] = map["gal"]!

        return map
    }()

    private enum TempScale: String {
        case c, f, k
        var display: String { rawValue.uppercased() }
        var longName: String {
            switch self { case .c: return "Celsius"; case .f: return "Fahrenheit"; case .k: return "Kelvin" }
        }
        func toCelsius(_ v: Double) -> Double {
            switch self { case .c: return v; case .f: return (v - 32) * 5 / 9; case .k: return v - 273.15 }
        }
        static func fromCelsius(_ c: Double, to scale: TempScale) -> Double {
            switch scale { case .c: return c; case .f: return c * 9 / 5 + 32; case .k: return c + 273.15 }
        }
    }

    private static let tempAliases: [String: TempScale] = {
        var map: [String: TempScale] = [:]
        for scale in [TempScale.c, .f, .k] {
            map[scale.rawValue] = scale
            map[scale.longName.lowercased()] = scale
        }
        map["degrees"] = .c
        return map
    }()

    private static let currencyNames: [String: String] = {
        var map: [String: String] = [:]
        func add(_ code: String, _ names: [String]) {
            for n in names { map[n] = code }
        }
        add("usd", ["usd", "dollar", "dollars", "us dollar", "us dollars"])
        add("eur", ["eur", "euro", "euros"])
        add("gbp", ["gbp", "british pound", "british pounds"])
        add("jpy", ["jpy", "yen"])
        add("chf", ["chf", "swiss franc", "swiss francs", "franc", "francs"])
        add("cad", ["cad", "canadian dollar", "canadian dollars"])
        add("aud", ["aud", "australian dollar", "australian dollars"])
        add("nzd", ["nzd", "new zealand dollar", "new zealand dollars"])
        add("sek", ["sek", "swedish krona", "krona", "kronor"])
        add("inr", ["inr", "indian rupee", "indian rupees", "rupee", "rupees"])
        add("cny", ["cny", "yuan", "renminbi", "rmb"])
        add("krw", ["krw", "won", "south korean won"])
        add("sgd", ["sgd", "singapore dollar", "singapore dollars"])
        add("hkd", ["hkd", "hong kong dollar", "hong kong dollars"])
        add("brl", ["brl", "brazilian real", "real", "reais"])
        add("mxn", ["mxn", "mexican peso", "peso", "pesos"])
        add("btc", ["btc", "bitcoin"])
        add("eth", ["eth", "ethereum", "ether"])
        return map
    }()

    // MARK: - Entry point

    /// Unit kind for a unit name ("mb" → .data, nil when unknown).
    /// Powers multi-target conversion + honest incompatible-dimension
    /// errors in ConverterMulti without duplicating the tables.
    static func kind(of unit: String) -> Kind? {
        units[unit.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)]?.kind
    }

    /// Currency code for a currency name ("dollars" → "usd").
    static func currencyCode(of name: String) -> String? {
        currencyNames[name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// All units of a kind, largest factor first (for toBest auto-scale).
    static func units(of kind: Kind) -> [(key: String, display: String, factor: Double)] {
        units.compactMap { key, def in
            def.kind == kind ? (key, def.display, def.factor) : nil
        }.sorted { $0.factor > $1.factor }
    }

    static func convert(_ rawQuery: String, fxRates: [String: Double]? = nil) -> ConverterResult? {        let q = normalize(rawQuery)
        guard q.count >= 4 else { return nil }
        if let base = parseNumberBase(q) { return base }
        if let scaled = parseScaled(q) { return scaled }
        if let money = parseCurrency(q, fxRates: fxRates) { return money }
        if let temperature = parseTemperature(q) { return temperature }
        if let zoned = WorldClockEngine.convertQuery(rawQuery) { return zoned }
        return nil
    }

    // MARK: - Parsing helpers

    private static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
        s = s.replacingOccurrences(of: "->", with: " to ")
        s = s.replacingOccurrences(of: "→", with: " to ")
        s = s.replacingOccurrences(of: "=", with: " to ")
        s = s.replacingOccurrences(of: ",", with: "")
        // Collapse whitespace runs.
        let ws = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return ws.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits a query into whitespace words after ungluing number+unit runs
    /// like "512mb" or "2h".
    /// Regexes are compiled once, this runs on every palette keystroke.
    private static let unglueRegex: NSRegularExpression? = try? NSRegularExpression(pattern: "(-?\\d+(?:\\.\\d+)?)([a-z]+)")
    private static let numberTokenRegex: NSRegularExpression? = try? NSRegularExpression(pattern: "^-?\\d+(?:\\.\\d+)?$")

    private static func words(_ q: String) -> [String] {
        var s = q
        if let regex = unglueRegex {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "$1 $2")
        }
        return s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static let connectors: Set<String> = ["in", "to", "as"]

    /// Locates the "X <unit> in <unit>" structure. Returns the numeric token,
    /// the from-unit words, and the to-unit words.
    private static func splitConversion(_ q: String) -> (value: String, from: String, to: String)? {
        let w = words(q)
        guard w.count >= 4, let value = firstToken(w[0]), !value.isEmpty else { return nil }
        guard let c = w.indices.first(where: { connectors.contains(w[$0]) }), c >= 2, c + 1 < w.count else {
            return nil
        }
        let from = w[1..<c].joined(separator: " ")
        let to = w[(c + 1)...].joined(separator: " ")
        guard !from.isEmpty, !to.isEmpty else { return nil }
        return (value, from, to)
    }

    private static func firstToken(_ token: String) -> String? {
        let t = token
        guard let regex = numberTokenRegex else { return nil }
        let range = NSRange(t.startIndex..., in: t)
        return regex.firstMatch(in: t, range: range) != nil ? t : nil
    }

    static func parseNumber(_ s: String) -> Double? {
        Double(s)
    }

    // MARK: Scalar (factor-based) units

    private static func parseScaled(_ q: String) -> ConverterResult? {
        guard let (valueToken, fromRaw, toRaw) = splitConversion(q),
              let value = parseNumber(valueToken),
              let from = units[fromRaw], let to = units[toRaw],
              from.kind == to.kind else { return nil }
        let converted = value * from.factor / to.factor
        let detail = "1 \(from.display) = \(formatNumber(from.factor / to.factor)) \(to.display)"
        return result(query: q, fromDisplay: from.display, toDisplay: to.display,
                      valueToken: valueToken, converted: converted, toDisplayUnit: to.display,
                      detail: detail, icon: icon(for: from.kind), approx: false)
    }

    // MARK: Currency

    private static func parseCurrency(_ q: String, fxRates: [String: Double]?) -> ConverterResult? {
        guard let (valueToken, fromRaw, toRaw) = splitConversion(q),
              let value = parseNumber(valueToken),
              let fromCode = currencyNames[fromRaw], let toCode = currencyNames[toRaw] else { return nil }

        // Live rates win; a code missing from the live table falls back to the
        // snapshot and the whole row is flagged approximate so the UI can say
        // so (a partly-live quote is still not a real one).
        var fromRate: Double?
        var toRate: Double?
        var approx = true
        if let live = fxRates, !live.isEmpty {
            fromRate = live[fromCode] ?? fallbackRatesUSD[fromCode]
            toRate = live[toCode] ?? fallbackRatesUSD[toCode]
            approx = live[fromCode] == nil || live[toCode] == nil
        } else {
            fromRate = fallbackRatesUSD[fromCode]
            toRate = fallbackRatesUSD[toCode]
        }
        guard let fromRate, let toRate, fromRate > 0, toRate > 0 else { return nil }

        let converted = value * toRate / fromRate
        let fromDisplay = fromCode.uppercased()
        let toDisplay = toCode.uppercased()
        let rateLine = "1 \(fromDisplay) = \(formatNumber(toRate / fromRate)) \(toDisplay)"
        let detail = approx ? "\(rateLine) · approximate rates" : "\(rateLine) · live rates"
        return result(query: q, fromDisplay: fromDisplay, toDisplay: toDisplay,
                      valueToken: valueToken, converted: converted, toDisplayUnit: toDisplay,
                      detail: detail, icon: icon(for: .currency), approx: approx)
    }

    // MARK: Temperature

    private static func parseTemperature(_ q: String) -> ConverterResult? {
        guard let (valueToken, fromRaw, toRaw) = splitConversion(q),
              let value = parseNumber(valueToken),
              let from = tempAliases[fromRaw], let to = tempAliases[toRaw] else { return nil }
        let celsius = from.toCelsius(value)
        let converted = TempScale.fromCelsius(celsius, to: to)
        let detail = "\(from.longName) → \(to.longName)"
        return result(query: q, fromDisplay: from.display, toDisplay: to.display,
                      valueToken: valueToken, converted: converted, toDisplayUnit: to.display,
                      detail: detail, icon: icon(for: .temperature), approx: false)
    }

    // MARK: Number bases

    private static let baseWords: [String: (radix: Int, name: String)] = [
        "hex": (16, "hexadecimal"), "hexadecimal": (16, "hexadecimal"),
        "bin": (2, "binary"), "binary": (2, "binary"),
        "oct": (8, "octal"), "octal": (8, "octal"),
        "dec": (10, "decimal"), "decimal": (10, "decimal"),
    ]

    private static func parseNumberBase(_ q: String) -> ConverterResult? {
        // Hex/bin/oct literals must NOT go through the number-unit glue splitter
        // (it would break "0xff" into "0 xff"), so this parser tokenizes on
        // whitespace only.
        let w = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !w.isEmpty else { return nil }

        func radixOf(_ token: String) -> Int {
            if token.hasPrefix("0x") { return 16 }
            if token.hasPrefix("0b") { return 2 }
            if token.hasPrefix("0o") { return 8 }
            return 10
        }
        func digits(_ token: String) -> String {
            if token.hasPrefix("0x") || token.hasPrefix("0b") || token.hasPrefix("0o") {
                return String(token.dropFirst(2))
            }
            return token
        }
        func parseInteger(_ token: String) -> Int64? {
            let radix = radixOf(token)
            let raw = digits(token)
            guard !raw.isEmpty else { return nil }
            return Int64(raw, radix: radix)
        }
        func baseName(forRadix r: Int) -> String {
            switch r { case 2: return "binary"; case 8: return "octal"; case 16: return "hexadecimal"; default: return "decimal" }
        }

        var source: Int64?
        var sourceRadix = 10
        var targetRadix = 10
        var targetName = "decimal"

        if w.count == 3, connectors.contains(w[1]), let t = baseWords[w[2]] {
            // "<number> in <base>", the number may itself be a prefixed literal.
            guard let n = parseInteger(w[0]) else { return nil }
            source = n
            sourceRadix = radixOf(w[0])
            targetRadix = t.radix
            targetName = t.name
        } else if w.count == 1, radixOf(w[0]) != 10, let n = parseInteger(w[0]) {
            // Bare "0xff" → decimal
            source = n
            sourceRadix = radixOf(w[0])
        } else {
            return nil
        }

        guard let value = source else { return nil }
        let converted = String(value, radix: targetRadix).uppercased()
        let prefixed: String
        switch targetRadix {
        case 2: prefixed = "0b" + converted
        case 8: prefixed = "0o" + converted
        case 16: prefixed = "0x" + converted
        default: prefixed = converted
        }
        let answer = targetRadix == 10 ? converted : prefixed
        let sourceToken = valueTokenString(value, radix: sourceRadix)
        let detail = "\(baseName(forRadix: sourceRadix).capitalized) → \(baseName(forRadix: targetRadix).capitalized)"
        return ConverterResult(
            query: q,
            icon: icon(for: .base),
            title: "\(sourceToken) in \(targetName)",
            detail: detail,
            answer: answer,
            answerSuffix: "",
            copyText: answer,
            isApproximate: false
        )
    }

    private static func valueTokenString(_ v: Int64, radix: Int) -> String {
        let s = String(v, radix: radix).uppercased()
        switch radix {
        case 2: return "0b" + s
        case 8: return "0o" + s
        case 16: return "0x" + s
        default: return s
        }
    }

    // MARK: Shared builders

    private static func result(query: String, fromDisplay: String, toDisplay: String,
                               valueToken: String, converted: Double, toDisplayUnit: String,
                               detail: String, icon: String, approx: Bool) -> ConverterResult {
        let answer = formatNumber(converted)
        let suffix = toDisplayUnit.isEmpty ? "" : toDisplayUnit
        let copyText = suffix.isEmpty ? answer : "\(answer) \(suffix)"
        return ConverterResult(
            query: query,
            icon: icon,
            title: "\(valueToken) \(fromDisplay) in \(toDisplay)",
            detail: detail,
            answer: answer,
            answerSuffix: suffix,
            copyText: copyText,
            isApproximate: approx
        )
    }

    static func formatNumber(_ v: Double) -> String {
        if !v.isFinite { return "" }
        if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
        return String(format: "%.6g", v)
    }

    static func icon(for kind: Kind) -> String {
        switch kind {
        case .data: return "internaldrive"
        case .length: return "ruler"
        case .mass: return "scalemass"
        case .time: return "clock"
        case .speed: return "speedometer"
        case .volume: return "drop.fill"
        case .temperature: return "thermometer"
        case .currency: return "dollarsign.circle.fill"
        case .base: return "number"
        }
    }
}
