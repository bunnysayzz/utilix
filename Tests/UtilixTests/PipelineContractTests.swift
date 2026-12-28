import Foundation

#if DEBUG
@testable import UtilixCore

// Pipeline contract tests (1.0.51).
//
// These exist because two defects shipped in 1.0.49/1.0.50 that the unit suite
// could not see, both of them "the dev layout differs from the shipped
// artifact":
//
//   1. the emoji dataset was resolved through `Bundle.module`, which traps when
//      its resource bundle is absent. It is present next to the test binary and
//      absent from the assembled .app, so every test passed and the shipped app
//      died on the first palette open;
//   2. the DMG is assembled from a hardcoded asset list in
//      scripts/package_release.sh that was never updated when the dataset was
//      added, so the artifact users install had no dataset at all.
//
// The fix for the class is to check the ARTIFACT inputs here: the scripts that
// build the bundle must carry every asset the code reads at runtime, and the
// release pipeline must run the artifact smoke test before it publishes. Both
// are read from the real scripts, so a new resource or a removed gate fails in
// the suite instead of on a user's Mac after an update.
func runPipelineContractTests() {

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Tests/UtilixTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repo root

    func read(_ relative: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Every script that assembles a runnable .app bundle.
    let assemblers = ["install.sh", "scripts/package_release.sh", "test/run_test.sh"]

    /// Assets the bundle must carry flat in Contents/Resources, because they are
    /// read at runtime (directly or through NSImage(named:), which does not
    /// search subfolders). Kept here rather than inferred so the list is
    /// deliberate: adding a runtime asset means adding it, and every assembler
    /// then has to copy it.
    let flatAssets = ["emoji-test.txt",
                      "Utilix.icns",
                      "UtilixMenuBar.png",
                      "UtilixAppIcon.png",
                      "UtilixAppIcon@2x.png"]

    /// Directories whose contents are copied wholesale by name.
    let assetDirectories = ["WebChat"]

    T.run("every runtime asset is copied by every bundle assembler") {
        for assembler in assemblers {
            let text = try! T.unwrap(read(assembler), "cannot read \(assembler) from \(root.path)")
            for asset in flatAssets {
                T.expect(text.contains(asset), "\(assembler) never copies \(asset); the shipped bundle would be missing it")
            }
            for directory in assetDirectories {
                T.expect(text.contains(directory), "\(assembler) never copies the \(directory) resources")
            }
        }
    }

    T.run("every asset the contract names actually exists in Sources/Resources") {
        for asset in flatAssets {
            let path = root.appendingPathComponent("Sources/Resources/\(asset)")
            T.expect(FileManager.default.fileExists(atPath: path.path), "Sources/Resources/\(asset) is missing")
        }
        for directory in assetDirectories {
            let path = root.appendingPathComponent("Sources/Resources/\(directory)")
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir)
            T.expect(exists && isDir.boolValue, "Sources/Resources/\(directory) is missing")
        }
    }

    T.run("the release pipeline runs the artifact smoke test before publishing") {
        let release = try! T.unwrap(read("scripts/release.sh"), "cannot read scripts/release.sh")
        let smoke = try! T.unwrap(release.range(of: "smoke_test_app.sh"),
                                  "release.sh never runs scripts/smoke_test_app.sh: a bundle that crashes on its first palette render could publish")
        // Ordering is the point: the check has to happen while the release is
        // still abortable, i.e. before the DMG is published and the feed moves.
        // Anchor on the real invocation, not the bare phrase: the packaging
        // comment above mentions `gh release create` too, and matching that
        // would compare against a line thousands of bytes too early.
        let publish = try! T.unwrap(release.range(of: "gh release create \"v$VERSION\""),
                                    "release.sh no longer publishes with `gh release create`; update this contract")
        T.expect(smoke.lowerBound < publish.lowerBound,
                 "release.sh runs the smoke test after publishing, so a crashing build has already shipped")
    }

    T.run("the smoke test script is present and executable") {
        let path = root.appendingPathComponent("scripts/smoke_test_app.sh")
        T.expect(FileManager.default.fileExists(atPath: path.path), "scripts/smoke_test_app.sh is missing")
        let attrs = try? FileManager.default.attributesOfItem(atPath: path.path)
        let mode = (attrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        T.expect(mode & 0o111 != 0, "scripts/smoke_test_app.sh is not executable (mode \(String(mode, radix: 8))), so a gate could not run it")
    }

    T.run("the smoke sweep drives every palette pane, and pane ids are unique") {
        // The sweep walks UtilitySection.displayOrder, so this pins the two
        // things that would make it lie: an empty list, and duplicate ids (the
        // deep-link lookup `displayOrder.first(where: paletteUtilityID == ...)`
        // would then open the wrong pane).
        let ids = UtilitySection.displayOrder.map(\.paletteUtilityID)
        T.expect(ids.count >= 20, "only \(ids.count) palette panes are swept")
        T.expectEqual(Set(ids).count, ids.count, "palette pane ids are not unique")
        T.expect(ids.allSatisfy { !$0.isEmpty })
        T.expect(ids.allSatisfy { !$0.contains(" ") }, "pane ids must be url-safe")
    }

    T.run("the smoke gate is off unless it is explicitly requested") {
        // A normal launch must never drive the UI: the gate is env-only.
        T.expectFalse(LaunchSmoke.isEnabled(environment: [:]))
        T.expectFalse(LaunchSmoke.isEnabled(environment: [LaunchSmoke.enableKey: "0"]))
        T.expectFalse(LaunchSmoke.isEnabled(environment: [LaunchSmoke.enableKey: ""]))
        T.expect(LaunchSmoke.isEnabled(environment: [LaunchSmoke.enableKey: "1"]))
        // Both markers must be distinctive enough to grep out of the app log.
        T.expect(LaunchSmoke.paneMarker.hasSuffix("="))
        T.expect(LaunchSmoke.completionMarker.hasSuffix("="))
        T.expect(!LaunchSmoke.completionMarker.contains(LaunchSmoke.paneMarker))
    }

    T.run("the app log can be redirected, so a smoke run never writes the user's log") {
        // The sweep is read back out of app.log by the script; that only works
        // if the directory is redirectable.
        let source = try! T.unwrap(read("Sources/Logging.swift"), "cannot read Sources/Logging.swift")
        T.expect(source.contains(AppLog.logDirectoryKey),
                 "AppLog no longer honours \(AppLog.logDirectoryKey); the smoke test would read the user's log")
    }
}
#endif
