import Foundation
#if DEBUG
@testable import UtilixCore

/// Phase 3a safety net: MonitorProcess must behave exactly like the old
/// private helper (success passes through, timeout kills and throws) since
/// every monitor leg now routes through it.
func runMonitorProcessTests() {
    T.run("successful process passes through with stdout") {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/echo")
        p.arguments = ["hello"]
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            let data = try MonitorProcess.run(p, timeout: 10)
            let out = String(data: data, encoding: .utf8) ?? ""
            T.expect(out.contains("hello"), "expected echo output, got \(out)")
        } catch {
            T.fail("echo must not throw: \(error)")
        }
    }

    T.run("large output never deadlocks (pipe drained before join)") {
        // 200KB >> the 64KB pipe buffer: the old wait-then-read order
        // deadlocked parent and child until the watchdog fired. Must
        // complete fast with all bytes intact.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "head -c 204800 /dev/zero | tr '\\0' 'x'; echo done"]
        let pipe = Pipe()
        p.standardOutput = pipe
        let start = Date()
        do {
            let data = try MonitorProcess.run(p, timeout: 15)
            let out = String(data: data, encoding: .utf8) ?? ""
            T.expect(out.hasSuffix("done\n") || out.hasSuffix("done"), "tail marker must survive, got \(out.suffix(8))")
            T.expect(data.count >= 204800, "all bytes must arrive, got \(data.count)")
            T.expect(Date().timeIntervalSince(start) < 10, "must not wait out the watchdog")
        } catch {
            T.fail("large output must not throw: \(error)")
        }
    }

    T.run("hung process is killed and throws timedOut") {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["60"]
        p.standardOutput = Pipe()
        let start = Date()
        do {
            try MonitorProcess.run(p, timeout: 1)
            T.fail("sleep 60 with a 1s timeout must throw")
        } catch let e as MonitorProcessError {
            T.expectEqual(e, .timedOut(timeout: 1))
        } catch {
            T.fail("wrong error type: \(error)")
        }
        T.expect(Date().timeIntervalSince(start) < 10, "watchdog must kill quickly")
        T.expectFalse(p.isRunning, "hung process must be terminated")
    }

    T.run("externally SIGTERMed child is not misclassified as timeout") {
        // A child that exits via SIGTERM on its own (not our watchdog)
        // must surface normally — the old reason-based check called every
        // SIGTERM death a timeout.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "kill -TERM $$"]
        p.standardOutput = Pipe()
        do {
            _ = try MonitorProcess.run(p, timeout: 10)
        } catch let e as MonitorProcessError {
            T.fail("self-SIGTERM must not throw timedOut, got \(e)")
        } catch {
            T.fail("self-SIGTERM must not throw at all, got \(error)")
        }
    }

    T.run("missing binary throws launch error, not timedOut") {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/nonexistent-tool-xyz")
        do {
            try MonitorProcess.run(p, timeout: 5)
            T.fail("missing binary must throw")
        } catch is MonitorProcessError {
            T.fail("launch failure must not masquerade as a timeout")
        } catch {
            // Expected: Cocoa launch error.
        }
    }
}
#endif
