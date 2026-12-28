import Foundation
import Combine

// MARK: - Typed Router (Phase 2: stringly bus → typed actions)
//
// Why this exists: routing ran on raw-string NotificationCenter names with
// untyped userInfo dicts ("id"/"createSnippet"/"editingSnippetID"), the same
// name spelled in up to 3 places (e.g. "UtilixPaletteDidShow" via .init in
// two views + a post in the controller). Ordering races were patched with
// surfaceGeneration/hideIsToggle/isPresentingModal/pendingAutoHide, which
// work, but the bus itself stayed implicit.
//
// Shape: ONE source of truth for every route name + typed payloads with a
// legacy bridge (toUserInfo/fromUserInfo). Poster sites go through
// FeatureRouter.post; observers keep their existing publishers untouched, so
// this phase is behavior-identical by construction (raw values pinned by
// test, a rename fails loudly instead of silently disconnecting).
//
// (Architecture: modular monolith, App → Features → Core; the router is the
// Core contract cross-utility flows use instead of feature→feature calls.)

/// Typed open-utility request (palette deep-link payload).
struct PaletteUtilityRoute: Equatable {
    /// Stable per-utility id (`UtilitySection.paletteUtilityID`).
    var utilityID: String
    var createSnippet: Bool = false
    var editingSnippetID: UUID? = nil

    /// userInfo keys (legacy bridge, do not rename without migrating both).
    enum Key {
        static let id = "id"
        static let createSnippet = "createSnippet"
        static let editingSnippetID = "editingSnippetID"
    }

    /// Parses a legacy userInfo dict. Returns nil when "id" is missing or
    /// not a String (same guard the palette observer applies).
    init?(userInfo: [AnyHashable: Any]?) {
        guard let id = userInfo?[Key.id] as? String else { return nil }
        self.utilityID = id
        self.createSnippet = (userInfo?[Key.createSnippet] as? Bool) ?? false
        if let s = userInfo?[Key.editingSnippetID] as? String, !s.isEmpty {
            self.editingSnippetID = UUID(uuidString: s)
        }
    }

    init(utilityID: String, createSnippet: Bool = false, editingSnippetID: UUID? = nil) {
        self.utilityID = utilityID
        self.createSnippet = createSnippet
        self.editingSnippetID = editingSnippetID
    }

    /// Legacy shape the palette observer reads (nil editingID posts NSNull-
    /// free `as Any`, matching the old `editingSnippetID?.uuidString as Any`).
    var userInfo: [String: Any] {
        [
            Key.id: utilityID,
            Key.createSnippet: createSnippet,
            Key.editingSnippetID: editingSnippetID?.uuidString as Any,
        ]
    }
}

/// Every route in the app. Raw values are the EXACT legacy notification
/// names (pinned by test), renaming one silently disconnects a surface.
enum RouterAction {
    case openPaletteUtility(PaletteUtilityRoute)
    case openFeedbackPopover
    case openMenuBarPopover
    case paletteDidShow
    case interfaceModeChanged
    case popoverAppearanceChanged
    case shortcutSettingsChanged
    case paletteModalWillShow
    case paletteModalDidHide

    // MARK: Legacy bridge

    var name: Notification.Name {
        switch self {
        case .openPaletteUtility: return .utilixPaletteOpenUtility
        case .openFeedbackPopover: return .utilixOpenFeedbackPopover
        case .openMenuBarPopover: return .utilixOpenMenuBarPopover
        case .paletteDidShow: return Notification.Name("UtilixPaletteDidShow")
        case .interfaceModeChanged: return .utilixInterfaceModeChanged
        case .popoverAppearanceChanged: return Notification.Name("PopoverAppearanceChanged")
        case .shortcutSettingsChanged: return Notification.Name("ShortcutSettingsChanged")
        case .paletteModalWillShow: return .utilixPaletteModalWillShow
        case .paletteModalDidHide: return .utilixPaletteModalDidHide
        }
    }

    var object: Any? { nil }

    var userInfo: [String: Any]? {
        switch self {
        case .openPaletteUtility(let route): return route.userInfo
        case .openFeedbackPopover, .openMenuBarPopover, .paletteDidShow, .interfaceModeChanged,
             .popoverAppearanceChanged, .shortcutSettingsChanged,
             .paletteModalWillShow, .paletteModalDidHide:
            return nil
        }
    }
}

enum FeatureRouter {
    /// Posts a typed action on the given center (default: .default).
    /// Observers are unchanged, same name, same userInfo shape.
    static func post(_ action: RouterAction,
                     center: NotificationCenter = .default) {
        center.post(name: action.name, object: action.object, userInfo: action.userInfo)
    }

    /// Typed publisher for new observers (legacy observers keep theirs).
    static func publisher(_ name: Notification.Name,
                          center: NotificationCenter = .default) -> AnyPublisher<Notification, Never> {
        center.publisher(for: name).eraseToAnyPublisher()
    }
}

// MARK: - Canonical name declarations
//
// The `Notification.Name` constants themselves stay at their current sites
// for this phase (no churn): `.utilixPaletteOpenUtility` +
// `.utilixPaletteModalWillShow/.utilixPaletteModalDidHide` in
// CommandPaletteController.swift, `.utilixOpenMenuBarPopover` +
// `.utilixInterfaceModeChanged` in Utilities.swift. This file centralizes
// every POST through RouterAction so renames fail loudly (pinned by test)
// instead of silently disconnecting a surface. Observer migration follows
// per-slice; poster migration starts with the controller + Utilities.
