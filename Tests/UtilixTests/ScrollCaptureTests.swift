import AppKit
import CoreGraphics
import Foundation
#if DEBUG
@testable import UtilixCore

func runScrollCaptureTests() {

    // MARK: Stepping

    T.run("a step never outruns the overlap the stitcher needs") {
        // Half the region, so consecutive frames always share content to align
        // against (the engine's noise floor is a few pixels). This is the
        // overlap contract, not a speed setting: a faster step is a step the
        // matcher cannot place.
        T.expectEqual(ScrollCapturePlan.maxStepPixels(regionPixelHeight: 1000), 500)
        T.expectEqual(ScrollCapturePlan.maxStepPixels(regionPixelHeight: 2000), 1000)
        // A tiny region still gets a usable step rather than zero.
        T.expectEqual(ScrollCapturePlan.maxStepPixels(regionPixelHeight: 20),
                      ScrollCapturePlan.minStepPixels)
        T.expectEqual(ScrollCapturePlan.maxStepPixels(regionPixelHeight: 0),
                      ScrollCapturePlan.minStepPixels)
        T.expectEqual(ScrollCapturePlan.maxStepPixels(regionPixelHeight: .nan),
                      ScrollCapturePlan.minStepPixels)
    }

    // MARK: What an unmoved page means

    T.run("one unmoved step is never the end, and the session keeps going") {
        // The first silent step is usually the app swallowing the first events
        // right after the selection closed, so it may not end anything.
        T.expectFalse(ScrollCapturePlan.reachedEnd(idleSteps: 0))
        T.expectFalse(ScrollCapturePlan.reachedEnd(idleSteps: 1))
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: true, idleSteps: 0), .keepScrolling)
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: true, idleSteps: 1), .keepScrolling)
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: false, idleSteps: 1), .keepScrolling)
        T.expectEqual(ScrollCapturePlan.idleStepsToReportEnd, 2, "pinned: the rule counts to two")
    }

    T.run("a page that has moved for us and stopped means the content ran out") {
        // Growth is the proof the page scrolls for us: after that, silence is
        // the end of the page, and the session finishes itself.
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: true, idleSteps: 2), .endOfContent)
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: true, idleSteps: 9), .endOfContent)
        T.expect(ScrollCapturePlan.reachedEnd(idleSteps: 2))
    }

    T.run("a page that never moved for us hands the scrolling to the user") {
        // This is the Terminal / VS Code / Catalyst case: they ignore posted
        // scroll events (Shottr's KB lists the same apps as manual-mode cases).
        // Finishing here would silently capture one screenful and call it a
        // page, which is the worst of the options.
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: false, idleSteps: 2), .switchToManual)
        T.expectEqual(ScrollCapturePlan.autoOutcome(grownEver: false, idleSteps: 7), .switchToManual)
    }

    // MARK: Who scrolls

    T.run("the user drives unless they asked the app to and macOS lets it") {
        // The reported takeover: a region picked in a browser started a page that
        // scrolled itself to the bottom while the user could not do anything with
        // it. So auto needs BOTH the preference and the grant; trust on its own
        // is never enough to take the page away from the person reading it.
        T.expectEqual(ScrollCapturePlan.mode(autoScroll: false, trusted: false), .manual)
        T.expectEqual(ScrollCapturePlan.mode(autoScroll: false, trusted: true), .manual,
                      "the grant must not turn auto-scroll on by itself")
        T.expectEqual(ScrollCapturePlan.mode(autoScroll: true, trusted: true), .auto)
        T.expectEqual(ScrollCapturePlan.mode(autoScroll: true, trusted: false), .manual)
    }

    T.run("auto-scroll is off on a fresh install") {
        // Stored, not computed: the default has to survive the next launch, and
        // a fresh install must never move the user's page for them.
        let suite = "utilix.tests.scrollAutoScroll"
        guard let defaults = UserDefaults(suiteName: suite) else {
            T.fail("could not build a defaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        T.expectFalse(ScreenshotSessionMachine.scrollAutoScroll(defaults: defaults),
                      "off by default")
        defaults.set(true, forKey: ScreenshotSessionMachine.scrollAutoScrollKey)
        T.expect(ScreenshotSessionMachine.scrollAutoScroll(defaults: defaults),
                 "on once the user turns it on")
        // Pinned, and NOT the retired `...scrollAutoScroll`: that name is in
        // PersistenceService.retiredKeys and is purged on every launch, so a
        // preference stored under it would be forgotten on the next start.
        T.expectEqual(ScreenshotSessionMachine.scrollAutoScrollKey,
                      "utilix.screenshot.scrollPageForMe")
        T.expectFalse(PersistenceService.retiredKeys
                        .contains(ScreenshotSessionMachine.scrollAutoScrollKey),
                      "a live key must never be on the retired list")
        T.expect(PersistenceService.resettableEphemeralKeys
                    .contains(ScreenshotSessionMachine.scrollAutoScrollKey),
                 "Reset Settings has to bring the mode back to \"you scroll\"")
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Manual mode

    T.run("manual mode finishes when the page stops moving, not before") {
        // Shottr's rule for its manual mode: the user scrolls, and a few seconds
        // without movement means they are done.
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 0, hasGrown: true))
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 1.5, hasGrown: true))
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 2.9, hasGrown: true))
        T.expect(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 3.0, hasGrown: true))
        T.expect(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 40, hasGrown: true))
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: .nan, hasGrown: true),
                      "a garbage elapsed time must not end a session by itself")
        T.expectEqual(ScrollCapturePlan.manualStillnessSeconds, 3.0, "pinned: three seconds")

        // Before the user has scrolled at all the session waits longer: manual
        // is the default now, so the seconds after the selection closes are
        // spent reading the pill and finding the wheel, not scrolling.
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 3.0, hasGrown: false),
                      "the three-second rule must not fire before the first scroll")
        T.expectFalse(ScrollCapturePlan.manualShouldFinish(secondsSinceGrowth: 9.9, hasGrown: false))
        T.expect(ScrollCapturePlan.manualShouldFinish(
                    secondsSinceGrowth: ScrollCapturePlan.manualStartGraceSeconds, hasGrown: false))
        T.expect(ScrollCapturePlan.manualStartGraceSeconds
                    > ScrollCapturePlan.manualStillnessSeconds,
                 "the start grace has to be the longer of the two")
        // The poll is what makes a manual session notice the movement at all.
        T.expect(ScrollCapturePlan.manualPollSeconds > 0
                    && ScrollCapturePlan.manualPollSeconds < ScrollCapturePlan.manualStillnessSeconds)
    }

    T.run("a session cannot outlive the user's attention") {
        // Backstop for a page that animates forever: without it, auto mode would
        // scroll until the height cap with nobody watching.
        T.expectFalse(ScrollCapturePlan.exceedsTimeLimit(elapsed: 0))
        T.expectFalse(ScrollCapturePlan.exceedsTimeLimit(elapsed: 119))
        T.expect(ScrollCapturePlan.exceedsTimeLimit(elapsed: ScrollCapturePlan.maxSessionSeconds))
        T.expectFalse(ScrollCapturePlan.exceedsTimeLimit(elapsed: .nan))
    }

    // MARK: Copy

    T.run("every readout names the way out") {
        // The old session had no Stop and no timeout, so a user whose grant was
        // missing could not scroll it, could not stop it, and could not leave.
        // Both exits are on screen in every sentence now.
        let first = ScrollCapturePlan.autoReadout(frames: 1, stripHeight: 0)
        T.expect(first.lowercased().contains("scroll"), first)
        let grown = ScrollCapturePlan.autoReadout(frames: 12, stripHeight: 4300)
        T.expect(grown.contains("12") && grown.contains("4300"), grown)
        T.expect(grown.lowercased().contains("stop"), "must name the Stop control: \(grown)")
        T.expect(grown.lowercased().contains("esc"), "must name Esc: \(grown)")

        let manual = ScrollCapturePlan.manualReadout(frames: 4, stripHeight: 1200)
        T.expect(manual.lowercased().contains("stop") && manual.lowercased().contains("esc"), manual)
        // Manual mode has to say who scrolls: it is the one thing the user
        // cannot work out from a readout.
        T.expect(ScrollCapturePlan.manualHint.lowercased().contains("scroll"),
                 ScrollCapturePlan.manualHint)
        T.expect(ScrollCapturePlan.manualHint.lowercased().contains("capture"),
                 ScrollCapturePlan.manualHint)
        // The opening line fits the pill before the Stop button truncates it.
        T.expect(ScrollCapturePlan.manualHint.count <= 46, ScrollCapturePlan.manualHint)
    }

    T.run("the automatic readout never asks the user to scroll") {
        // The whole point of the model: the app scrolls. Copy that asks the user
        // to drag or scroll would contradict what is happening on screen.
        for frames in [1, 3, 40] {
            let s = ScrollCapturePlan.autoReadout(frames: frames, stripHeight: frames * 300)
            T.expectFalse(s.lowercased().contains("drag"), s)
            T.expectFalse(s.lowercased().contains("keep dragging"), s)
        }
        let auto = ScrollCapturePlan.selectHint(mode: .auto, autoRequested: true)
        T.expectFalse(auto.lowercased().contains("handle"), auto)
        T.expect(auto.lowercased().contains("scrolls by itself"), auto)
        T.expectEqual(auto, ScrollCapturePlan.selectHintAuto)
    }

    T.run("a session that cannot scroll for the user says so before the drag") {
        // Asked for auto and did not get it: name the grant before the drag,
        // where there is room for the reason, instead of letting the user find
        // out when the page does not move.
        let ungranted = ScrollCapturePlan.selectHint(mode: .manual, autoRequested: true)
        T.expect(ungranted.lowercased().contains("accessibility"), ungranted)
        T.expectFalse(ungranted.lowercased().contains("scrolls by itself"), ungranted)
        T.expectEqual(ungranted, ScrollCapturePlan.selectHintNeedsGrant)

        // Manual because the user never asked the app to drive. That is not a
        // permission problem, so it does not mention one: this is the default
        // path now, and nagging about a grant nobody wanted is its own bug.
        let byChoice = ScrollCapturePlan.selectHint(mode: .manual, autoRequested: false)
        T.expectFalse(byChoice.lowercased().contains("accessibility"), byChoice)
        T.expectEqual(byChoice, ScrollCapturePlan.selectHintManual)
        for line in [byChoice, ungranted] {
            T.expect(line.lowercased().contains("scroll"), line)
        }
        // The default line is the whole instruction, way out included. The
        // ungranted one spends its words on the reason instead: both exits are
        // on screen (the pill's Stop, Esc from anywhere) either way.
        T.expect(byChoice.lowercased().contains("esc"), "must name the way out: \(byChoice)")

        let line = ScrollCapturePlan.openingLine(mode: .manual)
        T.expect(line.lowercased().contains("scroll"), line)
        T.expect(line.count <= 46, "must fit the pill: \(line)")
        let autoLine = ScrollCapturePlan.openingLine(mode: .auto)
        T.expect(autoLine.lowercased().contains("esc") && autoLine.lowercased().contains("stop"),
                 autoLine)

        // The pane's headline is what its permission callout matches on, so the
        // one tap that fixes this depends on the word being there.
        T.expect(PermissionCallout.kind(inStatus: ScrollCapturePlan.needsAccessibilityStatus)
                    == .accessibility,
                 ScrollCapturePlan.needsAccessibilityStatus)

        // VoiceOver gets told who scrolls as well, and only the case that wants
        // the grant mentions it.
        T.expect(ScrollCapturePlan.startHint(mode: .manual, autoRequested: true)
                    .lowercased().contains("accessibility"))
        T.expectFalse(ScrollCapturePlan.startHint(mode: .manual, autoRequested: false)
                        .lowercased().contains("accessibility"))
        T.expectFalse(ScrollCapturePlan.startHint(mode: .auto, autoRequested: true)
                        .lowercased().contains("accessibility"))
        T.expect(ScrollCapturePlan.startHint(mode: .auto, autoRequested: true)
                    .lowercased().contains("esc"))
    }

    T.run("the fallback explains itself and what to do instead") {
        let text = ScrollCapturePlan.switchedToManual
        T.expect(text.lowercased().contains("doesn't scroll for me"), text)
        T.expect(text.lowercased().contains("scroll it yourself"), text)
        T.expectEqual(ScrollCapturePlan.autoEnd, "That's the end of the page.")
        T.expect(ScrollCapturePlan.manualEnd.lowercased().contains("you scrolled"),
                 ScrollCapturePlan.manualEnd)
        T.expect(ScrollCapturePlan.timeLimit.lowercased().contains("two minutes"),
                 ScrollCapturePlan.timeLimit)
        T.expect(ScrollCapturePlan.nothingCaptured.lowercased().contains("nothing captured"),
                 ScrollCapturePlan.nothingCaptured)
        T.expect(ScrollCapturePlan.capped(16000).contains("16000"),
                 ScrollCapturePlan.capped(16000))
        T.expectEqual(ScrollCapturePlan.stopButtonTitle, "Stop")
    }

    // MARK: Region capture

    T.run("a region passes to ScreenCaptureKit unchanged") {
        // Measured, not assumed (macOS 26, 1440×900 at 2×, /tmp/regionprobe):
        // `sourceRect` is measured from the display's BOTTOM-LEFT, the same space
        // the overlay already works in, so an unchanged rect captured the exact
        // area the full-display crop verifies against (spread 0.00) while the
        // top-left interpretation was 15.5 off. An earlier version of this
        // function flipped and would have captured the wrong band of the screen.
        let display = CGSize(width: 1512, height: 982)
        let region = CGRect(x: 100, y: 200, width: 600, height: 300)
        let source = ScrollRegionCapture.sourceRect(for: region, displayPointSize: display)
        T.expectEqual(source, region)

        // A region running past the edge is clamped inside the display (a drag
        // can end a hair past it, and an out-of-display source rect is
        // undefined). Both axes, and never negative.
        let past = ScrollRegionCapture.sourceRect(
            for: CGRect(x: 1400, y: 900, width: 600, height: 300), displayPointSize: display)
        T.expectEqual(past.maxX, display.width)
        T.expectEqual(past.maxY, display.height)
        T.expectEqual(past.width, 600)
        let negative = ScrollRegionCapture.sourceRect(
            for: CGRect(x: -50, y: -20, width: 300, height: 200), displayPointSize: display)
        T.expectEqual(negative.origin.x, 0)
        T.expectEqual(negative.origin.y, 0)

        // Full display: unchanged, which is the sanity case.
        let full = ScrollRegionCapture.sourceRect(
            for: CGRect(origin: .zero, size: display), displayPointSize: display)
        T.expectEqual(full, CGRect(origin: .zero, size: display))

        // Garbage in, a usable rect out, never NaN and never empty.
        let degenerate = ScrollRegionCapture.sourceRect(
            for: CGRect(x: CGFloat.nan, y: 0, width: CGFloat.nan, height: 10),
            displayPointSize: CGSize(width: 100, height: CGFloat.nan))
        T.expect(degenerate.origin.x.isFinite && degenerate.origin.y.isFinite)
        T.expect(degenerate.width == 0 || degenerate.width >= 1)
        T.expect(degenerate.height >= 1)
    }

    T.run("a region capture is asked for at the display's own pixel size") {
        let region = CGRect(x: 0, y: 0, width: 600, height: 300)
        let retina = ScrollRegionCapture.outputPixelSize(for: region, pointPixelScale: 2)
        T.expectEqual(retina.width, 1200)
        T.expectEqual(retina.height, 600)
        let oneX = ScrollRegionCapture.outputPixelSize(for: region, pointPixelScale: 1)
        T.expectEqual(oneX.width, 600)
        // Never zero, never NaN, whatever the display reports.
        let degenerate = ScrollRegionCapture.outputPixelSize(
            for: CGRect(x: CGFloat.nan, y: 0, width: CGFloat.nan, height: 0),
            pointPixelScale: CGFloat.nan)
        T.expectEqual(degenerate.width, 1)
        T.expectEqual(degenerate.height, 1)
    }

    T.run("the region path is used only when it produced the same picture") {
        // The gate that makes the cheap path safe: the first frame is captured
        // both ways, and a mismatch retires region capture for the session
        // rather than silently delivering the wrong part of the screen.
        func solid(_ level: CGFloat, side: Int = 32) -> CGImage? {
            guard let context = CGContext(data: nil, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(CGColor(red: level, green: level, blue: level, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            return context.makeImage()
        }
        guard let dark = solid(0), let darkAgain = solid(0), let bright = solid(1) else {
            T.fail("could not build test images")
            return
        }
        T.expect(ScrollRegionCapture.framesAgree(dark, darkAgain), "identical frames agree")
        T.expectEqual(ScrollRegionCapture.disagreement(dark, darkAgain), 0)
        T.expectFalse(ScrollRegionCapture.framesAgree(dark, bright),
                      "a different picture is a different picture")
        T.expect(ScrollRegionCapture.disagreement(dark, bright)
                    > ScrollRegionCapture.agreementTolerance,
                 "the tolerance has to separate content, not just noise")
        // A size difference is not by itself a mismatch: the grid normalizes it,
        // so a one-pixel rounding difference cannot retire a good path.
        if let small = solid(0, side: 16) {
            T.expect(ScrollRegionCapture.framesAgree(dark, small))
        }
        // The tolerated spread is pinned: a wrong region lands in the tens, and
        // an animating page during the pair is a few points at most.
        T.expectEqual(ScrollRegionCapture.agreementTolerance, 12)
    }

    // MARK: Event posting

    T.run("a step carries a phase, and not the one AppKit accelerates") {
        // Measured on macOS 26 against a real NSScrollView, 200px asked for:
        // began/changed/ended moved the page 965px, no phase at all was dropped
        // (0px), and .changed on every event moved it exactly 200px. Pin the
        // measured shape: a gesture phase here is an unstitchable 5x step.
        T.expectEqual(ScrollEventPoster.stepPhase, .changed)
        guard let event = ScrollEventPoster.event(delta: 40, at: .zero) else {
            T.expect(false, "could not build a scroll event")
            return
        }
        event.setIntegerValueField(.scrollWheelEventScrollPhase,
                                   value: Int64(ScrollEventPoster.stepPhase.rawValue))
        let phase = ScrollEventPoster.stepPhase.rawValue
        T.expect(phase != 0, "a phase-less continuous event is dropped outright")
        T.expect(event.getIntegerValueField(.scrollWheelEventScrollPhase) == Int64(phase),
                 "the posted event must carry the phase")
    }

    T.run("the next step is sized from what the page actually moved") {
        let viewport: CGFloat = 1000
        // No measurement yet (first step, or a frame that could not be aligned):
        // the static half-viewport contract.
        T.expectEqual(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 1,
                                                       lastPostedPixels: 0, lastAchievedPixels: nil),
                      500)
        // Movement matches what was posted: nothing to correct.
        T.expectEqual(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 1,
                                                       lastPostedPixels: 500, lastAchievedPixels: 500),
                      500)
        // The app amplified 5x (the measured gesture case): ask for a fifth, so
        // the page still moves half a viewport and the frames still overlap.
        T.expectEqual(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 1,
                                                       lastPostedPixels: 200, lastAchievedPixels: 1000),
                      100)
        // Half as far as asked: ask for more, never past the overlap ceiling.
        T.expectEqual(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 1,
                                                       lastPostedPixels: 500, lastAchievedPixels: 250),
                      500)
        // A shrink on an unalignable frame still applies to the ceiling.
        T.expectEqual(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 0.5,
                                                       lastPostedPixels: 0, lastAchievedPixels: nil),
                      250)
        // Never below the floor (a step too small to move anything is no step),
        // and never a zero or negative value.
        let floor = ScrollCapturePlan.nextStepPixels(viewportPixelHeight: viewport, scale: 1,
                                                     lastPostedPixels: 10, lastAchievedPixels: 10_000)
        T.expectEqual(floor, ScrollCapturePlan.minStepPixels)
        T.expect(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: .nan, scale: 1,
                                                  lastPostedPixels: 0, lastAchievedPixels: nil) > 0)
        T.expect(ScrollCapturePlan.nextStepPixels(viewportPixelHeight: -5, scale: 1,
                                                  lastPostedPixels: 0, lastAchievedPixels: nil) > 0)
    }

    T.run("a step reads to AppKit as a precise scroll of the pixels asked for") {
        // Measured on macOS 26: the constructor leaves the fixed-point delta at
        // the LINE delta, a tenth of the pixel delta, and that is the field the
        // event model documents for continuous scrolls. Pinned here so a "why
        // does it scroll a tenth of the way" report cannot come back.
        guard let event = ScrollEventPoster.event(delta: 200, at: .zero),
              let ns = NSEvent(cgEvent: event) else {
            T.expect(false, "could not build a scroll event")
            return
        }
        T.expect(ns.hasPreciseScrollingDeltas,
                 "this must read as a trackpad scroll, not a wheel tick")
        T.expectEqual(ns.scrollingDeltaY, -200)
        T.expectEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -200)
        T.expectEqual(event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1),
                      Int64(-200) << 16)
    }

    T.run("event deltas sum to the step and never go empty") {
        for pixels in [1, 7, 40, 500, 1234] {
            let deltas = ScrollEventPoster.eventDeltas(totalPixels: pixels)
            T.expectEqual(deltas.reduce(0, +), pixels,
                          "a step of \(pixels) must be posted in full")
            T.expect(deltas.allSatisfy { $0 > 0 }, "no zero-length events: \(deltas)")
            T.expect(deltas.count <= ScrollEventPoster.eventsPerStep)
        }
        // A step smaller than the event count posts one pixel per event (never
        // a zero-length event, and never more events than pixels).
        let small = ScrollEventPoster.eventDeltas(totalPixels: 3)
        T.expectEqual(small.count, 3)
        T.expectEqual(small.reduce(0, +), 3)
    }

    T.run("the step is posted where the user selected, not where the pointer is") {
        // Scroll events route to the window under the event's point, so the
        // point is the middle of the region in CoreGraphics global coordinates
        // (top-left origin, measured from the primary display's top edge).
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let region = CGRect(x: 100, y: 200, width: 400, height: 300)
        let point = ScrollEventPoster.postPoint(for: region, screenFrame: screen,
                                               primaryDisplayHeight: 900)
        T.expectEqual(point.x, 300)
        T.expectEqual(point.y, 900 - 350)
        // Secondary display to the right of the primary.
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let onSecond = ScrollEventPoster.postPoint(for: region, screenFrame: second,
                                                  primaryDisplayHeight: 900)
        T.expectEqual(onSecond.x, 1440 + 300)
    }

    // MARK: The on-screen frame and pill

    T.run("the frame outlines the selection and never covers it") {
        let region = CGRect(x: 100, y: 200, width: 400, height: 300)
        let rects = ScrollHUDPlacement.frameRects(region: region)
        T.expectEqual(rects.count, 4)
        for rect in rects {
            // Every border panel lies on an edge of the region.
            let onEdge = rect.minX == region.minX || rect.maxX == region.maxX
                || rect.minY == region.minY || rect.maxY == region.maxY
            T.expect(onEdge, "frame panel left the selection edge: \(rect)")
            T.expect(rect.width <= region.width && rect.height <= region.height,
                     "a frame panel may not grow beyond the selection: \(rect)")
        }
        T.expectEqual(rects[0].height, ScrollHUDPlacement.thickness)
        T.expectEqual(rects[2].width, ScrollHUDPlacement.thickness)
        // Interior is NOT covered: a panel over the middle would swallow both the
        // scroll events this feature posts and the user's own wheel.
        T.expect(!rects.contains { $0.contains(CGPoint(x: region.midX, y: region.midY)) })
    }

    T.run("the pill flips inside when there is no room below") {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pill = ScrollHUDPlacement.pillSize
        // Room below: centered, just under the region.
        let high = CGRect(x: 600, y: 500, width: 400, height: 300)
        let below = ScrollHUDPlacement.pillOrigin(pillSize: pill, region: high, screenFrame: screen)
        T.expectEqual(below.x, high.midX - pill.width / 2)
        T.expect(below.y < high.minY, "the pill belongs below the selection")
        T.expect(below.y + pill.height <= high.minY)
        // Region at the bottom edge: the pill flips inside instead of leaving
        // the display.
        let low = CGRect(x: 600, y: 0, width: 400, height: 120)
        let flipped = ScrollHUDPlacement.pillOrigin(pillSize: pill, region: low, screenFrame: screen)
        T.expect(flipped.y >= 0, "the pill must stay on screen: \(flipped)")
        T.expect(flipped.y + pill.height <= screen.maxY)
        // Region at the right edge: horizontally clamped, never off-display.
        let right = CGRect(x: 1300, y: 500, width: 140, height: 300)
        let clamped = ScrollHUDPlacement.pillOrigin(pillSize: pill, region: right, screenFrame: screen)
        T.expect(clamped.x >= 0)
        T.expect(clamped.x + pill.width <= screen.maxX,
                 "a wide pill on a narrow region must stay inside the display: \(clamped)")
    }

    T.run("the pill is wide enough for the readout and a real Stop control") {
        // The Stop button is the guaranteed way out of a session, so the pill
        // has to hold it plus the longest readout the session can show.
        let longest = ScrollCapturePlan.autoReadout(frames: 999, stripHeight: 123456)
        T.expect(ScrollHUDPlacement.pillSize.width >= 300,
                 "the old 232pt handle had no room for a button")
        T.expect(longest.count < 48, "the readout must fit without truncating it away: \(longest)")
    }
}
#endif
