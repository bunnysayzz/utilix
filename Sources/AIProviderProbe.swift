import Foundation

// MARK: - AIProviderProbe
// Parallel key-probing engine for Add-key auto-detect. Decides WHICH host
// issued a pasted key by probing a small capped candidate set concurrently
// instead of walking 100+ hosts sequentially (9 x 6s = ~54s worst case
// before the catalog grew; unbounded after).
//
// Bounded-parallelism pattern: the sliding-window TaskGroup from WWDC
// "Beyond the basics of structured concurrency" (seed K tasks, add one per
// completion, also documented by Swift with Majid 2025, Swift Crafted
// 2026, and Apple's swift-migration-guide RuntimeBehavior). No external
// deps (groue/Semaphore, SwiftyLab/AsyncObjects), overkill for a set the
// cap keeps at <= 3 members; the window loop is ~15 lines.

/// One auto-detect probe attempt: which host to test, in candidate order.
struct ProbeAttempt: Sendable, Equatable {
    /// Rank in findCandidates order (0 = most likely). The winner is the
    /// lowest-rank accept, deterministic, never first-to-respond.
    let rank: Int
    let provider: AIProvider
}

/// Outcome of probing one host, without rank. The engine pairs the signal
/// with the attempt rank itself, so callers can never mislabel a verdict
/// (the closure only sees the provider, never its rank).
enum ProbeSignal: Sendable, Equatable {
    /// Host accepted the key (200 + strict body check in the chat phase).
    case accepted
    /// Host definitively rejected it (401/403). Never worth retrying.
    case rejected
    /// Route miss (404), timeout, network error, 429, 5xx, inconclusive,
    /// but not a match. Still counts against the probe budget.
    case inconclusive
}

/// Ranked verdict, produced by the engine (or by classifyGetStatus for the
/// cheap-GET phase). Carries the candidate rank for deterministic winner
/// selection: lowest rank wins, never first-to-respond.
enum ProbeVerdict: Sendable, Equatable {
    case accepted(rank: Int)
    case rejected(rank: Int)
    case inconclusive(rank: Int)

    var rank: Int {
        switch self {
        case .accepted(let r), .rejected(let r), .inconclusive(let r): return r
        }
    }

    var signal: ProbeSignal {
        switch self {
        case .accepted: return .accepted
        case .rejected: return .rejected
        case .inconclusive: return .inconclusive
        }
    }

    var isAccept: Bool {
        if case .accepted = self { return true }
        return false
    }
}

enum AIProviderProbe {
    /// Max hosts probed concurrently in one wave.
    static let maxConcurrent = 4
    /// Max hosts auto-probed per Add-key attempt. Past this the UI shows
    /// the candidate picker instead of sending the secret to more hosts.
    static let probeCap = 3
    /// Whole-detect deadline: on expiry the group cancels and the caller
    /// falls through to the picker (candidates remain) or invalid-key.
    static let globalDeadline: TimeInterval = 15

    /// Probes `candidates` (already ranked, already capped by the caller)
    /// with at most `maxConcurrent` in flight. Returns the lowest-rank
    /// accept, or nil when nothing accepted. Deterministic under shuffled
    /// completion: rank decides, not arrival order. The engine pairs each
    /// result with its attempt rank, so the probe closure only sees the
    /// provider and cannot mislabel ranks. Per-host failures arrive as
    /// signals, never thrown errors, so one failing host can't cancel its
    /// siblings (a withTaskGroup of values keeps successes when siblings
    /// fail, Nasib Ali, Swift 6 Concurrency 2026).
    static func firstAccept(
        candidates: [AIProvider],
        maxConcurrent: Int = maxConcurrent,
        probe: @Sendable @escaping (AIProvider) async -> ProbeSignal
    ) async -> AIProvider? {
        guard !candidates.isEmpty else { return nil }
        // Single-candidate fast path: no TaskGroup overhead.
        if candidates.count == 1 {
            return await probe(candidates[0]) == .accepted ? candidates[0] : nil
        }
        let attempts = candidates.enumerated().map { ProbeAttempt(rank: $0.offset, provider: $0.element) }
        let window = max(1, min(maxConcurrent, attempts.count))
        return await withTaskGroup(of: (Int, ProbeSignal).self) { group in
            var next = 0
            // Seed the first wave.
            for _ in 0..<window {
                let attempt = attempts[next]
                next += 1
                group.addTask { (attempt.rank, await probe(attempt.provider)) }
            }
            var bestRank: Int?
            // Each completion frees a slot for the next attempt.
            for await (rank, signal) in group {
                if signal == .accepted {
                    if bestRank == nil || rank < bestRank! {
                        bestRank = rank
                    }
                }
                if next < attempts.count {
                    let attempt = attempts[next]
                    next += 1
                    // Returns false only when the group is already cancelled ,
                    // then the for-await below drains and exits anyway.
                    _ = group.addTaskUnlessCancelled { (attempt.rank, await probe(attempt.provider)) }
                }
            }
            return bestRank.map { attempts[$0].provider }
        }
    }

    /// Maps an HTTP status (or transport failure) to a verdict. Shared by
    /// the live cheap-GET phase and unit tests.
    /// - 200: accept-signal (caller still runs the strict chat confirm).
    /// - 401/403: definitive reject, wrong key for this host.
    /// - 404: route miss, NOT key evidence (Google's compat route 404'd
    ///   for every auth shape except Bearer, verified live 2026-09-14).
    /// - timeout/network/429/5xx: inconclusive.
    static func classifyGetStatus(_ status: Int?, rank: Int) -> ProbeVerdict {
        guard let status else { return .inconclusive(rank: rank) }
        switch status {
        case 200: return .accepted(rank: rank)
        case 401, 403: return .rejected(rank: rank)
        default: return .inconclusive(rank: rank)
        }
    }
}
