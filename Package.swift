// swift-tools-version: 5.9
import PackageDescription

// Layout note: `Sources/` holds one library target (UtilixCore, everything the
// app and the tests share) plus the thin executable entry point (main.swift).
// Tests are a plain executable (`swift run utilix-tests`) rather than an XCTest
// target so the suite runs on machines with only the Command Line Tools, where
// XCTest is not available.
let package = Package(
    name: "Utilix",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "Utilix",
            targets: ["Utilix"]
        ),
        .executable(
            name: "utilix-tests",
            targets: ["utilix-tests"]
        )
    ],
    dependencies: [
        // Auto-updates (same mechanism as SideTerminal): Sparkle's own EdDSA
        // update signing is separate from Apple code signing, so it works for
        // an unsigned/ad-hoc app. The framework is embedded into the app bundle
        // by install.sh (SwiftPM does not embed binary frameworks itself).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.6"),
        // YAML parse/serialize (jpsim/Yams, MIT, pure Swift + bundled
        // libYAML sources — builds from source, nothing binary to embed).
        // Taken deliberately for DevTools YAML: libYAML is the reference parser
        // and hand-rolling YAML is how data loss happens.
        .package(url: "https://github.com/jpsim/Yams", from: "6.0.0"),
        // ZIP create/extract/list (weichsel/ZIPFoundation, MIT, pure Swift on
        // Apple's libcompression — nothing binary to embed). Taken for the
        // archive surface: the CLI version (ditto/unzip) could report no
        // progress, and its failures left half-extracted trees behind with no
        // way to tell. Repo decision recorded in audit/06-depth-and-dependencies.
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.0"),
    ],
    targets: [
        .target(
            name: "UtilixCore",
            dependencies: [
                // Only the app bundle reads SUFeedURL/SUPublicEDKey; the
                // updater refuses to start anywhere else (see UpdateController).
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            path: "Sources",
            exclude: ["UtilixApp"],
            resources: [
                .process("Resources")
            ],
            // System SQLite (libsqlite3.tbd ships in the macOS + CLT SDKs ,
            // no SPM dependency, works on the macOS 13 floor). S0 spike
            // proves the link; S1 builds the real wrapper on top.
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "Utilix",
            dependencies: ["UtilixCore"],
            path: "Sources/UtilixApp",
            linkerSettings: [
                // Sparkle.framework is linked into the binary (via UtilixCore)
                // but SwiftPM never embeds it, so dyld needs the rpath to the
                // copy that install.sh / test/run_test.sh place in
                // Contents/Frameworks.
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ])
            ]
        ),
        .executableTarget(
            name: "utilix-tests",
            dependencies: ["UtilixCore"],
            path: "Tests/UtilixTests"
        )
    ]
)
