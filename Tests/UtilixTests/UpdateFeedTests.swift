import Foundation
#if DEBUG
@testable import UtilixCore

// Update delivery surface: the feed entry shape, version/build ordering,
// and bundle-config shapes. Update *decisions* are pure Sparkle (covered
// in UpdateCenterTests); what is pinned here is everything that can make
// Sparkle reject, misroute, or silently skip an update — the
// break-updates-forever class.
func runUpdateFeedTests() {

    func sig64() -> String { Data(repeating: 7, count: 64).base64EncodedString() }
    func key32() -> String { Data(repeating: 9, count: 32).base64EncodedString() }

    /// Entry XML in update-appcast.py's exact shape (namespaces included).
    func entryXML(url: String = "https://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                  build: String = "202609200033",
                  version: String = "1.0.40",
                  signature: String? = nil,
                  omitSignature: Bool = false,
                  length: String = "16774801") -> String {
        let sigAttr = omitSignature ? "" : " sparkle:edSignature=\"\(signature ?? sig64())\""
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel><title>Utilix</title>
            <item><title>Version \(version)</title>
              <description>notes</description>
              <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
              <enclosure url="\(url)" type="application/octet-stream" sparkle:version="\(build)" sparkle:shortVersionString="\(version)"\(sigAttr) length="\(length)" />
            </item>
          </channel>
        </rss>
        """
    }

    T.run("well-formed entry parses and validates") {
        let parsed = try! T.unwrap(UpdateFeedContract.parseFirstEnclosure(xml: entryXML()))
        T.expectEqual(parsed.version, "1.0.40")
        T.expectEqual(parsed.build, "202609200033")
        T.expect(UpdateFeedContract.isValidEnclosure(parsed))
    }

    T.run("every corruption fails closed") {
        // Missing signature attribute.
        T.expectNil(UpdateFeedContract.parseFirstEnclosure(xml: entryXML(omitSignature: true)),
                    "unsigned entry must not parse")
        // Empty URL still parses (shape) but never validates.
        let emptyURL = try! T.unwrap(UpdateFeedContract.parseFirstEnclosure(xml: entryXML(url: "")))
        T.expectFalse(UpdateFeedContract.isValidEnclosure(emptyURL))
        // http URL, non-numeric build, bad version, zero length.
        for bad in [
            UpdateFeedContract.Enclosure(url: "http://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                                         build: "202609200033", version: "1.0.40", signature: sig64(), length: "1"),
            UpdateFeedContract.Enclosure(url: "https://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                                         build: "yesterday", version: "1.0.40", signature: sig64(), length: "1"),
            UpdateFeedContract.Enclosure(url: "https://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                                         build: "202609200033", version: "latest", signature: sig64(), length: "1"),
            UpdateFeedContract.Enclosure(url: "https://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                                         build: "202609200033", version: "1.0.40", signature: "bogus", length: "1"),
            UpdateFeedContract.Enclosure(url: "https://github.com/bunnysayzz/utilix/releases/download/v1.0.40/Utilix-1.0.40.dmg",
                                         build: "202609200033", version: "1.0.40", signature: sig64(), length: "0"),
        ] {
            T.expectFalse(UpdateFeedContract.isValidEnclosure(bad), "must fail: \(bad)")
        }
        // Malformed XML and item-less feeds parse to nil.
        T.expectNil(UpdateFeedContract.parseFirstEnclosure(xml: "not xml at all"))
        T.expectNil(UpdateFeedContract.parseFirstEnclosure(
            xml: "<?xml version=\"1.0\"?><rss><channel></channel></rss>"))
    }

    T.run("version compare is numeric, not lexicographic") {
        // The trap: string compare says 1.0.10 < 1.0.9 (Sparkle would stay
        // silent on a real upgrade). Numeric segments get it right.
        T.expectEqual(UpdateFeedContract.compareVersions("1.0.10", "1.0.9"), .orderedDescending)
        T.expectEqual(UpdateFeedContract.compareVersions("1.0.9", "1.0.10"), .orderedAscending)
        T.expectEqual(UpdateFeedContract.compareVersions("1.0.40", "1.0.40"), .orderedSame)
        T.expectEqual(UpdateFeedContract.compareVersions("1.0", "1.0.0"), .orderedSame)
        T.expectEqual(UpdateFeedContract.compareVersions("2.0", "1.9.9"), .orderedDescending)
        T.expectNil(UpdateFeedContract.compareVersions("latest", "1.0.40"))
        T.expectNil(UpdateFeedContract.compareVersions("1.0.40", ""))
    }

    T.run("build compare is strictly numeric") {
        T.expectEqual(UpdateFeedContract.compareBuilds("202609200033", "202609190026"), .orderedDescending)
        T.expectEqual(UpdateFeedContract.compareBuilds("202609190026", "202609190026"), .orderedSame)
        T.expectNil(UpdateFeedContract.compareBuilds("yesterday", "202609190026"))
    }

    T.run("bundle config shapes hold") {
        T.expect(UpdateFeedContract.isValidFeedURL(
            "https://raw.githubusercontent.com/bunnysayzz/utilix/main/appcast.xml"))
        T.expectFalse(UpdateFeedContract.isValidFeedURL("http://example.com/appcast.xml"))
        T.expectFalse(UpdateFeedContract.isValidFeedURL("https://example.com/feed.xml"))
        T.expectFalse(UpdateFeedContract.isValidFeedURL("not a url"))
        T.expect(UpdateFeedContract.isValidPubKey(key32()))
        T.expectFalse(UpdateFeedContract.isValidPubKey("tooshort"))
        T.expectFalse(UpdateFeedContract.isValidPubKey(String(repeating: "!", count: 44)))
        T.expect(UpdateFeedContract.isValidVersion("1.0.40"))
        T.expectFalse(UpdateFeedContract.isValidVersion("1.0.40.1.2.3"))
        T.expectFalse(UpdateFeedContract.isValidVersion("latest"))
    }
}
#endif
