import Foundation

// The whole file is guarded: `swift build -c release` compiles this target too,
// and without -enable-testing the @testable import and every UtilixCore symbol
// it brings in are absent. Unguarded, the production build fails.
#if DEBUG
@testable import UtilixCore

// Native speed test (Phase 2 of the depth audit).
//
// The pure half is pinned here as usual. The last two cases run the REAL
// transport against the live endpoint with sub-second windows: the point of this
// phase was that a curl child could not report progress and could only be
// stopped by being killed, and a mock would prove nothing about either. They
// accept a clean failure (no network in a sandbox is not a bug) and never assert
// a speed, only that the run finishes, reports once, and reports honestly.

func runSpeedTestTests() {

    T.run("endpoints keep the host the curl version measured") {
        T.expectEqual(SpeedTestEngine.latencyURL()?.absoluteString,
                      "https://speed.cloudflare.com/__down?bytes=0")
        T.expect(SpeedTestEngine.downloadURL()?.absoluteString.contains("bytes=262144000") == true,
                 "the download leg must ask for more than the window can transfer")
        T.expectEqual(SpeedTestEngine.uploadURL()?.absoluteString,
                      "https://speed.cloudflare.com/__up")
        // A negative byte request is clamped, never emitted as a broken URL.
        T.expect(SpeedTestEngine.downloadURL(bytes: -5)?.absoluteString.contains("bytes=0") == true)
    }

    T.run("speeds are computed from bytes over the window, never invented") {
        // 1,000,000 bytes in one second is 8 Mbps.
        T.expectClose(SpeedTestEngine.mbps(bytes: 1_000_000, seconds: 1) ?? -1, 8, accuracy: 0.001)
        T.expectNil(SpeedTestEngine.mbps(bytes: 0, seconds: 1), "no bytes is not a measurement")
        T.expectNil(SpeedTestEngine.mbps(bytes: 100, seconds: 0), "no window is not a measurement")
        T.expectNil(SpeedTestEngine.mbps(bytes: 100, seconds: .infinity))
        T.expectNil(SpeedTestEngine.mbps(bytes: -1, seconds: 1))
    }

    T.run("aggregate takes the median so one stalled leg cannot drag the result") {
        T.expectEqual(SpeedTestEngine.aggregate([90, 100, 110]), 100)
        // The average of these is 30; the median is 100, which is the honest read.
        T.expectEqual(SpeedTestEngine.aggregate([100, 0, 100]), 100)
        T.expectEqual(SpeedTestEngine.aggregate([10, 20]), 15)
        T.expectNil(SpeedTestEngine.aggregate([]))
        T.expectNil(SpeedTestEngine.aggregate([0, 0]), "all-zero samples are not a result")
        T.expectNil(SpeedTestEngine.aggregate([.nan, .infinity]))
    }

    T.run("latency is milliseconds or nothing") {
        T.expectEqual(SpeedTestEngine.pingMs(fromSeconds: 0.042), 42)
        T.expectNil(SpeedTestEngine.pingMs(fromSeconds: 0), "zero is a missing sample")
        T.expectNil(SpeedTestEngine.pingMs(fromSeconds: 0.0002), "sub-millisecond is clock noise")
        T.expectNil(SpeedTestEngine.pingMs(fromSeconds: .nan))
        T.expectEqual(SpeedTestEngine.pingMs(fromSamples: [40, 12, 90]), 40)
        T.expectNil(SpeedTestEngine.pingMs(fromSamples: [0, 0]))
    }

    T.run("the upload body is deterministic and not compressible away") {
        let body = SpeedTestEngine.uploadBody(bytes: 4096)
        T.expectEqual(body.count, 4096)
        T.expectEqual(body, SpeedTestEngine.uploadBody(bytes: 4096), "same bytes every run")
        T.expect(body.contains { $0 != 0 }, "an all-zero body can be compressed in flight")
        // Not a 4-byte repeating pattern either, which is what `0` bodies look
        // like to a proxy: the first 32 bytes must not all be equal.
        T.expect(Set(body.prefix(32)).count > 4, "the body must look random to the link")
        T.expectEqual(SpeedTestEngine.uploadBody(bytes: 0).count, 0)
    }

    T.run("progress fractions cover the whole run and never leave 0...1") {
        T.expectClose(SpeedTestEngine.fraction(phase: .latency, legProgress: 0), 0, accuracy: 1e-9)
        T.expectClose(SpeedTestEngine.fraction(phase: .latency, legProgress: 1), 0.1, accuracy: 1e-9)
        T.expectClose(SpeedTestEngine.fraction(phase: .download, legProgress: 1), 0.55, accuracy: 1e-9)
        T.expectClose(SpeedTestEngine.fraction(phase: .upload, legProgress: 1), 1, accuracy: 1e-9)
        // Clamped: a leg that overruns its budget must not push the bar past the end.
        T.expect(SpeedTestEngine.fraction(phase: .upload, legProgress: 4) <= 1)
        T.expect(SpeedTestEngine.fraction(phase: .download, legProgress: -3) >= 0)
    }

    T.run("a real run reports once, terminates, and is honest about what it got") {
        let runner = SpeedTestRunner()
        // Sub-second windows: the transport under test is the same code path, the
        // durations are just shorter than a user would see.
        runner.latencySampleCount = 1
        runner.latencyProbeTimeout = 3
        runner.downloadBudget = 0.6
        runner.uploadBudget = 0.6
        runner.uploadBodyBytes = 128 * 1024

        var outcomes: [SpeedTestOutcome] = []
        var progressPhases: [SpeedTestPhase] = []
        runner.start(progress: { progress in
            if progressPhases.last != progress.phase { progressPhases.append(progress.phase) }
            T.expect(progress.fraction >= 0 && progress.fraction <= 1,
                     "progress out of range: \(progress.fraction)")
        }, finish: { outcomes.append($0) })

        // The runner reports on the main queue, so the harness has to let the main
        // run loop turn while it waits (a plain sleep would deadlock here).
        let deadline = Date().addingTimeInterval(30)
        while outcomes.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        T.expectEqual(outcomes.count, 1, "a run reports exactly one outcome")
        guard let outcome = outcomes.first else {
            T.fail("the run never finished: the transport can hang, which is the bug this replaced")
            return
        }
        switch outcome {
        case .cancelled:
            T.fail("nothing cancelled this run")
        case .completed(let result):
            T.expect(result.hasAnyMeasurement, "a completed run must carry a measurement")
            if let down = result.downMbps {
                T.expect(down.isFinite && down > 0, "download speed must be a real number")
            }
            if let up = result.upMbps {
                T.expect(up.isFinite && up > 0, "upload speed must be a real number")
            }
        case .failed(let reason):
            // No network, or the endpoint refused: acceptable here, but it must be
            // a sentence with a next step, never an empty string or a crash.
            T.expect(reason.count > 20, "failure reason must be usable: \(reason)")
        }
        // Whatever happened, the run walked its phases in order.
        if !progressPhases.isEmpty {
            T.expectEqual(progressPhases.first, .latency, "a run starts by measuring latency")
        }
    }

    T.run("cancel stops a live run without waiting for the window") {
        let runner = SpeedTestRunner()
        runner.latencySampleCount = 1
        runner.downloadBudget = 20
        runner.uploadBudget = 20

        var outcome: SpeedTestOutcome?
        runner.start(progress: { _ in }, finish: { outcome = $0 })
        // Let the run reach the latency probe, then stop it.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let started = Date()
        runner.cancel()
        let deadline = Date().addingTimeInterval(10)
        while outcome == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        T.expectEqual(outcome, .cancelled)
        T.expect(Date().timeIntervalSince(started) < 5,
                 "cancel must not wait out the measurement window")
    }
}
#endif
