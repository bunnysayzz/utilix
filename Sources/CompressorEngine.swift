import Foundation

// MARK: - CompressorEngine
// Pure compression-preset logic (Foundation-only). Presets capture the
// common intents (web photo, transparent graphic, max squeeze) so the
// common case is one click; the pipeline itself stays in ImageConvert
// (ImageIO, lossless-first per ImageOptim guidance: keep the smallest
// result, strip GPS by default, never upscale).
//
// Format availability still gates at runtime via
// ImageTargetFormat.writeAvailable (HEIC/WebP vary by hardware/VM).

struct CompressPreset: Equatable, Identifiable {
    var id: String
    var name: String
    /// ImageTargetFormat rawValue ("jpeg"/"png"/"tiff"/"heic"/"webp").
    var format: String
    /// 1-100 (lossy formats; ignored for PNG/TIFF).
    var quality: Int
    /// Long-edge cap px; nil = keep dimensions.
    var maxLongEdge: Int?
    var stripEXIF: Bool = true

    static let webPhoto = CompressPreset(
        id: "web-photo", name: "Web photo", format: "jpeg",
        quality: 80, maxLongEdge: 1920)
    static let webGraphic = CompressPreset(
        id: "web-graphic", name: "Web graphic", format: "webp",
        quality: 85, maxLongEdge: 1600)
    static let maxSqueeze = CompressPreset(
        id: "max-squeeze", name: "Max squeeze", format: "jpeg",
        quality: 60, maxLongEdge: 1280)
    static let keepOriginal = CompressPreset(
        id: "keep-original", name: "Keep size + format", format: "jpeg",
        quality: 92, maxLongEdge: nil)

    static let builtIn: [CompressPreset] = [.webPhoto, .webGraphic, .maxSqueeze, .keepOriginal]
}

/// The compression settings a batch runs with. Read from the same UserDefaults
/// keys the pane binds, through one reader, so the Finder service and the pane
/// can never disagree about what "the current settings" means (audit FC5: the
/// service read the raw keys while the pane held bindings, which is two answers
/// to one question even when they happen to agree today).
struct CompressionSettings: Equatable {
    var quality: Int
    var format: ImageTargetFormat
    var maxLongEdge: Int?
    var stripEXIF: Bool

    /// The saved defaults, with the pane's own fallbacks.
    static func saved(defaults: UserDefaults = .standard) -> CompressionSettings {
        let quality = defaults.object(forKey: "utilix_compress_quality") as? Double ?? 80
        let format = ImageTargetFormat(rawValue: defaults.string(forKey: "utilix_compress_format") ?? "jpeg") ?? .jpeg
        let edge = defaults.object(forKey: "utilix_compress_edge") as? Int ?? 0
        let strip = defaults.object(forKey: "utilix_compress_stripexif") as? Bool ?? true
        return CompressionSettings(quality: Int(quality), format: format,
                                   maxLongEdge: edge > 0 ? edge : nil, stripEXIF: strip)
    }
}

/// Outcome of one compression batch (audit FC5). `attempted` is what the runner
/// actually got to, so a stop or a full history can put the untouched files back
/// in the queue instead of losing them.
struct CompressionBatchOutcome: Equatable {
    var completed: Int = 0
    var attempted: Int = 0
    var errors: [String] = []
}

enum CompressorEngine {

    // MARK: - Batch save plan (audit FC4)

    /// Destination names for a batch save into a folder whose current contents
    /// are `taken`. Each row keeps its own suggested name; a collision with the
    /// folder, or with an earlier row of this same batch, gets the " (2)" suffix
    /// rule rather than overwriting anything (audit FC4's never-clobber rule,
    /// and the reason running Save All twice adds instead of replacing).
    /// Pure, unit-tested; the copy loop follows this list exactly.
    static func batchSaveNames(_ names: [String], taken: Set<String>) -> [String] {
        var used = taken
        var out: [String] = []
        out.reserveCapacity(names.count)
        for name in names {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let unique = ServicesProvider.uniqueFileName(base: base,
                                                        ext: ext.isEmpty ? nil : ext,
                                                        taken: used)
            used.insert(unique)
            out.append(unique)
        }
        return out
    }

    /// Lossless-first choice (ImageOptim keep-smallest pattern): returns
    /// the smallest candidate, or the original when nothing beats it.
    /// Pure byte comparison, callers produce candidates via ImageConvert.
    static func pickSmallest(original: Data, candidates: [Data]) -> Data {
        var best = original
        for c in candidates where c.count < best.count {
            best = c
        }
        return best
    }

    /// Matches current slider values to a built-in preset id, or "custom".
    /// Derived (never stored): hand-tuning automatically reads Custom, so
    /// the picker can never disagree with the sliders. Pure (unit-tested).
    static func matchPreset(quality: Int, format: String, maxLongEdge: Int?,
                            stripEXIF: Bool) -> String {
        CompressPreset.builtIn.first {
            $0.quality == quality && $0.format == format
                && $0.maxLongEdge == maxLongEdge && $0.stripEXIF == stripEXIF
        }?.id ?? "custom"
    }

    /// Validates a preset against known formats + quality range. Unknown
    /// format ids and out-of-range quality fail with a reason (UI surfaces
    /// inline; never silently clamps a saved preset).
    static func validate(_ p: CompressPreset, knownFormats: [String]) -> String? {
        guard knownFormats.contains(p.format) else {
            return "Unknown format '\(p.format)'."
        }
        guard (1...100).contains(p.quality) else {
            return "Quality must be 1-100."
        }
        if let edge = p.maxLongEdge, edge <= 0 {
            return "Size cap must be positive."
        }
        return nil
    }
}
