import SwiftUI
import AppKit

// MARK: - Pomodoro Phases

enum PomodoroPhase: String, CaseIterable {
    case focus
    case shortBreak
    case longBreak

    var title: String {
        switch self {
        case .focus: return "Focus"
        case .shortBreak: return "Break"
        case .longBreak: return "Long break"
        }
    }

    /// The ring caption. "Long break" at 10pt tracked out does not fit the
    /// circle, so the label stays short even though the notification does not.
    var ringLabel: String {
        switch self {
        case .focus: return "FOCUS"
        case .shortBreak: return "BREAK"
        case .longBreak: return "LONG BREAK"
        }
    }

    var isBreak: Bool { self != .focus }
}

// MARK: - Pomodoro Manager
// Owns the running timer, phase transitions, and the daily completed count.
// A weak reference to Utilities lets it ping the popover's observed object so
// status lines update while the countdown runs, without a hard dependency.

final class PomodoroManager: ObservableObject {
    @Published var phase: PomodoroPhase = .focus
    @Published var remainingSeconds: Int = 25 * 60
    @Published var isRunning = false
    @Published var completedFocusToday = 0
    /// Focus blocks finished since the last long break (audit batch 8: the
    /// timer had two phases and no cycle, so it could never schedule one).
    /// Resets when a long break starts.
    @Published private(set) var completedInCycle = 0

    private weak var utilities: Utilities?
    private var ticker: Timer?

    private static let focusKey = "utilix_pomodoro_focus_minutes"
    private static let breakKey = "utilix_pomodoro_break_minutes"
    private static let longBreakKey = "utilix_pomodoro_long_break_minutes"
    private static let sessionsPerCycleKey = "utilix_pomodoro_sessions_per_cycle"

    /// Bounds, exposed so Settings and the tests share one truth.
    static let longBreakRange = 5...60
    static let sessionsPerCycleRange = 2...8
    private static let completedDateKey = "utilix_pomodoro_completed_date"
    private static let completedCountKey = "utilix_pomodoro_completed_count"
    private static let focusStatsKey = "utilix.focusStats"
    /// Streaks + daily minutes + week CSV (the evidence behind the dots).
    /// JSON blob, Tier-3 resettable. Not @Published (pane reads it through
    /// completedFocusToday changes, which fire on every completion).
    private(set) var focusStats = FocusStats()

    static func loadFocusStats(defaults: UserDefaults = .standard) -> FocusStats {
        guard let data = defaults.data(forKey: focusStatsKey),
              let stats = try? JSONDecoder().decode(FocusStats.self, from: data) else {
            return FocusStats()
        }
        return stats
    }

    private(set) var focusMinutes: Int
    private(set) var breakMinutes: Int
    private(set) var longBreakMinutes: Int
    private(set) var sessionsPerCycle: Int
    /// Block-observer token (didBecomeActive day-rollover): removed in
    /// deinit, the old code never did, leaking every manager.
    private var activateObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?

    init(utilities: Utilities) {
        self.utilities = utilities
        let defaults = UserDefaults.standard
        let focus = defaults.object(forKey: Self.focusKey) as? Int ?? 25
        let brk = defaults.object(forKey: Self.breakKey) as? Int ?? 5
        self.focusMinutes = Self.clamp(focus, min: 1, max: 90)
        self.breakMinutes = Self.clamp(brk, min: 1, max: 30)
        let longBreak = defaults.object(forKey: Self.longBreakKey) as? Int ?? 15
        self.longBreakMinutes = Self.clamp(longBreak,
                                           min: Self.longBreakRange.lowerBound,
                                           max: Self.longBreakRange.upperBound)
        let perCycle = defaults.object(forKey: Self.sessionsPerCycleKey) as? Int ?? 4
        self.sessionsPerCycle = Self.clamp(perCycle,
                                           min: Self.sessionsPerCycleRange.lowerBound,
                                           max: Self.sessionsPerCycleRange.upperBound)
        self.completedFocusToday = Self.loadCompletedCount(defaults: defaults)
        self.focusStats = Self.loadFocusStats(defaults: defaults)
        self.remainingSeconds = self.focusMinutes * 60
        // Day rollover: the count loaded once at init and went stale at
        // midnight. Re-check on activation (covers sleep past midnight too).
        activateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadCompletedCountIfDayChanged()
        }
        // Sleep stops the clock and is never counted (audit batch 6). Pausing
        // here, rather than relying on the wake tick, means the popover shows
        // the session as paused the moment the Mac goes to sleep.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleSystemSleep()
        }
    }

    deinit {
        if let t = activateObserver { NotificationCenter.default.removeObserver(t) }
        if let t = sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(t) }
    }

    /// Resets "done today" when the calendar day turned over underneath us.
    /// Pane observes this manager directly, no Utilities forward needed.
    func reloadCompletedCountIfDayChanged() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.completedDateKey) != Self.dayKey() else { return }
        completedFocusToday = 0
        defaults.set(Self.dayKey(), forKey: Self.completedDateKey)
        defaults.set(0, forKey: Self.completedCountKey)
    }

    // MARK: Durations

    private var durationSeconds: Int {
        switch phase {
        case .focus: return focusMinutes * 60
        case .shortBreak: return breakMinutes * 60
        case .longBreak: return longBreakMinutes * 60
        }
    }

    static func clamp(_ value: Int, min: Int, max: Int) -> Int {
        Swift.max(min, Swift.min(max, value))
    }

    func setFocusMinutes(_ minutes: Int) {
        focusMinutes = Self.clamp(minutes, min: 1, max: 90)
        UserDefaults.standard.set(focusMinutes, forKey: Self.focusKey)
        if !isRunning && phase == .focus {
            remainingSeconds = focusMinutes * 60
        }
        // focusMinutes is NOT @Published (slider label reads it): notify
        // our own observers directly. Pane observes this manager.
        objectWillChange.send()
    }

    func setBreakMinutes(_ minutes: Int) {
        breakMinutes = Self.clamp(minutes, min: 1, max: 30)
        UserDefaults.standard.set(breakMinutes, forKey: Self.breakKey)
        if !isRunning && phase == .shortBreak {
            remainingSeconds = breakMinutes * 60
        }
        objectWillChange.send()
    }

    func setLongBreakMinutes(_ minutes: Int) {
        longBreakMinutes = Self.clamp(minutes,
                                      min: Self.longBreakRange.lowerBound,
                                      max: Self.longBreakRange.upperBound)
        UserDefaults.standard.set(longBreakMinutes, forKey: Self.longBreakKey)
        if !isRunning && phase == .longBreak {
            remainingSeconds = longBreakMinutes * 60
        }
        objectWillChange.send()
    }

    /// How many focus blocks run before a long break. Clamping to 2...8 keeps
    /// a "cycle" meaningful (one is just a short break, more than eight is not
    /// a cycle anyone schedules).
    func setSessionsPerCycle(_ sessions: Int) {
        sessionsPerCycle = Self.clamp(sessions,
                                      min: Self.sessionsPerCycleRange.lowerBound,
                                      max: Self.sessionsPerCycleRange.upperBound)
        UserDefaults.standard.set(sessionsPerCycle, forKey: Self.sessionsPerCycleKey)
        // A shortened cycle can land behind the counter (4 of 4 shown, goal
        // now 2): pull the counter back so the strip never reads impossible.
        if completedInCycle >= sessionsPerCycle { completedInCycle = sessionsPerCycle - 1 }
        objectWillChange.send()
    }

    /// Focus blocks still to go before the long break, for the pane's strip.
    var sessionsUntilLongBreak: Int {
        Swift.max(0, sessionsPerCycle - completedInCycle)
    }

    /// Which phase follows the current one. After a focus block the rest is
    /// long only when the cycle is full; a rest always returns to focus.
    /// `completed` is false for a skip, and a skipped block never counts
    /// toward the cycle (same rule as the daily count).
    static func nextPhase(after phase: PomodoroPhase, completed: Bool,
                          completedInCycle: Int, sessionsPerCycle: Int) -> PomodoroPhase {
        guard phase == .focus else { return .focus }
        guard completed else { return .shortBreak }
        let perCycle = Swift.max(1, sessionsPerCycle)
        return completedInCycle > 0 && completedInCycle % perCycle == 0 ? .longBreak : .shortBreak
    }

    /// Daily streak goal (minutes of focus). Same notify pattern as the
    /// durations: focusStats isn't @Published, observers refresh on send.
    static func clampedGoal(_ minutes: Int) -> Int {
        Self.clamp(minutes, min: 30, max: 240)
    }

    func setDailyGoalMinutes(_ minutes: Int) {
        focusStats.dailyGoalMinutes = Self.clampedGoal(minutes)
        if let data = try? JSONEncoder().encode(focusStats) {
            UserDefaults.standard.set(data, forKey: Self.focusStatsKey)
        }
        objectWillChange.send()
    }

    // MARK: Controls

    func toggle() {
        isRunning ? pause() : start()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        endDate = Date().addingTimeInterval(TimeInterval(remainingSeconds))
        lastTickAt = Date()
        suspensionNotice = nil
        startTicker()
    }

    func pause() {
        syncRemaining()
        isRunning = false
        endDate = nil
        stopTicker()
    }

    /// Jump to the next phase without counting a completion (completion only
    /// counts when a timer actually finishes).
    func skip() {
        advancePhase(completed: false)
    }

    func reset() {
        pause()
        remainingSeconds = durationSeconds
    }

    func stopAndResetToFocus() {
        pause()
        phase = .focus
        remainingSeconds = focusMinutes * 60
    }

    // MARK: Ticking
    // The countdown is driven by an absolute end date rather than decrementing
    // a counter, so a sleeping Mac or coalesced timer can never drift the
    // remaining time.
    private var endDate: Date?
    /// When the previous tick ran, for the suspension rule above. Nil until a
    /// session starts, so the first tick of a session is never read as a gap.
    private var lastTickAt: Date?
    /// Set when a session was stopped by a suspension; the pane shows it and
    /// clears it on dismiss or on the next start.
    @Published var suspensionNotice: String? = nil

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func syncRemaining() {
        guard let end = endDate else { return }
        remainingSeconds = max(0, Int(ceil(end.timeIntervalSinceNow)))
    }

    private func tick() {
        guard isRunning, let end = endDate else { return }
        let now = Date()
        let sinceLastTick = now.timeIntervalSince(lastTickAt ?? now)
        lastTickAt = now
        let left = max(0, Int(ceil(end.timeIntervalSinceNow)))
        // Narrow publish: PomodoroPane observes this manager directly, so
        // remainingSeconds alone repaints the countdown. The old manual
        // utilities forward invalidated all 26 Utilities observers 1x/sec.
        if left != remainingSeconds {
            remainingSeconds = left
        }
        switch Self.tickOutcome(secondsUntilEnd: left, secondsSinceLastTick: sinceLastTick) {
        case .running:
            break
        case .complete:
            advancePhase(completed: phase == .focus)
        case .suspended:
            pauseForSuspension(resetPhase: left <= 0)
        }
    }

    /// What a tick should do, given how long it has been since the last one.
    ///
    /// Audit batch 6: a sleeping Mac silently completed and counted a session,
    /// because the countdown is an absolute end date and the ticker simply does
    /// not run while the process is suspended. On wake the first tick saw a
    /// negative remaining time and counted a focus block the user was absent
    /// for. A tick that arrives far later than its interval means suspension
    /// (system sleep, App Nap, a stalled run loop), and the honest answer is to
    /// stop the session and say so, not to award it.
    enum TickOutcome: Equatable {
        case running
        case complete
        case suspended
    }

    /// A tick this much later than its 1-second interval cannot be a scheduled
    /// tick: the process was not running.
    static let suspensionThreshold: TimeInterval = 5

    static func tickOutcome(secondsUntilEnd: Int, secondsSinceLastTick: TimeInterval) -> TickOutcome {
        if secondsSinceLastTick > suspensionThreshold { return .suspended }
        return secondsUntilEnd <= 0 ? .complete : .running
    }

    /// Stop the clock after a suspension, keeping the user's phase choice. When
    /// the suspension outlasted the phase there is nothing left to resume, so
    /// the phase restarts at full duration rather than showing a 0:00 that the
    /// user must clear by hand.
    func pauseForSuspension(resetPhase: Bool = false) {
        syncRemaining()
        isRunning = false
        endDate = nil
        lastTickAt = nil
        stopTicker()
        if resetPhase { remainingSeconds = durationSeconds }
        suspensionNotice = "Paused while your Mac slept. Nothing was counted; resume when you are back."
    }

    /// System sleep: pause immediately instead of waiting for the wake tick, so
    /// the popover never shows a phantom countdown that is silently running
    /// down while the Mac is asleep.
    func handleSystemSleep() {
        guard isRunning else { return }
        pauseForSuspension(resetPhase: false)
    }

    func clearSuspensionNotice() {
        suspensionNotice = nil
    }

    private func advancePhase(completed: Bool) {
        let wasFocus = phase == .focus
        if completed && wasFocus {
            completedFocusToday += 1
            completedInCycle += 1
            saveCompletedCount()
            // Feed the streak engine (same completion event, minutes from
            // the current focus length, skip doesn't record).
            focusStats.record(minutes: focusMinutes)
            if let data = try? JSONEncoder().encode(focusStats) {
                UserDefaults.standard.set(data, forKey: Self.focusStatsKey)
            }
        }
        let next = Self.nextPhase(after: phase,
                                  completed: completed && wasFocus,
                                  completedInCycle: completedInCycle,
                                  sessionsPerCycle: sessionsPerCycle)
        if next == .longBreak { completedInCycle = 0 }
        phase = next
        remainingSeconds = durationSeconds
        // Skip while paused used to auto-start the next phase; preserve the
        // paused-ness the user explicitly chose.
        if isRunning {
            endDate = Date().addingTimeInterval(TimeInterval(remainingSeconds))
            startTicker()
        } else {
            endDate = nil
            stopTicker()
        }
        notifyPhaseChange(fromFocus: wasFocus, to: next)
    }

    // MARK: Daily count persistence

    static func dayKey(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func loadCompletedCount(defaults: UserDefaults) -> Int {
        guard defaults.string(forKey: completedDateKey) == dayKey() else {
            defaults.set(dayKey(), forKey: completedDateKey)
            defaults.set(0, forKey: completedCountKey)
            return 0
        }
        return defaults.integer(forKey: completedCountKey)
    }

    private func saveCompletedCount() {
        let defaults = UserDefaults.standard
        defaults.set(Self.dayKey(), forKey: Self.completedDateKey)
        defaults.set(completedFocusToday, forKey: Self.completedCountKey)
    }

    // MARK: Status

    var statusText: String {
        if isRunning {
            return "\(Self.formatted(remainingSeconds)) · \(phase.title.lowercased())"
        }
        return completedFocusToday > 0 ? "\(completedFocusToday) done today" : "Ready"
    }

    /// M:SS with a leading-zero minute-free seconds field: "24:05".
    static func formatted(_ totalSeconds: Int) -> String {
        let s = Swift.max(0, totalSeconds)
        let minutes = s / 60
        let seconds = s % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    // MARK: Notifications

    private func notifyPhaseChange(fromFocus: Bool, to next: PomodoroPhase) {
        guard (UserDefaults.standard.object(forKey: "showNotifications") as? Bool) ?? true else { return }
        if fromFocus {
            let isLong = next == .longBreak
            AppNotifications.send(
                title: isLong ? "Cycle complete" : "Focus complete",
                body: isLong
                    ? "Take a \(longBreakMinutes)-minute long break, \(sessionsPerCycle) sessions done."
                    : "Time for a \(breakMinutes)-minute break.",
                category: .pomodoro
            )
        } else {
            AppNotifications.send(
                title: "Break over",
                body: "Ready for another \(focusMinutes)-minute focus session.",
                category: .pomodoro
            )
        }
    }
}

// MARK: - Pomodoro Pane
// Large countdown with a progress ring, Start/Pause, Skip, Reset, and the
// daily session count. Compact layout fits the popover.

struct PomodoroPane: View {
    @ObservedObject var pomodoro: PomodoroManager
    var compact: Bool = false
    /// Palette Enter-key trigger (Start/Pause). Popover passes nil, the
    /// binding exists so the palette's ↩ hint ("Toggle") actually fires.
    var primaryActionToken: Binding<Int>? = nil

    /// Focus burns ember; rest stays semantic green. No purple anywhere.
    private var phaseColor: Color {
        pomodoro.phase == .focus ? UXColors.ember : UXColors.accentSuccess
    }

    private var progress: Double {
        let total = pomodoro.phase == .focus
            ? pomodoro.focusMinutes * 60
            : (pomodoro.phase == .longBreak
                ? pomodoro.longBreakMinutes * 60
                : pomodoro.breakMinutes * 60)
        guard total > 0 else { return 0 }
        return Double(pomodoro.remainingSeconds) / Double(total)
    }

    /// One sentence for the cycle strip. A run in progress names the rest that
    /// is next; otherwise it names how full the cycle is.
    private var cycleText: String {
        if pomodoro.phase == .longBreak {
            return "Long break, then a fresh cycle of \(pomodoro.sessionsPerCycle)"
        }
        let left = pomodoro.sessionsUntilLongBreak
        if left == 0 {
            return "Long break next (\(pomodoro.longBreakMinutes) min)"
        }
        return "\(pomodoro.completedInCycle) of \(pomodoro.sessionsPerCycle) to a \(pomodoro.longBreakMinutes)-min long break"
    }

    var body: some View {
        VStack(spacing: compact ? 10 : 18) {            ZStack {
                Circle()
                    .stroke(UXColors.surfaceOverlay, lineWidth: compact ? 7 : 10)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        AngularGradient(
                            colors: [phaseColor.opacity(0.6), phaseColor],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: compact ? 7 : 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    // Ticks once per second with the countdown (numeric
                    // progress, not decorative motion): exempt from the
                    // Reduce Motion sweep, like the typewriter reveal.
                    .animation(.linear(duration: 0.4), value: progress)

                VStack(spacing: compact ? 0 : 4) {
                    Text(pomodoro.phase.ringLabel)
                        .font(UXFont.microLabel())
                        .tracking(1.5)
                        .foregroundColor(phaseColor)
                    Text(PomodoroManager.formatted(pomodoro.remainingSeconds))
                        .font(compact ? UXFont.metric() : UXFont.display())
                        .monospacedDigit()
                        .foregroundColor(UXColors.textPrimary)
                }
            }
            .frame(width: compact ? 110 : 170, height: compact ? 110 : 170)

            // Controls: Start is the pane's one primary (white pill);
            // Pause/Skip/Reset step down to secondary and ghost.
            HStack(spacing: compact ? 8 : 14) {
                if pomodoro.isRunning {
                    Button(action: { pomodoro.toggle() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "pause.fill")
                            Text("Pause")
                        }
                        .font(compact ? UXFont.captionEmphasis() : UXFont.heading())
                    }
                    .buttonStyle(UXSecondaryButtonStyle())
                } else {
                    Button(action: { pomodoro.toggle() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                            Text("Start")
                        }
                        .font(compact ? UXFont.captionEmphasis() : UXFont.heading())
                    }
                    .buttonStyle(UXPrimaryButtonStyle())
                }

                Button(action: { pomodoro.skip() }) {
                    Text("Skip")
                        .font(compact ? UXFont.captionEmphasis() : UXFont.paneEmphasis())
                }
                .buttonStyle(UXSecondaryButtonStyle(tint: UXColors.textSecondary))

                UXGhostIconButton(icon: "arrow.counterclockwise",
                                  help: "Stop and reset",
                                  accessibilityLabel: "Stop and reset") {
                    pomodoro.stopAndResetToFocus()
                }
            }

            // Suspension notice: the session stopped itself (system sleep,
            // App Nap, a stalled run loop) and nothing was counted. Silence
            // here was the audit batch 6 finding, a missing phase looked
            // exactly like a finished one.
            if let notice = pomodoro.suspensionNotice, !compact {
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz")
                        .font(UXFont.caption())
                        .foregroundColor(UXColors.textSecondary)
                    Text(notice)
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Dismiss") { pomodoro.clearSuspensionNotice() }
                        .buttonStyle(.plain)
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.ember)
                        .accessibilityLabel("Dismiss the sleep notice")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm, style: .continuous)
                        .fill(UXColors.surfaceOverlay)
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel(notice)
            }

            HStack(spacing: 5) {
                ForEach(0..<min(pomodoro.completedFocusToday, 8), id: \.self) { _ in
                    Circle()
                        .fill(UXColors.accentSuccess)
                        .frame(width: 6, height: 6)
                }
                if pomodoro.completedFocusToday > 0 {
                    Text("\(pomodoro.completedFocusToday) focus session\(pomodoro.completedFocusToday == 1 ? "" : "s") today")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textTertiary)
                } else {
                    Text("No sessions yet today")
                        .font(UXFont.micro())
                        .foregroundColor(UXColors.textMuted)
                }
            }

            // Cycle strip: how many focus blocks are left before the long
            // break, so a long break is something the user can see coming
            // rather than a surprise after the fourth session.
            HStack(spacing: 5) {
                ForEach(0..<pomodoro.sessionsPerCycle, id: \.self) { index in
                    Circle()
                        .fill(index < pomodoro.completedInCycle ? UXColors.ember : UXColors.surfaceOverlay)
                        .frame(width: 6, height: 6)
                }
                Text(cycleText)
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(cycleText)
            // Streak evidence (reads through completedFocusToday changes,
            // no extra observation needed, completion is the only writer).
            HStack(spacing: 5) {
                let streak = pomodoro.focusStats.streak()
                let today = pomodoro.focusStats.minutesToday()
                let goal = pomodoro.focusStats.dailyGoalMinutes
                Image(systemName: streak > 0 ? "flame.fill" : "flame")
                    .font(UXFont.micro())
                    .foregroundColor(streak > 0 ? UXColors.ember : UXColors.textMuted)
                Text(streak > 0 ? "\(streak)-day streak" : "No streak yet")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textTertiary)
                Text("· \(today)/\(goal) min today")
                    .font(UXFont.micro())
                    .foregroundColor(UXColors.textMuted)
                Button("Copy week CSV") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(pomodoro.focusStats.csv(), forType: .string)
                }
                .buttonStyle(.plain)
                .font(UXFont.micro())
                .foregroundColor(UXColors.ember)
                .accessibilityLabel("Copy last 7 days as CSV")
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: primaryActionToken?.wrappedValue ?? -1) { _ in
            // Palette ↩ primary (Start/Pause). Token only ever arrives from
            // the palette, popover passes nil, which reads a constant -1.
            if primaryActionToken != nil {
                pomodoro.toggle()
            }
        }
    }
}
