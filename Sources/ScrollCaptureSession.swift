import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

// MARK: - Scrolling capture
//
// The user scrolls, the app captures and stitches, and the session ends when
// they stop (three seconds of stillness), press Stop or Escape, hit the height
// cap, or run out of the two-minute budget. That is the whole model, and it is
// the default because it is the one the owner asked for after living with the
// alternative: "it hijacks my mouse and auto-scrolls within the selected area, I
// cannot do anything... why not a simple solution, when I drag the selector, if
// there is content below, just scroll until the user wants the portions."
//
// The app CAN scroll the page itself (Shottr's default, shottr.cc/kb/
// scrollingcapture: "Release the mouse button. Shottr will begin scrolling and
// capturing automatically... hit Escape"). Posted scroll events land in whatever
// window is at the region's location, which takes the page away from the person
// reading it: the page moves to the bottom whether or not that is where they
// wanted to stop. That is now opt-in (`scrollAutoScroll`, off by default) rather
// than the thing that happens when you pick a region.
//
// What is gone for good is the model before that: dragging a handle attached to
// the selection, so the drag distance WAS the scroll distance. No comparable tool
// teaches that, and it had no exit that worked when the synthetic scroll was
// refused, since the frame panels are click-through by design — reported as "I
// cannot scroll it, I cannot stop it, my mouse is stuck in that portion".
//
// Two modes, one trigger:
//   .manual  the user scrolls, the app captures and stitches. Needs nothing.
//   .auto    the app posts the scroll steps (needs Accessibility, and the
//            `scrollAutoScroll` preference to be on), and switches itself to
//            manual when a few steps in a row add nothing, which is what
//            non-native scroll views do (Shottr's KB lists the same apps:
//            Terminal, iTerm2, VS Code, Apple News/Music, Catalyst apps).
//
// Either way there is always a visible Stop, Esc always ends it, and the session
// has a time limit, so it cannot outlive the user's attention.

// MARK: - Pure policy

/// What one stitched frame did to the strip. Returned rather than acted on so
/// the session decides (continue, fall back to manual, stop) in one place.
enum ScrollStitchOutcome: Equatable {
    /// Rows were appended: `pixels` is how many.
    case grew(pixels: Int)
    /// The frame was identical to the last one: the page is not moving.
    case unchanged
    /// Changed but unalignable (the step outran the overlap, or the region has
    /// nothing to align on): nothing appended, the next step tries smaller.
    case unaligned
    /// The height cap: the strip stops growing here.
    case capped
    /// The frame could not be used at all.
    case failed(String)
}

/// Which input drives the scroll.
enum ScrollCaptureMode {
    /// The app posts the steps; needs Accessibility and `scrollAutoScroll`.
    case auto
    /// The user scrolls; the app only captures. The default, and the only mode
    /// that needs no permission at all.
    case manual
}

enum ScrollCapturePlan {

    /// A single posted step may not exceed this fraction of the region's pixel
    /// height. The stitcher needs shared content between consecutive frames to
    /// align them at all (its noise floor is ~6px), so this is the overlap
    /// contract, not a speed dial.
    static let maxStepFraction: CGFloat = 0.5

    /// Floor for the step: below this a step is noise, not movement.
    static let minStepPixels = 40

    /// Largest single step for a region of this pixel height.
    static func maxStepPixels(regionPixelHeight: CGFloat) -> Int {
        let height = regionPixelHeight.isFinite ? max(0, regionPixelHeight) : 0
        return max(minStepPixels, Int((height * maxStepFraction).rounded()))
    }

    /// Pixels to post for the next step, from the movement the last step
    /// actually produced.
    ///
    /// The overlap contract is about the PAGE, not about the events we post, and
    /// those are not the same number. An app that amplifies what it is given (see
    /// `stepPhase`) turns a half-viewport step into a full-viewport jump, the
    /// next frame shares no content, the matcher returns `.unaligned`, and the
    /// strip never grows: the page scrolls and nothing is captured. So the size
    /// is derived from the shift the stitcher measured, with the static contract
    /// as the starting guess and the fallback whenever there is no measurement.
    ///
    /// `scale` is the backstop the caller already keeps: it shrinks on a frame
    /// that could not be aligned at all and grows back after clean steps.
    static func nextStepPixels(viewportPixelHeight: CGFloat,
                               scale: CGFloat,
                               lastPostedPixels: Int,
                               lastAchievedPixels: Int?) -> Int {
        let ceiling = maxStepPixels(regionPixelHeight: viewportPixelHeight * scale)
        guard let achieved = lastAchievedPixels, achieved > 0, lastPostedPixels > 0 else {
            return ceiling
        }
        let ratio = Double(achieved) / Double(lastPostedPixels)
        guard ratio.isFinite, ratio > 0.01 else { return ceiling }
        let wanted = Double(ceiling) / ratio
        return max(minStepPixels, min(ceiling, Int(wanted.rounded())))
    }

    // MARK: Pacing

    /// How long to wait between settle polls, and how long to keep polling
    /// before capturing the last frame anyway. A page still animating at the
    /// deadline still gets captured, and an unalignable frame is retried with
    /// the next step rather than abandoning the session.
    static let settlePollMicros: useconds_t = 120_000
    static let settleTimeout: TimeInterval = 1.2

    /// Pause between posted steps: the page needs a moment to paint what the
    /// last step revealed (and lazy content needs a moment to load, or it lands
    /// blank in the strip).
    static let autoPauseSeconds: Double = 0.18

    /// Floor for the adaptive step: a step too small to overlap is a step that
    /// never grows the strip.
    static let minStepScale: CGFloat = 0.35

    /// Consecutive steps that produced no new rows before the session treats the
    /// content as finished. Two, not one: a single unmoved step is usually the
    /// app swallowing the first events after the selection closes.
    static let idleStepsToReportEnd = 2

    static func reachedEnd(idleSteps: Int) -> Bool { idleSteps >= idleStepsToReportEnd }

    /// What an unmoved page means, decided by whether this session has ever
    /// captured anything.
    ///
    /// Counting steps instead would get both ordinary cases wrong. A short page
    /// that ends after one step looks exactly like an app that refuses to
    /// scroll, and a page that scrolls fine for twenty steps and then stops
    /// looks exactly like the interesting case. Growth is the only evidence that
    /// separates them: it proves the page moves for us, so silence after that is
    /// the end of the content, while silence from the start means the app is not
    /// playing along and the user should scroll instead.
    enum AutoOutcome: Equatable {
        /// Keep posting steps.
        case keepScrolling
        /// The page has never moved for us: hand the scrolling to the user
        /// instead of pretending it works.
        case switchToManual
        /// The content genuinely ran out.
        case endOfContent
    }

    static func autoOutcome(grownEver: Bool, idleSteps: Int) -> AutoOutcome {
        guard reachedEnd(idleSteps: idleSteps) else { return .keepScrolling }
        return grownEver ? .endOfContent : .switchToManual
    }

    // MARK: Manual mode

    /// How often a manual session looks for new content.
    static let manualPollSeconds: Double = 0.35

    /// How long the page has to stop moving before a manual session finishes.
    /// Three seconds is Shottr's rule for its manual mode, and it matches what
    /// a reader's pause looks like when they have finished reading the page.
    static let manualStillnessSeconds: Double = 3.0

    /// How long a manual session waits for the FIRST movement before deciding
    /// the user is not going to scroll.
    ///
    /// Longer than the stillness rule on purpose, and the difference matters now
    /// that manual is the default: the moment the selection closed the user is
    /// reading the pill and finding the wheel, and a session that ended itself
    /// three seconds in would hand them a one-frame strip they never asked for.
    /// Once the page has moved, the pause that ends the session is the short one.
    static let manualStartGraceSeconds: Double = 10.0

    /// `hasGrown` is whether the strip has any row the page itself supplied (a
    /// seed frame alone does not count: the user has not scrolled yet).
    static func manualShouldFinish(secondsSinceGrowth: Double, hasGrown: Bool) -> Bool {
        guard secondsSinceGrowth.isFinite else { return false }
        return secondsSinceGrowth >= (hasGrown ? manualStillnessSeconds : manualStartGraceSeconds)
    }

    // MARK: Bounds

    /// Backstop so a session can never outlive the user's attention: a page that
    /// keeps animating would otherwise scroll until the height cap.
    static let maxSessionSeconds: Double = 120

    static func exceedsTimeLimit(elapsed: Double) -> Bool {
        elapsed.isFinite && elapsed >= maxSessionSeconds
    }

    // MARK: Copy
    //
    // Every sentence the session can show. The HUD carries the whole contract:
    // what is happening, WHO is scrolling, and how to get out.

    /// Who drives the scroll: the user, unless they asked the app to drive it
    /// AND macOS lets the app post events.
    ///
    /// This decision is the fix for the reported takeover. The old rule was the
    /// other way round (auto whenever the grant existed), so picking a region in
    /// a browser started a page that scrolled itself to the bottom and left the
    /// user unable to do anything with it. The app only drives when it is asked
    /// to now; otherwise the user scrolls, which needs no grant.
    static func mode(autoScroll: Bool, trusted: Bool) -> ScrollCaptureMode {
        autoScroll && trusted ? .auto : .manual
    }

    /// The selection overlay's instruction line.
    ///
    /// Manual is the normal case now, so it says who scrolls without apologising
    /// for a missing grant. Only a session that ASKED for auto and did not get it
    /// mentions Accessibility, where the permission callout can offer the fix.
    static func selectHint(mode: ScrollCaptureMode, autoRequested: Bool) -> String {
        switch mode {
        case .auto: return selectHintAuto
        case .manual: return autoRequested ? selectHintNeedsGrant : selectHintManual
        }
    }

    /// The page will scroll under the box: the app posts the steps.
    static let selectHintAuto = "Drag the area to capture — it scrolls by itself"

    /// The user scrolls, the app captures. The whole instruction in one line:
    /// when to scroll, and both ways to finish.
    static let selectHintManual =
        "Drag the area, then scroll it yourself — Stop or Esc when you have enough"

    /// Auto was asked for and macOS will not let the app post events, so the user
    /// scrolls anyway. Named BEFORE the drag, where there is room for the reason,
    /// instead of being discovered when nothing moves.
    static let selectHintNeedsGrant =
        "Drag the area — auto-scroll needs Accessibility, so you scroll it"

    /// Pane headline while a session is manual for want of the grant. Names the
    /// permission so the pane's permission callout appears (PermissionCallout
    /// matches on the word): that button is the one tap that makes the next
    /// session automatic.
    static let needsAccessibilityStatus = "Needs Accessibility — you scroll it for now"

    /// The start button's spoken hint, for the same reason: VoiceOver users get
    /// told who scrolls too, rather than a promise the session cannot keep.
    static func startHint(mode: ScrollCaptureMode, autoRequested: Bool) -> String {
        let who: String
        switch mode {
        case .auto:
            who = "Select the area and it scrolls by itself."
        case .manual:
            who = autoRequested
                ? "Select the area, then scroll it yourself — auto-scroll needs Accessibility."
                : "Select the area, then scroll it yourself."
        }
        return who + " Stop or Escape finishes it."
    }

    /// Live readout while the app scrolls. Names both exits, because there is
    /// always a Stop control on screen and Esc works from anywhere, and says
    /// what is happening from the first frame rather than showing a bare
    /// ellipsis while the user wonders whether anything started.
    static func autoReadout(frames: Int, stripHeight: Int) -> String {
        frames <= 1
            ? "Scrolling the page… Esc or Stop to finish"
            : "\(frames) frames · \(stripHeight) px · Esc or Stop to finish"
    }

    /// Same line, for the mode the user drives. Says who scrolls, because that
    /// is the one thing they cannot guess.
    static func manualReadout(frames: Int, stripHeight: Int) -> String {
        frames <= 1 ? manualHint : "\(frames) frames · \(stripHeight) px · Esc or Stop to finish"
    }

    /// The pill's live line in manual mode, and its opening line: who scrolls,
    /// short enough to fit before the Stop button truncates it.
    static let manualHint = "Scroll the page — I'll capture as you go"

    /// The session's opening line. Auto opens with the readout it is about to
    /// keep showing; manual opens by saying who scrolls, which is the one thing
    /// the user cannot guess from a status line.
    static func openingLine(mode: ScrollCaptureMode) -> String {
        switch mode {
        case .auto: return autoReadout(frames: 1, stripHeight: 0)
        case .manual: return manualHint
        }
    }

    /// The moment auto gives up: plain-language why, and what to do instead.
    static let switchedToManual =
        "This app doesn't scroll for me. Scroll it yourself — I'll capture as you go."

    /// The height cap, named with the number that stopped it.
    static func capped(_ cap: Int) -> String {
        "Height limit \(cap) px · Stop keeps what you have"
    }

    static let autoEnd = "That's the end of the page."
    static let manualEnd = "Captured as far as you scrolled."
    static let timeLimit = "Stopped after two minutes."
    static let nothingCaptured = "Nothing captured — the page never moved."
    static let captureFailed = "Capture failed — stopping."
    static let stopButtonTitle = "Stop"
}

/// Where the frame and the status pill go. Pure, so the flip-when-there-is-no-
/// room rule and the clamping are pinned by test rather than by eye.
enum ScrollHUDPlacement {

    /// Wide enough for the readout plus the Stop button.
    static let pillSize = NSSize(width: 322, height: 36)
    static let thickness: CGFloat = 2

    /// The four 2pt border panels around the region, in whole-screen
    /// coordinates (bottom-left origin, matching `NSScreen.frame`).
    static func frameRects(region: CGRect,
                           thickness: CGFloat = ScrollHUDPlacement.thickness) -> [CGRect] {
        let t = max(1, thickness)
        return [
            CGRect(x: region.minX, y: region.maxY - t, width: region.width, height: t),
            CGRect(x: region.minX, y: region.minY, width: region.width, height: t),
            CGRect(x: region.minX, y: region.minY, width: t, height: region.height),
            CGRect(x: region.maxX - t, y: region.minY, width: t, height: region.height),
        ]
    }

    /// The pill: centered under the region, flipped inside it when there is no
    /// room below, always fully inside the display.
    static func pillOrigin(pillSize: CGSize, region: CGRect, screenFrame: CGRect,
                           gap: CGFloat = 10, margin: CGFloat = 6) -> CGPoint {
        var x = region.midX - pillSize.width / 2
        x = min(max(x, screenFrame.minX + margin),
                max(screenFrame.minX + margin, screenFrame.maxX - pillSize.width - margin))
        var y = region.minY - pillSize.height - gap
        if y < screenFrame.minY + margin { y = region.minY + gap }
        y = min(max(y, screenFrame.minY + margin),
                max(screenFrame.minY + margin, screenFrame.maxY - pillSize.height - margin))
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Event posting

enum ScrollEventPoster {

    /// The phase every event of a step carries.
    ///
    /// A step used to be sent as a whole gesture (began → changed × n → ended,
    /// the shape a trackpad produces) on the theory that Chromium and Electron
    /// drop a continuous scroll event with no phase. Measured on macOS 26
    /// against a real NSScrollView, 200px asked for:
    ///   began/changed/ended  → 965px moved (AppKit accelerates a gesture)
    ///   no phase at all      → 0px (dropped outright)
    ///   .changed every event → 200px, exactly
    /// So `.changed` keeps the phase the Chromium case was about, and drops the
    /// acceleration that made every auto step overrun the stitcher's overlap.
    static let stepPhase: CGScrollPhase = .changed

    /// How many events carry one step. One big event reads as a fling to most
    /// scroll views and they animate the whole distance themselves, so the
    /// captured frame lands mid-animation; a handful of small events looks like
    /// the beginning of a trackpad gesture instead.
    static let eventsPerStep = 6
    static let eventSpacingMicros: useconds_t = 8_000

    /// Split a step into per-event deltas that sum to exactly `totalPixels`
    /// (never a zero-length event, never a lost remainder).
    static func eventDeltas(totalPixels: Int, events: Int = ScrollEventPoster.eventsPerStep) -> [Int] {
        let total = max(1, totalPixels)
        let count = max(1, min(events, total))
        let each = max(1, total / count)
        var deltas = Array(repeating: each, count: count)
        // The last event absorbs the rounding so the sum stays honest.
        deltas[count - 1] = max(1, total - each * (count - 1))
        return deltas
    }

    /// One event carrying `delta` pixels downward. Split out of `postDown` so
    /// the fields that decide how far an app actually scrolls are pinned by
    /// test rather than by reading.
    ///
    /// Sign: a positive wheel delta scrolls up, so scrolling *down* the page
    /// (content moves up) is negative. Named here so the one-line flip lives in
    /// a single place if a display mode ever disagrees.
    static func event(delta: Int, at location: CGPoint) -> CGEvent? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 1, wheel1: Int32(-delta),
                                  wheel2: 0, wheel3: 0) else { return nil }
        event.location = location
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // The fixed-point delta is the field the event model documents for
        // continuous scrolls, and the constructor leaves it at the LINE delta —
        // a tenth of the pixel delta (measured: precise -200, fixed -20 for one
        // 200px step). Written out so both conventions agree on how far this
        // event scrolls instead of one of them being silently wrong.
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1,
                                   value: Int64(-delta) << 16)
        return event
    }

    /// Posts one downward scroll step of `pixels` at `location` (global
    /// CoreGraphics coordinates, top-left origin — the display image's own
    /// space, which is where the window server routes the event).
    @discardableResult
    static func postDown(pixels: Int, at location: CGPoint) -> Bool {
        let deltas = eventDeltas(totalPixels: pixels)
        var posted = false
        for (index, delta) in deltas.enumerated() {
            guard let event = event(delta: delta, at: location) else { continue }
            event.setIntegerValueField(.scrollWheelEventScrollPhase,
                                       value: Int64(stepPhase.rawValue))
            event.post(tap: .cghidEventTap)
            posted = true
            if index < deltas.count - 1 { usleep(eventSpacingMicros) }
        }
        return posted
    }

    /// The point a step is posted at: the middle of the selected region, in
    /// global CoreGraphics coordinates.
    ///
    /// Scroll events go to the window under the event's location, so the event
    /// carries the location of the content the user selected rather than
    /// wherever the pointer happens to be. The pointer itself is never warped:
    /// moving the user's cursor would fire hover states all over the page being
    /// captured.
    static func postPoint(for displayLocalRect: CGRect, screenFrame: CGRect,
                          primaryDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: screenFrame.minX + displayLocalRect.midX,
                y: primaryDisplayHeight - (screenFrame.minY + displayLocalRect.midY))
    }
}

// MARK: - Region capture

/// Geometry and verification for a region-only capture, and the check that
/// proves it agrees with the full-display path.
enum ScrollRegionCapture {

    /// `SCStreamConfiguration.sourceRect` for `region`.
    ///
    /// `region` is overlay-local: the selector covers its display exactly, so
    /// that is display-local in NSScreen's space (bottom-left origin).
    /// ScreenCaptureKit documents `sourceRect` only as "points in the display's
    /// logical coordinate system", which does not say which way y runs, so this
    /// was measured instead of guessed — macOS 26, 1440×900 at 2× (probe in
    /// /tmp/regionprobe, using this app's own crop math):
    ///
    ///   sourceRect passed through unchanged → PIXEL-IDENTICAL to the crop of a
    ///   full-display grab of the same rect (luma spread 0.00)
    ///   sourceRect flipped to top-left origin → spread 15.5, a different part
    ///   of the screen entirely
    ///
    /// So `sourceRect` is bottom-left based, the space the app already works in,
    /// and no flip belongs here (an earlier version of this function flipped and
    /// would have captured the wrong area on every session). The only work left
    /// is keeping the rect inside the display: a drag can end a hair past the
    /// edge, and an out-of-display source rect is undefined.
    static func sourceRect(for region: CGRect, displayPointSize: CGSize) -> CGRect {
        let limitW = displayPointSize.width.isFinite && displayPointSize.width > 0
            ? displayPointSize.width : region.width
        let limitH = displayPointSize.height.isFinite && displayPointSize.height > 0
            ? displayPointSize.height : region.height
        let width = min(region.width.isFinite ? region.width : 0, limitW)
        let height = min(region.height.isFinite ? region.height : 0, limitH)
        guard width >= 1, height >= 1 else {
            return CGRect(x: 0, y: 0, width: max(1, limitW), height: max(1, limitH))
        }
        let maxX = max(0, limitW - width)
        let maxY = max(0, limitH - height)
        let x = region.minX.isFinite ? min(max(region.minX, 0), maxX) : 0
        let y = region.minY.isFinite ? min(max(region.minY, 0), maxY) : 0
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Pixels a region capture should come back as, at the display's own scale.
    static func outputPixelSize(for region: CGRect,
                                pointPixelScale: CGFloat) -> (width: Int, height: Int) {
        let scale = pointPixelScale.isFinite && pointPixelScale > 0 ? pointPixelScale : 1
        let width = region.width.isFinite ? region.width : 0
        let height = region.height.isFinite ? region.height : 0
        return (max(1, Int((width * scale).rounded())),
                max(1, Int((height * scale).rounded())))
    }

    /// Mean per-cell difference between two images on a coarse luma grid, 0 for
    /// identical. This is how the first frame decides which capture path the
    /// session may use: the cheap region path is trusted only if it produced the
    /// same picture as a full-display grab cropped the proven way.
    ///
    /// A grid rather than pixel-for-pixel because an off-by-one in size or a
    /// resampling difference must not read as "the region is wrong", while a
    /// different part of the screen is a different picture at any scale. The
    /// answer is in 0…255 luma, so the tolerance is a number a person can judge.
    static func disagreement(_ a: CGImage, _ b: CGImage) -> Double {
        guard let ga = lumaGrid(a), let gb = lumaGrid(b), ga.count == gb.count else {
            return 255
        }
        var total = 0
        for index in 0..<ga.count {
            total += abs(Int(ga[index]) - Int(gb[index]))
        }
        return Double(total) / Double(ga.count)
    }

    /// Above this, the two frames are not the same picture. Measured region
    /// captures of the same area differ by ~0.5 on a static page and by a few
    /// points when something on screen is animating; a wrong part of the screen
    /// lands in the tens.
    static let agreementTolerance: Double = 12

    static func framesAgree(_ a: CGImage, _ b: CGImage) -> Bool {
        disagreement(a, b) <= agreementTolerance
    }

    /// Side of the luma grid both images are drawn into.
    static let gridSide = 24

    /// The image as a tiny grayscale grid, or nil if it cannot be drawn.
    static func lumaGrid(_ image: CGImage) -> [UInt8]? {
        let side = gridSide
        guard side > 0,
              let context = CGContext(data: nil, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side)
        return Array(UnsafeBufferPointer(start: bytes, count: side * side))
    }
}

/// One session's frames: the selected region of one display, captured as cheaply
/// as the OS allows.
///
/// Two costs dominated a session before this existed. `SCScreenshotManager`
/// needs an `SCContentFilter`, and building one means
/// `SCShareableContent.getExcludingDesktopWindows` — an XPC round trip that
/// enumerates every window on the machine — which the old code did once per
/// FRAME (a settle poll captured up to ten frames per step). And every frame was
/// a full-display grab cropped afterwards in memory, so keeping a narrow region
/// current re-grabbed and re-copied the whole display several times a second.
/// That is the "what is lagging my Mac" in the report. So the session builds
/// content and filter once (rebuilt when a capture fails, since shareable
/// content can go stale), and asks for the region alone.
///
/// The region path is only trusted after it has been checked against the
/// full-display path on the first frame: `sourceRect`'s coordinate space is
/// documented in one sentence and this feature learned the hard way that the
/// sentence does not say which way y runs (the measurement is on
/// `ScrollRegionCapture.sourceRect`). A mismatch retires region capture for the
/// rest of the session, and the path taken is logged.
final class ScrollFrameSource {

    enum Path {
        /// Region only, via `sourceRect` (the cheap path).
        case region
        /// Full display, cropped the way every other capture in the app crops.
        case fullDisplay
    }

    private let displayID: CGDirectDisplayID
    /// Display-local, bottom-left origin (the overlay's own space).
    private let region: CGRect
    private let screenFrame: CGRect

    /// The display's filter (ScreenCaptureKit exists from macOS 12.3; only the
    /// one-shot screenshot API is 14+). Built on first use, kept for the session.
    private var filter: SCContentFilter?
    /// Which path this session settled on. Nil until the first frame decides.
    private var path: Path?

    init(displayID: CGDirectDisplayID, region: CGRect, screenFrame: CGRect) {
        self.displayID = displayID
        self.region = region
        self.screenFrame = screenFrame
    }

    /// One frame of the region, or nil if the capture failed.
    func grab() -> CGImage? {
        if #available(macOS 14.0, *) {
            return grabModern()
        }
        // macOS 13 has no one-shot ScreenCaptureKit capture, so the region is a
        // full-display grab cropped in memory (the legacy path the rest of the
        // app uses there too).
        return crop(CGDisplayCreateImage(displayID))
    }

    private func crop(_ full: CGImage?) -> CGImage? {
        guard let full,
              let rect = Utilities.cropRectForSelection(
                fullImageSize: CGSize(width: full.width, height: full.height),
                selectedRect: region,
                screenFrame: screenFrame) else { return nil }
        return full.cropping(to: rect)
    }

    @available(macOS 14.0, *)
    private func grabModern() -> CGImage? {
        if path == nil { path = decidePath() }
        switch path ?? .fullDisplay {
        case .region:
            if let image = capture(regionOnly: true) { return image }
            // Rebuild once (stale shareable content is the usual reason a
            // capture starts failing), then keep the strip growing on the path
            // that is known to work.
            filter = nil
            if let image = capture(regionOnly: true) { return image }
            AppLog.append("scroll capture region failed — using the full display")
            path = .fullDisplay
            return grabFullDisplay()
        case .fullDisplay:
            return grabFullDisplay()
        }
    }

    @available(macOS 14.0, *)
    private func grabFullDisplay() -> CGImage? {
        if let full = capture(regionOnly: false) { return crop(full) }
        filter = nil
        if let full = capture(regionOnly: false) { return crop(full) }
        return nil
    }

    /// Captures the first frame both ways and picks a path. Two attempts, since
    /// a page that happens to be animating during the pair would otherwise
    /// retire a perfectly good path.
    @available(macOS 14.0, *)
    private func decidePath() -> Path {
        var lastSpread: Double?
        for _ in 0..<2 {
            guard let regionImage = capture(regionOnly: true),
                  let cropped = crop(capture(regionOnly: false)) else { continue }
            let spread = ScrollRegionCapture.disagreement(regionImage, cropped)
            if spread <= ScrollRegionCapture.agreementTolerance {
                AppLog.append("scroll capture path=region spread=\(String(format: "%.1f", spread))")
                return .region
            }
            lastSpread = spread
        }
        AppLog.append("scroll capture path=full spread="
                      + (lastSpread.map { String(format: "%.1f", $0) } ?? "unmeasured"))
        return .fullDisplay
    }

    /// One screenshot with the session's cached filter.
    @available(macOS 14.0, *)
    private func capture(regionOnly: Bool) -> CGImage? {
        guard let filter = ensureFilter() else { return nil }
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        if regionOnly {
            // Same rect for the source and for the size asked for: computing one
            // from the raw rect and the other from the clamped one would make
            // ScreenCaptureKit rescale the output, and a rescaled strip cannot
            // be stitched against itself.
            let source = ScrollRegionCapture.sourceRect(for: region,
                                                       displayPointSize: filter.contentRect.size)
            config.sourceRect = source
            let size = ScrollRegionCapture.outputPixelSize(for: source, pointPixelScale: scale)
            config.width = size.width
            config.height = size.height
        } else {
            let size = CaptureGeometry.outputPixelSize(contentRect: filter.contentRect,
                                                      pointPixelScale: scale)
            config.width = size.width
            config.height = size.height
        }
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        if #available(macOS 14.2, *) { config.captureResolution = .best }

        var image: CGImage?
        let group = DispatchGroup()
        group.enter()
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { result, error in
            if let error {
                AppLog.append("scroll capture failed: \(error.localizedDescription)")
            }
            image = result
            group.leave()
        }
        group.wait()
        return image
    }

    /// The display's filter, with our own windows excluded (the HUD frame sits
    /// on the region and would be baked into every frame otherwise). Built on
    /// first use and kept for the session.
    @available(macOS 14.0, *)
    private func ensureFilter() -> SCContentFilter? {
        if let filter { return filter }
        var built: SCContentFilter?
        let group = DispatchGroup()
        group.enter()
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            defer { group.leave() }
            guard error == nil, let content,
                  let display = content.displays.first(where: { $0.displayID == self.displayID })
                    ?? content.displays.first else { return }
            let ownPID = NSRunningApplication.current.processIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
            built = SCContentFilter(display: display, excludingWindows: ownWindows)
        }
        group.wait()
        filter = built
        return built
    }
}

// MARK: - The status pill

/// A readout plus one button: the shape both capture sessions need.
///
/// Scrolling capture's version replaced a draggable handle, and it is its only
/// control: app-owned and always visible, so the session can be ended with the
/// mouse no matter what the page is doing, and it never covers the region
/// (posted scroll events are routed by the window server to whatever sits at the
/// event's location, so a panel over the selection would swallow the app's own
/// scrolls along with the user's). Multi-Snap uses the same control with "Done"
/// to finish the loop with the mouse, since Enter otherwise owns that.
final class StatusPillView: FirstMouseView {

    /// What the button does. Named `onPress` rather than `onStop` because the
    /// button's meaning is the caller's (Stop ends a session, Done finishes a
    /// loop), and the title is set with it so the two cannot drift apart.
    var onPress: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    // FirstMouseButton, not NSButton: the pill sits on a panel that is shown
    // without activating the app, so a plain button would need two clicks — and
    // this is the only control a session has (FirstMouseView's note explains
    // the rule).
    private let button = FirstMouseButton(title: ScrollCapturePlan.stopButtonTitle,
                                          target: nil, action: nil)
    private var textScale: CGFloat = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = NSColor(UXColors.textPrimary)
        label.font = .systemFont(ofSize: max(10, 11 * textScale), weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityLabel("Scrolling capture status")
        addSubview(label)

        // A real button, not a drawn hotspot: it has to be reachable by
        // VoiceOver and by keyboard (Tab), and it is the guaranteed way out.
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .recessed
        button.isBordered = false
        button.contentTintColor = NSColor(UXColors.ember)
        button.font = .systemFont(ofSize: max(10, 11 * textScale), weight: .semibold)
        button.target = self
        button.action = #selector(buttonTapped)
        addSubview(button)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor,
                                            constant: 8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
        ])
    }

    /// Sets the button's title and what a screen reader says about it. Called
    /// once by each session, before it is shown.
    func configure(buttonTitle: String, accessibilityLabel: String, accessibilityHelp: String) {
        button.title = buttonTitle
        button.setAccessibilityLabel(accessibilityLabel)
        button.setAccessibilityHelp(accessibilityHelp)
    }

    required init?(coder: NSCoder) { nil }

    /// The pill paints itself; the button inside is the one interactive child,
    /// so hit-testing must reach it rather than being swallowed here.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit
    }

    func apply(textScale: CGFloat) {
        self.textScale = textScale
        label.font = .systemFont(ofSize: max(10, 11 * textScale), weight: .medium)
        button.font = .systemFont(ofSize: max(10, 11 * textScale), weight: .semibold)
    }

    func show(_ text: String, emphasize: Bool) {
        label.stringValue = text
        label.textColor = NSColor(emphasize ? UXColors.ember : UXColors.textPrimary)
    }

    /// Test seam: the probe presses this to prove the way out works, since a
    /// session that cannot be stopped is the bug this control exists for.
    var debugButton: NSButton? { button }

    var shownText: String { label.stringValue }

    @objc private func buttonTapped() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(bounds.height / 2, ScrollHUDPlacement.pillSize.height / 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: radius, yRadius: radius)
        NSColor(UXColors.surfaceElevated).setFill()
        path.fill()
        NSColor(UXColors.border).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Owns the frame panels, the pill, and the Esc monitor for one session:
/// created when the selection is confirmed, closed on every exit path (finish,
/// cancel, failure), never left on screen behind a dead session.
final class ScrollHUDControl: NSObject {

    private var panels: [NSWindow] = []
    private var pill: NSWindow?
    private var statusView: StatusPillView?
    private var escMonitor: Any?
    private var textScale: CGFloat = 1

    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    /// Shows the frame + pill for `region` (display-local rect). Returns an
    /// unshown control if the region is degenerate.
    init(region: CGRect, screen: NSScreen, textScale: CGFloat) {
        self.textScale = textScale
        super.init()
        let global = CGRect(x: screen.frame.minX + region.minX,
                            y: screen.frame.minY + region.minY,
                            width: region.width, height: region.height)
        guard global.width > 4, global.height > 4 else { return }

        for rect in ScrollHUDPlacement.frameRects(region: global) {
            // Click-through: the frame is a visual boundary only, so a click on
            // it must reach the app underneath (and must not beep as an
            // unhandled click on one of our windows).
            panels.append(makePanel(frame: rect, filled: true, clickThrough: true))
        }

        let pillFrame = NSRect(origin: ScrollHUDPlacement.pillOrigin(
            pillSize: ScrollHUDPlacement.pillSize, region: global, screenFrame: screen.frame),
                               size: ScrollHUDPlacement.pillSize)
        let view = StatusPillView(frame: NSRect(origin: .zero,
                                                size: ScrollHUDPlacement.pillSize))
        view.apply(textScale: textScale)
        view.configure(buttonTitle: ScrollCapturePlan.stopButtonTitle,
                       accessibilityLabel: "Stop scrolling capture",
                       accessibilityHelp: "Finishes now and keeps what has been captured.")
        view.onPress = { [weak self] in self?.onStop?() }
        let pillPanel = makePanel(frame: pillFrame, filled: false, clickThrough: false)
        pillPanel.contentView = view
        view.frame = NSRect(origin: .zero, size: pillFrame.size)
        view.autoresizingMask = [.width, .height]
        statusView = view
        pill = pillPanel

        for panel in panels { panel.orderFront(nil) }
        pillPanel.orderFront(nil)
        installEscMonitor()
    }

    /// Borderless, transparent, and non-activating: the session must not pull
    /// Utilix forward (activation is what makes macOS reveal a Space, and the
    /// user is working in another app).
    private func makePanel(frame: NSRect, filled: Bool, clickThrough: Bool) -> NSWindow {
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        // Above the captured app in its own fullscreen Space (OverlayPresentation:
        // the Space the user is on, never every Space), and out of the shot: every
        // capture excludes this app's windows by PID.
        //
        // The overlay band, not `.floating`: `.floating` (3) sits under the Dock
        // (layer 20) and under any fullscreen window, so the pill's Stop button is
        // unclickable where the Dock is and invisible where the user actually is
        // (a fullscreen browser, which is exactly where a long page lives).
        panel.level = OverlayPresentation.overlayLevel
        panel.collectionBehavior = OverlayPresentation.spaceBehavior
        panel.ignoresMouseEvents = clickThrough
        if filled {
            let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor(UXColors.ember).withAlphaComponent(0.9).cgColor
            panel.contentView = view
        }
        return panel
    }

    /// Esc leaves the session without keeping the strip. A global monitor
    /// because the user is scrolling in another app and the pill only holds key
    /// status after it has been clicked once.
    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            DispatchQueue.main.async { self?.onCancel?() }
        }
    }

    func show(_ text: String, emphasize: Bool) {
        statusView?.show(text, emphasize: emphasize)
    }


    /// Test seams (see the overlay probe): the pill's Stop button and the line
    /// it is showing.
    var debugStopButton: NSButton? { statusView?.debugButton }
    var debugShownText: String? { statusView?.shownText }
    var debugWindowIsOnActiveSpace: Bool? { pill?.isOnActiveSpace }

    func close() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        pill?.orderOut(nil)
        pill?.close()
        pill = nil
        statusView = nil
    }
}
