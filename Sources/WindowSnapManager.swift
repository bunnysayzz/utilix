import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Window Snap (keyboard halves/thirds/quarters + display cycling)
//
// Moves the frontmost window via the Accessibility API, the same mechanism
// Rectangle (MIT, rxhanson/Rectangle) uses: no SIP changes, no daemon. Key
// patterns adapted from Rectangle's AccessibilityElement + WindowCalculation:
// position/size set individually with the size→position→size dance for
// multi-display, AXEnhancedUserInterface dampening for Chromium/Electron,
// largest-area screen pick, Dock-corrected visible frame, and coordinate
// flip at the AX boundary (AX is top-left, AppKit bottom-left).
// Original code throughout; see ATTRIBUTION.md for the reference.

/// Snap targets. Hotkeys cover halves, thirds (⌃⌥1/2/3), display-cycle
/// (⌃⌥N), maximize + restore; quarters/center live in the pane + palette.
/// Repeat-press on a third cycles first→center→last (Rectangle-style).
enum SnapAction: String, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird
    case maximize, center, restore
    case nextDisplay, previousDisplay
    /// Almost-maximize (visible frame minus margin, keeps window chrome
    /// grabbable, Rectangle pattern). Larger/smaller step the current size
    /// in place. Pane/palette only: nil hotkeys, no Carbon IDs.
    case almostMaximize, larger, smaller
    /// Sixths (third across × half down) and top/bottom thirds, then the
    /// move-edge family that parks a window without resizing it (Phase 1C,
    /// Rectangle's action set). Pane/palette/automation only, no hotkeys,
    /// exactly like quarters and almost-maximize above.
    case topLeftSixth, topRightSixth, bottomLeftSixth, bottomRightSixth
    case topThird, bottomThird
    case moveLeft, moveRight, moveUp, moveDown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .maximize: return "Maximize"
        case .center: return "Center"
        case .restore: return "Restore"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        case .almostMaximize: return "Almost Maximize"
        case .larger: return "Larger"
        case .smaller: return "Smaller"
        case .topLeftSixth: return "Top Left Sixth"
        case .topRightSixth: return "Top Right Sixth"
        case .bottomLeftSixth: return "Bottom Left Sixth"
        case .bottomRightSixth: return "Bottom Right Sixth"
        case .topThird: return "Top Third"
        case .bottomThird: return "Bottom Third"
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        }
    }

    /// Hotkey subset (v1 core + thirds + display-cycle). Quarters/center
    /// stay pane-only (no free mnemonic without collisions).
    var carbonKey: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .leftHalf: return (UInt32(kVK_LeftArrow), UInt32(controlKey | optionKey))
        case .rightHalf: return (UInt32(kVK_RightArrow), UInt32(controlKey | optionKey))
        case .topHalf: return (UInt32(kVK_UpArrow), UInt32(controlKey | optionKey))
        case .bottomHalf: return (UInt32(kVK_DownArrow), UInt32(controlKey | optionKey))
        case .maximize: return (UInt32(kVK_Return), UInt32(controlKey | optionKey))
        case .restore: return (UInt32(kVK_Delete), UInt32(controlKey | optionKey))
        case .firstThird: return (UInt32(kVK_ANSI_1), UInt32(controlKey | optionKey))
        case .centerThird: return (UInt32(kVK_ANSI_2), UInt32(controlKey | optionKey))
        case .lastThird: return (UInt32(kVK_ANSI_3), UInt32(controlKey | optionKey))
        case .nextDisplay: return (UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey))
        case .previousDisplay: return (UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey))
        default: return nil
        }
    }

    /// Carbon hotkey ids 10-20 shared with the AppDelegate handler.
    var carbonID: Int? {
        switch self {
        case .leftHalf: return 10
        case .rightHalf: return 11
        case .topHalf: return 12
        case .bottomHalf: return 13
        case .maximize: return 14
        case .restore: return 15
        case .firstThird: return 16
        case .centerThird: return 17
        case .lastThird: return 18
        case .nextDisplay: return 19
        case .previousDisplay: return 20
        default: return nil
        }
    }

    static func fromCarbonID(_ id: Int) -> SnapAction? {
        allCases.first { $0.carbonID == id }
    }
}

/// Why a snap refused (surfaced inline, never a silent beep-only path in UI).
enum SnapRefusal: String {
    case noPermission = "Needs Accessibility access, grant it in Settings → Permissions."
    case noWindow = "No movable window found."
    case needsTwoDisplays = "Needs a second display for that move."
    case fullscreen = "macOS owns fullscreen Spaces, exit fullscreen first."
    case minimized = "Window is minimized, unminimize it first."
    case fixedSize = "That window has a fixed size and won't stretch."
}

/// Pure rect math in AppKit coordinates (NSScreen.visibleFrame space).
/// Everything here is unit-tested; AX lives in WindowSnapManager.
enum WindowSnapMath {

    /// Target rect for an action inside a visible frame. `window` is the
    /// current frame (used for the size-keeping actions: center, larger/
    /// smaller, the move-edge family).
    ///
    /// `spacing` grows a gap around every tiled rect (Rectangle's gap
    /// concept, rxhanson/Rectangle): each edge is inset by that many points,
    /// so adjacent windows end up 2×spacing apart and the screen edge gets
    /// one. Zero, the default, returns exactly the rects that shipped before
    /// the setting existed. Size-keeping actions never take it: an action
    /// named "move" must never resize, and centering must not either.
    static func rect(for action: SnapAction, in vf: CGRect, window: CGRect,
                     spacing: CGFloat = 0) -> CGRect? {
        let x = vf.minX, y = vf.minY, w = vf.width, h = vf.height
        func third(_ i: Int) -> CGRect {
            let tw = floor(w / 3)
            return CGRect(x: x + CGFloat(i) * tw, y: y, width: tw, height: h)
        }
        /// Gaps: inset a tiled rect by `spacing` on every edge. Refuses to
        /// collapse a zone (a tiny visible frame would go negative otherwise).
        func tiled(_ r: CGRect) -> CGRect {
            guard spacing > 0 else { return r }
            let inset = r.insetBy(dx: spacing, dy: spacing)
            return inset.width > 0 && inset.height > 0 ? inset : r
        }
        switch action {
        case .leftHalf:
            return tiled(CGRect(x: x, y: y, width: floor(w / 2), height: h))
        case .rightHalf:
            let hw = floor(w / 2)
            return tiled(CGRect(x: x + w - hw, y: y, width: hw, height: h))
        case .topHalf:
            let hh = floor(h / 2)
            return tiled(CGRect(x: x, y: y + h - hh, width: w, height: hh))
        case .bottomHalf:
            return tiled(CGRect(x: x, y: y, width: w, height: floor(h / 2)))
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let hw = floor(w / 2), hh = floor(h / 2)
            let qx = (action == .topLeft || action == .bottomLeft) ? x : x + w - hw
            let qy = (action == .topLeft || action == .topRight) ? y + h - hh : y
            return tiled(CGRect(x: qx, y: qy, width: hw, height: hh))
        case .firstThird:
            return tiled(third(0))
        case .centerThird:
            return tiled(third(1))
        case .lastThird:
            let tw = floor(w / 3)
            return tiled(CGRect(x: x + w - tw, y: y, width: tw, height: h))
        case .topThird, .bottomThird:
            let th = floor(h / 3)
            let ty = action == .topThird ? y + h - th : y
            return tiled(CGRect(x: x, y: ty, width: w, height: th))
        case .topLeftSixth, .topRightSixth, .bottomLeftSixth, .bottomRightSixth:
            // Thirds across, halves down: the left column starts at the
            // frame edge, the right column is pinned to the far edge like
            // `lastThird`, so neighbours never overlap on odd sizes.
            let tw = floor(w / 3), hh = floor(h / 2)
            let left = action == .topLeftSixth || action == .bottomLeftSixth
            let top = action == .topLeftSixth || action == .topRightSixth
            return tiled(CGRect(x: left ? x : x + w - tw, y: top ? y + h - hh : y,
                                width: tw, height: hh))
        case .moveLeft, .moveRight, .moveUp, .moveDown:
            return moved(action, in: vf, window: window)
        case .maximize:
            return tiled(vf)
        case .almostMaximize:
            // 12pt margin: window chrome stays grabbable on every edge.
            // The user's spacing adds to it, same as every other tiling
            // action, so the setting never quietly skips a target.
            return vf.insetBy(dx: 12 + spacing, dy: 12 + spacing)
        case .larger, .smaller:
            // Step around the current center, clamped into the frame.
            let factor: CGFloat = action == .larger ? 1.1 : 1 / 1.1
            let w = floor(max(200, min(vf.width, window.width * factor)))
            let h = floor(max(100, min(vf.height, window.height * factor)))
            var ox = window.midX - w / 2
            var oy = window.midY - h / 2
            ox = min(max(ox, x), x + vf.width - w)
            oy = min(max(oy, y), y + vf.height - h)
            return CGRect(x: round(ox), y: round(oy), width: w, height: h)
        case .center:
            let cw = min(window.width, w), ch = min(window.height, h)
            return CGRect(x: x + round((w - cw) / 2), y: y + round((h - ch) / 2),
                          width: cw, height: ch)
        case .restore, .nextDisplay, .previousDisplay:
            // Handled by the manager (history / screen list), not pure math.
            return nil
        }
    }

    /// Move-without-resize (Rectangle's move-edge family): the requested
    /// window edge parks on the visible frame's matching edge and the free
    /// axis is nudged only as far as keeping the window fully reachable.
    /// The size is never touched, so this works on fixed-size windows too —
    /// the manager's fixed-size refusal can never fire for a move.
    static func moved(_ action: SnapAction, in vf: CGRect, window: CGRect) -> CGRect {
        var ox = window.minX, oy = window.minY
        switch action {
        case .moveLeft: ox = vf.minX
        case .moveRight: ox = vf.maxX - window.width
        case .moveUp: oy = vf.maxY - window.height
        case .moveDown: oy = vf.minY
        default: break
        }
        func clamp(_ value: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            min(max(value, lo), max(lo, hi))
        }
        if action == .moveLeft || action == .moveRight {
            oy = clamp(oy, vf.minY, vf.maxY - window.height)
        } else {
            ox = clamp(ox, vf.minX, vf.maxX - window.width)
        }
        return CGRect(x: round(ox), y: round(oy), width: window.width, height: window.height)
    }

    /// Picks the screen containing the largest area of the rect (Rectangle's
    /// screenContaining rule), falling back to main.
    static func screenContaining(_ rect: CGRect, screens: [CGRect]) -> Int {
        guard !screens.isEmpty else { return 0 }
        var best = 0, bestArea: CGFloat = -1
        for (i, screen) in screens.enumerated() {
            let area = rect.intersection(screen).area
            if area > bestArea {
                bestArea = area
                best = i
            }
        }
        return best
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? -1 : width * height }
}

// MARK: - Manager (AX apply + restore history + status)

/// Owns all window-snapping: AX reads/writes, restore history, last-action
/// status. Utilities only toggles/persists/forwards changes (edgeGlow
/// pattern). AX calls must run on main; the manager never spawns threads.
final class WindowSnapManager: NSObject, ObservableObject {
    /// Human status for rows ("Left Half", "Needs permission", …).
    @Published private(set) var lastActionTitle: String? = nil
    /// Last refusal for inline errors. Cleared on every new attempt/success.
    @Published private(set) var lastRefusal: SnapRefusal? = nil

    /// Drag-to-edge switching (Rectangle paradigm). Default ON: with AX
    /// granted for snapping, edge drops are the expected behavior, and the
    /// toggle sits beside the snap controls. Tier-3 persisted.
    @Published var dragSnapEnabled: Bool = true

    /// Named custom zones (normalized rects). Hit-tested before DragZones.
    @Published var customZones: [SnapCustomZone] = []

    /// Gap around every tiled snap rect, in points (Phase 1C, Rectangle's
    /// gap concept). 0, the default, is the flush behavior that shipped
    /// before this setting existed. Only the three values the pane offers
    /// are accepted (`setSnapSpacing` clamps); size-keeping actions ignore it.
    @Published private(set) var snapSpacing: CGFloat = 0

    // MARK: - Drag tracker (event tap + highlight + drop)

    private var dragTapPort: CFMachPort?
    private var dragTapSource: CFRunLoopSource?
    /// Retained owner box for the tap's refcon (released in stopDragTap).
    /// The callback only ever holds the MANAGER weakly: retaining the
    /// manager itself caused an EXC_BAD_ACCESS when a real mouse event
    /// landed after the owner died (two utilix-tests crashes, same
    /// signature — the test's Utilities() deallocates mid-run).
    private var dragTapOwner: Unmanaged<DragTapOwner>?
    private var dragMouseDownMonitor: Any?
    private var dragStart: CGPoint?
    private var dragLastEval: CGPoint?
    private var dragHighlight: NSPanel?
    private var dragPendingAction: SnapAction?
    private var dragPendingRect: CGRect?
    private var dragPendingName: String?
    /// The window the current press is dragging, with its frame at the first
    /// dragged event. The gate in handleDragTapEvent refuses (no preview, no
    /// release snap) until that frame has MOVED (windowDragMoved): that is
    /// what keeps a text selection or any other in-view drag from painting
    /// the landing preview.
    private var dragWindow: AXUIElement?
    private var dragWindowFrame: CGRect?

    override init() {
        super.init()
        loadDragPrefs()
        if dragSnapEnabled {
            // Defer a beat: the main runloop (tap source) + AX trust must
            // exist, neither is ready inside init during launch.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.dragSnapEnabled else { return }
                self.startDragTap()
            }
        }
    }

    deinit {
        // Tear down synchronously: a live tap calling back after this
        // returns is the crash above. The callback guards the weak owner,
        // invalidate+release here closes the race from our side.
        if dragTapPort != nil {
            if let source = dragTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                dragTapSource = nil
            }
            if let port = dragTapPort {
                CFMachPortInvalidate(port)
                dragTapPort = nil
            }
            dragTapOwner?.release()
            dragTapOwner = nil
        }
        if let monitor = dragMouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            dragMouseDownMonitor = nil
        }
        // NSPanel orders out on main only; off-main dealloc (never happens
        // in production — the manager is app-lived) skips the hide rather
        // than syncing and risking a deadlock with the waiting thread.
        if Thread.isMainThread {
            hideDragHighlight()
        }
    }

    /// Minimum drag travel before edges arm (clicks and micro-drags never
    /// highlight; text-selection drags rarely travel this far sideways).
    /// Pure threshold helper below keeps it unit-tested.
    static let dragArmDistance: CGFloat = 60

    static func dragArmed(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= dragArmDistance
    }

    /// CG event points are top-left of the primary display; NSScreen frames
    /// and NSEvent.mouseLocation are bottom-left. The tap used to feed CG
    /// points straight into AppKit math, which mirrored the vertical axis (a
    /// drag near the physical top previewed the bottom zone) and made the arm
    /// distance nonsense (its start and point lived in different spaces).
    /// Pure so the flip is pinned by test.
    static func appKitPoint(fromCG point: CGPoint, mainHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainHeight - point.y)
    }

    /// A drag only counts as a WINDOW drag when the window the press landed
    /// on moved with it. Text selections, file drags, sliders and canvas pans
    /// leave that frame exactly where the press found it, and they must never
    /// paint the landing preview (the reported red area appearing while
    /// working in other apps) nor arm a release snap. Origin only: a resize
    /// that keeps the origin is not a window being moved. Pure + tested.
    static func windowDragMoved(from start: CGRect, to current: CGRect,
                                tolerance: CGFloat = 3) -> Bool {
        abs(current.minX - start.minX) >= tolerance || abs(current.minY - start.minY) >= tolerance
    }

    func setDragSnapEnabled(_ on: Bool) {
        dragSnapEnabled = on
        UserDefaults.standard.set(on, forKey: Self.dragSnapKey)
        on ? startDragTap() : stopDragTap()
    }

    static let dragSnapKey = "utilix_snap_drag_enabled"
    static let customZonesKey = "utilix.snap.customZones"
    static let snapSpacingKey = "utilix.snap.spacing"

    /// The spacing options the pane and Settings offer, in points.
    static let spacingOptions: [CGFloat] = [0, 8, 16]

    /// Keeps the setting inside the option list, the same clamp the GIF
    /// recorder uses: a hand-edited default can never produce a mystery
    /// margin (nor a negative one, which a huge stored value could).
    static func clampedSpacing(_ value: CGFloat) -> CGFloat {
        spacingOptions.contains(value) ? value : 0
    }

    /// Setter (not a bare @Published write) so the value is clamped and
    /// persisted in one place, the pattern dragSnapEnabled uses.
    func setSnapSpacing(_ value: CGFloat) {
        let clamped = Self.clampedSpacing(value)
        snapSpacing = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.snapSpacingKey)
    }

    func loadDragPrefs() {
        if UserDefaults.standard.object(forKey: Self.dragSnapKey) != nil {
            dragSnapEnabled = UserDefaults.standard.bool(forKey: Self.dragSnapKey)
        }
        if let data = UserDefaults.standard.data(forKey: Self.customZonesKey),
           let zones = try? JSONDecoder().decode([SnapCustomZone].self, from: data) {
            customZones = zones
        }
        snapSpacing = Self.clampedSpacing(CGFloat(UserDefaults.standard.double(forKey: Self.snapSpacingKey)))
    }

    private func persistDragPrefs() {
        UserDefaults.standard.set(dragSnapEnabled, forKey: Self.dragSnapKey)
        if let data = try? JSONEncoder().encode(customZones) {
            UserDefaults.standard.set(data, forKey: Self.customZonesKey)
        }
    }

    func addCustomZone(_ zone: SnapCustomZone) {
        customZones.append(zone)
        persistDragPrefs()
    }

    func removeCustomZone(id: UUID) {
        customZones.removeAll { $0.id == id }
        persistDragPrefs()
    }

    /// Starts the listen-only tap (dragged + mouse-up) plus a global
    /// mouse-down monitor for the drag origin. Fails silently (log only)
    /// when AX trust is gone — the toggle reads as on but nothing tracks,
    /// same honesty rule as the rest of snap (statusText owns the truth
    /// via the permission check, not this flag).
    func startDragTap() {
        guard dragTapPort == nil else { return }
        guard AccessibilityPermission.isEffectivelyTrusted() else {
            print("⚠️ Snap drag: no AX trust, tap not installed")
            return
        }
        let owner = DragTapOwner()
        owner.manager = self
        let refcon = Unmanaged.passRetained(owner).toOpaque()
        dragTapOwner = Unmanaged<DragTapOwner>.fromOpaque(refcon)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseUp.rawValue),
            callback: { _, type, event, refcon in
                // Listen-only: never consume, always pass through. The
                // manager is weak: a dead owner means a dropped event,
                // never a retain of freed memory.
                if let refcon {
                    let owner = Unmanaged<DragTapOwner>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        // The system switches a tap off after a slow callback
                        // (AX reads happen here) and never switches it back
                        // on. Re-arm it, and drop the drag it was tracking:
                        // no dragged/mouse-up events can arrive until then,
                        // so a visible preview would otherwise be stranded
                        // on screen and the feature dead for the session.
                        if let port = owner.port {
                            CGEvent.tapEnable(tap: port, enable: true)
                        }
                        owner.manager?.handleDragTapInterrupted()
                    } else {
                        owner.manager?.handleDragTapEvent(type: type, event: event)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            print("⚠️ Snap drag: event tap creation failed (revoked?)")
            dragTapOwner?.release()
            dragTapOwner = nil
            return
        }
        dragTapPort = port
        // Hand the port to the refcon box too: the callback is the only place
        // the system's tap-disable notification arrives, and re-enabling needs
        // the port, not the proxy it is called with.
        owner.port = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        dragTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        dragMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self else { return }
            self.dragStart = NSEvent.mouseLocation
            self.dragLastEval = nil
            // The dragged window is captured on the first DRAGGED event, not
            // here: the press may still be focusing the window it is about to
            // drag, and the gate wants a frame read from the same window the
            // drag is moving.
            self.dragWindow = nil
            self.dragWindowFrame = nil
        }
    }

    func stopDragTap() {
        if let monitor = dragMouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            dragMouseDownMonitor = nil
        }
        if let source = dragTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            dragTapSource = nil
        }
        if let port = dragTapPort {
            CFMachPortInvalidate(port)
            dragTapPort = nil
        }
        // Balance startDragTap's passRetained: after invalidate no callback
        // can be in flight on the main runloop (the tap's only thread).
        dragTapOwner?.release()
        dragTapOwner = nil
        dragStart = nil
        dragLastEval = nil
        dragWindow = nil
        dragWindowFrame = nil
        hideDragHighlight()
    }

    /// Tap callback (main runloop thread): cheap guards first, AX only
    /// when armed + in-gutter. Throttled to 4pt of pointer travel so a
    /// 120Hz drag doesn't AX-read every event.
    private func handleDragTapEvent(type: CGEventType, event: CGEvent) {
        guard dragSnapEnabled else {
            hideDragHighlight()
            return
        }
        guard type == .leftMouseDragged || type == .leftMouseUp else { return }
        // Tap events carry CG coordinates (top-left of the primary display);
        // every NSScreen frame and every point this manager keeps is AppKit
        // (bottom-left). Converting once, here, is what makes the arm gate,
        // the screen lookup and the zone test agree on which edge the pointer
        // is at; before it, a drag near the physical top previewed the bottom
        // zone and the 60pt arm gate measured a meaningless distance.
        let point = Self.appKitPoint(fromCG: event.location,
                                     mainHeight: NSScreen.screens.first?.frame.height ?? 0)
        if type == .leftMouseUp {
            defer {
                dragStart = nil
                dragLastEval = nil
                dragWindow = nil
                dragWindowFrame = nil
                hideDragHighlight()
            }
            // Custom rects first (stored at hover time with their name).
            if let rect = dragPendingRect, let name = dragPendingName {
                dragPendingRect = nil
                dragPendingName = nil
                dragPendingAction = nil
                _ = snapToRect(rect, named: name)
                return
            }
            guard let action = dragPendingAction else { return }
            dragPendingAction = nil
            dragPendingRect = nil
            _ = snap(action)
            return
        }
        // Dragged: arm gate (travel), throttle, self-skip, then evaluate.
        guard let start = dragStart else {
            hideDragHighlight()
            dragPendingAction = nil
            return
        }
        // First dragged event of a press: remember the window it landed on
        // and where that window sat, so the gate below can tell a window drag
        // from a text selection or any other drag.
        if dragWindowFrame == nil { captureDragWindow() }
        guard Self.dragArmed(from: start, to: point) else {
            hideDragHighlight()
            dragPendingAction = nil
            return
        }
        if let last = dragLastEval, hypot(point.x - last.x, point.y - last.y) < 4 {
            return
        }
        dragLastEval = point
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
            hideDragHighlight()
            dragPendingAction = nil
            dragPendingRect = nil
            dragPendingName = nil
            return
        }
        let visible = screen.visibleFrame
        // Window-drag gate: the preview is for a WINDOW about to land, so it
        // only appears when the window the press landed on moved with the
        // drag. A text selection, a file drag, a slider or a canvas pan
        // leaves that frame where it was, and painting the preview for them
        // is the reported red area appearing while working in other apps.
        // The current frame read here is the one the preview is computed
        // from, so the gate costs no extra AX call.
        guard let window = dragWindow, let startedAt = dragWindowFrame,
              let current = frame(of: window),
              Self.windowDragMoved(from: startedAt, to: current) else {
            hideDragHighlight()
            dragPendingAction = nil
            dragPendingRect = nil
            dragPendingName = nil
            return
        }
        // Custom zones first (user geometry beats built-ins).
        for zone in customZones {
            guard let rect = zone.rect.rect(in: visible), rect.contains(point) else { continue }
            dragPendingAction = nil
            dragPendingRect = rect
            dragPendingName = zone.name
            showDragHighlight(rect)
            return
        }
        if let zone = SnapLayoutEngine.zone(at: point, in: visible) {
            let action = SnapLayoutEngine.action(for: zone)
            dragPendingAction = action
            dragPendingRect = nil
            dragPendingName = nil
            // Highlight the landing rect from the gate's own window read.
            if let target = WindowSnapMath.rect(for: action, in: visible, window: current,
                                                spacing: snapSpacing) {
                showDragHighlight(target)
            } else {
                hideDragHighlight()
            }
            return
        }
        dragPendingAction = nil
        dragPendingRect = nil
        dragPendingName = nil
        hideDragHighlight()
    }

    /// The window the current press is dragging, with its frame at the first
    /// dragged event. Skipped for our own UI; when AX has nothing to say the
    /// gate simply refuses, which is the safe direction (no preview rather
    /// than a preview on a drag that may be a text selection).
    private func captureDragWindow() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier,
              let window = focusedWindow(of: AXUIElementCreateApplication(front.processIdentifier)),
              let current = frame(of: window) else { return }
        dragWindow = window
        dragWindowFrame = current
    }

    /// The system disabled the event tap mid-drag: no further dragged or
    /// mouse-up events can arrive until it is re-enabled, so the drag this
    /// manager was tracking is over as far as it is concerned. Dropping the
    /// state is what keeps a visible preview from being stranded on screen.
    func handleDragTapInterrupted() {
        dragStart = nil
        dragLastEval = nil
        dragWindow = nil
        dragWindowFrame = nil
        dragPendingAction = nil
        dragPendingRect = nil
        dragPendingName = nil
        hideDragHighlight()
    }

    /// Applies a custom-zone rect with the full snap guard set (frontmost,
    /// own-UI skip, minimized, fullscreen, resizable, restore record).
    @discardableResult
    func snapToRect(_ rect: CGRect, named name: String) -> SnapRefusal? {
        lastRefusal = nil
        guard AccessibilityPermission.ensureTrustedPrompt() else {
            lastRefusal = .noPermission
            return .noPermission
        }
        guard let front = NSWorkspace.shared.frontmostApplication else {
            lastRefusal = .noWindow
            return .noWindow
        }
        if front.bundleIdentifier == Bundle.main.bundleIdentifier {
            lastRefusal = .noWindow
            return .noWindow
        }
        let appElement = AXUIElementCreateApplication(front.processIdentifier)
        guard let window = focusedWindow(of: appElement) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        if isMinimized(window) {
            lastRefusal = .minimized
            return .minimized
        }
        guard rect.width >= 1, rect.height >= 1 else {
            lastRefusal = .noWindow
            return .noWindow
        }
        guard let current = frame(of: window) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        guard isResizable(window) || rect.size == current.size else {
            lastRefusal = .fixedSize
            return .fixedSize
        }
        if restoreRects[front.processIdentifier] == nil
            || restoreRects[front.processIdentifier] == current {
            restoreRects[front.processIdentifier] = current
        }
        setFrame(window, to: rect)
        bringToFront(pid: front.processIdentifier, window: window)
        lastActionTitle = name
        return nil
    }

    private func showDragHighlight(_ rect: CGRect) {
        let panel: NSPanel
        if let existing = dragHighlight {
            panel = existing
        } else {
            panel = NSPanel(contentRect: rect,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.level = .popUpMenu
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            // Shared overlay rule (OverlayPresentation): .canJoinAllSpaces
            // parks a panel on the desktop Spaces, the same latent bug the
            // ruler overlay had (audit WS3).
            panel.collectionBehavior = OverlayPresentation.spaceBehavior
            let view = DragHighlightView()
            view.wantsLayer = true
            view.layer?.borderWidth = 2
            view.layer?.borderColor = NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 0.9).cgColor
            view.layer?.backgroundColor = NSColor(red: 1, green: 0.388, blue: 0.388, alpha: 0.12).cgColor
            view.layer?.cornerRadius = 8
            panel.contentView = view
            dragHighlight = panel
        }
        panel.setFrame(rect, display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    private func hideDragHighlight() {
        dragHighlight?.orderOut(nil)
    }
/// Empty layer-backed view for the drag highlight panel (border + wash
/// configured on its layer at creation; nothing to draw manually).
private class DragHighlightView: NSView {}

/// Retained refcon box for the drag event tap. The C callback cannot hold
/// ARC references, so it holds this box (retained) and reaches the manager
/// weakly through it — a dead manager drops the event instead of crashing.
private final class DragTapOwner: NSObject {
    weak var manager: WindowSnapManager?
    /// The tap this box belongs to, so the callback can re-enable it when the
    /// system disables it (kCGEventTapDisabledByTimeout / ByUserInput).
    var port: CFMachPort?
}

    /// Pre-snap rects by pid for Restore (best-effort: pids recycle).
    private var restoreRects: [pid_t: CGRect] = [:]
    /// Last applied snap (repeat-press on a third cycles the ring).
    private var lastSnapAction: SnapAction? = nil

    /// Repeat-press cycling (Rectangle-style): firing the same third twice
    /// advances around the ring instead of re-applying a no-op; repeating
    /// maximize toggles full vs margin.
    static func cycled(_ action: SnapAction, after last: SnapAction?) -> SnapAction {
        guard action == last else { return action }
        switch action {
        case .firstThird: return .centerThird
        case .centerThird: return .lastThird
        case .lastThird: return .firstThird
        case .maximize: return .almostMaximize
        case .almostMaximize: return .maximize
        default: return action
        }
    }

    /// Chromium/Electron families that misbehave with EnhancedUI on
    /// (Rectangle's automatic list, adapted).
    private static let enhancedUIOffBundlePrefixes = [
        "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.openai.atlas",
    ]

    var statusText: String {
        if !AccessibilityPermission.isEffectivelyTrusted() { return "Needs permission" }
        return lastActionTitle ?? "Ready"
    }

    /// Snaps the frontmost window. Returns nil on success, refusal otherwise.
    /// Safe to call from hotkeys, palette, panes, and agent tools alike.
    /// First snap without the grant fires the one-shot OS prompt (same as
    /// Auto-Type's Start); denies land inline as .noPermission.
    @discardableResult
    func snap(_ action: SnapAction) -> SnapRefusal? {
        lastRefusal = nil
        guard AccessibilityPermission.ensureTrustedPrompt() else {
            lastRefusal = .noPermission
            return .noPermission
        }
        guard let front = NSWorkspace.shared.frontmostApplication else {
            lastRefusal = .noWindow
            return .noWindow
        }
        // Never snap our own UI (palette/popover are borderless panels, but
        // Settings is a real window and could be frontmost).
        if front.bundleIdentifier == Bundle.main.bundleIdentifier {
            lastRefusal = .noWindow
            return .noWindow
        }
        let appElement = AXUIElementCreateApplication(front.processIdentifier)
        guard let window = focusedWindow(of: appElement) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        if isMinimized(window) {
            lastRefusal = .minimized
            return .minimized
        }

        if action == .restore {
            lastSnapAction = nil
            return restore(pid: front.processIdentifier)
        }
        // Repeat-press thirds cycling (see cycled(_:after:)).
        let effective = Self.cycled(action, after: lastSnapAction)
        lastSnapAction = effective

        let screens = NSScreen.screens.map(\.visibleFrame)
        guard !screens.isEmpty else {
            lastRefusal = .noWindow
            return .noWindow
        }
        guard let current = frame(of: window) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        var screenIndex = WindowSnapMath.screenContaining(current, screens: screens)
        if effective == .nextDisplay || effective == .previousDisplay {
            guard screens.count > 1 else {
                lastRefusal = .needsTwoDisplays
                return .needsTwoDisplays
            }
            screenIndex = (screenIndex + (effective == .nextDisplay ? 1 : screens.count - 1)) % screens.count
            return moveToScreen(window, pid: front.processIdentifier,
                                from: current, to: screens[screenIndex])
        }
        let vf = screens[screenIndex]
        // Fullscreen owns its Space: a window covering the whole screen
        // frame (menu bar included) silently ignores setFrame, refuse
        // loudly. Maximized-to-visibleFrame still re-snaps fine.
        let full = NSScreen.screens[screenIndex].frame
        if current.width >= full.width - 2 && current.height >= full.height - 2 {
            lastRefusal = .fullscreen
            return .fullscreen
        }
        guard let target = WindowSnapMath.rect(for: effective, in: vf, window: current,
                                               spacing: snapSpacing) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        if !isResizable(window) && (target.size != current.size) {
            lastRefusal = .fixedSize
            return .fixedSize
        }
        // Record pre-snap rect once (repeat snaps keep the original).
        if restoreRects[front.processIdentifier] == nil
            || restoreRects[front.processIdentifier] == current {
            restoreRects[front.processIdentifier] = current
        }
        dampenEnhancedUI(for: front.bundleIdentifier)
        defer { restoreEnhancedUI(for: front.bundleIdentifier) }
        setFrame(window, to: target)
        bringToFront(pid: front.processIdentifier, window: window)
        lastActionTitle = effective.title
        return nil
    }

    // MARK: - AX primitives

    private func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        var ref: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
           let el = ref, CFGetTypeID(el) == AXUIElementGetTypeID() {
            return unsafeDowncast(el, to: AXUIElement.self)
        }
        var wins: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &wins) == .success,
           let arr = wins as? [AXUIElement], let first = arr.first {
            return first
        }
        return nil
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        var posRef: AnyObject?, sizeRef: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posValue = posRef, let sizeValue = sizeRef,
              CFGetTypeID(posValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posValue, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
        // AX origin is top-left of the primary display; AppKit bottom-left.
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return nil }
        return CGRect(x: point.x, y: mainHeight - point.y - size.height,
                      width: size.width, height: size.height)
    }

    private func isMinimized(_ window: AXUIElement) -> Bool {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &ref) == .success,
              let num = ref as? NSNumber else { return false }
        return num.boolValue
    }

    private func isResizable(_ window: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable)
        return err == .success && settable.boolValue
    }

    /// The size→position→size dance: macOS clamps sizes to the current
    /// display, so position must land between two size writes on moves.
    private func setFrame(_ window: AXUIElement, to rect: CGRect) {
        AXUIElementSetMessagingTimeout(window, 1.0)
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return }
        var size = CGSize(width: rect.width, height: rect.height)
        var origin = CGPoint(x: rect.minX, y: mainHeight - rect.minY - rect.height)
        if let sizeValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        }
        if let posValue = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
        }
        if let sizeValue2 = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue2)
        }
    }

    private func bringToFront(pid: pid_t, window: AXUIElement) {
        // kAXMainAttribute takes a raw CFBoolean, not an AXValue wrapper.
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?
            .activate(options: .activateIgnoringOtherApps)
    }

    private func dampenEnhancedUI(for bundleID: String?) {
        guard let id = bundleID,
              Self.enhancedUIOffBundlePrefixes.contains(where: { id.hasPrefix($0) }) else { return }
        let app = AXUIElementCreateSystemWide()
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
    }

    private func restoreEnhancedUI(for bundleID: String?) {
        guard let id = bundleID,
              Self.enhancedUIOffBundlePrefixes.contains(where: { id.hasPrefix($0) }) else { return }
        let app = AXUIElementCreateSystemWide()
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Restores the frontmost app's pre-snap rect. Scoped to frontmost on
    /// purpose: yanking a background app forward would be a surprise.
    private func restore(pid: pid_t) -> SnapRefusal? {
        guard let rect = restoreRects[pid],
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid else {
            lastRefusal = .noWindow
            return .noWindow
        }
        let appElement = AXUIElementCreateApplication(pid)
        guard let window = focusedWindow(of: appElement) else {
            lastRefusal = .noWindow
            return .noWindow
        }
        setFrame(window, to: rect)
        restoreRects[pid] = nil
        lastActionTitle = SnapAction.restore.title
        return nil
    }

    private func moveToScreen(_ window: AXUIElement, pid: pid_t,
                              from current: CGRect, to vf: CGRect) -> SnapRefusal? {
        // Keep size, recenter on the target display (same-Space only, AX
        // cannot cross Spaces, so this refuses nothing but moves within).
        let w = min(current.width, vf.width), h = min(current.height, vf.height)
        let target = CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h)
        restoreRects[pid] = current
        setFrame(window, to: target)
        bringToFront(pid: pid, window: window)
        lastActionTitle = "Moved Display"
        return nil
    }
}
