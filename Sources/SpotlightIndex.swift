import CoreSpotlight
import UniformTypeIdentifiers

// MARK: - Spotlight Index (system search → Utilix)
// Indexes palette commands + snippet titles so Spotlight finds them.
// Taps route back via NSUserActivity (see AppDelegate.continueUserActivity).
// Reindexed on launch, snippet CRUD, and utility toggles, never per
// keystroke. Failures are silent (index is best-effort, never blocking).

enum SpotlightIndex {
    static let commandDomain = "com.utilix.command"
    static let snippetDomain = "com.utilix.snippet"

    struct Entry {
        let identifier: String
        let title: String
        let subtitle: String
        let keywords: [String]
    }

    static func refresh(commands: [Entry], snippets: [Entry]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let index = CSSearchableIndex.default()
        var items: [CSSearchableItem] = []
        items.reserveCapacity(commands.count + snippets.count)
        for entry in commands {
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = entry.title
            attrs.contentDescription = entry.subtitle
            attrs.keywords = entry.keywords
            items.append(CSSearchableItem(uniqueIdentifier: entry.identifier,
                                          domainIdentifier: commandDomain,
                                          attributeSet: attrs))
        }
        for entry in snippets {
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = entry.title
            attrs.contentDescription = entry.subtitle
            attrs.keywords = entry.keywords
            items.append(CSSearchableItem(uniqueIdentifier: entry.identifier,
                                          domainIdentifier: snippetDomain,
                                          attributeSet: attrs))
        }
        index.deleteAllSearchableItems { _ in
            guard !items.isEmpty else { return }
            index.indexSearchableItems(items)
        }
    }

    static func commandEntries(from commands: [(id: String, title: String, subtitle: String, keywords: [String])]) -> [Entry] {
        commands.map {
            Entry(identifier: "cmd:\($0.id)", title: $0.title, subtitle: $0.subtitle, keywords: $0.keywords)
        }
    }
}
