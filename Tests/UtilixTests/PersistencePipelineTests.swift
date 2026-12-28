import Foundation
#if DEBUG
@testable import UtilixCore

// PersistencePipeline contract: debounced coalescing + cancel/drain join.
// The production race: quit/reset/clear cancelled PENDING writes but an
// already-RUNNING stale snapshot could land after the flush/wipe and
// clobber fresh state or resurrect deleted data.
func runPersistencePipelineTests() {

    // Poll instead of one fixed sleep: on a loaded CI runner the 0.02s
    // debounce timer can fire well after a 0.1s sleep, which made these
    // read as "nothing ran". Assertions below are unchanged.
    func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    T.run("same-key schedule coalesces, only the last runs") {
        let pipe = PersistencePipeline(label: "test.coalesce", delay: 0.02)
        let lock = NSLock()
        var ran: [Int] = []
        pipe.schedule(key: "k") { lock.lock(); ran.append(1); lock.unlock() }
        pipe.schedule(key: "k") { lock.lock(); ran.append(2); lock.unlock() }
        pipe.schedule(key: "k") { lock.lock(); ran.append(3); lock.unlock() }
        pipe.drain()
        // drain waits for queued work; the debounce timer may still be
        // pending — wait it out, then drain again to join the survivor.
        waitUntil { lock.lock(); defer { lock.unlock() }; return !ran.isEmpty }
        pipe.drain()
        lock.lock(); defer { lock.unlock() }
        T.expectEqual(ran, [3])
    }

    T.run("cancel drops pending work, nothing runs") {
        let pipe = PersistencePipeline(label: "test.cancel", delay: 0.02)
        let lock = NSLock()
        var ran = false
        pipe.schedule(key: "k") { lock.lock(); ran = true; lock.unlock() }
        pipe.cancel(key: "k")
        Thread.sleep(forTimeInterval: 0.1)
        pipe.drain()
        lock.lock(); defer { lock.unlock() }
        T.expectFalse(ran)
    }

    T.run("cancelAll + drain: no older write lands after") {
        let pipe = PersistencePipeline(label: "test.flush", delay: 0.02)
        let lock = NSLock()
        var order: [String] = []
        pipe.schedule(key: "a") { lock.lock(); order.append("stale"); lock.unlock() }
        pipe.schedule(key: "b") { lock.lock(); order.append("stale"); lock.unlock() }
        pipe.cancelAll()
        pipe.drain()
        // The flush's own synchronous write happens here (on the caller).
        lock.lock(); order.append("flush"); lock.unlock()
        Thread.sleep(forTimeInterval: 0.1)
        pipe.drain()
        lock.lock(); defer { lock.unlock() }
        T.expectEqual(order, ["flush"])
    }

    T.run("drain joins a slow in-flight write") {
        let pipe = PersistencePipeline(label: "test.join", delay: 0.0)
        let lock = NSLock()
        var done = false
        pipe.schedule(key: "slow") {
            Thread.sleep(forTimeInterval: 0.15)
            lock.lock(); done = true; lock.unlock()
        }
        Thread.sleep(forTimeInterval: 0.05) // let it start running
        pipe.cancelAll() // must NOT stop the running block…
        pipe.drain()     // …but must wait for it.
        lock.lock(); defer { lock.unlock() }
        T.expect(done)
    }

    T.run("different keys do not coalesce each other") {
        let pipe = PersistencePipeline(label: "test.keys", delay: 0.02)
        let lock = NSLock()
        var ran: Set<String> = []
        pipe.schedule(key: "a") { lock.lock(); ran.insert("a"); lock.unlock() }
        pipe.schedule(key: "b") { lock.lock(); ran.insert("b"); lock.unlock() }
        waitUntil { lock.lock(); defer { lock.unlock() }; return ran.count == 2 }
        pipe.drain()
        lock.lock(); defer { lock.unlock() }
        T.expectEqual(ran, ["a", "b"])
    }

    T.run("debounce delay matches the legacy 0.75s window") {
        T.expectClose(PersistencePipeline.defaultDelay, 0.75, accuracy: 0.001)
    }
}
#endif
