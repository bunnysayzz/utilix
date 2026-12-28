import Foundation
#if DEBUG
@testable import UtilixCore

/// Phase 2 safety net: the typed router must emit byte-identical names and
/// userInfo shapes to the legacy posts (observers are untouched this phase).
/// A rename here fails loudly instead of silently disconnecting a surface.
func runFeatureRouterTests() {
    T.run("route names pin legacy raw values") {
        T.expectEqual(RouterAction.openMenuBarPopover.name.rawValue, "UtilixOpenMenuBarPopover")
        T.expectEqual(RouterAction.paletteDidShow.name.rawValue, "UtilixPaletteDidShow")
        T.expectEqual(RouterAction.interfaceModeChanged.name.rawValue, "UtilixInterfaceModeChanged")
        T.expectEqual(RouterAction.popoverAppearanceChanged.name.rawValue, "PopoverAppearanceChanged")
        T.expectEqual(RouterAction.shortcutSettingsChanged.name.rawValue, "ShortcutSettingsChanged")
        T.expectEqual(RouterAction.paletteModalWillShow.name.rawValue, "UtilixPaletteModalWillShow")
        T.expectEqual(RouterAction.paletteModalDidHide.name.rawValue, "UtilixPaletteModalDidHide")
        T.expectEqual(
            RouterAction.openPaletteUtility(PaletteUtilityRoute(utilityID: "x")).name.rawValue,
            "UtilixPaletteOpenUtility"
        )
        T.expectEqual(RouterAction.openFeedbackPopover.name.rawValue, "UtilixOpenFeedbackPopover")
    }

    T.run("route round-trips full payload") {
        let id = UUID()
        let route = PaletteUtilityRoute(utilityID: "clipboard", createSnippet: true, editingSnippetID: id)
        let info = route.userInfo
        T.expectEqual(info["id"] as? String, "clipboard")
        T.expectEqual(info["createSnippet"] as? Bool, true)
        T.expectEqual(info["editingSnippetID"] as? String, id.uuidString)
        let back = PaletteUtilityRoute(userInfo: info)
        T.expectEqual(back, route)
    }

    T.run("route without editing id parses like the legacy observer") {
        // Legacy repost (translate handoff) sends id-only userInfo.
        let route = PaletteUtilityRoute(userInfo: ["id": "translate"])
        T.expectEqual(route?.utilityID, "translate")
        T.expectEqual(route?.createSnippet, false)
        T.expectNil(route?.editingSnippetID)
    }

    T.run("route rejects missing id like the palette guard") {
        T.expectNil(PaletteUtilityRoute(userInfo: nil))
        T.expectNil(PaletteUtilityRoute(userInfo: [:]))
        T.expectNil(PaletteUtilityRoute(userInfo: ["createSnippet": true]))
    }

    T.run("route action carries legacy userInfo shape") {
        let id = UUID()
        let action = RouterAction.openPaletteUtility(PaletteUtilityRoute(
            utilityID: "snippets", createSnippet: false, editingSnippetID: id))
        let info = action.userInfo
        T.expectEqual(info?["id"] as? String, "snippets")
        T.expectEqual(info?["editingSnippetID"] as? String, id.uuidString)
        // The observer's exact reads still work on the new payload.
        T.expectEqual((info?["createSnippet"] as? Bool) ?? true, false)
        T.expectNil(RouterAction.openMenuBarPopover.userInfo)
        T.expectNil(RouterAction.paletteDidShow.userInfo)
    }

    T.run("router post reaches legacy observers") {
        let center = NotificationCenter()
        var seen: [String] = []
        let t1 = center.addObserver(forName: .utilixPaletteOpenUtility, object: nil, queue: nil) { note in
            seen.append(note.userInfo?["id"] as? String ?? "?")
        }
        let t2 = center.addObserver(forName: .utilixOpenMenuBarPopover, object: nil, queue: nil) { _ in
            seen.append("popover")
        }
        FeatureRouter.post(.openPaletteUtility(PaletteUtilityRoute(utilityID: "qr")), center: center)
        FeatureRouter.post(.openMenuBarPopover, center: center)
        center.removeObserver(t1)
        center.removeObserver(t2)
        T.expectEqual(seen, ["qr", "popover"])
    }

    T.run("modal userInfo stays nil") {
        T.expectNil(RouterAction.paletteModalWillShow.userInfo)
        T.expectNil(RouterAction.paletteModalDidHide.userInfo)
    }

    T.run("modal bracket posts reach legacy observers") {
        let center = NotificationCenter()
        var seen: [String] = []
        let t1 = center.addObserver(forName: .utilixPaletteModalWillShow, object: nil, queue: nil) { _ in
            seen.append("will")
        }
        let t2 = center.addObserver(forName: .utilixPaletteModalDidHide, object: nil, queue: nil) { _ in
            seen.append("did")
        }
        FeatureRouter.post(.paletteModalWillShow, center: center)
        FeatureRouter.post(.paletteModalDidHide, center: center)
        center.removeObserver(t1)
        center.removeObserver(t2)
        T.expectEqual(seen, ["will", "did"])
    }
}
#endif
