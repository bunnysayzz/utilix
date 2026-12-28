import Foundation
#if DEBUG
@testable import UtilixCore

// Screenshot session decisions (Sources/ScreenshotSession.swift). Every entry
// point funnels through this matrix, so it is the contract that a refused
// capture is always a sentence the user can act on, and that one editor or one
// scroll session can be live at a time (the bug it replaces: a capture that
// silently did nothing, and a second editor opening over a live scroll session).
func runScreenshotSessionTests() {

    func decide(_ request: ScreenshotRequest,
                kind: ScreenshotSessionKind = .idle,
                enabled: Bool = true,
                shot: Bool = true,
                region: Bool = true) -> ScreenshotDecision {
        ScreenshotSessionMachine.decision(for: request, kind: kind,
                                          captureEnabled: enabled,
                                          hasLastShot: shot, hasLastRegion: region)
    }

    T.run("idle accepts every request when its prerequisites exist") {
        for request in ScreenshotRequest.allCases {
            T.expectEqual(decide(request), .accepted, "\(request) must be accepted")
        }
    }

    T.run("a live editor refuses captures and names itself") {
        for request in [ScreenshotRequest.captureRegion, .captureWindow, .captureFullScreen,
                        .repeatRegion, .startScroll, .annotateLast, .beginEditor] {
            T.expect(decide(request, kind: .annotating).reason != nil,
                     "\(request) must be refused while the editor is open")
        }
        T.expectEqual(decide(.captureRegion, kind: .annotating).reason,
                      ScreenshotSessionMachine.editorOpen)
        T.expectEqual(decide(.beginEditor, kind: .annotating).reason,
                      ScreenshotSessionMachine.editorAlreadyOpen)
        // Teardown and a harmless copy never argue with the user.
        T.expectEqual(decide(.copyLast, kind: .annotating), .accepted)
        T.expectEqual(decide(.stopScroll, kind: .annotating), .accepted)
    }

    T.run("a live scroll session refuses a second capture and names the way out") {
        for request in [ScreenshotRequest.captureRegion, .captureWindow, .captureFullScreen,
                        .repeatRegion, .startScroll, .annotateLast, .beginEditor] {
            T.expect(decide(request, kind: .scrolling).reason != nil,
                     "\(request) must be refused while scrolling capture runs")
        }
        T.expectEqual(decide(.captureRegion, kind: .scrolling).reason,
                      ScreenshotSessionMachine.scrollingRunning)
        T.expectEqual(decide(.stopScroll, kind: .scrolling), .accepted)
        T.expectEqual(decide(.copyLast, kind: .scrolling), .accepted)
    }

    T.run("an open selection refuses a second selection") {
        T.expectEqual(decide(.captureRegion, kind: .selecting).reason,
                      ScreenshotSessionMachine.selectionOpen)
        T.expectEqual(decide(.repeatRegion, kind: .selecting).reason,
                      ScreenshotSessionMachine.selectionOpen)
        T.expectEqual(decide(.copyLast, kind: .selecting), .accepted)
    }

    T.run("utility off refuses captures but keeps recents readable") {
        for request in [ScreenshotRequest.captureRegion, .captureWindow, .captureFullScreen,
                        .repeatRegion, .startScroll, .annotateLast, .beginEditor] {
            T.expectEqual(decide(request, enabled: false).reason,
                          ScreenshotSessionMachine.utilityOff, "\(request)")
        }
        T.expectEqual(decide(.copyLast, enabled: false), .accepted)
        T.expectEqual(decide(.stopScroll, enabled: false), .accepted)
        // Nothing to copy still says so rather than fake success.
        T.expectEqual(decide(.copyLast, enabled: false, shot: false).reason,
                      ScreenshotSessionMachine.noShot)
    }

    T.run("missing prerequisites are named, never silent") {
        T.expectEqual(decide(.annotateLast, shot: false).reason, ScreenshotSessionMachine.noShot)
        T.expectEqual(decide(.copyLast, shot: false).reason, ScreenshotSessionMachine.noShot)
        T.expectEqual(decide(.repeatRegion, region: false).reason, ScreenshotSessionMachine.noRegion)
        // A capture needs no prior shot or region.
        T.expectEqual(decide(.captureRegion, shot: false, region: false), .accepted)
        T.expectEqual(decide(.beginEditor, shot: false, region: false), .accepted)
    }

    T.run("every refusal reason is a full sentence with a next step") {
        let reasons = [ScreenshotSessionMachine.utilityOff,
                       ScreenshotSessionMachine.selectionOpen,
                       ScreenshotSessionMachine.scrollingRunning,
                       ScreenshotSessionMachine.editorOpen,
                       ScreenshotSessionMachine.editorAlreadyOpen,
                       ScreenshotSessionMachine.noShot,
                       ScreenshotSessionMachine.noRegion]
        for reason in reasons {
            T.expect(reason.count > 20, "reason too terse: \(reason)")
            T.expect(reason.hasSuffix("."), "reason must read as a sentence: \(reason)")
        }
        // Distinct strings, or the UI would report the wrong cause.
        T.expectEqual(Set(reasons).count, reasons.count)
    }

    T.run("composing always opens the editor, plain captures follow the switch") {
        // Multi-Snap's promise (combine more shots on this image) lives in the
        // editor, so "Open editor on capture: off" must not quietly turn it into
        // a single saved shot.
        T.expect(ScreenshotSessionMachine.opensEditor(prefersEditor: false, composing: true))
        T.expect(ScreenshotSessionMachine.opensEditor(prefersEditor: true, composing: true))
        T.expect(ScreenshotSessionMachine.opensEditor(prefersEditor: true, composing: false))
        // The switch still means something for everything else.
        T.expectFalse(ScreenshotSessionMachine.opensEditor(prefersEditor: false, composing: false))
    }

    T.run("live kind derives from the flags every surface already reads") {
        let utilities = Utilities()
        T.expectEqual(utilities.screenshotSessionKind, .idle)
        utilities.isScrollCapturing = true
        T.expectEqual(utilities.screenshotSessionKind, .scrolling)
        // The editor outranks everything: it is the state the user is in.
        utilities.isAnnotateSessionLive = true
        T.expectEqual(utilities.screenshotSessionKind, .annotating)
        utilities.isAnnotateSessionLive = false
        utilities.isScrollCapturing = false
        T.expectEqual(utilities.screenshotSessionKind, .idle)
        // A capture attempt while the utility is off reports the switch, not a
        // mystery no-op.
        utilities.isScreenshotEnabled = false
        T.expectEqual(utilities.screenshotRefusal(for: .captureRegion),
                      ScreenshotSessionMachine.utilityOff)
        utilities.isScreenshotEnabled = true
        T.expectNil(utilities.screenshotRefusal(for: .captureRegion))
    }

    // MARK: Scroll-session policy (Step 5)
    //
    // The old rules auto-finished an idle session in ~2.4s (stillness counted
    // from the first tick), read slow scrolling as "stopped" (flat 8-row
    // match floor), and said "No movement — finished" for all of it. These are
    // the contracts that replace that behaviour.

    func tickState(frame: Int = 1, strip: Int = 800, idle: Int = 0,
                   cap: Int = 16000,
                   mode: ScrollCaptureMode = .auto) -> ScreenshotSessionMachine.ScrollTickState {
        .init(frameNumber: frame, stripHeight: strip, idleSteps: idle,
              maxHeight: cap, mode: mode)
    }

    T.run("grew copy reports the frame number, the height, and how it ends") {
        let s = ScreenshotSessionMachine.scrollStatus(.grew(pixels: 120),
                                                      state: tickState(frame: 3, strip: 1240))
        T.expect(s.contains("3"), "frame number: \(s)")
        T.expect(s.contains("1240"), "strip height: \(s)")
        T.expect(s.lowercased().contains("stop"), "must name the Stop control: \(s)")
        T.expect(s.lowercased().contains("esc"), "must name Esc: \(s)")
    }

    T.run("an unmoved step keeps going, and manual mode reports the end") {
        // One silent step is usually the app swallowing the first events after
        // the selection closed; it must not read as an end.
        let once = ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 1))
        T.expectFalse(ScrollCapturePlan.reachedEnd(idleSteps: 1))
        T.expect(once.lowercased().contains("still capturing"), "must keep going: \(once)")
        // Auto mode still does not announce the end here: the same silence is
        // also what a page that will not scroll for us looks like, and the
        // session decides that with one more frame, not with this string.
        let autoTwice = ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 2))
        T.expectFalse(autoTwice.lowercased().contains("end of the page"), autoTwice)
        T.expect(!autoTwice.lowercased().contains("finished"), autoTwice)
        // Manual mode does report it: there, silence means the user stopped.
        let manual = ScreenshotSessionMachine.scrollStatus(
            .unchanged, state: tickState(idle: 2, mode: .manual))
        T.expectEqual(manual, ScrollCapturePlan.manualEnd)
    }

    T.run("an unaligned step is neither an end nor a failure") {
        let s = ScreenshotSessionMachine.scrollStatus(.unaligned, state: tickState())
        T.expect(s.lowercased().contains("still capturing"), "must keep going: \(s)")
        T.expect(!s.lowercased().contains("failed"), s)
    }

    T.run("the cap names the limit and keeps what was captured") {
        T.expectEqual(ScreenshotSessionMachine.scrollStatus(.capped, state: tickState(cap: 16000)),
                      ScrollCapturePlan.capped(16000))
    }

    T.run("the readout says who scrolls, in both modes") {
        // The one thing the user cannot guess: whether the app is scrolling for
        // them or waiting for them.
        let auto = ScreenshotSessionMachine.scrollStatus(.firstFrame, state: tickState())
        let manual = ScreenshotSessionMachine.scrollStatus(.firstFrame,
                                                           state: tickState(mode: .manual))
        T.expect(auto.lowercased().contains("scrolling"), auto)
        T.expect(manual.lowercased().contains("scroll the page"), manual)
        T.expect(auto != manual, "the two modes must not read the same")
    }

    T.run("finish copy is honest about a release that never scrolled") {
        T.expectEqual(ScreenshotSessionMachine.scrollFinishedStatus(frames: 4, stripHeight: 2400),
                      "4 frames · 2400 px")
        T.expect(ScreenshotSessionMachine.scrollFinishedStatus(frames: 1, stripHeight: 600)
                    .lowercased().contains("nothing scrolled"),
                 "one frame is the selection as it was, not a long shot")
    }

    T.run("every scroll status is a complete, distinct sentence") {
        let statuses = [
            ScreenshotSessionMachine.scrollStatus(.firstFrame, state: tickState()),
            ScreenshotSessionMachine.scrollStatus(.grew(pixels: 40),
                                                  state: tickState(frame: 2, strip: 900)),
            ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 1)),
            ScreenshotSessionMachine.scrollStatus(.unaligned, state: tickState()),
            ScreenshotSessionMachine.scrollStatus(.capped, state: tickState(cap: 16000)),
        ]
        for s in statuses {
            T.expect(!s.isEmpty, "status must not be empty")
            T.expect(s.count > 12, "status must read as a sentence, not a token: \(s)")
        }
        // In auto mode the two "unchanged" stages deliberately share one string:
        // the same silence is also what an app that will not scroll for us looks
        // like, and announcing the end there would be a lie half the time. In
        // MANUAL mode they must not, because there the readout is the only place
        // the user can tell "nothing yet" from "that's all you scrolled".
        T.expectEqual(
            ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 1)),
            ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 2)),
            "auto mode must not announce an end it cannot tell apart yet")
        let manualStatuses = [
            ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 1, mode: .manual)),
            ScreenshotSessionMachine.scrollStatus(.unchanged, state: tickState(idle: 2, mode: .manual)),
        ]
        T.expectEqual(Set(manualStatuses).count, 2,
                      "manual mode is the one place the end can be announced")
        T.expectEqual(Set(statuses + manualStatuses).count,
                      statuses.count + manualStatuses.count,
                      "two stages must never share a string")
    }

    T.run("height cap: default, passthrough, and clamps") {
        let d = UserDefaults(suiteName: "scrollcap-test")!
        let key = ScreenshotSessionMachine.scrollMaxHeightKey
        d.removeObject(forKey: key)
        T.expectEqual(ScreenshotSessionMachine.scrollMaxHeight(defaults: d), 16000)
        d.set(24000, forKey: key)
        T.expectEqual(ScreenshotSessionMachine.scrollMaxHeight(defaults: d), 24000)
        d.set(10, forKey: key)
        T.expectEqual(ScreenshotSessionMachine.scrollMaxHeight(defaults: d), 2000,
                      "absurdly small values clamp to the floor")
        d.set(1_000_000, forKey: key)
        T.expectEqual(ScreenshotSessionMachine.scrollMaxHeight(defaults: d), 60000,
                      "memory bound is a hard ceiling")
        d.removeObject(forKey: key)
    }
}
#endif
