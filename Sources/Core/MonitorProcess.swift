import Foundation

// MARK: - MonitorProcess (Phase 3a: monitors slice, execution layer)
//
// Why this exists: every monitor leg (battery system_profiler, trash
// osascript, network ifconfig) spawned subprocesses through a private helper
// buried in Utilities (7,800+ lines). The helper itself was correct, hard
// timeout via watchdog so a hung tool can't stall its queue, but it was
// only reachable as `Utilities.runMonitorProcess`, coupling all future
// monitor services to the god store.
//
// Shape: pure static runner, no state, no singletons. Throws on launch
// failure or timeout-kill (caller decides fallback vs sentinel, same as
// before). Moved verbatim from Utilities, behavior-identical.
//
// (Architecture: modular monolith, App → Features → Core; SaneBar runs one
// small service per monitor leg off @MainActor, this runner is the shared
// Core primitive those legs use.)

enum MonitorProcess {
    /// Runs a subprocess with a hard timeout and returns its stdout.
    /// A bare waitUntilExit used to stall the (then single, serial) monitor
    /// queue forever when a tool hung, starving every monitor leg queued
    /// behind it.
    ///
    /// PIPE CONTRACT (the deadlock fix): stdout is drained on a reader
    /// thread BEFORE waitUntilExit joins. A child writing more than the
    /// 64KB pipe buffer (system_profiler SPPowerDataType is large) blocks
    /// in write() until someone reads; waiting first and reading after
    /// deadlocks parent and child against each other until the watchdog
    /// fires, and every such leg reported a bogus timeout. The reader
    /// starts before run() returns and waitUntilExit only joins AFTER the
    /// reader hits EOF, so output size can never stall a leg.
    ///
    /// KILL CONTRACT: the watchdog terminates a still-running process;
    /// termination is classified from the reason the kernel reports, not
    /// from "was it a signal" alone — an externally SIGTERM'd child (user
    /// kill, system pressure) used to masquerade as our own timeout.
    /// Only a watchdog kill (flag set by the watchdog block itself, and
    /// only if the process was actually still running) throws timedOut.
    ///
    /// - Throws: the launch error, or `MonitorProcessError.timedOut` when
    ///   the watchdog had to terminate a still-running process.
    @discardableResult
    static func run(_ process: Process, timeout: TimeInterval = 20) throws -> Data {
        let outputPipe = process.standardOutput as? Pipe
        // Reader starts draining the instant the child writes, long before
        // waitUntilExit joins. readDataToEndOfFile blocks this thread (not
        // the caller's queue) until EOF, then hands the bytes back.
        var captured = Data()
        let readerDone = DispatchSemaphore(value: 0)
        if let handle = outputPipe?.fileHandleForReading {
            Thread.detachNewThread {
                captured = handle.readDataToEndOfFile()
                readerDone.signal()
            }
        }
        do {
            try process.run()
        } catch {
            readerDone.signal() // no child coming; don't strand a waiter
            throw error
        }
        var watchdogFired = false
        let watchdog = DispatchWorkItem { [weak process] in
            guard let process, process.isRunning else { return }
            watchdogFired = true
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        process.waitUntilExit()
        // Join the reader AFTER the child exits: EOF is guaranteed then
        // (all write ends closed), so this cannot block beyond exit.
        if outputPipe != nil {
            readerDone.wait()
        }
        watchdog.cancel()
        if watchdogFired {
            throw MonitorProcessError.timedOut(timeout: timeout)
        }
        return captured
    }
}

enum MonitorProcessError: Error, Equatable {
    case timedOut(timeout: TimeInterval)
}
