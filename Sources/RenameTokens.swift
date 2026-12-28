import Foundation

// MARK: - RenameTokens
// Pure name-template engine (Foundation-only). One template replaces a
// stack of prefix/suffix/counter/date rules for the common intent
// ("IMG_{exif:yyyyMMdd}_{counter:1:03}"), ABFR tag-bubble pattern:
// `{orig}` `{ext}` `{counter:START:PAD}` `{date:FORMAT}` `{exif:FORMAT}`
// `{upper:…}` `{lower:…}`. Unknown `{…}` stays verbatim (single pass, no
// re-scan, same contract as SnippetTokenResolver).
//
// `{exif:…}` needs a capture date: render returns nil when the template
// asks for EXIF but none exists, and the planner blocks that row (same as
// the exifDate rule) instead of guessing.

enum RenameTokens {
    /// Renders `template`. `orig` excludes extension; `ext` excludes the
    /// dot (maybe empty). `index` is 0-based (counter shows index+start).
    /// Returns nil only when `{exif:…}` is required but `exifDate` is nil.
    static func render(template: String, orig: String, ext: String,
                       index: Int, date: Date = Date(), exifDate: Date? = nil) -> String? {
        var out = ""
        out.reserveCapacity(template.count + 16)
        var i = template.startIndex
        while i < template.endIndex {
            guard template[i] == "{",
                  let close = template[i...].firstIndex(of: "}"),
                  close > template.index(after: i) else {
                out.append(template[i])
                i = template.index(after: i)
                continue
            }
            let token = String(template[template.index(after: i)..<close])
            guard let rendered = resolve(token: token, orig: orig, ext: ext,
                                         index: index, date: date, exifDate: exifDate) else {
                return nil
            }
            out.append(rendered)
            i = template.index(after: close)
        }
        return out
    }

    private static func resolve(token: String, orig: String, ext: String,
                                index: Int, date: Date, exifDate: Date?) -> String? {
        switch token {
        case "orig", "name": return orig
        case "ext": return ext
        case "date": return fmt(date, "yyyy-MM-dd")
        default: break
        }
        if token.hasPrefix("counter") {
            // {counter} {counter:START:PAD}, defaults 1 / 3.
            let args = token.dropFirst("counter".count)
                .split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            let start = args.count > 0 ? (Int(args[0]) ?? 1) : 1
            let pad = args.count > 1 ? (Int(args[1]) ?? 3) : 3
            return String(format: "%0\(max(1, pad))d", start + index)
        }
        if token.hasPrefix("date:") {
            return fmt(date, String(token.dropFirst("date:".count)))
        }
        if token.hasPrefix("exif:") {
            guard let exifDate else { return nil }
            return fmt(exifDate, String(token.dropFirst("exif:".count)))
        }
        if token.hasPrefix("upper:") {
            return String(token.dropFirst("upper:".count)).uppercased()
        }
        if token.hasPrefix("lower:") {
            return String(token.dropFirst("lower:".count)).lowercased()
        }
        return "{\(token)}"
    }

    private static func fmt(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format.isEmpty ? "yyyy-MM-dd" : format
        return f.string(from: date)
    }

    /// SMB/APFS-safe filename: `/` → `-` (Finder shows `:` as `/`),
    /// control chars dropped, trailing dots/spaces trimmed (Windows
    /// rejects them), blank → nil. The planner's existing blank/`/` blocks
    /// stay as the backstop; this makes templates produce shippable names.
    static func sanitizeFileName(_ s: String) -> String? {
        var out = s.replacingOccurrences(of: "/", with: "-")
        out = out.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init).joined()
        // Trailing dots/spaces break Windows/SMB round-trips.
        while out.hasSuffix(".") || out.hasSuffix(" ") { out = String(out.dropLast()) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? nil : out
    }
}
