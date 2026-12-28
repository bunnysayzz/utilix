import Foundation
#if DEBUG
@testable import UtilixCore

// App surfaces: a segmented mode (not two toggles) so "both off" is
// unrepresentable. These tests pin the truth table, the safe decode, and
// that every mode explains itself (the subtitle under the picker).
func runInterfaceModeTests() {

    T.run("truth table: each mode enables the right surfaces") {
        T.expect(InterfaceMode.both.isPaletteEnabled)
        T.expect(InterfaceMode.both.isMenuBarEnabled)
        T.expect(InterfaceMode.paletteOnly.isPaletteEnabled)
        T.expectFalse(InterfaceMode.paletteOnly.isMenuBarEnabled)
        T.expectFalse(InterfaceMode.menuBarOnly.isPaletteEnabled)
        T.expect(InterfaceMode.menuBarOnly.isMenuBarEnabled)
    }

    T.run("no mode leaves the user with zero surfaces") {
        for mode in InterfaceMode.allCases {
            T.expect(mode.isPaletteEnabled || mode.isMenuBarEnabled,
                     "\(mode) strands the user")
        }
    }

    T.run("decode falls back to both on missing or corrupt values") {
        T.expectEqual(InterfaceMode.decode(nil), .both)
        T.expectEqual(InterfaceMode.decode(""), .both)
        T.expectEqual(InterfaceMode.decode("palette"), .both)
        T.expectEqual(InterfaceMode.decode("paletteOnly"), .paletteOnly)
        T.expectEqual(InterfaceMode.decode("menuBarOnly"), .menuBarOnly)
        T.expectEqual(InterfaceMode.decode("both"), .both)
    }

    T.run("every mode has a distinct label and explainer") {
        let labels = InterfaceMode.allCases.map(\.label)
        T.expectEqual(Set(labels).count, InterfaceMode.allCases.count)
        for mode in InterfaceMode.allCases {
            T.expect(!mode.label.isEmpty)
            T.expect(!mode.explainer.isEmpty)
        }
    }

    T.run("explainers stay one-liners so the row never moves") {
        for mode in InterfaceMode.allCases {
            T.expect(mode.explainer.count <= 70,
                     "\(mode) explainer is \(mode.explainer.count) chars, row will jump")
            T.expectFalse(mode.explainer.contains("\n"))
        }
    }
}
#endif
