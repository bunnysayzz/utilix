import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers

// MARK: - Screen Recorder (short silent captures → GIF)
//
// Records the mouse-location display via ScreenCaptureKit into MP4
// (AVAssetWriter, works macOS 13-26, one code path, no SCRecordingOutput
// version split, no deprecated AVCaptureScreenInput), then transcodes to GIF
// natively with CGImageDestination (no bundled gifski/ffmpeg: zero signing,
// notarization, or Sparkle-delta cost). Reference flows: wulkano/Kap +
// Aperture (MIT). Adapted concepts, original code.
//
// Guardrails (load-bearing, not tuning): 12fps capture, export fps 8/10/12,
// width 480/640/960, take length 15s or 30s under one 300-frame ceiling,
// silent (no mic/system audio, keeps those TCC prompts dormant), own windows
// excluded. The frame policy (`min(fps * seconds, ceiling)`) lives in
// GifEditEngine so capture, trim, crop and speed cannot disagree.

/// GIF budget + the options the pane offers. Exported for unit tests.
enum GIFBudget {
    /// Capture is fixed at 12fps (pipeline constant). Export fps may pick
    /// 8, 10 or 12, never more than capture: sampling above the capture rate
    /// would duplicate frames and lie about smoothness.
    static let captureFPS = 12.0
    static let exportFPSOptions: [Double] = [8, 10, 12]
    static let defaultExportFPS = 10.0
    static let widthOptions: [Int] = [480, 640, 960]
    static let defaultMaxWidth = 640
    /// Take length options in seconds. 30s rides the same 300-frame ceiling
    /// (30 at 10fps), so a longer take is affordable rather than free.
    static let lengthOptions: [Double] = [15, 30]
    static let defaultMaxSeconds = GifEditEngine.defaultMaxSeconds
    static let maxFrameCeiling = GifEditEngine.maxFrameCeiling

    /// Frame timestamps for a capture of `duration` seconds.
    static func sampleTimes(duration: Double, fps: Double = defaultExportFPS,
                            maxFrames: Int = maxFrameCeiling) -> [Double] {
        GifEditEngine.sampleTimes(duration: duration, fps: fps, maxFrames: maxFrames)
    }

    /// GIF loop + per-frame delay property dictionaries.
    static func fileProperties() -> CFDictionary {
        [kCGImagePropertyGIFDictionary as String:
            [kCGImagePropertyGIFLoopCount as String: 0]] as CFDictionary
    }

    static func frameProperties(fps: Double = defaultExportFPS) -> CFDictionary {
        [kCGImagePropertyGIFDictionary as String:
            [kCGImagePropertyGIFDelayTime as String: 1.0 / fps]] as CFDictionary
    }
}

final class ScreenRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    /// Failure reason for the inline banner. Cleared on every start.
    @Published var error: String? = nil
    /// True when error is a permission denial (start gate, begin-capture
    /// userDeclined, mid-stream revoke): the UI offers Open Settings.
    /// Plain failures (save errors, GIF build) keep text-only errors.
    @Published var permissionDenied: Bool = false
    /// Most recent finished GIF (in-session; Save copies it out).
    @Published private(set) var lastGIFURL: URL? = nil
    /// GIF export width (Tier-3, 640 default, 480/640/960). Threaded into the
    /// export generator; sampled on main at start so the off-main exporter
    /// never reads @Published state.
    @Published var gifMaxWidth: Int = GIFBudget.defaultMaxWidth {
        didSet { UserDefaults.standard.set(gifMaxWidth, forKey: "utilix_gif_max_width") }
    }
    /// Export frame rate (Tier-3, 10 default, 8/10/12). Same sampling rule as
    /// width: read on main at start, then constant for the take.
    @Published var gifFPS: Double = GIFBudget.defaultExportFPS {
        didSet { UserDefaults.standard.set(gifFPS, forKey: "utilix_gif_fps") }
    }
    /// Take length cap in seconds (Tier-3, 15 default, 15/30). The auto-stop
    /// reads it, so a longer take is an explicit choice, never a runaway
    /// stream.
    @Published var maxLengthSeconds: Double = GIFBudget.defaultMaxSeconds {
        didSet { UserDefaults.standard.set(maxLengthSeconds, forKey: "utilix_gif_max_seconds") }
    }
    /// Most recent finished MP4 (only when Keep MP4 is on; Save copies out).
    @Published private(set) var lastMP4URL: URL? = nil
    /// Persisted: keep the intermediate MP4 alongside the GIF (Kap-style).
    /// Default off, GIF-only keeps AppSupport small.
    @Published var keepMP4: Bool {
        didSet { UserDefaults.standard.set(keepMP4, forKey: "utilix_gif_keep_mp4") }
    }
    /// Duration of the finished take in seconds (0 when there is none). Trims
    /// need it, and it turns the size estimate into a real number instead of a
    /// full-length ceiling (audit G1, G4).
    @Published private(set) var lastTakeDuration: Double = 0
    /// height / width of the finished take, for that estimate.
    @Published private(set) var lastTakeAspect: Double = 9.0 / 16.0
    /// True while a trim re-export runs, so the trim button can show it.
    @Published private(set) var isTrimming = false

    // MARK: - Persisted take (audit G3)
    // The take used to be in-session only: after a relaunch the pane read
    // "Record Screen" while the GIF sat in Application Support with no way
    // back to it. One JSON record, validated on load, so a take whose files a
    // reset or the user removed never leaves a dead Save behind.
    struct TakeRecord: Codable, Equatable {
        var gifPath: String
        var keptMP4Path: String?
        var sourcePath: String?
        var duration: Double
        var aspect: Double
    }

    static let lastTakeKey = "utilix.gif.lastTake"

    /// The take's source MP4, retained so a trim can re-sample it (audit G1:
    /// trim was promised by the pane and impossible once the intermediate was
    /// deleted). At most one source lives at a time; the previous take's is
    /// removed when the next one finishes.
    private var trimSourceURL: URL?
    /// height / width of the capture in flight, read when the take lands.
    private var captureAspect = 9.0 / 16.0

    override init() {
        keepMP4 = UserDefaults.standard.object(forKey: "utilix_gif_keep_mp4") as? Bool ?? false
        let storedWidth = UserDefaults.standard.object(forKey: "utilix_gif_max_width") as? Int ?? GIFBudget.defaultMaxWidth
        gifMaxWidth = GIFBudget.widthOptions.contains(storedWidth) ? storedWidth : GIFBudget.defaultMaxWidth
        let storedFPS = UserDefaults.standard.object(forKey: "utilix_gif_fps") as? Double ?? GIFBudget.defaultExportFPS
        gifFPS = GIFBudget.exportFPSOptions.contains(storedFPS) ? storedFPS : GIFBudget.defaultExportFPS
        let storedSeconds = UserDefaults.standard.object(forKey: "utilix_gif_max_seconds") as? Double ?? GIFBudget.defaultMaxSeconds
        maxLengthSeconds = GIFBudget.lengthOptions.contains(storedSeconds) ? storedSeconds : GIFBudget.defaultMaxSeconds
        super.init()
        restoreLastTake()
    }

    private func restoreLastTake() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.lastTakeKey),
              let record = try? JSONDecoder().decode(TakeRecord.self, from: data),
              FileManager.default.fileExists(atPath: record.gifPath) else {
            defaults.removeObject(forKey: Self.lastTakeKey)
            return
        }
        lastGIFURL = URL(fileURLWithPath: record.gifPath)
        lastTakeDuration = record.duration.isFinite && record.duration > 0.2 ? record.duration : 0
        lastTakeAspect = record.aspect > 0.05 ? record.aspect : 9.0 / 16.0
        if let path = record.keptMP4Path, FileManager.default.fileExists(atPath: path) {
            lastMP4URL = URL(fileURLWithPath: path)
        }
        if let path = record.sourcePath, FileManager.default.fileExists(atPath: path) {
            trimSourceURL = URL(fileURLWithPath: path)
        }
    }

    /// Writes the finished take so the pane can offer Copy / Save / Reveal /
    /// Trim on the next launch. Clears the record when there is no take.
    private func persistLastTake() {
        let defaults = UserDefaults.standard
        guard let gif = lastGIFURL else {
            defaults.removeObject(forKey: Self.lastTakeKey)
            return
        }
        let record = TakeRecord(gifPath: gif.path,
                                keptMP4Path: lastMP4URL?.path,
                                sourcePath: trimSourceURL?.path,
                                duration: lastTakeDuration,
                                aspect: lastTakeAspect)
        if let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: Self.lastTakeKey)
        }
    }

    /// True when the finished take can be re-sampled from its source MP4
    /// (trim, crop, speed all read the same source).
    var canTrim: Bool { trimSourceURL != nil && lastTakeDuration > 0.4 }

    /// Honest size estimate (audit G4 was a square at maximum frames): uses the
    /// finished take's real frame count and aspect when there is one, and the
    /// documented ceiling before that.
    var estimatedSizeText: String {
        let hasTake = lastTakeDuration > 0.2
        let frames = hasTake ? GifEditEngine.frameCount(duration: lastTakeDuration, fps: gifFPS)
                             : GIFBudget.maxFrameCeiling
        let aspect = hasTake ? lastTakeAspect : 1.0
        let bytes = GifEditEngine.estimatedBytes(frames: max(1, frames),
                                                width: gifMaxWidth, aspect: aspect)
        return GifEditEngine.sizeText(bytes)
    }

    var progress: Double { min(elapsed / maxLengthSeconds, 1) }
    var elapsedText: String {
        let s = Int(elapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var writerStarted = false
    private var mp4URL: URL?
    private var startDate: Date?
    private var stopWork: DispatchWorkItem?
    private var tickTimer: Timer?
    private let sessionQueue = DispatchQueue(label: "utilix.gifrecord")
    /// keepMP4 sampled on main at start (sessionQueue must never touch    /// @Published state directly).
    private var keepMP4AtStart = false
    /// Export settings sampled on main at start (same rule: sessionQueue
    /// never touches @Published state).
    private var gifMaxWidthAtStart = GIFBudget.defaultMaxWidth
    private var gifFPSAtStart = GIFBudget.defaultExportFPS
    private var maxSecondsAtStart = GIFBudget.defaultMaxSeconds

    // MARK: - Record

    /// Starts recording the display under the mouse. Safe to call twice
    /// (second call is a no-op); refuses loudly without Screen Recording.
    func start() {
        guard !isRecording else { return }
        error = nil
        permissionDenied = false
        guard hasScreenRecordingPermission() else {
            // First Record tap without the grant: one-shot OS prompt (same
            // rule as every capture path — sheets once per process, then
            // inline guidance only).
            _ = Utilities.ensureScreenCapturePrompt()
            permissionDenied = true
            error = "Screen recording permission required. Grant it in System Settings > Privacy & Security > Screen Recording."
            return
        }
        isRecording = true
        elapsed = 0
        startDate = Date()
        keepMP4AtStart = keepMP4
        gifMaxWidthAtStart = gifMaxWidth
        gifFPSAtStart = gifFPS
        maxSecondsAtStart = maxLengthSeconds
        sessionQueue.async { [weak self] in
            self?.beginCapture()
        }
        // Live countdown on main for the pane button.
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let start = self.startDate else { return }
            self.elapsed = Date().timeIntervalSince(start)
        }
        // Hard cap: auto-stop, never a runaway stream.
        stopWork?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stop() }
        stopWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + maxSecondsAtStart, execute: item)
    }

    /// Stops (user Cancel/Stop or auto-cap) and transcodes what was captured.
    func stop() {
        guard isRecording else { return }
        stopWork?.cancel()
        stopWork = nil
        tickTimer?.invalidate()
        tickTimer = nil
        sessionQueue.async { [weak self] in
            self?.finishCapture()
        }
    }

    /// Quit/teardown path: no orphaned SCStream keeps capturing after the UI
    /// dies (same teardown contract as the Keep Awake assertion).
    func teardown() {
        stopWork?.cancel()
        stopWork = nil
        tickTimer?.invalidate()
        tickTimer = nil
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        writer = nil
        videoInput = nil
        if let mp4URL {
            try? FileManager.default.removeItem(at: mp4URL)
            self.mp4URL = nil
        }
        DispatchQueue.main.async { [weak self] in self?.isRecording = false }
    }

    // MARK: - Capture internals (sessionQueue unless noted)

    private func hasScreenRecordingPermission() -> Bool {
        CGDisplayCreateImage(CGMainDisplayID()) != nil
    }

    private func recordingDirectory() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Utilix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func beginCapture() {
        Task {
            do {
                // Display under the mouse (same rule as Mac Vision), else main.
                let mouse = NSEvent.mouseLocation
                let screens = NSScreen.screens
                let screen = screens.first(where: { $0.frame.contains(mouse) })
                    ?? NSScreen.main ?? screens.first
                guard let screen else { throw RecorderError.noDisplay }
                // Completion-handler variant (works macOS 13+, unlike the
                // newer async overload): bridge into the Task.
                let content = await withCheckedContinuation { (cont: CheckedContinuation<SCShareableContent?, Never>) in
                    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                        cont.resume(returning: content)
                    }
                }
                guard let content else { throw RecorderError.noDisplay }
                guard let display = content.displays.first(where: {
                    $0.frame.origin == screen.frame.origin && $0.frame.size == screen.frame.size
                }) ?? content.displays.first else { throw RecorderError.noDisplay }
                // Never record our own palette/popover/overlays.
                let ownPID = ProcessInfo.processInfo.processIdentifier
                let excluded = content.windows.filter {
                    $0.owningApplication?.processID == ownPID
                }
                let filter = SCContentFilter(display: display, excludingWindows: excluded)
                // Pixel dims (not points, Retina), evened for H.264.
                let scale = screen.backingScaleFactor
                var pw = Int((screen.frame.width * scale).rounded(.down))
                var ph = Int((screen.frame.height * scale).rounded(.down))
                pw -= pw % 2
                ph -= ph % 2
                let config = SCStreamConfiguration()
                config.width = pw
                config.height = ph
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(GIFBudget.captureFPS))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.capturesAudio = false

                let mp4 = recordingDirectory()
                    .appendingPathComponent("UtilixCapture-\(Int(Date().timeIntervalSince1970)).mp4")
                if FileManager.default.fileExists(atPath: mp4.path) {
                    try? FileManager.default.removeItem(at: mp4)
                }
                let writer = try AVAssetWriter(outputURL: mp4, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: pw,
                    AVVideoHeightKey: ph,
                ])
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw RecorderError.writerSetup }
                writer.add(input)
                self.captureAspect = Double(ph) / Double(max(1, pw))

                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                self.stream = stream
                self.writer = writer
                self.videoInput = input
                self.mp4URL = mp4
                self.writerStarted = false
                try stream.addStreamOutput(self, type: .screen,
                                           sampleHandlerQueue: sessionQueue)
                try await stream.startCapture()
            } catch {
                await MainActor.run {
                    self.error = Self.describe(error)
                    self.permissionDenied = (error as? SCStreamError)?.code == .userDeclined
                    self.isRecording = false
                }
                cleanupPartial()
            }
        }
    }

    private func finishCapture() {
        guard let stream, let writer, let mp4URL else {
            DispatchQueue.main.async { [weak self] in self?.isRecording = false }
            return
        }
        self.stream = nil
        Task {
            do {
                try await stream.stopCapture()
                try stream.removeStreamOutput(self, type: .screen)
            } catch {
                // Best effort, finishing the file matters more.
                print("⚠️ GIF stopCapture: \(error)")
            }
            await writer.finishWritingCompat()
            let ok = writer.status == .completed
            var built: (url: URL, duration: Double)?
            if ok {
                built = await transcodeToGIF(mp4: mp4URL)
            }
            // Kap-style MP4 keep: retain the intermediate next to the GIF.
            // Default off (GIF-only). The intermediate is also this take's
            // trim source, so a successful take keeps it either way and the
            // previous take's source is deleted here (audit G1); a failed
            // transcode never leaves a stray.
            let keptMP4: URL? = (built != nil && self.keepMP4AtStart) ? mp4URL : nil
            let source: URL? = built != nil ? mp4URL : nil
            if let previous = self.trimSourceURL, previous != self.lastMP4URL {
                try? FileManager.default.removeItem(at: previous)
            }
            if source == nil {
                try? FileManager.default.removeItem(at: mp4URL)
            }
            self.trimSourceURL = source
            self.mp4URL = nil
            self.writer = nil
            self.videoInput = nil
            let aspect = self.captureAspect
            await MainActor.run {
                if let built {
                    self.lastGIFURL = built.url
                    self.lastMP4URL = keptMP4
                    self.lastTakeDuration = built.duration
                    self.lastTakeAspect = aspect > 0.05 ? aspect : 9.0 / 16.0
                    self.persistLastTake()
                    self.error = nil
                    // Unattended transcode (user walked away after Stop):
                    // surface completion instead of a silent row.
                    AppNotifications.send(title: "GIF ready",
                                          body: "See the GIF Recorder pane to save or share it.",
                                          sound: false)
                } else {
                    self.error = "Couldn't build the GIF, try a shorter capture."
                }
                self.isRecording = false
            }
        }
    }

    /// One finished-take edit: range, speed and optional crop. A spec (not
    /// four loose parameters) so the pane and the exporter cannot disagree
    /// about what an edit is.
    struct GifEditSpec: Equatable {
        var start: Double
        var end: Double
        var speed: Double = 1.0
        var crop: GifEditEngine.CropRect? = nil
    }

    /// Re-exports the finished take over [start, end] seconds with optional
    /// speed and crop (audit G1; the pane promised trim, this is trim + the
    /// two edits Kap/Gifox users reach for next). The sample-time math is
    /// `GifEditEngine`; the source MP4 is left untouched, so editing again
    /// with another range still works.
    func applyEdit(_ spec: GifEditSpec) {
        guard !isRecording, !isTrimming, let source = trimSourceURL else { return }
        let duration = lastTakeDuration
        guard let base = GifEditEngine.trimSampleTimes(
            duration: duration, fps: gifFPS, in: spec.start, out: spec.end) else {
            error = "Pick a range inside the \(String(format: "%.1f", duration))s recording."
            return
        }
        guard let times = GifEditEngine.speedSampleTimes(base, speed: spec.speed), !times.isEmpty else {
            error = "Couldn't apply that speed, try 0.5x, 1x or 2x."
            return
        }
        if let crop = spec.crop, !crop.isValid {
            error = "Crop needs at least \(Int(GifEditEngine.minCropSide * 100))% on each side."
            return
        }
        error = nil
        isTrimming = true
        let maxWidth = gifMaxWidth
        let fps = gifFPS
        let aspect = lastTakeAspect
        let outURL = recordingDirectory()
            .appendingPathComponent("UtilixCapture-\(Int(Date().timeIntervalSince1970))-edit.gif")
        sessionQueue.async { [weak self] in
            guard let self else { return }
            Task {
                let asset = AVAsset(url: source)
                let gif = await self.finalizeGIFData(gifURL: outURL, asset: asset,
                                                     times: times, maxWidth: maxWidth,
                                                     fps: fps, crop: spec.crop)
                await MainActor.run {
                    self.isTrimming = false
                    guard let gif else {
                        self.error = "Couldn't apply that edit, try a wider selection."
                        return
                    }
                    // The edited result replaces the take; the previous GIF
                    // goes away so nothing accumulates in Application Support.
                    if let previous = self.lastGIFURL, previous != gif {
                        try? FileManager.default.removeItem(at: previous)
                    }
                    self.lastGIFURL = gif
                    self.lastTakeDuration = Double(times.count) / fps
                    if let crop = spec.crop {
                        // Height/width of the visible result, so the size
                        // estimate keeps matching the file it describes.
                        self.lastTakeAspect = aspect * crop.height / crop.width
                    }
                    self.persistLastTake()
                    AppNotifications.send(title: "GIF updated",
                                          body: "\(times.count) frames kept.",
                                          sound: false)
                }
            }
        }
    }

    /// Trim-only convenience for callers that predate `GifEditSpec`.
    func trimLastTake(from start: Double, to end: Double) {
        applyEdit(GifEditSpec(start: start, end: end))
    }

    private func cleanupPartial() {
        if let stream { self.stream = nil; Task { try? await stream.stopCapture() } }
        writer = nil
        videoInput = nil
        if let mp4URL { try? FileManager.default.removeItem(at: mp4URL); self.mp4URL = nil }
    }

    /// S6: deletes finished recording outputs (lastGIFURL/lastMP4URL) for
    /// reset paths. Finished captures used to live forever, no expiry, no
    /// quit sweep, not covered by data resets.
    func sweepFinishedOutputs() {
        if let gif = lastGIFURL { try? FileManager.default.removeItem(at: gif) }
        if let mp4 = lastMP4URL { try? FileManager.default.removeItem(at: mp4) }
        // The trim source is ours (not a kept MP4 the user asked for), so a
        // data reset owns it too.
        if let source = trimSourceURL, source != lastMP4URL {
            try? FileManager.default.removeItem(at: source)
        }
        lastGIFURL = nil
        lastMP4URL = nil
        trimSourceURL = nil
        lastTakeDuration = 0
        persistLastTake()
    }

    /// MP4 → GIF at the chosen fps/width. Runs off-main; returns the GIF URL,
    /// its duration, or nil.
    private func transcodeToGIF(mp4: URL) async -> (url: URL, duration: Double)? {
        let asset = AVAsset(url: mp4)
        // Duration via the legacy sync accessor (deprecated in macOS 13 but
        // correct here): the async load(.duration) API floors short local
        // files and costs a hop; the header parse is milliseconds off-main.
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 0.2 else { return nil }
        let times = GIFBudget.sampleTimes(duration: duration, fps: gifFPSAtStart)
        guard !times.isEmpty else { return nil }
        guard let gif = await finalizeGIFData(gifURL: recordingDirectory()
            .appendingPathComponent("UtilixCapture-\(Int(Date().timeIntervalSince1970)).gif"),
            asset: asset, times: times, maxWidth: gifMaxWidthAtStart,
            fps: gifFPSAtStart) else { return nil }
        return (gif, duration)
    }

    /// Renders sampled frames straight into the GIF file, optionally cropped.
    private func finalizeGIFData(gifURL: URL, asset: AVAsset, times: [Double],
                                maxWidth: Int, fps: Double,
                                crop: GifEditEngine.CropRect? = nil) async -> URL? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            buffer, UTType.gif.identifier as CFString, times.count, nil) else { return nil }
        CGImageDestinationSetProperties(dest, GIFBudget.fileProperties())
        var added = 0
        var dropped = 0
        for t in times {
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            guard let full = try? generator.copyCGImage(at: cmTime, actualTime: nil) else {
                // R7: dropped frames used to vanish silently (GIF glitch
                // with no trace); count + log in diagnostics, debug-only.
                dropped += 1
                continue
            }
            var cg = full
            if let crop {
                guard let rect = crop.pixelRect(in: CGSize(width: full.width, height: full.height)),
                      let cropped = full.cropping(to: rect) else {
                    // A crop that cannot apply must never write uncropped
                    // frames: fail the export and let the pane say so.
                    print("❌ GIF crop could not apply")
                    return nil
                }
                cg = cropped
            }
            CGImageDestinationAddImage(dest, cg, GIFBudget.frameProperties(fps: fps))
            added += 1
        }
        if dropped > 0 {
            print("🎞️ GIF dropped \(dropped)/\(times.count) frames")
        }
        guard added > 0, CGImageDestinationFinalize(dest) else { return nil }
        do {
            try (buffer as Data).write(to: gifURL, options: .atomic)
            print("🎞️ GIF saved: \(gifURL.path) (\(added) frames)")
            return gifURL
        } catch {
            print("❌ GIF write failed: \(error)")
            return nil
        }
    }

    /// Copies the finished GIF out via Save panel. Returns silently on
    /// cancel (a cancel is not an error).
    func saveLastGIF() {
        guard let gifURL = lastGIFURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = gifURL.lastPathComponent
        panel.title = "Save GIF Capture"
        UtilixPanelPresenter.present(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                // Replace-or-create with no window where a failed copy has
                // already deleted the destination.
                try AtomicFileCopy.replace(destination: url, withContentsOf: gifURL)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.error = "Couldn't save there (\(error.localizedDescription))."
                }
            }
        }
    }

    /// Copies the kept MP4 out via Save panel (only when Keep MP4 is on).
    func saveLastMP4() {
        guard let mp4URL = lastMP4URL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = mp4URL.lastPathComponent
        panel.title = "Save MP4 Capture"
        UtilixPanelPresenter.present(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try AtomicFileCopy.replace(destination: url, withContentsOf: mp4URL)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.error = "Couldn't save there (\(error.localizedDescription))."
                }
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        if let scError = error as? SCStreamError, scError.code == .userDeclined {
            return "Screen recording permission required. Grant it in System Settings > Privacy & Security > Screen Recording."
        }
        return "Couldn't start capture (\(error.localizedDescription))."
    }

    enum RecorderError: Error {
        case noDisplay
        case writerSetup
    }
}

// MARK: - SCStreamOutput + SCStreamDelegate

extension ScreenRecorder: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        guard outputType == .screen,
              let writer, let videoInput, writer.status == .writing else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // Skip stale state: only sample buffers, only while recording.
        guard isRecordingInternal else { return }
        if !writerStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            writerStarted = true
        }
        if videoInput.isReadyForMoreMediaData {
            videoInput.append(sampleBuffer)
        }
    }

    /// Read on sessionQueue (not published): the @Published flag flips on
    /// main slightly later, so this avoids dropping early frames.
    private var isRecordingInternal: Bool { stream != nil }
}

extension ScreenRecorder: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("⚠️ GIF stream stopped with error: \(error)")
        DispatchQueue.main.async { [weak self] in
            // A revocation mid-stream lands here, say so with a way back.
            self?.error = ScreenRecorder.describe(error)
            self?.permissionDenied = (error as? SCStreamError)?.code == .userDeclined
            self?.isRecording = false
        }
    }
}

private extension AVAssetWriter {
    /// finishWriting bridging for async contexts (macOS 13 compatible).
    func finishWritingCompat() async {
        await withCheckedContinuation { continuation in
            finishWriting {
                continuation.resume()
            }
        }
    }
}
