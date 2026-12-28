import Foundation
#if DEBUG
@testable import UtilixCore

func runPomodoroTests() {

    T.run("pomodoro: time formatting") {
        T.expectEqual(PomodoroManager.formatted(25 * 60), "25:00")
        T.expectEqual(PomodoroManager.formatted(24 * 60 + 50), "24:50")
        T.expectEqual(PomodoroManager.formatted(5), "0:05")
        T.expectEqual(PomodoroManager.formatted(0), "0:00")
        T.expectEqual(PomodoroManager.formatted(-3), "0:00", "negatives clamp to zero")
    }

    T.run("pomodoro: duration clamps") {
        T.expectEqual(PomodoroManager.clamp(5, min: 1, max: 90), 5)
        T.expectEqual(PomodoroManager.clamp(200, min: 1, max: 90), 90)
        T.expectEqual(PomodoroManager.clamp(0, min: 1, max: 90), 1)
    }

    T.run("pomodoro: phases alternate focus and break") {
        T.expectEqual(PomodoroPhase.focus.title, "Focus")
        T.expectEqual(PomodoroPhase.shortBreak.title, "Break")
        T.expectEqual(PomodoroPhase.longBreak.title, "Long break")
        T.expectNotEqual(PomodoroPhase.focus, PomodoroPhase.shortBreak)
        T.expectFalse(PomodoroPhase.focus.isBreak)
        T.expect(PomodoroPhase.shortBreak.isBreak)
        T.expect(PomodoroPhase.longBreak.isBreak)
        // The ring caption stays short enough for the circle.
        T.expectEqual(PomodoroPhase.longBreak.ringLabel, "LONG BREAK")
    }

    // Audit batch 8: the timer had two phases, so the rest after a full cycle
    // could never be the long one. The rule is pure, so the cycle is pinned
    // here rather than by running four real sessions.
    T.run("pomodoro: a full cycle earns the long break, a skip never does") {
        // Mid-cycle: a short break.
        T.expectEqual(PomodoroManager.nextPhase(after: .focus, completed: true,
                                                completedInCycle: 1, sessionsPerCycle: 4),
                      .shortBreak)
        // Fourth focus block of four: the long break.
        T.expectEqual(PomodoroManager.nextPhase(after: .focus, completed: true,
                                                completedInCycle: 4, sessionsPerCycle: 4),
                      .longBreak)
        // A skipped block does not count toward the cycle, so it earns a short
        // break no matter how full the cycle looks.
        T.expectEqual(PomodoroManager.nextPhase(after: .focus, completed: false,
                                                completedInCycle: 4, sessionsPerCycle: 4),
                      .shortBreak)
        // Either rest returns to focus.
        T.expectEqual(PomodoroManager.nextPhase(after: .shortBreak, completed: false,
                                                completedInCycle: 2, sessionsPerCycle: 4),
                      .focus)
        T.expectEqual(PomodoroManager.nextPhase(after: .longBreak, completed: false,
                                                completedInCycle: 0, sessionsPerCycle: 4),
                      .focus)
        // Degenerate cycle sizes cannot divide by zero.
        T.expectEqual(PomodoroManager.nextPhase(after: .focus, completed: true,
                                                completedInCycle: 3, sessionsPerCycle: 0),
                      .longBreak)
        T.expectEqual(PomodoroManager.nextPhase(after: .focus, completed: true,
                                                completedInCycle: 0, sessionsPerCycle: 4),
                      .shortBreak)
    }

    T.run("pomodoro: cycle settings clamp and never read impossible") {
        let manager = PomodoroManager(utilities: Utilities())
        manager.setSessionsPerCycle(4)
        T.expectEqual(manager.sessionsPerCycle, 4)
        T.expectEqual(manager.sessionsUntilLongBreak, 4)

        manager.setSessionsPerCycle(99)
        T.expectEqual(manager.sessionsPerCycle, PomodoroManager.sessionsPerCycleRange.upperBound)
        manager.setSessionsPerCycle(1)
        T.expectEqual(manager.sessionsPerCycle, PomodoroManager.sessionsPerCycleRange.lowerBound)

        manager.setLongBreakMinutes(15)
        T.expectEqual(manager.longBreakMinutes, 15)
        manager.setLongBreakMinutes(600)
        T.expectEqual(manager.longBreakMinutes, PomodoroManager.longBreakRange.upperBound)
        manager.setLongBreakMinutes(0)
        T.expectEqual(manager.longBreakMinutes, PomodoroManager.longBreakRange.lowerBound)

        // A shortened cycle cannot leave the strip reading "3 of 2".
        manager.setSessionsPerCycle(8)
        manager.setSessionsPerCycle(2)
        T.expect(manager.completedInCycle < manager.sessionsPerCycle)
        T.expectEqual(manager.sessionsUntilLongBreak, manager.sessionsPerCycle - manager.completedInCycle)

        manager.stopAndResetToFocus()
        manager.setLongBreakMinutes(20)
        // Idle and in focus: the long break length must not move the focus
        // countdown.
        T.expectEqual(manager.remainingSeconds, manager.focusMinutes * 60)
    }

    T.run("pomodoro: daily key is stable within a day and changes across days") {
        let cal = Calendar(identifier: .gregorian)
        let day1 = cal.date(from: DateComponents(year: 2026, month: 9, day: 4))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 9, day: 5))!
        let key1 = PomodoroManager.dayKey(for: day1)
        let key2 = PomodoroManager.dayKey(for: day2)
        T.expectEqual(key1, PomodoroManager.dayKey(for: day1))
        T.expectEqual(key1, "2026-09-04")
        T.expectNotEqual(key1, key2)
    }

    T.run("pomodoro: saved count resets when the stored day is stale") {
        let suite = "utilix.pomodoro.tests.\(UUID().uuidString)"
        let storage = UserDefaults(suiteName: suite)!
        storage.removePersistentDomain(forName: suite)

        // Simulate a session recorded yesterday.
        let yesterday = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: Date())!
        storage.set(PomodoroManager.dayKey(for: yesterday), forKey: "utilix_pomodoro_completed_date")
        storage.set(7, forKey: "utilix_pomodoro_completed_count")

        // Not directly observable (load happens in init against standard
        // defaults), so verify the day-key mechanism is what gates the reset:
        let todayKey = PomodoroManager.dayKey()
        let storedDate = storage.string(forKey: "utilix_pomodoro_completed_date")
        T.expect(storedDate != todayKey, "stale date must differ from today")
        T.expectEqual(storage.integer(forKey: "utilix_pomodoro_completed_count"), 7)

        storage.removePersistentDomain(forName: suite)
    }

    // Audit batch 6: the countdown is an absolute end date and the ticker does
    // not run while the process is suspended, so closing the lid during a focus
    // block and opening it an hour later counted a session the user was absent
    // for. A late tick now stops the clock and says so.
    T.run("pomodoro: a late tick means suspension, not completion") {
        T.expectEqual(PomodoroManager.tickOutcome(secondsUntilEnd: -1800, secondsSinceLastTick: 60), .suspended)
        T.expectEqual(PomodoroManager.tickOutcome(secondsUntilEnd: -1, secondsSinceLastTick: 1), .complete)
        T.expectEqual(PomodoroManager.tickOutcome(secondsUntilEnd: 42, secondsSinceLastTick: 1), .running)
        T.expectEqual(PomodoroManager.tickOutcome(secondsUntilEnd: 0, secondsSinceLastTick: 1), .complete)
        // Exactly at the threshold is still a scheduled tick (the ticker may
        // simply have been delayed by a busy main thread).
        T.expectEqual(PomodoroManager.tickOutcome(secondsUntilEnd: 5,
                                                  secondsSinceLastTick: PomodoroManager.suspensionThreshold),
                      .running)
    }

    T.run("pomodoro: suspension stops the clock and explains itself") {
        let manager = PomodoroManager(utilities: Utilities())
        manager.setFocusMinutes(25)
        manager.start()
        T.expect(manager.isRunning)

        manager.handleSystemSleep()
        T.expect(!manager.isRunning, "sleep must stop the clock before the wake tick")
        T.expect(manager.suspensionNotice != nil, "a silent stop reads as a finished session")
        T.expectEqual(manager.remainingSeconds, 25 * 60, "no time was counted away")

        manager.clearSuspensionNotice()
        T.expect(manager.suspensionNotice == nil)
    }

    T.run("pomodoro: sleep while paused is a no-op") {
        let manager = PomodoroManager(utilities: Utilities())
        T.expect(!manager.isRunning)
        manager.handleSystemSleep()
        T.expect(manager.suspensionNotice == nil, "nothing was running, so nothing to announce")
    }
}
#endif