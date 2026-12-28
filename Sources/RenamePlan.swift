import Foundation
import ImageIO

/// Outcome of one rename batch. `cancelled` is deliberately separate from
/// `errors`: a stop is not a failure, and the caller has to keep the files that
/// were never processed staged rather than clearing them (audit BR4).
struct RenameBatchOutcome {
    var errors: [String] = []
    /// How many files actually moved (the reverse log's pair count).
    var applied: Int = 0
    var cancelled: Bool = false
}

// MARK: - Batch Rename Plan (pure engine, no I/O by default)
//
// Builds an old → new rename plan from an ordered rule stack. All filesystem
// access (EXIF dates, existence checks) is injected so the engine is fully
// unit-testable. References: 75lb/renamer dry-run plans, szyszka rule stacks,
// obsidian-bulk-renamer safety checklist (collision-block, APFS case-only
// temp-hop, persistent reverse log). Adapted concepts, original code.

/// One rename rule. Applied in stack order to the basename (extension kept).
enum RenameRule: Equatable {
    case replace(find: String, isRegex: Bool, replacement: String)
    case addPrefix(String)
    case addSuffix(String)
    case counter(start: Int, pad: Int, separator: String)
    case exifDate(format: String)
    case upperCase
    case lowerCase
    case trim
    /// Name template (`IMG_{exif:yyyyMMdd}_{counter:1:03}`). Renders from
    /// the pre-rule basename; `{exif:…}` without EXIF blocks the row.
    case template(String)
}

/// Per-file plan outcome.
enum RenameStatus: Equatable {
    case ok
    /// Proceeds but needs care (e.g. case-only on APFS → temp-hop).
    case warning(String)
    /// Must not execute (duplicate target, exists on disk, blank, illegal).
    case blocked(String)
}

struct RenameItem: Equatable {
    let oldURL: URL
    let newName: String
    let status: RenameStatus
    /// True when the rename differs by case only (needs a temp hop on
    /// case-insensitive APFS: name → name.tmp → NAME).
    let needsTempHop: Bool
    /// Where the EXIF/file-date value came from (nil unless a date rule
    /// ran): lets rows say "file date" vs "EXIF" honestly.
    let dateSource: DateSource?

    enum DateSource: String, Equatable {
        case exif, fileDate
    }

    var newURL: URL {
        oldURL.deletingLastPathComponent().appendingPathComponent(newName)
    }
}

/// Builds the plan. `exifDateFor` / `exists` default to live implementations;
/// tests inject fakes. Never touches the disk itself.
/// `fileDateFor` is the fallback when EXIF is absent (live: file creation
/// date; C6): image rows without EXIF no longer hard-block, they fall back
/// with the reason named in the item (see dateSource below).
func buildRenamePlan(
    files: [URL],
    rules: [RenameRule],
    exifDateFor: (URL) -> Date? = RenamePlanDefaults.exifDate,
    fileDateFor: (URL) -> Date? = RenamePlanDefaults.fileDate,
    exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
) -> [RenameItem] {
    var seenTargets = Set<String>()
    return files.enumerated().map { index, url in
        let ext = url.pathExtension
        var base = url.deletingPathExtension().lastPathComponent
        var blockedReason: String? = nil
        var warning: String? = nil
        var dateSource: RenameItem.DateSource? = nil

        /// Resolves EXIF first, file creation date second (C6 fallback).
        /// Returns nil only when both are absent (row genuinely blocks).
        func resolveDate() -> (date: Date, source: RenameItem.DateSource)? {
            if let date = exifDateFor(url) { return (date, .exif) }
            if let date = fileDateFor(url) { return (date, .fileDate) }
            return nil
        }

        for rule in rules {
            switch rule {
            case .replace(let find, let isRegex, let replacement):
                guard !find.isEmpty else { continue }
                if isRegex {
                    guard let regex = try? NSRegularExpression(pattern: find) else {
                        blockedReason = "Bad regex: \(find)"
                        break
                    }
                    let range = NSRange(base.startIndex..., in: base)
                    base = regex.stringByReplacingMatches(in: base, range: range, withTemplate: replacement)
                } else {
                    base = base.replacingOccurrences(of: find, with: replacement)
                }
            case .addPrefix(let text):
                base = text + base
            case .addSuffix(let text):
                base = base + text
            case .counter(let start, let pad, let separator):
                let number = start + index
                let padded = String(format: "%0\(max(1, pad))d", number)
                base = base + separator + padded
            case .exifDate(let format):
                guard let resolved = resolveDate() else {
                    blockedReason = "No date found in \(url.lastPathComponent) (no EXIF, no file date)"
                    break
                }
                dateSource = resolved.source
                let formatter = DateFormatter()
                formatter.dateFormat = format
                base = formatter.string(from: resolved.date)
            case .upperCase:
                base = base.uppercased()
            case .lowerCase:
                base = base.lowercased()
            case .trim:
                base = base.trimmingCharacters(in: .whitespacesAndNewlines)
            case .template(let t):
                guard !t.isEmpty else { continue }
                // Date-less templates (counter/orig-only) never need a
                // date: only resolve when the template actually asks for
                // one ({exif:…}/{date…}), else dateless files would block
                // on templates that don't use dates at all.
                let needsDate = t.contains("{exif:") || t.contains("{date")
                var resolvedDate: Date? = nil
                if needsDate {
                    guard let resolved = resolveDate() else {
                        blockedReason = "No date found in \(url.lastPathComponent) (no EXIF, no file date)"
                        break
                    }
                    dateSource = resolved.source
                    resolvedDate = resolved.date
                }
                guard let rendered = RenameTokens.render(
                    template: t, orig: base, ext: ext, index: index,
                    exifDate: resolvedDate) else {
                    blockedReason = "Template needs a date: none in \(url.lastPathComponent)"
                    break
                }
                // Sanitize to SMB-safe names; unfixable (blank) blocks.
                guard let clean = RenameTokens.sanitizeFileName(rendered), !clean.isEmpty else {
                    blockedReason = "Template produced a blank name"
                    break
                }
                base = clean
            }
            if blockedReason != nil { break }
        }

        var newName = ext.isEmpty ? base : base + "." + ext
        if newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blockedReason = "Resulting name is blank"
            newName = url.lastPathComponent
        } else if newName.contains("/") {
            blockedReason = "Name can't contain /"
        }

        let oldName = url.lastPathComponent
        let targetDir = url.deletingLastPathComponent()
        let caseOnly = blockedReason == nil
            && newName != oldName
            && newName.lowercased() == oldName.lowercased()
        if caseOnly {
            warning = "Case-only change, renames via a temp name"
        }

        let status: RenameStatus
        if let reason = blockedReason {
            status = .blocked(reason)
        } else if newName == oldName {
            status = .blocked("Unchanged")
        } else if seenTargets.contains(newURLKey(dir: targetDir, name: newName)) {
            status = .blocked("Two files would become \(newName)")
        } else if !caseOnly && exists(targetDir.appendingPathComponent(newName)) {
            status = .blocked("\(newName) already exists")
        } else if let warning {
            status = .warning(warning)
        } else {
            status = .ok
        }
        seenTargets.insert(newURLKey(dir: targetDir, name: newName))

        return RenameItem(oldURL: url, newName: newName, status: status,
                          needsTempHop: caseOnly, dateSource: dateSource)
    }
}

/// Case-insensitive target key so `A.png` vs `a.png` collide on APFS.
private func newURLKey(dir: URL, name: String) -> String {
    dir.standardizedFileURL.path.lowercased() + "/" + name.lowercased()
}

/// Reverse-log entry: re-applying pairs in reverse order undoes a batch.
struct RenameBatch: Codable {    let id: UUID
    let createdAt: Date
    let ruleSummary: String
    /// Stored as path strings (old → new) so the log survives relaunch.
    let pairs: [[String]]

    init(id: UUID = UUID(), createdAt: Date = Date(), ruleSummary: String,
         pairs: [(old: String, new: String)]) {
        self.id = id
        self.createdAt = createdAt
        self.ruleSummary = ruleSummary
        self.pairs = pairs.map { [$0.old, $0.new] }
    }

    /// Import merge: incoming wins per id, live-only entries survive.
    /// Empty replaces (explicit emptiness — see MemoryManager.importData).
    static func merge(_ incoming: [RenameBatch], into live: [RenameBatch]) -> [RenameBatch] {
        guard !incoming.isEmpty else { return [] }
        var byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        for item in incoming { byID[item.id] = item }
        return Array(byID.values)
    }
}

enum RenamePlanDefaults {
    /// Live EXIF-date read via ImageIO. Returns nil when absent/unreadable ,
    /// the planner falls back to fileDateFor, then blocks that row.
    static func exifDate(_ url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let date = formatter.date(from: original) { return date }
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let taken = tiff[kCGImagePropertyTIFFDateTime] as? String {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            return formatter.date(from: taken)
        }
        return nil
    }

    /// File-date fallback (creation date preferred, modification second).
    /// Lets non-EXIF images (screenshots, downloads) use date rules with
    /// the source named in the row, instead of hard-blocking.
    static func fileDate(_ url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else {
            return nil
        }
        return values.creationDate ?? values.contentModificationDate
    }
}

// MARK: - Rule Draft (composer UI model)

/// One editable rule row in the composer. Empty text fields mean "row does
/// nothing" (toRule returns nil) rather than an error, the plan simply
/// skips it, so half-typed rows never block Apply.
enum RenameRuleKind: String, CaseIterable, Identifiable {
    case replace, prefix, suffix, counter, exifDate, upper, lower, trim, template

    var id: String { rawValue }

    var title: String {
        switch self {
        case .replace: return "Replace"
        case .prefix: return "Add prefix"
        case .suffix: return "Add suffix"
        case .counter: return "Counter"
        case .exifDate: return "EXIF date"
        case .upper: return "UPPERCASE"
        case .lower: return "lowercase"
        case .trim: return "Trim spaces"
        case .template: return "Name template"
        }
    }
}

struct RenameRuleDraft: Identifiable, Equatable {
    var id = UUID()
    var kind: RenameRuleKind = .replace
    /// find / prefix / suffix / separator / date format (per kind).
    var text1 = ""
    /// Replacement text (replace only).
    var text2 = ""
    /// Regex mode (replace only).
    var isRegex = false
    /// Counter start.
    var number1 = 1
    /// Counter zero-pad width.
    var number2 = 3

    func toRule() -> RenameRule? {
        switch kind {
        case .replace:
            return text1.isEmpty ? nil : .replace(find: text1, isRegex: isRegex, replacement: text2)
        case .prefix:
            return text1.isEmpty ? nil : .addPrefix(text1)
        case .suffix:
            return text1.isEmpty ? nil : .addSuffix(text1)
        case .counter:
            return .counter(start: max(0, number1), pad: max(1, number2),
                            separator: text1.isEmpty ? "_" : text1)
        case .exifDate:
            return .exifDate(format: text1.isEmpty ? "yyyy-MM-dd" : text1)
        case .upper:
            return .upperCase
        case .lower:
            return .lowerCase
        case .trim:
            return .trim
        case .template:
            return text1.isEmpty ? nil : .template(text1)
        }
    }

    /// One-line summary for the undo log + confirm dialog.
    var summary: String {
        switch kind {
        case .replace:
            return "Replace \"\(text1)\" → \"\(text2)\"" + (isRegex ? " (regex)" : "")
        case .prefix:
            return "Prefix \"\(text1)\""
        case .suffix:
            return "Suffix \"\(text1)\""
        case .counter:
            return "Counter from \(number1)"
        case .exifDate:
            return "EXIF date"
        case .upper:
            return "UPPERCASE"
        case .lower:
            return "lowercase"
        case .trim:
            return "Trim spaces"
        case .template:
            return "Template \"\(text1)\""
        }
    }
}
