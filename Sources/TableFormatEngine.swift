import Foundation
import Yams

// MARK: - Table/format conversion engine
//
// CSV <-> JSON, CSV/TSV -> Markdown table, XML pretty-print. Pure
// Foundation (manual CSV parser honoring quotes/embedded newlines,
// JSONSerialization, XMLDocument). YAML deliberately excluded: it needs a
// third-party parser and this project ships zero dependencies.
enum TableFormatEngine {
    // MARK: CSV parsing (RFC 4180-ish: quotes, doubled quotes, CRLF)

    static func parseCSV(_ input: String) throws -> [[String]] {
        var rows: [[String]] = []
        var field = ""
        var row: [String] = []
        var inQuotes = false
        var hasContent = false
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            hasContent = true
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\""); i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"", field.isEmpty {
                inQuotes = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r" {
                if c == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if inQuotes {
            throw DevToolsError.message("Unclosed quote in CSV input")
        }
        if hasContent {
            row.append(field)
            rows.append(row)
        }
        // Drop the single trailing empty row a final newline produces.
        if rows.count > 1, rows.last?.allSatisfy(\.isEmpty) == true {
            rows.removeLast()
        }
        return rows.filter { !$0.allSatisfy(\.isEmpty) }
    }

    static func csvField(_ s: String, delimiter: String = ",") -> String {
        guard s.contains(delimiter) || s.contains("\"") || s.contains("\n") || s.contains("\r") else {
            return s
        }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func csvToJSON(_ input: String) throws -> String {
        let rows = try parseCSV(input)
        guard rows.count >= 2 else {
            throw DevToolsError.message("Need a header row plus at least one data row")
        }
        let headers = rows[0]
        let objects = rows.dropFirst().map { row -> [String: String] in
            var obj: [String: String] = [:]
            for (index, header) in headers.enumerated() {
                obj[header] = index < row.count ? row[index] : ""
            }
            return obj
        }
        let data = try JSONSerialization.data(
            withJSONObject: Array(objects),
            options: [.prettyPrinted, .sortedKeys])
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    static func jsonToCSV(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            throw DevToolsError.message("Input is not valid JSON")
        }
        let objects: [[String: Any]]
        if let array = root as? [[String: Any]] {
            objects = array
        } else if let single = root as? [String: Any] {
            objects = [single]
        } else {
            throw DevToolsError.message("Need a JSON array of objects (or one object)")
        }
        guard !objects.isEmpty else {
            throw DevToolsError.message("JSON array is empty")
        }
        var headers: [String] = []
        for obj in objects {
            for key in obj.keys where !headers.contains(key) { headers.append(key) }
        }
        var lines = [headers.map { csvField($0) }.joined(separator: ",")]
        for obj in objects {
            lines.append(headers.map { key -> String in
                let value = obj[key]
                if let value { return csvField(jsonScalar(value)) }
                return ""
            }.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    private static func jsonScalar(_ value: Any) -> String {
        if let s = value as? String { return s }
        if value is NSNull { return "" }
        // Bool before NSNumber (Bool bridges to NSNumber). Containers only
        // reach JSONSerialization: bare scalars throw an NSException there,
        // which Swift try? cannot catch (crashed the suite once).
        if let b = value as? Bool { return b ? "true" : "false" }
        if let n = value as? NSNumber { return n.stringValue }
        if (value as? [Any]) != nil || (value as? [String: Any]) != nil,
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) { return s }
        return "\(value)"
    }

    /// CSV or TSV (tab presence decides) -> padded Markdown table.
    static func markdownTable(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste CSV or TSV rows")
        }
        let delimiter: Character = trimmed.contains("\t") ? "\t" : ","
        let rows: [[String]]
        if delimiter == "\t" {
            rows = trimmed.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
        } else {
            rows = try parseCSV(trimmed)
        }
        let clean = rows.filter { !$0.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) }
        guard clean.count >= 1 else {
            throw DevToolsError.message("No rows found")
        }
        let width = clean.map(\.count).max() ?? 0
        let padded = clean.map { row in
            row + Array(repeating: "", count: max(0, width - row.count))
        }
        // Pipes inside cells break tables: escape them.
        let esc: ([String]) -> [String] = {
            $0.map { $0.replacingOccurrences(of: "|", with: "\\|") }
        }
        let colWidths = (0..<width).map { col in
            padded.map { esc($0)[col].count }.max() ?? 3
        }
        func line(_ cells: [String]) -> String {
            "| " + zip(esc(cells), colWidths).map { cell, w in
                cell + String(repeating: " ", count: max(0, w - cell.count))
            }.joined(separator: " | ") + " |"
        }
        var out = [line(padded[0])]
        out.append("| " + colWidths.map { String(repeating: "-", count: max(3, $0)) }.joined(separator: " | ") + " |")
        out += padded.dropFirst().map(line)
        return out.joined(separator: "\n")
    }

    static func formatXML(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste XML")
        }
        do {
            let doc = try XMLDocument(xmlString: trimmed, options: [])
            doc.characterEncoding = "UTF-8"
            return doc.xmlString(options: [.nodePrettyPrint])
        } catch {
            throw DevToolsError.message("Input is not valid XML (\(error.localizedDescription))")
        }
    }

    // MARK: - YAML (Yams — the one third-party dependency, see Package.swift)

    /// YAML mapping/sequence -> pretty JSON. Scalars at the top level
    /// refuse honestly (a converter needs structure, not a bare string).
    static func yamlToJSON(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste YAML")
        }
        let loaded: Any?
        do {
            loaded = try Yams.load(yaml: trimmed)
        } catch {
            throw DevToolsError.message("Input is not valid YAML (\(error.localizedDescription))")
        }
        guard let value = loaded, JSONSerialization.isValidJSONObject(value) else {
            throw DevToolsError.message("YAML must hold a mapping or sequence, not a bare scalar")
        }
        let data = try JSONSerialization.data(withJSONObject: value,
                                              options: [.prettyPrinted, .sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// JSON -> YAML via libYAML serialization (anchors/aliases preserved
    /// by the library, not hand-flattened).
    static func jsonToYAML(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DevToolsError.message("Paste JSON")
        }
        guard let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(root) else {
            throw DevToolsError.message("Input is not valid JSON")
        }
        do {
            return try Yams.dump(object: normalizeForYAML(root))
        } catch {
            throw DevToolsError.message("Couldn't render YAML (\(error.localizedDescription))")
        }
    }

    /// Restores scalar types JSONSerialization erases: its booleans arrive
    /// as NSNumber, which Yams renders numerically ("true" -> "1e+0").
    /// CFBoolean check recovers real bools; integral numbers become Int so
    /// "1" dumps as "1", not "1e+0". Recurses containers.
    static func normalizeForYAML(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            return dict.mapValues(normalizeForYAML)
        }
        if let array = value as? [Any] {
            return array.map(normalizeForYAML)
        }
        if let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        // Strings never reach here as NSNumber (bridging fails the cast),
        // so this branch is numbers only: integrals dump as ints.
        if let number = value as? NSNumber {
            let double = number.doubleValue
            if double.truncatingRemainder(dividingBy: 1) == 0,
               double >= Double(Int.min), double <= Double(Int.max) {
                return Int(double)
            }
            return double
        }
        return value
    }
}
