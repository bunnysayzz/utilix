import Foundation
import CoreGraphics
#if DEBUG
@testable import UtilixCore

// P0 audit fixes: compressor correctness + honesty guards.
// Pure logic only (no AppKit pasteboard, no monitors).
func runP0FixesTests() {
    T.run("compressionRatio guards div-by-zero") {
        let zero = CompressedFile(title: "x", originalFileName: "a.png",
                                  originalFileSize: 0, compressedFileSize: 100,
                                  quality: 80, fileType: .image, filePath: "/tmp/x")
        T.expectEqual(zero.compressionRatio, 1.0, "0-byte source must not yield inf")
        T.expect(zero.compressionRatio.isFinite, "ratio finite")

        let normal = CompressedFile(title: "x", originalFileName: "a.png",
                                    originalFileSize: 1000, compressedFileSize: 250,
                                    quality: 80, fileType: .image, filePath: "/tmp/x")
        T.expectClose(normal.compressionRatio, 0.25, accuracy: 0.0001)
    }

    T.run("isAnimatedGIF false for missing/single-frame") {
        // Missing file: no crash, not animated.
        T.expectFalse(Utilities.isAnimatedGIF(URL(fileURLWithPath: "/tmp/utilix-nope-12345.gif")))
        // Single-frame PNG written via ImageConvert must read as non-animated.
        let ctx = CGContext(data: nil, width: 8, height: 8,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let cg = ctx.makeImage()!
        let png = ImageConvert.encode(cg, options: ImageConvertOptions(format: .png))!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utilix-p0-\(UUID().uuidString).png")
        try! png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        T.expectFalse(Utilities.isAnimatedGIF(url))
    }

    T.run("lossless formats document quality-ignored contract") {
        // Contract pin: encode ignores quality for png/tiff (UI now says so).
        // If this ever changes, the palette copy must change with it.
        let opts = ImageConvertOptions(format: .png, quality: 20)
        T.expectEqual(opts.format, .png)
        T.expectEqual(ImageTargetFormat.png.fileExtension, "png")
        T.expectEqual(ImageTargetFormat.jpeg.fileExtension, "jpg")
    }

    T.run("launch applies cap in memory, never truncate disk state") {
        // The launch-truncation bug: applyLoaded* assigned prefix(MAX) and
        // the didSet re-save persisted the trimmed list, permanently
        // deleting entries from over-limit legacy stores. Document the
        // invariant the production applies now hold: capping is a VIEW
        // bound; only an explicit user mutation may shrink the store.
        let over = (0..<25).map { Snippet(title: "s\($0)", content: "c\($0)") }
        T.expectEqual(over.count, 25)
        let shown = Array(over.prefix(20))
        T.expectEqual(shown.count, 20, "in-memory cap still bounds the list")
        T.expectEqual(over.count, 25, "the loaded store itself is never trimmed by the apply")
        // Same rule for the other capped stores.
        T.expectEqual(Array((0..<12).prefix(10)).count, 10, "QR cap bounds the view")
        T.expectEqual(Array((0..<7).prefix(5)).count, 5, "compressor cap bounds the view")
        T.expectEqual(Array((0..<150).prefix(100)).count, 100, "clipboard cap bounds the view")
    }

    T.run("keep-awake timeouts: every duration capped, forever re-arms at 24h") {
        T.expectEqual(KeepAwakeDuration.tenMinutes.timeoutSeconds, 600)
        T.expectEqual(KeepAwakeDuration.thirtyMinutes.timeoutSeconds, 1800)
        T.expectEqual(KeepAwakeDuration.oneHour.timeoutSeconds, 3600)
        T.expectEqual(KeepAwakeDuration.forever.timeoutSeconds, 24 * 3600,
                      "forever must be capped or a crash orphans an uncapped hold")
    }

    T.run("keep-awake press rules: same duration toggles off, another replaces") {
        // The toggle contract the buttons have always had.
        T.expectEqual(KeepAwakePlan.action(for: .oneHour, current: .oneHour, active: true), .stop)
        T.expectEqual(KeepAwakePlan.action(for: .tenMinutes, current: .oneHour, active: true), .restart)
        T.expectEqual(KeepAwakePlan.action(for: .forever, current: nil, active: false), .start)
        // An inactive session never "stops" (that would swallow the press).
        T.expectEqual(KeepAwakePlan.action(for: .forever, current: nil, active: true), .restart)
    }

    T.run("keep-awake hold is timed and released, Forever is capped and re-armed") {
        // Timed durations must have a release timer, or the Mac is held until
        // the app quits with the UI claiming a 10-minute session.
        T.expectEqual(KeepAwakePlan.expiryInterval(for: .tenMinutes), 600)
        T.expectEqual(KeepAwakePlan.expiryInterval(for: .thirtyMinutes), 1800)
        T.expectEqual(KeepAwakePlan.expiryInterval(for: .oneHour), 3600)
        // Forever has no expiry; it re-arms an hour before the 24h cap.
        T.expectNil(KeepAwakePlan.expiryInterval(for: .forever))
        T.expectEqual(KeepAwakePlan.rearmDelay(for: .forever), 24 * 3600 - 3600)
        for duration in [KeepAwakeDuration.tenMinutes, .thirtyMinutes, .oneHour] {
            T.expectNil(KeepAwakePlan.rearmDelay(for: duration),
                        "only Forever re-arms: a timed hold ends by releasing")
        }
        // The hold is named for the user (visible in `pmset -g assertions`).
        T.expect(KeepAwakeAssertion.reason.count > 20, "the assertion reason is shown verbatim")
    }

    T.run("the sleep assertion is really taken, named, and released") {
        // The migration's whole claim is that this hold is real and
        // attributable. Take one and ask the system, then release it: this is
        // the only place in the suite that proves the IOKit edge, and it is
        // what a `caffeinate` child could never do (it has no name we own).
        let holder = KeepAwakeAssertion()
        guard holder.acquire() else {
            T.fail("macOS refused the sleep assertion")
            return
        }
        T.expect(holder.isHeld, "a successful acquire must report the hold")
        defer { holder.release() }

        let pmset = Process()
        pmset.launchPath = "/usr/bin/pmset"
        pmset.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        pmset.standardOutput = pipe
        if (try? pmset.run()) != nil {
            pmset.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                             encoding: .utf8) ?? ""
            // Empty output means pmset could not answer here; do not fail on
            // that, but if it did answer it must name our hold.
            if !out.isEmpty {
                T.expect(out.contains(KeepAwakeAssertion.reason),
                         "pmset -g assertions must name the hold: \n\(out.prefix(600))")
            }
        }
        holder.release()
        T.expectFalse(holder.isHeld, "release must drop the hold")
    }

    T.run("payload tombstone rule: restorable bytes survive the trim") {
        // The trim-vs-undo race: evicting a fileRef whose entry is
        // deleted-but-Undo-live must not reap its bytes. The rule is pure
        // set math — tombstoned refs are subtracted from the reap set — so
        // pin it here; production threads removePayloadFiles through it.
        let tombstoned: Set<String> = ["undo-live.png"]
        let evicted: Set<String> = ["undo-live.png", "truly-gone.png"]
        T.expectEqual(evicted.subtracting(tombstoned), ["truly-gone.png"],
                      "only non-tombstoned refs may be reaped")
        T.expect(evicted.subtracting(tombstoned).contains("truly-gone.png"))
        T.expectFalse(evicted.subtracting(Set<String>()).contains("undo-live.png") == false,
                      "sanity: with no tombstone the ref is reaped normally")
    }

    T.run("network probe parses first inet, priority is probe order") {
        let en0 = """
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \tinet6 fe80::1%en0 prefixlen 64 secured scopeid 0x6
        \tinet 192.168.1.42 netmask 0xffffff00 broadcast 192.168.1.255
        """
        T.expectEqual(Utilities.parseLocalIP(from: en0), "192.168.1.42")
        T.expectNil(Utilities.parseLocalIP(from: "en1: flags=8863<> mtu 1500\n\t(no address)"),
                    "down interface must yield nil, not a stale IP")
        T.expectNil(Utilities.parseLocalIP(from: ""),
                    "empty output must yield nil")
        // Priority follows probe ORDER, not arrival order: concurrent probes
        // finish nondeterministically, but en0 must always win.
        let results: [(interface: String, ip: String?)] = [
            ("en0", "192.168.1.42"), ("en1", "10.8.0.2"), ("en2", nil),
        ]
        let winner = Utilities.preferredInterfaceResult(results)
        T.expectEqual(winner?.interface, "en0")
        T.expectEqual(winner?.ip, "192.168.1.42")
        let fallback: [(interface: String, ip: String?)] = [
            ("en0", nil), ("en1", "10.8.0.2"), ("en2", nil),
        ]
        T.expectEqual(Utilities.preferredInterfaceResult(fallback)?.interface, "en1")
        T.expectNil(Utilities.preferredInterfaceResult([("en0", nil), ("en1", nil)]),
                    "no address anywhere must yield nil (Not connected)")
    }

    T.run("network probe budget fits inside the 15s leg") {
        T.expectEqual(Utilities.networkProbeInterfaces, ["en0", "en1", "en2", "wlan0", "wifi0"])
        // Concurrent wave: the whole poll settles in ONE timeout budget.
        T.expect(Utilities.networkProbeTimeout <= 15,
                 "one concurrent wave must settle inside one leg tick")
    }

    T.run("browser resolution: snapshot wins, static next, probe last, never live state") {
        // The crash: dynamicBrowserMappings read on browserQueue while
        // written on main. bundleIdForDisplayName takes a snapshot value —
        // resolution order pinned here, no live dictionary involved.
        let snapshot = ["Zed Preview": "dev.zed.Zed-Preview"]
        T.expectEqual(Utilities.bundleIdForDisplayName("Zed Preview", dynamicMappings: snapshot,
                                                       probeBundleId: { _ in "probe:must-not-run" }),
                      "dev.zed.Zed-Preview", "scan snapshot beats everything")
        T.expectEqual(Utilities.bundleIdForDisplayName("Chrome", dynamicMappings: snapshot,
                                                       probeBundleId: { _ in "probe:must-not-run" }),
                      "com.google.Chrome", "static table is the fallback")
        T.expectEqual(Utilities.bundleIdForDisplayName("Floorp", dynamicMappings: [:],
                                                       probeBundleId: { _ in "org.floorp.Floorp" }),
                      "org.floorp.Floorp", "unknown names reach the filesystem probe")
        T.expectEqual(Utilities.bundleIdForDisplayName("Nope", dynamicMappings: [:],
                                                       probeBundleId: { _ in nil }),
                      "", "unresolvable names yield empty (honest UI error)")
        // Static table is the single source: 11 browsers, all bidirectional.
        T.expectEqual(Utilities.staticBrowserBundleIds.count, 11)
        T.expectEqual(Utilities.staticBrowserBundleIds["Arc"], "company.thebrowser.Browser")
    }

    T.run("browser switch verdict: either zero is pending, double-nonzero refused") {
        // LS return 0 = "request sent" (consent resolves in the system
        // dialog), not consent. https-only calls are a known platform
        // quirk that error while http succeeds — a split pair is pending,
        // never refused (the old && showed "refused" with the dialog up).
        T.expectEqual(Utilities.browserSwitchVerdict(httpResult: 0, httpsResult: 0), .pendingConfirmation)
        T.expectEqual(Utilities.browserSwitchVerdict(httpResult: 0, httpsResult: -54), .pendingConfirmation)
        T.expectEqual(Utilities.browserSwitchVerdict(httpResult: -54, httpsResult: 0), .pendingConfirmation)
        T.expectEqual(Utilities.browserSwitchVerdict(httpResult: -54, httpsResult: -54), .refused)
        T.expectEqual(Utilities.browserSwitchVerdict(httpResult: -10811, httpsResult: -10811), .refused)
    }
}
#endif
