import Foundation

// MARK: - SpeedTestEngine
//
// Native transport for the speed test. The app used to run `/usr/bin/curl` three
// times per leg with `-w %{speed_download}` and parse the string, which cost it
// three things that matter: no progress while a leg ran, no way to stop a
// measurement except killing the child (the old comment said so: the queue "may
// be blocked in waitUntilExit for 15s"), and no fixed measurement window, so a
// 1 MB fetch on a fast link finished before the link had warmed up.
//
// This uses the same Cloudflare endpoints the curl version did
// (`speed.cloudflare.com/__down?bytes=` and `/__up`), measured over a fixed
// window: request more than the window can transfer, count what arrives, stop at
// the budget. That is the shape of a real speed test, and it is what makes live
// progress possible at all.
//
// Split as everywhere else: URL building, speed maths, aggregation and the
// wording are pure and unit-tested; the URLSession wiring is the thin edge.

enum SpeedTestPhase: String, CaseIterable {
    case latency, download, upload

    var label: String {
        switch self {
        case .latency: return "Measuring latency"
        case .download: return "Testing download"
        case .upload: return "Testing upload"
        }
    }
}

/// What the UI reads while a run is in flight.
struct SpeedTestProgress: Equatable {
    var phase: SpeedTestPhase
    /// 0...1 across the whole run.
    var fraction: Double
    /// Live throughput of the current leg, when one is being measured.
    var liveMbps: Double?
}

/// Finished run. Nil fields are honest: a leg that failed says nothing rather
/// than reporting zero as a measurement.
struct SpeedTestResult: Equatable {
    var downMbps: Double?
    var upMbps: Double?
    var pingMs: Int?

    var hasAnyMeasurement: Bool { downMbps != nil || upMbps != nil }
}

enum SpeedTestOutcome: Equatable {
    case completed(SpeedTestResult)
    case failed(String)
    case cancelled
}

enum SpeedTestEngine {
    // MARK: Endpoints (unchanged from the curl version)

    static let host = "speed.cloudflare.com"

    /// `bytes=0` is the latency probe: nothing to transfer, so the time to first
    /// byte is the network's, not a file's.
    static func latencyURL() -> URL? {
        URL(string: "https://\(host)/__down?bytes=0")
    }

    /// Ask for more than the window can transfer, then cut it off at the budget.
    static func downloadURL(bytes: Int = 250 * 1024 * 1024) -> URL? {
        URL(string: "https://\(host)/__down?bytes=\(max(0, bytes))")
    }

    static func uploadURL() -> URL? {
        URL(string: "https://\(host)/__up")
    }

    // MARK: Measurement window

    /// Fixed windows, in seconds: long enough to get past TCP slow start, short
    /// enough that a whole run stays around half a minute. The old
    /// three-request-per-leg curl version could take 45s and still average a
    /// warm-up with a steady link.
    static let latencySamples = 3
    static let latencyTimeout: TimeInterval = 5
    static let downloadBudget: TimeInterval = 8
    static let uploadBudget: TimeInterval = 8
    /// Extra grace after a budget before a leg is force-closed: a task that never
    /// reports back must not leave the run stuck on "Testing download".
    static let completionGrace: TimeInterval = 6

    static var totalBudget: TimeInterval {
        latencyTimeout * Double(latencySamples) + downloadBudget + uploadBudget
    }

    // MARK: Maths (pure)

    /// Mbps from bytes over a window. A zero/negative/nonsense window returns nil
    /// rather than an infinity the UI would print.
    static func mbps(bytes: Int64, seconds: TimeInterval) -> Double? {
        guard bytes > 0, seconds > 0, seconds.isFinite else { return nil }
        let value = (Double(bytes) * 8) / seconds / 1_000_000
        return value.isFinite && value >= 0 ? value : nil
    }

    /// Median of the samples that were taken, so one stalled request cannot drag
    /// the number down the way an average let it.
    static func aggregate(_ samples: [Double]) -> Double? {
        let valid = samples.filter { $0 > 0 && $0.isFinite }.sorted()
        guard !valid.isEmpty else { return nil }
        let middle = valid.count / 2
        if valid.count % 2 == 1 { return valid[middle] }
        return (valid[middle - 1] + valid[middle]) / 2
    }

    static func pingMs(fromSeconds seconds: Double) -> Int? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let ms = Int((seconds * 1000).rounded())
        // Sub-millisecond is clock noise, not a network hop.
        return ms >= 1 ? ms : nil
    }

    /// Median of latency samples, in milliseconds.
    static func pingMs(fromSamples samples: [Int]) -> Int? {
        let valid = samples.filter { $0 > 0 }.sorted()
        guard !valid.isEmpty else { return nil }
        return valid[valid.count / 2]
    }

    /// Non-compressible body for the upload leg, built deterministically so a
    /// test can pin its shape. All zeros can be compressed in flight, which would
    /// flatter the result.
    static func uploadBody(bytes: Int) -> Data {
        let count = max(0, bytes)
        var generator = LCG(seed: 0x5EED_1234)
        var data = Data(capacity: count)
        while data.count < count {
            var word = generator.next()
            withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
        }
        return data.prefix(count)
    }

    /// Small linear congruential generator: same bytes every call, cheap, and
    /// deliberately not all-zero.
    struct LCG {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
    }

    /// Where a leg sits in the whole run: latency 0-0.1, download 0.1-0.55,
    /// upload 0.55-1.
    static func fraction(phase: SpeedTestPhase, legProgress: Double) -> Double {
        let clamped = min(max(legProgress, 0), 1)
        switch phase {
        case .latency: return clamped * 0.1
        case .download: return 0.1 + clamped * 0.45
        case .upload: return 0.55 + clamped * 0.45
        }
    }
}

// MARK: - Runner (thin URLSession edge)

/// Runs one speed test: latency samples, then a fixed-window download, then a
/// fixed-window upload. Every leg has exactly one driver on the delegate queue,
/// and the outcome is reported exactly once on the main queue.
final class SpeedTestRunner: NSObject {
    /// Measurement window, overridable so a test can run the real transport in
    /// about a second instead of standing in for it with a mock (mock-timeout
    /// bugs are exactly what this phase is fixing).
    var latencySampleCount = SpeedTestEngine.latencySamples
    var downloadBudget = SpeedTestEngine.downloadBudget
    var uploadBudget = SpeedTestEngine.uploadBudget
    var uploadBodyBytes = 25 * 1024 * 1024
    var latencyProbeTimeout = SpeedTestEngine.latencyTimeout

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private var session: URLSession?

    // Touched only on `queue`.
    private var finished = false
    private var cancelled = false
    private var phase: SpeedTestPhase = .latency
    private var legStart = Date()
    private var legBytes: Int64 = 0
    private var downloadSamples: [Double] = []
    private var uploadSamples: [Double] = []
    private var latencyMs: [Int] = []
    private var currentTask: URLSessionTask?
    private var budgetTimer: DispatchWorkItem?
    private var watchdog: DispatchWorkItem?

    private var onProgress: ((SpeedTestProgress) -> Void)?
    private var onFinish: ((SpeedTestOutcome) -> Void)?

    func start(progress: @escaping (SpeedTestProgress) -> Void,
               finish: @escaping (SpeedTestOutcome) -> Void) {
        guard session == nil else { return }
        onProgress = progress
        onFinish = finish
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = latencyProbeTimeout
        configuration.timeoutIntervalForResource = SpeedTestEngine.totalBudget + 10
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        queue.addOperation { [weak self] in self?.measureLatency() }
    }

    /// Stops the run now. The curl version could only kill the child and wait for
    /// a queue that might be blocked 15s; this drops the tasks and reports
    /// `.cancelled` immediately.
    func cancel() {
        queue.addOperation { [weak self] in
            guard let self, !self.finished else { return }
            self.cancelled = true
            self.budgetTimer?.cancel()
            self.watchdog?.cancel()
            self.currentTask?.cancel()
            self.session?.invalidateAndCancel()
            self.session = nil
            self.complete(with: .cancelled)
        }
    }

    // MARK: Leg drivers

    private func measureLatency() {
        phase = .latency
        legStart = Date()
        report(nil)
        nextPing()
    }

    /// The only place the latency leg advances: a probe ends in
    /// `didCompleteWithError` (success or failure) or in `probeTimedOut`, and all
    /// three routes call back here, so a dead probe moves the leg on instead of
    /// hanging the run. Attempts are bounded, so an unreachable host fails the
    /// run with a sentence rather than retrying forever.
    private func nextPing() {
        guard !cancelled, !finished else { return }
        if latencyMs.count >= latencySampleCount {
            startDownload()
            return
        }
        guard latencyAttempts < latencySampleCount * 2 else {
            if latencyMs.isEmpty {
                complete(with: .failed("No response from the speed test host. Check the connection and try again."))
            } else {
                startDownload()
            }
            return
        }
        guard let url = SpeedTestEngine.latencyURL() else {
            startDownload()
            return
        }
        latencyAttempts += 1
        legStart = Date()
        let task = session?.dataTask(with: URLRequest(url: url))
        currentTask = task
        armWatchdog(after: latencyProbeTimeout + SpeedTestEngine.completionGrace) { [weak self] in
            self?.probeTimedOut()
        }
        task?.resume()
    }

    /// A probe whose task never reported: drop it and move on.
    private func probeTimedOut() {
        guard phase == .latency, !cancelled, !finished else { return }
        watchdog?.cancel()
        currentTask?.cancel()
        currentTask = nil
        nextPing()
    }

    private var latencyAttempts = 0

    private func startDownload() {
        guard !cancelled else { return }
        phase = .download
        legBytes = 0
        legStart = Date()
        report(nil)
        guard let url = SpeedTestEngine.downloadURL() else {
            startUpload()
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session?.dataTask(with: request)
        currentTask = task
        armBudget(downloadBudget) { [weak self] in self?.closeDownload() }
        armWatchdog(after: downloadBudget + SpeedTestEngine.completionGrace) { [weak self] in
            self?.closeDownload()
        }
        task?.resume()
    }

    /// Ends the download leg once: the budget timer and the task's own completion
    /// both call this, and only the first call does anything (the phase moves on).
    private func closeDownload() {
        guard phase == .download, !cancelled else { return }
        budgetTimer?.cancel()
        watchdog?.cancel()
        currentTask?.cancel()
        currentTask = nil
        if let speed = SpeedTestEngine.mbps(bytes: legBytes, seconds: Date().timeIntervalSince(legStart)) {
            downloadSamples.append(speed)
        }
        startUpload()
    }

    private func startUpload() {
        guard !cancelled else { return }
        phase = .upload
        legBytes = 0
        legStart = Date()
        report(nil)
        guard let url = SpeedTestEngine.uploadURL() else {
            finishWithResult()
            return
        }
        let body = SpeedTestEngine.uploadBody(bytes: uploadBodyBytes)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let task = session?.uploadTask(with: request, from: body)
        currentTask = task
        armBudget(uploadBudget) { [weak self] in self?.closeUpload() }
        armWatchdog(after: uploadBudget + SpeedTestEngine.completionGrace) { [weak self] in
            self?.closeUpload()
        }
        task?.resume()
    }

    private func closeUpload() {
        guard phase == .upload, !cancelled else { return }
        budgetTimer?.cancel()
        watchdog?.cancel()
        currentTask?.cancel()
        currentTask = nil
        if let speed = SpeedTestEngine.mbps(bytes: legBytes, seconds: Date().timeIntervalSince(legStart)) {
            uploadSamples.append(speed)
        }
        finishWithResult()
    }

    private func finishWithResult() {
        let result = SpeedTestResult(downMbps: SpeedTestEngine.aggregate(downloadSamples),
                                     upMbps: SpeedTestEngine.aggregate(uploadSamples),
                                     pingMs: SpeedTestEngine.pingMs(fromSamples: latencyMs))
        guard result.hasAnyMeasurement else {
            complete(with: .failed("The test finished without measuring anything. Try again, or check the connection."))
            return
        }
        complete(with: .completed(result))
    }

    // MARK: Plumbing

    private func report(_ liveMbps: Double?) {
        let elapsed = Date().timeIntervalSince(legStart)
        let budget: TimeInterval = phase == .download ? downloadBudget
            : phase == .upload ? uploadBudget : latencyProbeTimeout
        let snapshot = SpeedTestProgress(phase: phase,
                                         fraction: SpeedTestEngine.fraction(phase: phase,
                                                                            legProgress: elapsed / budget),
                                         liveMbps: liveMbps)
        let handler = onProgress
        DispatchQueue.main.async { handler?(snapshot) }
    }

    private func complete(with outcome: SpeedTestOutcome) {
        guard !finished else { return }
        finished = true
        budgetTimer?.cancel()
        watchdog?.cancel()
        session?.finishTasksAndInvalidate()
        session = nil
        let report = onFinish
        onFinish = nil
        onProgress = nil
        DispatchQueue.main.async { report?(outcome) }
    }

    /// The measurement window's own timer.
    private func armBudget(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
        budgetTimer?.cancel()
        let work = DispatchWorkItem(block: action)
        budgetTimer = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Safety net for a task that never reports back.
    private func armWatchdog(after seconds: TimeInterval, _ action: @escaping () -> Void) {
        watchdog?.cancel()
        let work = DispatchWorkItem(block: action)
        watchdog = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

extension SpeedTestRunner: URLSessionDataDelegate {
    /// Response headers arrived: for the latency probe that IS the measurement
    /// (a zero-byte body never produces a data callback).
    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if phase == .latency {
            if let sample = SpeedTestEngine.pingMs(fromSeconds: Date().timeIntervalSince(legStart)) {
                latencyMs.append(sample)
            }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard phase == .download else { return }
        legBytes += Int64(data.count)
        report(SpeedTestEngine.mbps(bytes: legBytes, seconds: Date().timeIntervalSince(legStart)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !cancelled, !finished else { return }
        switch phase {
        case .latency:
            watchdog?.cancel()
            currentTask = nil
            nextPing()
        case .download:
            // Reached when the server closes early or the task errors: either way
            // the leg is over and whatever arrived counts.
            closeDownload()
        case .upload:
            closeUpload()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard phase == .upload else { return }
        legBytes = totalBytesSent
        report(SpeedTestEngine.mbps(bytes: totalBytesSent, seconds: Date().timeIntervalSince(legStart)))
    }
}
