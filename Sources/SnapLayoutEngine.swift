import CoreGraphics
import Foundation

// MARK: - SnapLayoutEngine
// Pure window-layout helpers (CoreGraphics-only, no AX/AppKit).
// Rectangle patterns adapted: drag-to-edge snap zones, normalized custom
// rects, hotkey conflict map, and a `utilix://snap` URL for automation
// (Shortcuts, scripts, agent tools).

/// Drag-to-edge snap zone (Rectangle drag areas, portrait-aware via the
/// frame's aspect, callers pass the visible frame).
enum DragZone: String, CaseIterable {
    case leftHalf, rightHalf, topMaximize, bottomThirds
    case topLeft, topRight, bottomLeft, bottomRight
}

/// Named user zone (normalized rect + label). Codable for Tier-3 JSON;
/// invalid rects are rejected at add time (clamped + isValid), never
/// stored, so the file can never hold a zero-area zone.
struct SnapCustomZone: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var rect: SnapLayoutEngine.CustomRect

    init(id: UUID = UUID(), name: String, rect: SnapLayoutEngine.CustomRect) {
        self.id = id
        self.name = name
        self.rect = rect
    }
}

enum SnapLayoutEngine {
    /// Edge/corner thickness in points (Rectangle-style: thin edges,
    /// generous corners so corners win ties).
    static let edgeThickness: CGFloat = 8
    static let cornerSize: CGFloat = 24

    /// Zone for a drag point in screen coordinates within `frame`.
    /// Corners first, then edges; nil = center (no snap).
    static func zone(at point: CGPoint, in frame: CGRect) -> DragZone? {
        let inX = point.x >= frame.minX && point.x <= frame.maxX
        let inY = point.y >= frame.minY && point.y <= frame.maxY
        guard inX, inY else { return nil }
        let left = point.x - frame.minX < cornerSize
        let right = frame.maxX - point.x < cornerSize
        let top = frame.maxY - point.y < cornerSize
        let bottom = point.y - frame.minY < cornerSize
        if top, left { return .topLeft }
        if top, right { return .topRight }
        if bottom, left { return .bottomLeft }
        if bottom, right { return .bottomRight }
        if frame.maxY - point.y < edgeThickness { return .topMaximize }
        if point.x - frame.minX < edgeThickness { return .leftHalf }
        if frame.maxX - point.x < edgeThickness { return .rightHalf }
        if point.y - frame.minY < edgeThickness { return .bottomThirds }
        return nil
    }

    /// SnapAction for a drag zone (thirds use the middle third as the
    /// bottom landing; corners map to quarters).
    static func action(for zone: DragZone) -> SnapAction {
        switch zone {
        case .leftHalf: return .leftHalf
        case .rightHalf: return .rightHalf
        case .topMaximize: return .maximize
        case .bottomThirds: return .centerThird
        case .topLeft: return .topLeft
        case .topRight: return .topRight
        case .bottomLeft: return .bottomLeft
        case .bottomRight: return .bottomRight
        }
    }

    // MARK: Custom rects

    /// Normalized custom rect (0...1 fractions of the visible frame).
    /// Clamped into range; zero/negative sizes rejected (nil).
    struct CustomRect: Equatable, Codable {
        var x, y, width, height: Double

        func clamped() -> CustomRect {
            CustomRect(
                x: min(max(x, 0), 1),
                y: min(max(y, 0), 1),
                width: min(max(width, 0), 1),
                height: min(max(height, 0), 1))
        }

        var isValid: Bool { width > 0 && height > 0 }

        func rect(in frame: CGRect) -> CGRect? {
            let c = clamped()
            guard c.isValid else { return nil }
            let w = floor(frame.width * c.width)
            let h = floor(frame.height * c.height)
            guard w >= 1, h >= 1 else { return nil }
            let ox = frame.minX + round((frame.width - w) * c.x)
            let oy = frame.minY + round((frame.height - h) * c.y)
            return CGRect(x: ox, y: oy, width: w, height: h)
        }
    }

    // MARK: Conflicts + automation

    // NOTE (audit WS4): a `conflicts(signatures:)` helper used to live here.
    // Hotkey conflict reporting is owned by the hotkey registry
    // (CommandHotkeys), so this was a second, unwired implementation of an
    // existing feature: removed rather than left advertising itself.

    /// Automation URL (`utilix://snap?action=leftHalf`). Rectangle's
    /// `rectangle://execute-action` pattern, own scheme.
    static func automationURL(for action: SnapAction) -> URL? {
        URL(string: "utilix://snap?action=\(action.rawValue)")
    }

    /// Parses an automation URL back to an action. Nil for anything else
    /// (wrong scheme/host/action, never a guess).
    static func parseAutomationURL(_ url: URL) -> SnapAction? {
        guard url.scheme?.lowercased() == "utilix", url.host?.lowercased() == "snap",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let name = items.first(where: { $0.name == "action" })?.value else {
            return nil
        }
        return SnapAction(rawValue: name)
    }
}
