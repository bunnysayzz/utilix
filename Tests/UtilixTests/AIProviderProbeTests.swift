import Foundation
#if DEBUG
@testable import UtilixCore

func runAIProviderProbeTests() {
    T.run("empty candidates yield nil without probing") {
        let counter = ProbeCallCounter()
        let winner = ProbeTestBridge.firstAccept(candidates: []) { _ in
            counter.increment()
            return .accepted
        }
        T.expectNil(winner)
        T.expectEqual(counter.count, 0)
    }

    T.run("single candidate takes the fast path") {
        let winner = ProbeTestBridge.firstAccept(candidates: [.groq]) { _ in
            .accepted
        }
        T.expectEqual(winner, .groq)
        let loser = ProbeTestBridge.firstAccept(candidates: [.groq]) { _ in
            .rejected
        }
        T.expectNil(loser)
    }

    T.run("winner is lowest rank, not first to respond") {
        // Slow rank-0 accept vs instant rank-2 accept: rank must win even
        // though rank-2 finishes first.
        let candidates: [AIProvider] = [.openAI, .groq, .cerebras]
        let winner = ProbeTestBridge.firstAccept(candidates: candidates) { provider in
            if provider == .openAI {
                Thread.sleep(forTimeInterval: 0.2)
            }
            return .accepted
        }
        T.expectEqual(winner, .openAI)
    }

    T.run("all rejected yields nil") {
        let winner = ProbeTestBridge.firstAccept(candidates: [.openAI, .groq]) { _ in
            .rejected
        }
        T.expectNil(winner)
    }

    T.run("inconclusive never wins, even alone") {
        let winner = ProbeTestBridge.firstAccept(candidates: [.openAI]) { _ in
            .inconclusive
        }
        T.expectNil(winner)
    }

    T.run("concurrency never exceeds the cap") {
        let candidates: [AIProvider] = [.openAI, .groq, .cerebras, .deepSeek, .mistral, .xAI]
        let tracker = ProbeConcurrencyTracker()
        _ = ProbeTestBridge.firstAccept(candidates: candidates, maxConcurrent: 2) { _ in
            tracker.enter()
            Thread.sleep(forTimeInterval: 0.05)
            tracker.leave()
            return .rejected
        }
        T.expect(tracker.peak <= 2, "peak in-flight was \(tracker.peak), cap is 2")
        T.expect(tracker.peak > 1, "expected real parallelism, peak was \(tracker.peak)")
    }

    T.run("parallel waves beat sequential time") {
        let candidates: [AIProvider] = [.openAI, .groq, .cerebras, .deepSeek]
        let t0 = Date()
        _ = ProbeTestBridge.firstAccept(candidates: candidates, maxConcurrent: 4) { _ in
            Thread.sleep(forTimeInterval: 0.1)
            return .inconclusive
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        // Sequential would take ~400ms; one wave of 4 takes ~100ms.
        // Generous bound: under 300ms proves real parallelism.
        T.expect(ms < 300, "4 parallel probes took \(Int(ms))ms")
    }

    T.run("get-status classification table") {
        T.expectEqual(AIProviderProbe.classifyGetStatus(200, rank: 0), .accepted(rank: 0))
        T.expectEqual(AIProviderProbe.classifyGetStatus(401, rank: 1), .rejected(rank: 1))
        T.expectEqual(AIProviderProbe.classifyGetStatus(403, rank: 2), .rejected(rank: 2))
        // 404 is a route miss, never key evidence (Gemini outage).
        T.expectEqual(AIProviderProbe.classifyGetStatus(404, rank: 3), .inconclusive(rank: 3))
        T.expectEqual(AIProviderProbe.classifyGetStatus(429, rank: 4), .inconclusive(rank: 4))
        T.expectEqual(AIProviderProbe.classifyGetStatus(500, rank: 5), .inconclusive(rank: 5))
        T.expectEqual(AIProviderProbe.classifyGetStatus(nil, rank: 6), .inconclusive(rank: 6))
    }

    T.run("verdict exposes its signal without losing rank") {
        T.expectEqual(ProbeVerdict.accepted(rank: 2).signal, .accepted)
        T.expectEqual(ProbeVerdict.rejected(rank: 1).signal, .rejected)
        T.expectEqual(ProbeVerdict.inconclusive(rank: 0).signal, .inconclusive)
        T.expectEqual(ProbeVerdict.accepted(rank: 2).rank, 2)
    }

    T.run("probe and pick caps stay consistent") {
        T.expectEqual(AIProviderProbe.probeCap, 3)
        T.expectEqual(AIProviderProbe.maxConcurrent, 4)
        T.expect(AIProviderProbe.globalDeadline >= 10)
    }
}

/// Synchronous bridge: runs the async engine to completion on a helper
/// thread. The suite is a plain executable (no XCTest async support), so
/// tests pump the engine with a semaphore, the engine itself stays fully
/// async for app use. Never called on the main thread in tests.
private enum ProbeTestBridge {
    static func firstAccept(
        candidates: [AIProvider],
        maxConcurrent: Int = AIProviderProbe.maxConcurrent,
        probe: @Sendable @escaping (AIProvider) -> ProbeSignal
    ) -> AIProvider? {
        var result: AIProvider??
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            result = await AIProviderProbe.firstAccept(candidates: candidates, maxConcurrent: maxConcurrent, probe: probe)
            sem.signal()
        }
        sem.wait()
        return result ?? nil
    }
}

/// Thread-safe call counter (NSLock, plain executable, no XCTest
/// expectations; the engine under test is what exercises concurrency).
private final class ProbeCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

/// Thread-safe peak in-flight tracker (NSLock, the engine under test is
/// what exercises Swift concurrency; the tracker just counts).
private final class ProbeConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0

    func enter() {
        lock.lock()
        current += 1
        peak = max(peak, current)
        lock.unlock()
    }

    func leave() {
        lock.lock()
        current -= 1
        lock.unlock()
    }
}
#endif
