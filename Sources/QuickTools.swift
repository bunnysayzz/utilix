import AppKit
import CryptoKit
import SwiftUI

// MARK: - Emoji Catalog

struct EmojiItem: Identifiable {
    let char: String
    let keywords: [String]
    var id: String { char }
    /// Full name for the tooltip and VoiceOver. Nil for the hand-written
    /// fallback entries, which only carry a keyword list.
    var displayName: String? = nil
    /// Space-separated code points ("1F44B"), from the Unicode dataset.
    var codepoints: String = ""
    /// True when a skin-tone modifier composes onto this emoji.
    var toneable: Bool = false
    var name: String { displayName ?? keywords.first ?? "emoji" }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        // Diacritic-insensitive so "cafe" finds "café".
        let folded = query.folding(options: .diacriticInsensitive, locale: .current)
        return keywords.contains {
            $0.folding(options: .diacriticInsensitive, locale: .current).localizedCaseInsensitiveContains(folded)
        } || name.folding(options: .diacriticInsensitive, locale: .current).localizedCaseInsensitiveContains(folded)
    }
}

/// Builds an EmojiItem from a compact "word word word" keyword list.
private func emoji(_ char: String, _ words: String) -> EmojiItem {
    EmojiItem(char: char, keywords: words.split(separator: " ").map(String.init))
}

enum EmojiCatalog {
    struct Section: Identifiable {
        let title: String
        let icon: String
        let items: [EmojiItem]
        var id: String { title }
    }

    static let fallbackSections: [Section] = [
        Section(title: "Faces & Feelings", icon: "face.smiling", items: [
            emoji("😀", "grinning smile face happy"),
            emoji("😃", "big grin happy smile"),
            emoji("😁", "beaming teeth smile"),
            emoji("😂", "joy tears crying laugh"),
            emoji("🤣", "rofl rolling floor laughing"),
            emoji("😅", "sweat smile nervous awkward"),
            emoji("😊", "blush happy smile"),
            emoji("😉", "wink"),
            emoji("😍", "heart eyes love"),
            emoji("🤩", "star struck amazed"),
            emoji("😘", "kiss blowing"),
            emoji("😋", "yum delicious tongue"),
            emoji("😜", "wink tongue silly"),
            emoji("🤪", "zany crazy goofy"),
            emoji("🤗", "hug"),
            emoji("🤭", "hand over mouth giggle"),
            emoji("🤫", "shh quiet lips"),
            emoji("🤔", "thinking hmm consider"),
            emoji("🙄", "eye roll annoyed"),
            emoji("😴", "sleeping tired"),
            emoji("🤤", "drooling sleepy"),
            emoji("😷", "mask sick"),
            emoji("🤢", "nauseated sick"),
            emoji("🤮", "vomiting sick"),
            emoji("🥵", "hot fever face"),
            emoji("🥶", "cold freezing face"),
            emoji("🥳", "party celebrating"),
            emoji("😎", "cool sunglasses"),
            emoji("🤓", "nerd glasses"),
            emoji("🤯", "exploding head mind blown"),
            emoji("🥺", "pleading puppy eyes"),
            emoji("😭", "crying loudly sob"),
            emoji("😱", "screaming fear shocked"),
            emoji("😡", "angry red face"),
            emoji("😈", "smiling devil horns"),
            emoji("💀", "skull dead"),
            emoji("👻", "ghost spooky"),
            emoji("🤖", "robot"),
            emoji("💩", "poop pile"),
            emoji("😺", "cat smile happy"),
            emoji("🙈", "see no evil monkey"),
            emoji("🙉", "hear no evil monkey"),
            emoji("🙊", "speak no evil monkey"),
        ]),
        Section(title: "Gestures & Hearts", icon: "hand.raised", items: [
            emoji("👍", "thumbs up like yes"),
            emoji("👎", "thumbs down dislike"),
            emoji("👌", "ok perfect fine"),
            emoji("✌️", "victory peace two fingers"),
            emoji("🤞", "crossed fingers luck"),
            emoji("🤟", "love you gesture"),
            emoji("🤘", "horns rock on"),
            emoji("🤙", "call me shaka"),
            emoji("👋", "wave hello goodbye"),
            emoji("🤝", "handshake deal"),
            emoji("🙏", "pray please thanks folded hands"),
            emoji("✍️", "writing hand"),
            emoji("💪", "flex muscles strong bicep"),
            emoji("👏", "clap applause"),
            emoji("🙌", "raising hands celebrate"),
            emoji("🤲", "palms up together"),
            emoji("🫶", "heart hands love"),
            emoji("👐", "open hands"),
            emoji("👆", "point up index"),
            emoji("👇", "point down index"),
            emoji("👉", "point right"),
            emoji("👈", "point left"),
            emoji("☝️", "up hand index"),
            emoji("🖐️", "hand spread five"),
            emoji("✊", "fist raised power"),
            emoji("👊", "oncoming fist punch"),
            emoji("✋", "raised hand stop"),
            emoji("🫰", "fingers pinching money"),
            emoji("❤️", "heart love red"),
            emoji("🧡", "orange heart"),
            emoji("💛", "yellow heart"),
            emoji("💚", "green heart"),
            emoji("💙", "blue heart"),
            emoji("💜", "purple heart"),
            emoji("🖤", "black heart"),
            emoji("🤍", "white heart"),
            emoji("🤎", "brown heart"),
            emoji("💔", "broken heart"),
            emoji("❣️", "heart exclamation"),
            emoji("💕", "two hearts"),
            emoji("💞", "revolving hearts"),
            emoji("💓", "beating heart"),
            emoji("💗", "growing heart"),
            emoji("💖", "sparkling heart"),
            emoji("💘", "cupid arrow love"),
            emoji("💝", "heart gift chocolate"),
            emoji("💯", "hundred perfect score"),
            emoji("💢", "anger symbol"),
            emoji("💥", "collision boom"),
            emoji("💫", "dizzy star"),
            emoji("💬", "speech bubble chat"),
            emoji("💭", "thought bubble idea"),
        ]),
        Section(title: "Animals & Nature", icon: "pawprint", items: [
            emoji("🐶", "dog puppy face"),
            emoji("🐱", "cat face"),
            emoji("🐭", "mouse face"),
            emoji("🐹", "hamster"),
            emoji("🐰", "rabbit bunny"),
            emoji("🦊", "fox"),
            emoji("🐻", "bear"),
            emoji("🐼", "panda"),
            emoji("🐨", "koala"),
            emoji("🐯", "tiger face"),
            emoji("🦁", "lion"),
            emoji("🐮", "cow face"),
            emoji("🐷", "pig face"),
            emoji("🐸", "frog"),
            emoji("🐵", "monkey face"),
            emoji("🐔", "chicken hen"),
            emoji("🐧", "penguin"),
            emoji("🐦", "bird"),
            emoji("🐤", "chick baby bird"),
            emoji("🦆", "duck"),
            emoji("🦅", "eagle"),
            emoji("🦉", "owl"),
            emoji("🦋", "butterfly"),
            emoji("🐝", "bee honeybee"),
            emoji("🐌", "snail"),
            emoji("🐞", "ladybug lady beetle"),
            emoji("🐜", "ant"),
            emoji("🕷️", "spider"),
            emoji("🐢", "turtle"),
            emoji("🐍", "snake"),
            emoji("🦎", "lizard"),
            emoji("🐙", "octopus"),
            emoji("🦑", "squid"),
            emoji("🦐", "shrimp"),
            emoji("🦞", "lobster"),
            emoji("🐠", "tropical fish"),
            emoji("🐬", "dolphin"),
            emoji("🐳", "whale spouting"),
            emoji("🦈", "shark"),
            emoji("🦄", "unicorn"),
            emoji("🐴", "horse face"),
            emoji("🦓", "zebra"),
            emoji("🐘", "elephant"),
            emoji("🦒", "giraffe"),
            emoji("🦘", "kangaroo"),
            emoji("🌹", "rose flower"),
            emoji("🌸", "cherry blossom"),
            emoji("🌷", "tulip"),
            emoji("🌻", "sunflower"),
            emoji("🌵", "cactus"),
            emoji("🌲", "pine tree evergreen"),
            emoji("🍀", "four leaf clover luck"),
            emoji("🌈", "rainbow"),
            emoji("⭐", "star"),
            emoji("🌟", "glowing star"),
            emoji("✨", "sparkles"),
            emoji("⚡", "high voltage lightning zap"),
            emoji("🔥", "fire flame hot"),
            emoji("💧", "droplet water"),
            emoji("❄️", "snowflake cold"),
            emoji("🌙", "crescent moon"),
            emoji("☀️", "sun sunny"),
            emoji("☁️", "cloud cloudy"),
            emoji("⛅", "sun behind cloud partly cloudy"),
        ]),
        Section(title: "Food & Drink", icon: "fork.knife", items: [
            emoji("🍎", "apple red fruit"),
            emoji("🍏", "green apple"),
            emoji("🍌", "banana"),
            emoji("🍇", "grapes"),
            emoji("🍉", "watermelon"),
            emoji("🍓", "strawberry berry"),
            emoji("🍊", "tangerine orange"),
            emoji("🍋", "lemon"),
            emoji("🍑", "peach"),
            emoji("🥭", "mango"),
            emoji("🥝", "kiwi fruit"),
            emoji("🥑", "avocado"),
            emoji("🍅", "tomato"),
            emoji("🥕", "carrot"),
            emoji("🌽", "corn maize"),
            emoji("🥦", "broccoli"),
            emoji("🥬", "lettuce leafy green"),
            emoji("🍆", "eggplant aubergine"),
            emoji("🍔", "burger hamburger"),
            emoji("🍟", "fries french"),
            emoji("🍕", "pizza"),
            emoji("🌭", "hot dog"),
            emoji("🌮", "taco"),
            emoji("🌯", "burrito"),
            emoji("🥗", "salad green"),
            emoji("🍝", "spaghetti pasta"),
            emoji("🍜", "noodles ramen"),
            emoji("🍣", "sushi"),
            emoji("🍤", "fried shrimp tempura"),
            emoji("🍦", "soft ice cream"),
            emoji("🍩", "donut doughnut"),
            emoji("🍪", "cookie biscuit"),
            emoji("🎂", "birthday cake"),
            emoji("🍰", "shortcake slice"),
            emoji("🧁", "cupcake"),
            emoji("🍫", "chocolate bar"),
            emoji("🍬", "candy sweet"),
            emoji("🍿", "popcorn"),
            emoji("🥜", "peanut nuts"),
            emoji("🍞", "bread loaf"),
            emoji("🥐", "croissant"),
            emoji("🥨", "pretzel"),
            emoji("🧀", "cheese wedge"),
            emoji("🥚", "egg"),
            emoji("🍳", "cooking frying pan"),
            emoji("🥓", "bacon"),
            emoji("🍗", "chicken leg poultry"),
            emoji("🥩", "steak meat"),
            emoji("☕", "coffee hot drink"),
            emoji("🍵", "tea cup"),
            emoji("🧋", "bubble tea"),
            emoji("🥤", "cup drink soda"),
            emoji("🍺", "beer mug"),
            emoji("🍷", "wine glass"),
            emoji("🥂", "cheers clinking glasses"),
            emoji("🍸", "cocktail martini"),
            emoji("🥛", "glass milk"),
            emoji("🍯", "honey pot"),
        ]),
        Section(title: "Activities", icon: "figure.run", items: [
            emoji("⚽", "soccer football ball"),
            emoji("🏀", "basketball"),
            emoji("🏈", "american football"),
            emoji("⚾", "baseball"),
            emoji("🎾", "tennis"),
            emoji("🏐", "volleyball"),
            emoji("🏉", "rugby"),
            emoji("🎱", "billiards pool eight ball"),
            emoji("🏓", "ping pong table tennis"),
            emoji("🏸", "badminton"),
            emoji("🥊", "boxing glove"),
            emoji("🥋", "martial arts"),
            emoji("⛳", "golf flag hole"),
            emoji("🎣", "fishing pole"),
            emoji("🏹", "archery bow arrow"),
            emoji("🎿", "ski skiing"),
            emoji("🏂", "snowboard"),
            emoji("🚴", "cycling bicyclist"),
            emoji("🏊", "swimming swimmer"),
            emoji("🏋️", "weight lifting"),
            emoji("🤸", "gymnastics cartwheel"),
            emoji("🧘", "meditation lotus pose"),
            emoji("🏆", "trophy champion"),
            emoji("🥇", "gold medal first"),
            emoji("🥈", "silver medal second"),
            emoji("🥉", "bronze medal third"),
            emoji("🎖️", "military medal"),
            emoji("🎮", "video game controller"),
            emoji("🕹️", "joystick arcade"),
            emoji("🎲", "dice game"),
            emoji("🎯", "dart target bullseye"),
            emoji("🎳", "bowling"),
            emoji("♟️", "chess pawn"),
            emoji("🎭", "performing arts masks"),
            emoji("🎨", "artist palette paint"),
            emoji("🎬", "movie clapper film"),
            emoji("🎤", "microphone sing"),
            emoji("🎧", "headphones music listen"),
            emoji("🎸", "guitar"),
            emoji("🎹", "piano keyboard musical"),
            emoji("🥁", "drum"),
            emoji("🎺", "trumpet"),
            emoji("🎻", "violin"),
            emoji("🎷", "saxophone"),
        ]),
        Section(title: "Travel & Places", icon: "airplane", items: [
            emoji("✈️", "airplane plane"),
            emoji("🛫", "takeoff departure"),
            emoji("🛬", "landing arrival"),
            emoji("🚀", "rocket launch"),
            emoji("🛸", "ufo flying saucer"),
            emoji("🚁", "helicopter"),
            emoji("⛵", "sailboat yacht"),
            emoji("🚤", "speedboat"),
            emoji("🛳️", "cruise ship"),
            emoji("🚢", "ship boat"),
            emoji("🚂", "locomotive steam train"),
            emoji("🚄", "bullet train speed"),
            emoji("🚅", "bullet train shinkansen"),
            emoji("🚗", "car automobile"),
            emoji("🚕", "taxi cab"),
            emoji("🚙", "suv off road vehicle"),
            emoji("🚌", "bus"),
            emoji("🚲", "bicycle bike"),
            emoji("🛵", "scooter motor"),
            emoji("🏍️", "motorcycle motorbike"),
            emoji("🚓", "police car"),
            emoji("🚒", "fire truck"),
            emoji("🚑", "ambulance"),
            emoji("🚚", "delivery truck"),
            emoji("🚜", "tractor"),
            emoji("🏠", "house home"),
            emoji("🏡", "house garden"),
            emoji("🏢", "office building"),
            emoji("🏨", "hotel"),
            emoji("🏥", "hospital"),
            emoji("🏫", "school"),
            emoji("🏦", "bank"),
            emoji("🏪", "convenience store"),
            emoji("🏰", "castle"),
            emoji("🏯", "japanese castle"),
            emoji("🗽", "statue of liberty"),
            emoji("🗼", "tokyo tower"),
            emoji("🎡", "ferris wheel"),
            emoji("🎢", "roller coaster"),
            emoji("🌉", "bridge night"),
            emoji("🌁", "foggy bridge"),
            emoji("🌃", "night city skyline"),
            emoji("🌆", "cityscape dusk"),
            emoji("🌇", "sunset city"),
            emoji("🌅", "sunrise"),
            emoji("🌌", "milky way galaxy"),
            emoji("🌍", "earth globe europe africa"),
            emoji("🌎", "earth globe americas"),
            emoji("🌏", "earth globe asia australia"),
            emoji("🗺️", "world map"),
            emoji("⛺", "camping tent"),
            emoji("🏖️", "beach umbrella"),
            emoji("🏝️", "desert island"),
            emoji("🏜️", "desert"),
            emoji("🌋", "volcano"),
            emoji("⛰️", "mountain"),
            emoji("🏔️", "snow mountain"),
        ]),
        Section(title: "Objects & Symbols", icon: "shippingbox", items: [
            emoji("📱", "smartphone iphone phone"),
            emoji("💻", "laptop computer macbook"),
            emoji("🖥️", "desktop computer monitor"),
            emoji("⌨️", "keyboard type"),
            emoji("🖱️", "computer mouse"),
            emoji("🖨️", "printer print"),
            emoji("📷", "camera photo"),
            emoji("📸", "camera flash picture"),
            emoji("📹", "video camera"),
            emoji("📼", "videocassette tape vhs"),
            emoji("💿", "cd optical disc"),
            emoji("📀", "dvd disc"),
            emoji("📺", "television tv"),
            emoji("📻", "radio"),
            emoji("🔋", "battery power"),
            emoji("🔌", "electric plug power"),
            emoji("💡", "lightbulb idea"),
            emoji("🕯️", "candle"),
            emoji("💰", "money bag cash"),
            emoji("💵", "dollar banknote"),
            emoji("💶", "euro banknote"),
            emoji("💷", "pound banknote"),
            emoji("💳", "credit card payment"),
            emoji("🛒", "shopping cart"),
            emoji("🛍️", "shopping bags"),
            emoji("🎁", "gift wrapped present"),
            emoji("🎈", "balloon"),
            emoji("📦", "package box parcel"),
            emoji("✉️", "envelope mail email"),
            emoji("📧", "e-mail letter"),
            emoji("📝", "memo note writing"),
            emoji("📁", "folder"),
            emoji("📂", "open folder"),
            emoji("📋", "clipboard"),
            emoji("📎", "paperclip"),
            emoji("✂️", "scissors cut"),
            emoji("🔒", "locked padlock"),
            emoji("🔓", "unlocked padlock"),
            emoji("🔑", "key"),
            emoji("🔨", "hammer"),
            emoji("🛠️", "hammer wrench tools"),
            emoji("🔧", "wrench tool"),
            emoji("⚙️", "gear settings"),
            emoji("🧲", "magnet"),
            emoji("💎", "gem diamond jewel"),
            emoji("🏷️", "tag label price"),
            emoji("🔍", "magnifying glass search"),
            emoji("📌", "pushpin pin"),
            emoji("📍", "map pin location"),
            emoji("⏰", "alarm clock wake"),
            emoji("⏳", "hourglass time waiting"),
            emoji("🧭", "compass navigation"),
            emoji("🕶️", "sunglasses shades"),
            emoji("👓", "glasses spectacles"),
            emoji("🧸", "teddy bear toy"),
            emoji("🔔", "bell notification"),
            emoji("✅", "check mark button yes done"),
            emoji("❌", "cross mark no wrong"),
            emoji("⚠️", "warning caution"),
            emoji("🚫", "prohibited no entry"),
            emoji("❓", "question mark help"),
            emoji("❗", "exclamation important"),
            emoji("💤", "zzz sleeping"),
            emoji("🎵", "musical note"),
            emoji("🎶", "musical notes"),
            emoji("📢", "loudspeaker announcement"),
            emoji("🔊", "speaker volume loud"),
            emoji("🔇", "muted speaker silent"),
        ]),
    ]

    static var count: Int {
        let loaded = records()
        return loaded.isEmpty ? fallbackSections.reduce(0) { $0 + $1.items.count } : loaded.count
    }

    /// Items for a query, in the dataset's own (CLDR) order. An empty query
    /// returns everything: the pane sections it, the palette's flat list is what
    /// the arrow keys walk.
    static func search(_ query: String, tone: EmojiTone = .selected) -> [EmojiItem] {
        let items = sections(for: tone).flatMap(\.items)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter { $0.matches(trimmed) }
    }

    // MARK: Dataset-backed catalog
    //
    // Coverage and tone support come from Unicode's emoji-test.txt (see
    // EmojiDataset). The hand-written list right above is kept only as the
    // shown-if-unreadable fallback, so a stripped resource degrades to a small
    // picker instead of an empty one, and the log says why.

    private static let cacheLock = NSLock()
    private static var loadedRecords: [EmojiRecord]?
    private static var builtSections: [EmojiTone: [Section]] = [:]

    private static func records() -> [EmojiRecord] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let loadedRecords { return loadedRecords }
        let loaded = EmojiDataset.bundledText().map(EmojiDataset.parse) ?? []
        if loaded.isEmpty {
            AppLog.append("emoji dataset unreadable — using the built-in fallback catalog")
        }
        loadedRecords = loaded
        return loaded
    }

    static var sections: [Section] { sections(for: .selected) }

    /// Sections for one tone, built once per tone and then reused: the grid
    /// re-renders on every keystroke, and re-parsing 3,700 records there would
    /// be the jank the audit warns about.
    static func sections(for tone: EmojiTone) -> [Section] {
        let records = records()
        guard !records.isEmpty else { return fallbackSections }

        cacheLock.lock()
        if let cached = builtSections[tone] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let built = buildSections(from: records, tone: tone)
        cacheLock.lock()
        builtSections[tone] = built
        cacheLock.unlock()
        return built
    }

    private static func buildSections(from records: [EmojiRecord], tone: EmojiTone) -> [Section] {
        var groupOrder: [String] = []
        var grouped: [String: [EmojiItem]] = [:]
        for record in records {
            if grouped[record.group] == nil { groupOrder.append(record.group) }
            let toned = EmojiDataset.char(for: record, tone: tone)
            let name = pageLabel(for: record, tone: tone)
            grouped[record.group, default: []].append(
                EmojiItem(char: toned,
                          keywords: EmojiDataset.keywords(for: record.name),
                          displayName: name,
                          codepoints: record.codepoints,
                          toneable: record.toneable))
        }
        return groupOrder.map { group in
            let presentation = EmojiDataset.groupPresentation(group)
            return Section(title: presentation.title,
                           icon: presentation.icon,
                           items: grouped[group] ?? [])
        }
    }

    /// What the tooltip and VoiceOver say: the Unicode name, plus the tone when
    /// the pick actually carries one (so a screen reader never reads a toned
    /// hand as the plain one).
    private static func pageLabel(for record: EmojiRecord, tone: EmojiTone) -> String {
        guard record.toneable, tone != .none else { return record.name }
        return "\(record.name), \(tone.label.lowercased()) skin tone"
    }
}

// MARK: - Emoji Picker Pane

/// Searchable emoji grid used by the popover (compact, own search field) and
/// by the command palette (driven by the palette's search bar).
struct EmojiPickerPane: View {
    @ObservedObject var utilities: Utilities
    var onPick: (String) -> Void
    var externalSearch: Binding<String>? = nil
    var compact: Bool = false
    /// Keyboard-selected char (palette arrows + Enter). Ring highlight only;
    /// mouse/touch picking is unchanged. Nil in the popover.
    var highlightedChar: String? = nil

    @State private var localSearch = ""
    @State private var copiedChar: String?
    @State private var clearTask: DispatchWorkItem?
    /// Skin tone applied to tone-capable emoji in the grid and on pick.
    /// Persisted (EmojiTone.selected), so the popover, the palette and the
    /// next launch all agree.
    @State private var tone: EmojiTone = .selected
    /// Recents + favorites, loaded once per appear, written back on every
    /// pick/favorite (C6: wires the dead EmojiStore engine to the pane).
    @State private var store = EmojiStore()

    private var query: String {
        (externalSearch?.wrappedValue ?? localSearch)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Search hits ordered by the store (favorites, use count, name).
    /// Empty query shows sections with ranked items inside (recents row
    /// below covers the MRU surface separately).
    private var matched: [EmojiItem] {
        EmojiStore.rank(items: EmojiCatalog.search(query, tone: tone),
                        char: \.char, name: \.name, store: store)
    }

    private var toneSections: [EmojiCatalog.Section] { EmojiCatalog.sections(for: tone) }

    private var showsOwnSearch: Bool { externalSearch == nil }

    var body: some View {
        VStack(spacing: 0) {
            if showsOwnSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(compact ? UXFont.micro() : UXFont.caption())
                        .foregroundColor(.secondary)
                    TextField("Search emoji...", text: $localSearch)
                        .textFieldStyle(.plain)
                        .font(compact ? UXFont.paneBody() : UXFont.body())
                    if !localSearch.isEmpty {
                        Button(action: { localSearch = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(UXFont.caption())
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.adaptiveCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .strokeBorder(UXColors.adaptiveBorder, lineWidth: 1)
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            toneRow
            if matched.isEmpty {
                EmptyStateView(icon: "face.dashed",
                               title: "No emoji match “\(query)”")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: compact ? 6 : 10) {
                        // Recents row (MRU): most-used first, hidden while
                        // searching (search already ranks by usage).
                        if query.isEmpty, !store.recents.isEmpty {
                            recentsRow
                        }
                        if query.isEmpty {
                            ForEach(toneSections) { section in
                                emojiSection(section)
                            }
                        } else {
                            emojiGrid(matched, showSectionHeader: false)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
        }
        .onAppear { store = EmojiStore.load() }
    }

    /// Skin-tone picker: the plain hand plus the five Unicode modifiers, each
    /// drawn as the real glyph so the choice is visual. Only tone-capable emoji
    /// change under it (the dataset knows which ones those are); everything
    /// else keeps its own glyph, which is what the tooltip names.
    private var toneRow: some View {
        HStack(spacing: compact ? 3 : 5) {
            Text("Tone")
                .font(UXType.micro(utilities.textScaleFactor))
                .foregroundColor(.secondary)
            ForEach(EmojiTone.allCases) { option in
                Button {
                    tone = option
                    EmojiTone.selected = option
                } label: {
                    Text(option.preview)
                        .font(.system(size: compact ? 14 : 16))
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                .fill(tone == option ? UXColors.ember.opacity(0.18) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: UXRadius.sm)
                                .strokeBorder(tone == option ? UXColors.ember : UXColors.adaptiveBorder,
                                              lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(option.label) skin tone")
                .accessibilityLabel("\(option.label) skin tone")
                .accessibilityAddTraits(tone == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    /// Horizontal MRU strip: recent picks (+ favorites pinned first),
    /// tap re-picks, long-press (context menu) toggles favorite. Starred
    /// items carry a star badge so the pin reads at a glance.
    private var recentsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(UXFont.micro())
                    .foregroundColor(.secondary)
                Text("Recent")
                    .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                    .foregroundColor(.secondary)
            }
            .padding(.top, compact ? 2 : 6)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compact ? 2 : 4) {
                    ForEach(recentItems, id: \.self) { char in
                        recentCell(char)
                    }
                }
            }
        }
    }

    /// Recents ordered with favorites pinned first (same rule as search).
    private var recentItems: [String] {
        let recents = store.recents
        return recents.sorted {
            let lf = store.favorites.contains($0), rf = store.favorites.contains($1)
            if lf != rf { return lf }
            return recents.firstIndex(of: $0) ?? 0 < recents.firstIndex(of: $1) ?? 0
        }
    }

    private func recentCell(_ char: String) -> some View {
        let size: CGFloat = compact ? 28 : 34
        let isFavorite = store.favorites.contains(char)
        return Button(action: {
            recordPick(char)
            flashCopiedChar(char)
            onPick(char)
        }) {
            ZStack(alignment: .topTrailing) {
                Text(char)
                    .font(.system(size: compact ? 17 : 20))
                    .frame(width: size, height: size)
                if copiedChar == char {
                    Image(systemName: "checkmark.circle.fill")
                        .font(UXFont.paneBody())
                        .foregroundColor(UXColors.accentSuccess)
                        .transition(.scale.combined(with: .opacity))
                }
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(UXFont.microLabel())
                        .foregroundColor(UXColors.ember)
                        .accessibilityHidden(true)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(copiedChar == char ? UXColors.accentSuccess.opacity(0.15) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(UXPressEffect())
        .animation(UXAnimation.snappy, value: copiedChar == char)
        .help(isFavorite ? "Favorite, activate context menu to unpin" : "Pick, activate context menu to favorite")
        .accessibilityLabel("\(char)\(isFavorite ? ", favorite" : "")")
        .contextMenu {
            Button(isFavorite ? "Unfavorite" : "Favorite") {
                store.toggleFavorite(char)
                store.save()
            }
        }
    }

    /// Records a pick in the store + persists (recents MRU, use counts for
    /// search ranking). Single funnel: grid cells + recents + keyboard all
    /// route here.
    private func recordPick(_ char: String) {
        store.picked(char)
        store.save()
    }

    @ViewBuilder
    private func emojiSection(_ section: EmojiCatalog.Section) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: section.icon)
                    .font(UXFont.micro())
                    .foregroundColor(.secondary)
                Text(section.title)
                    .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                    .foregroundColor(.secondary)
            }
            .padding(.top, compact ? 2 : 6)
            emojiGrid(section.items, showSectionHeader: true)
        }
    }

    private func emojiGrid(_ items: [EmojiItem], showSectionHeader: Bool) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: compact ? 2 : 4), count: compact ? 8 : 10)
        return LazyVGrid(columns: columns, spacing: compact ? 2 : 4) {
            ForEach(items) { item in
                emojiCell(item)
            }
        }
    }

    private func emojiCell(_ item: EmojiItem) -> some View {
        let size: CGFloat = compact ? 28 : 34
        let isCopied = copiedChar == item.char
        let isHighlighted = highlightedChar == item.char
        let isFavorite = store.favorites.contains(item.char)
        return Button(action: {
            recordPick(item.char)
            flashCopiedChar(item.char)
            onPick(item.char)
        }) {
            ZStack {
                Text(item.char)
                    .font(.system(size: compact ? 17 : 20))
                    .frame(width: size, height: size)
                if isCopied {
                    Image(systemName: "checkmark.circle.fill")
                        .font(UXFont.paneBody())
                        .foregroundColor(UXColors.accentSuccess)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(isCopied ? UXColors.accentSuccess.opacity(0.15) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .strokeBorder(isHighlighted ? UXColors.ember : Color.clear, lineWidth: 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(UXPressEffect())
        .help("\(item.name)\(isFavorite ? ", favorite" : "")")
        .accessibilityLabel("\(item.name)\(isFavorite ? ", favorite" : "")")
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .animation(UXAnimation.snappy, value: isCopied)
        .contextMenu {
            Button(isFavorite ? "Unfavorite" : "Favorite") {
                store.toggleFavorite(item.char)
                store.save()
            }
            // The character is only one of the four things people need from
            // an emoji reference: the codepoint goes into code, the name into
            // an issue, the shortcode into a commit or a chat. All three are
            // transient copies (addToHistory: false) so a reference lookup does
            // not fill clipboard history.
            Divider()
            Button("Copy Emoji") { copyFromCell(item.char, acknowledging: item.char) }
            Button("Copy Shortcode") {
                copyFromCell(EmojiDataset.shortcode(for: item.name), acknowledging: item.char)
            }
            let codepoints = EmojiDataset.codepointLabel(for: item.char)
            if !codepoints.isEmpty {
                Button("Copy \\(codepoints)") { copyFromCell(codepoints, acknowledging: item.char) }
            }
            Button("Copy Name") { copyFromCell(item.name, acknowledging: item.char) }
        }
    }

    /// A context-menu copy: pasteboard only, no pick, no dismissal (the row's
    /// own action is what advances the flow). The acknowledgement reuses the
    /// cell checkmark, keyed on the emoji, so it reads the same whichever form
    /// was copied.
    /// Same simple copied flash as a clipboard pick, set before the
    /// pick dismisses so copy-only and blocked picks actually show it.
    private func flashCopiedChar(_ char: String) {
        withAnimation(UXAnimation.snappy) { copiedChar = char }
        clearTask?.cancel()
        let task = DispatchWorkItem {
            if copiedChar == char { copiedChar = nil }
        }
        clearTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: task)
    }

    private func copyFromCell(_ text: String, acknowledging emoji: String) {
        guard !text.isEmpty else { return }
        utilities.copyToClipboard(text, addToHistory: false)
        flashCopiedChar(emoji)
    }
}

// MARK: - Dev Tools

// Shared by the engine files (UnicodeEngine, TableFormatEngine,
// TotpEngine, FileHashEngine): same honest-error vocabulary.
enum DevToolsError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

struct DevTool: Identifiable {
    let id: String
    let icon: String
    let title: String
    let subtitle: String
    let run: (String) throws -> String
}

/// Session-only store for the JSON Diff toggles in the tool row (the
/// registry closures are static, so the toggles live here, not in the
/// tool definition). Defaults match JsonDiffEngine.Options().
enum DiffOptionsStore {
    static var ignoreArrayOrder = false
    static var numericTolerance: Double = 0

    static var current: JsonDiffEngine.Options {
        JsonDiffEngine.Options(ignoreArrayOrder: ignoreArrayOrder,
                               numericTolerance: numericTolerance)
    }
}

enum DevTools {
    static let tools: [DevTool] = [
        DevTool(id: "json_format", icon: "curlybraces", title: "Format JSON",
                subtitle: "Pretty-print and validate JSON") { input in
            try jsonString(input, pretty: true)
        },
        DevTool(id: "json_minify", icon: "arrow.down.and.line.horizontal.and.arrow.up", title: "Minify JSON",
                subtitle: "Remove whitespace") { input in
            try jsonString(input, pretty: false)
        },
        DevTool(id: "base64_encode", icon: "lock.doc", title: "Base64 Encode",
                subtitle: "UTF-8 to Base64") { input in
            input.data(using: .utf8)!.base64EncodedString()
        },
        DevTool(id: "base64_decode", icon: "doc.lock", title: "Base64 Decode",
                subtitle: "Base64 to UTF-8 text") { input in
            guard let data = Data(base64Encoded: input) else {
                throw DevToolsError.message("Invalid Base64 input")
            }
            guard let decoded = String(data: data, encoding: .utf8) else {
                throw DevToolsError.message("Decoded data is not valid UTF-8 text")
            }
            return decoded
        },
        DevTool(id: "url_encode", icon: "link", title: "URL Encode",
                subtitle: "Percent-encode query text") { input in
            guard let encoded = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
                throw DevToolsError.message("Could not URL-encode input")
            }
            return encoded
        },
        DevTool(id: "url_decode", icon: "link.badge.plus", title: "URL Decode",
                subtitle: "Decode percent-escapes") { input in
            guard let decoded = input.removingPercentEncoding else {
                throw DevToolsError.message("Could not URL-decode input")
            }
            return decoded
        },
        DevTool(id: "uppercase", icon: "textformat.abc", title: "UPPERCASE",
                subtitle: "Convert to uppercase") { input in
            input.uppercased()
        },
        DevTool(id: "lowercase", icon: "textformat.abc", title: "lowercase",
                subtitle: "Convert to lowercase") { input in
            input.lowercased()
        },
        DevTool(id: "title_case", icon: "textformat", title: "Title Case",
                subtitle: "Capitalize each word") { input in
            input.components(separatedBy: " ").map { word in
                word.prefix(1).uppercased() + word.dropFirst()
            }.joined(separator: " ")
        },
        DevTool(id: "collapse", icon: "text.justify", title: "Trim & Collapse",
                subtitle: "Trim edges, collapse repeated whitespace") { input in
            input.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        },
        DevTool(id: "count", icon: "number", title: "Count",
                subtitle: "Characters, words, and lines") { input in
            let chars = input.count
            let words = input.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
            let lines = input.split(whereSeparator: \.isNewline).count
            return "\(chars) characters\n\(words) words\n\(lines) lines"
        },
        DevTool(id: "md5", icon: "number.square", title: "MD5",
                subtitle: "MD5 hash (hex)") { input in
            hex(Insecure.MD5.hash(data: Data(input.utf8)))
        },
        DevTool(id: "sha1", icon: "number.square", title: "SHA-1",
                subtitle: "SHA-1 hash (hex)") { input in
            hex(Insecure.SHA1.hash(data: Data(input.utf8)))
        },
        DevTool(id: "sha256", icon: "number.square", title: "SHA-256",
                subtitle: "SHA-256 hash (hex)") { input in
            hex(SHA256.hash(data: Data(input.utf8)))
        },
        DevTool(id: "timestamp", icon: "clock.arrow.circlepath", title: "Unix Timestamp",
                subtitle: "Convert between epoch seconds and date") { input in
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if let epoch = Double(trimmed) {
                let date = Date(timeIntervalSince1970: epoch)
                return isoFormatter.string(from: date)
            }
            if let date = isoFormatter.date(from: trimmed) {
                return "\(Int(date.timeIntervalSince1970))"
            }
            // The documented example (no millis) used to throw: accept plain
            // internet datetimes too, plus a local-datetime fallback.
            if let date = isoFormatterNoMillis.date(from: trimmed) {
                return "\(Int(date.timeIntervalSince1970))"
            }
            let localFallback = DateFormatter()
            localFallback.dateFormat = "yyyy-MM-dd HH:mm:ss"
            if let date = localFallback.date(from: trimmed) {
                return "\(Int(date.timeIntervalSince1970))"
            }
            throw DevToolsError.message("Enter epoch seconds or an ISO date (2026-09-04T10:00:00Z)")
        },
        DevTool(id: "password", icon: "key.fill", title: "Random Password",
                subtitle: "Generate offline (input: length 8-128, default 20; add nosym)") { input in
            try generatePassword(options: input)
        },
        DevTool(id: "uuid4", icon: "number.square", title: "UUID v4",
                subtitle: "Random UUID, lowercase") { _ in
            UUID().uuidString.lowercased()
        },
        DevTool(id: "uuid7", icon: "number.square", title: "UUID v7",
                subtitle: "Time-ordered UUID (input ignored)") { _ in
            uuidV7()
        },
        DevTool(id: "cron", icon: "clock.badge", title: "Cron Explainer",
                subtitle: "5-field cron → plain English") { input in
            try explainCron(input)
        },
        DevTool(id: "diff", icon: "plus.forwardslash.minus", title: "Diff Texts",
                subtitle: "A \\n---\\n B → unified word diff") { input in
            try diffTexts(input)
        },
        DevTool(id: "json_path", icon: "point.topleft.down.curvedto.point.bottomright.up", title: "JSON Query",
                subtitle: "QUERY \\n---\\n JSON ($.a[0], $..key, *)") { input in
            let (query, json) = try JsonPathEngine.splitToolInput(input)
            let root = try JsonPathEngine.parse(json)
            let hits = try JsonPathEngine.query(root, query)
            guard !hits.isEmpty else { return "No matches" }
            return hits.map { "\($0.path): \($0.preview)" }.joined(separator: "\n")
        },
        DevTool(id: "json_diff", icon: "arrow.triangle.branch", title: "JSON Diff",
                subtitle: "A \\n---\\n B → semantic diff (order-free)") { input in
            let (aText, bText) = try JsonDiffEngine.splitToolInput(input)
            let a = try JsonDiffEngine.parse(aText)
            let b = try JsonDiffEngine.parse(bText)
            return JsonDiffEngine.render(JsonDiffEngine.diff(
                a: a, b: b, options: DiffOptionsStore.current))
        },
        DevTool(id: "jwt_decode", icon: "ticket", title: "Decode JWT",
                subtitle: "Header/payload/expiry (never verified)") { input in
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw DevToolsError.message("Paste a JWT (header.payload.signature)")
            }
            return JwtDecodeEngine.render(try JwtDecodeEngine.decode(trimmed))
        },
        DevTool(id: "regex", icon: "magnifyingglass", title: "Regex Tester",
                subtitle: "PATTERN \\n---\\n TEXT → matches + groups") { input in
            let (pattern, text) = try RegexPreviewEngine.splitToolInput(input)
            return RegexPreviewEngine.render(try RegexPreviewEngine.match(pattern: pattern, text: text))
        },
        DevTool(id: "unicode_inspect", icon: "character", title: "Unicode Inspector",
                subtitle: "Code points, names, escapes, hidden chars") { input in
            try UnicodeEngine.inspect(input)
        },
        DevTool(id: "csv_to_json", icon: "tablecells", title: "CSV to JSON",
                subtitle: "Header row becomes keys") { input in
            try TableFormatEngine.csvToJSON(input)
        },
        DevTool(id: "json_to_csv", icon: "tablecells.fill", title: "JSON to CSV",
                subtitle: "Array of objects to rows") { input in
            try TableFormatEngine.jsonToCSV(input)
        },
        DevTool(id: "markdown_table", icon: "table", title: "Markdown Table",
                subtitle: "CSV or TSV to a padded table") { input in
            try TableFormatEngine.markdownTable(input)
        },
        DevTool(id: "xml_format", icon: "chevron.left.forwardslash.chevron.right", title: "Format XML",
                subtitle: "Pretty-print XML") { input in
            try TableFormatEngine.formatXML(input)
        },
        DevTool(id: "yaml_to_json", icon: "doc.text", title: "YAML to JSON",
                subtitle: "Mapping or sequence to JSON") { input in
            try TableFormatEngine.yamlToJSON(input)
        },
        DevTool(id: "json_to_yaml", icon: "doc.text.fill", title: "JSON to YAML",
                subtitle: "JSON to YAML via libYAML") { input in
            try TableFormatEngine.jsonToYAML(input)
        },
        DevTool(id: "file_hash", icon: "lock.shield", title: "Hash File",
                subtitle: "SHA-256, SHA-1, MD5 of a pasted file path") { input in
            try FileHashEngine.renderPath(input)
        },
        DevTool(id: "totp", icon: "timer", title: "TOTP Code",
                subtitle: "Base32 secret or otpauth URI → current code") { input in
            try TotpEngine.renderCurrent(input)
        },
    ]

    // MARK: - Diff (line LCS + inline word refinement)

    /// Unified diff of A vs B (split on the first lone `---` line). Changed
    /// line pairs render inline word diffs ([-old-] / {+new+}); pure
    /// add/remove lines keep classic +/- prefixes.
    private static func diffTexts(_ input: String) throws -> String {
        let separator = "\n---\n"
        guard let range = input.range(of: separator) else {
            throw DevToolsError.message("Put A and B on either side of a --- line")
        }
        let a = String(input[..<range.lowerBound]).components(separatedBy: "\n")
        let b = String(input[range.upperBound...]).components(separatedBy: "\n")
        if a.allSatisfy(\.isEmpty) || b.allSatisfy(\.isEmpty) {
            throw DevToolsError.message("Both sides need at least one line")
        }
        // LCS table over lines.
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j]
                    ? table[i + 1][j + 1] + 1
                    : max(table[i + 1][j], table[i][j + 1])
            }
        }
        // Walk back into opcodes, pairing adjacent del+add as changes.
        enum Op { case same(String), del(String), add(String) }
        var ops: [Op] = []
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] {
                ops.append(.same(a[i])); i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                ops.append(.del(a[i])); i += 1
            } else {
                ops.append(.add(b[j])); j += 1
            }
        }
        while i < a.count { ops.append(.del(a[i])); i += 1 }
        while j < b.count { ops.append(.add(b[j])); j += 1 }

        // Render: fold del-run immediately followed by add-run into changes.
        var out: [String] = []
        var k = 0
        while k < ops.count {
            if case .same(let line) = ops[k] {
                out.append("  " + line); k += 1
                continue
            }
            var dels: [String] = [], adds: [String] = []
            while k < ops.count, case .del(let line) = ops[k] { dels.append(line); k += 1 }
            while k < ops.count, case .add(let line) = ops[k] { adds.append(line); k += 1 }
            for (d, ins) in zip(dels, adds) {
                out.append("~ " + wordDiff(old: d, new: ins))
            }
            for d in dels.dropFirst(adds.count) { out.append("- " + d) }
            for ins in adds.dropFirst(dels.count) { out.append("+ " + ins) }
        }
        return out.joined(separator: "\n")
    }

    /// Inline word diff: common prefix/suffix factored out, middle wrapped.
    private static func wordDiff(old: String, new: String) -> String {
        let ow = old.components(separatedBy: " "), nw = new.components(separatedBy: " ")
        var prefix = 0
        while prefix < ow.count && prefix < nw.count && ow[prefix] == nw[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < ow.count - prefix && suffix < nw.count - prefix
                && ow[ow.count - 1 - suffix] == nw[nw.count - 1 - suffix] { suffix += 1 }
        let kept = ow.prefix(prefix).joined(separator: " ")
        let keptTail = suffix > 0 ? " " + ow.suffix(suffix).joined(separator: " ") : ""
        let gone = ow.dropFirst(prefix).dropLast(suffix).joined(separator: " ")
        let came = nw.dropFirst(prefix).dropLast(suffix).joined(separator: " ")
        var parts: [String] = []
        if !kept.isEmpty { parts.append(kept) }
        if !gone.isEmpty { parts.append("[-" + gone + "-]") }
        if !came.isEmpty { parts.append("{+" + came + "+}") }
        let tail = keptTail.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts.joined(separator: " ")
    }

    // MARK: - Generators (offline; generate → copy → forget, never stored)

    /// CSPRNG bytes via Security framework, never accept
    /// SystemRandomNumberGenerator for secrets.
    private static func secureBytes(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw DevToolsError.message("System RNG failed, try again")
        }
        return bytes
    }

    private static func generatePassword(options input: String) throws -> String {
        let parts = input.lowercased().components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        var length = 20
        var symbols = true
        for part in parts {
            if part == "nosym" || part == "nosymbols" {
                symbols = false
            } else if let n = Int(part) {
                length = n
            }
        }
        guard (8...128).contains(length) else {
            throw DevToolsError.message("Length must be 8-128")
        }
        let letters = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789")
        let syms = Array("!@#$%^&*()-_=+[]{};:,.<>?")
        let alphabet = letters + (symbols ? syms : [])
        let bytes = try secureBytes(length)
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    /// UUID v7 (RFC 9562): 48-bit unix_ms + ver 0111 + rand, time-ordered,
    /// DB-friendly. Node bits from the CSPRNG.
    private static func uuidV7() -> String {
        let ms = UInt64(Date().timeIntervalSince1970 * 1000)
        let rand = (try? secureBytes(10)) ?? (0..<10).map { _ in UInt8.random(in: 0...255) }
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<6 { bytes[i] = UInt8((ms >> (8 * (5 - i))) & 0xFF) }
        bytes[6] = 0x70 | (rand[0] & 0x0F)
        bytes[7] = rand[1]
        bytes[8] = 0x80 | (rand[2] & 0x3F)
        for i in 3..<10 { bytes[6 + i] = rand[i] }
        let h = bytes.map { String(format: "%02x", $0) }.joined()
        func g(_ s: String.Index, _ e: String.Index) -> String { String(h[s..<e]) }
        let i0 = h.startIndex, i8 = h.index(i0, offsetBy: 8), i12 = h.index(i0, offsetBy: 12)
        let i16 = h.index(i0, offsetBy: 16), i20 = h.index(i0, offsetBy: 20)
        return "\(g(i0, i8))-\(g(i8, i12))-\(g(i12, i16))-\(g(i16, i20))-\(g(i20, h.endIndex))"
    }

    // MARK: - Cron explainer (5-field standard: minute hour dom month dow)

    private static let cronMonths = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                     "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
    private static let cronDays = ["sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6]

    private static func explainCron(_ input: String) throws -> String {
        let fields = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard fields.count == 5 else {
            throw DevToolsError.message("Need 5 fields: minute hour day month weekday")
        }
        func parse(_ field: String, min: Int, max: Int, names: [String: Int]? = nil) throws -> String {
            var f = field.lowercased()
            if let names {
                for (name, value) in names { f = f.replacingOccurrences(of: name, with: "\(value)") }
            }
            if f == "*" { return "every" }
            if f.hasPrefix("*/"), let step = Int(f.dropFirst(2)), step > 0 {
                return "every \(step)"
            }
            let parts = f.components(separatedBy: ",")
            var values: [Int] = []
            for part in parts {
                if part.contains("/") {
                    let pair = part.components(separatedBy: "/")
                    guard pair.count == 2, let step = Int(pair[1]), step > 0 else {
                        throw DevToolsError.message("Can't parse '\(field)'")
                    }
                    let bounds = pair[0] == "*" ? (min, max) : try cronRange(pair[0], min: min, max: max)
                    values += stride(from: bounds.0, through: bounds.1, by: step)
                } else if part.contains("-") {
                    let bounds = try cronRange(part, min: min, max: max)
                    values += bounds.0...bounds.1
                } else if part == "*" {
                    values += min...max
                } else if let v = Int(part), (min...max).contains(v) {
                    values.append(v)
                } else {
                    throw DevToolsError.message("Can't parse '\(field)' (range \(min)-\(max))")
                }
            }
            let unique = Array(Set(values)).sorted()
            if unique.count == max - min + 1 { return "every" }
            return unique.map(String.init).joined(separator: ", ")
        }
        let minute = try parse(fields[0], min: 0, max: 59)
        let hour = try parse(fields[1], min: 0, max: 23)
        let dom = try parse(fields[2], min: 1, max: 31)
        let month = try parse(fields[3], min: 1, max: 12, names: cronMonths)
        let dow = try parse(fields[4], min: 0, max: 7, names: cronDays)
        let months = month == "every" ? "" : " in \(monthNameList(month))"
        let days: String
        if dom == "every" && dow == "every" {
            days = "every day"
        } else if dom != "every" && dow == "every" {
            days = "on day \(dom) of the month"
        } else if dom == "every" {
            days = "on \(dowNameList(dow))"
        } else {
            days = "on day \(dom) or \(dowNameList(dow))"
        }
        let time: String
        if minute == "every" && hour == "every" {
            time = "every minute"
        } else if hour == "every" {
            // "*/15 * * * *" reads as minutes, not "every hour at…".
            if minute.hasPrefix("every "), let n = Int(minute.dropFirst(6)), n >= 1 {
                time = n == 1 ? "every minute" : "every \(n) minutes"
            } else {
                time = "every hour at minute \(minute)"
            }
        } else if minute == "every" {
            time = "every minute past hour \(hour)"
        } else if let h = Int(hour), let m = Int(minute) {
            time = String(format: "at %02d:%02d", h, m)
        } else {
            time = "at minutes \(minute) past hours \(hour)"
        }
        return (time + " " + days + months).trimmingCharacters(in: .whitespaces)
    }

    private static func cronRange(_ part: String, min: Int, max: Int) throws -> (Int, Int) {
        let bounds = part.components(separatedBy: "-")
        guard bounds.count == 2, let lo = Int(bounds[0]), let hi = Int(bounds[1]),
              (min...max).contains(lo), (min...max).contains(hi), lo <= hi else {
            throw DevToolsError.message("Can't parse range '\(part)'")
        }
        return (lo, hi)
    }

    private static func monthNameList(_ csv: String) -> String {
        let names = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                     "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return csv.components(separatedBy: ", ").compactMap { Int($0).flatMap { names.indices.contains($0) ? names[$0] : nil } }.joined(separator: ", ")
    }

    private static func dowNameList(_ csv: String) -> String {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return csv.components(separatedBy: ", ").compactMap { Int($0).map { names[$0 % 7] } }.joined(separator: ", ")
    }

    private static func jsonString(_ input: String, pretty: Bool) throws -> String {
        guard let data = input.data(using: .utf8) else {
            throw DevToolsError.message("Could not read input as UTF-8")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw DevToolsError.message("Invalid JSON: \(error.localizedDescription)")
        }
        let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : []
        let output = try JSONSerialization.data(withJSONObject: object, options: options)
        guard let string = String(data: output, encoding: .utf8) else {
            throw DevToolsError.message("Could not serialize JSON")
        }
        return string
    }

    private static func hex<D: Digest>(_ digest: D) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Same shape without millis (the common hand-typed form).
    private static let isoFormatterNoMillis: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// Text transformation tool for the clipboard or typed input.
struct DevToolsPane: View {
    @ObservedObject var utilities: Utilities
    var compact: Bool = false
    /// Palette Enter-key trigger (runs the first *visible* tool on the
    /// current input, filtered by the tool search when present).
    /// Popover passes nil.
    var primaryActionToken: Binding<Int>? = nil
    /// Prefill seed (palette search query). Applied once on appear when the
    /// input is still empty, the typed-to-find-DevTools query is otherwise
    /// lost on pane switch.
    var initialInput: String? = nil

    @State private var input = ""
    @State private var toolFilter = ""
    @State private var results: [String: String] = [:]
    @State private var errors: [String: String] = [:]
    @State private var latestOutput: String?
    @State private var copiedResult: String?
    @State private var clearTask: DispatchWorkItem?
    @State private var didPrefill = false
    /// JSON Diff toggles (session-only): mirrored into DiffOptionsStore on
    /// change so the static registry closure reads them at run time.
    @State private var jsonDiffIgnoreOrder = DiffOptionsStore.ignoreArrayOrder
    @State private var jsonDiffTolerance = DiffOptionsStore.numericTolerance

    /// Chain steps (`base64_decode | json_format`), session-only.
    @State private var chainSteps = ""
    @State private var chainError: String? = nil

    /// Tools matching the filter (title/subtitle/id). Empty filter = all.
    private var visibleTools: [DevTool] {
        let q = toolFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return DevTools.tools }
        return DevTools.tools.filter {
            $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) || $0.id.contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            // Input area
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Input")
                        .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("From Clipboard") {
                        // First *text* clip (image/file summaries are not
                        // transformable input).
                        input = utilities.clipboardHistory.first(where: { $0.payload == .text || $0.payload == .rtf })?.text ?? ""
                    }
                    .buttonStyle(PlainButtonStyle())
                    .font(compact ? UXFont.micro() : UXFont.caption())
                    .foregroundColor(UXColors.ember)
                    .disabled(!utilities.clipboardHistory.contains(where: { $0.payload == .text || $0.payload == .rtf }))
                    .help(utilities.clipboardHistory.isEmpty ? "Copy something first" : "Fill input from the latest text clip")
                    if !input.isEmpty {
                        Button("Clear") {
                            input = ""
                            results = [:]
                            errors = [:]
                        }
                        .buttonStyle(PlainButtonStyle())
                        .font(compact ? UXFont.micro() : UXFont.caption())
                        .foregroundColor(.secondary)
                    }
                }
                TextField("Paste or type text to transform...", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(compact ? UXFont.caption() : UXFont.paneBody())
                    .lineLimit(compact ? 2...3 : 2...5)
                    .paneField()
                    .onChange(of: input) { _ in
                        results = [:]
                        errors = [:]
                        latestOutput = nil
                        copiedResult = nil
                    }
            }

            // Tool rows
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(UXFont.micro())
                    .foregroundColor(.secondary)
                TextField("Filter tools…", text: $toolFilter)
                    .textFieldStyle(.plain)
                    .font(compact ? UXFont.micro() : UXFont.caption())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: UXRadius.sm)
                    .fill(UXColors.surfaceOverlay)
            )
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(visibleTools) { tool in
                        toolRow(tool)
                    }
                    if visibleTools.isEmpty {
                        Text("No tools match “\(toolFilter)”")
                            .font(compact ? UXFont.micro() : UXFont.caption())
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    }
                }
            }

            // Chain: pipe the input through `a | b | c` tool ids in order
            // (the PipelineRunner engine finally has a UI). Unknown ids and
            // step failures refuse with the step index, never partial output.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(UXFont.micro())
                        .foregroundColor(.secondary)
                    TextField("Chain: base64_decode | json_format", text: $chainSteps)
                        .textFieldStyle(.plain)
                        .font(compact ? UXFont.shortcut() : UXFont.mono())
                        .onChange(of: chainSteps) { _ in chainError = nil }
                    Button("Run chain") { runChain() }
                        .buttonStyle(.plain)
                        .font(compact ? UXFont.microLabel() : UXFont.captionEmphasis())
                        .foregroundColor(UXColors.ember)
                        .frame(minHeight: 24)
                        .disabled(chainSteps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("Run the tool chain on the input")
                        .accessibilityHint("Steps separated by vertical bars")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.surfaceOverlay)
                )
                if let chainError {
                    Text(chainError)
                        .font(compact ? UXFont.micro() : UXFont.caption())
                        .foregroundColor(UXStatus.danger)
                        .padding(.horizontal, 8)
                        .accessibilityLabel("Chain error: \(chainError)")
                }
            }

            // Result
            if let output = latestOutput {
                resultCard(output)
            }
        }
        .onAppear {
            // Send-to drafts land here on navigation (the caller jumps the
            // pane after routing): consumed once, then cleared so a later
            // open doesn't resurrect stale text. A palette-query seed loses
            // to an explicit send, never the reverse.
            if !utilities.devToolsDraftText.isEmpty,
               !utilities.devToolsDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                input = utilities.devToolsDraftText
                utilities.devToolsDraftText = ""
            } else if !didPrefill, input.isEmpty,
               let seed = initialInput?.trimmingCharacters(in: .whitespacesAndNewlines),
               !seed.isEmpty {
                input = seed
            }
            didPrefill = true
        }
        .onChange(of: primaryActionToken?.wrappedValue ?? -1) { _ in
            // Palette ↩ primary: first *visible* tool (respects the filter),
            // which reports its own per-tool error on empty input.
            if primaryActionToken != nil, let first = visibleTools.first {
                run(first)
            }
        }
    }

    private func toolRow(_ tool: DevTool) -> some View {
        let result = results[tool.id]
        let error = errors[tool.id]
        return VStack(alignment: .leading, spacing: 4) {
            Button(action: {
                run(tool)
            }) {
                HStack(spacing: 8) {
                    Image(systemName: tool.icon)
                        .font(compact ? UXFont.micro() : UXFont.paneBody())
                        .foregroundColor(.secondary)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.title)
                            .font(UXFont.paneBody())
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(tool.subtitle)
                            .font(UXFont.micro())
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if error != nil {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(UXFont.paneBody())
                            .foregroundColor(UXStatus.danger)
                    } else if result != nil {
                        Image(systemName: "checkmark.circle.fill")
                            .font(UXFont.paneBody())
                            .foregroundColor(UXColors.accentSuccess)
                    } else if let suggestion = suggestedToolID, suggestion == tool.id {
                        // SmartDetect auto-suggest: the input looks like this
                        // tool's native shape (JSON pasted → Format JSON).
                        // Suggestion only, never auto-runs.
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                                .font(UXFont.micro())
                            Text("Suggested")
                                .font(UXFont.microLabel())
                        }
                        .foregroundColor(UXColors.ember)
                        .accessibilityLabel("Suggested for this input")
                    } else {
                        Image(systemName: "arrow.right")
                            .font(UXFont.microLabel())
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.adaptiveCard)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(UXPressEffect())
            .help(error ?? "Run \(tool.title) on the input")

            // Inline extras, rendered only for their own tool after a run
            // (or for JSON Query, which needs no run to show structure).
            if tool.id == "json_path" {
                jsonQueryExtras
            }
            if tool.id == "json_diff", result != nil || error != nil {
                jsonDiffExtras
            }
        }
    }

    /// SmartDetect suggestion for the current input, mapped to a DevTools
    /// registry id. Nil when quiet (empty input, prose, or no registry
    /// match). Suggestion only: run() is never called from here.
    private var suggestedToolID: String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let registry = Set(DevTools.tools.map(\.id))
        for hit in SmartDetectRouter.detect(trimmed) {
            // Direct registry hit (jwt_decode, timestamp, base64_decode…).
            if registry.contains(hit.toolID) { return hit.toolID }
            // Alias shapes SmartDetect names without a registry twin.
            switch hit.toolID {
            case "json_format": return registry.contains("json_format") ? "json_format" : nil
            case "baseConvert": return registry.contains("base_convert") ? "base_convert" : nil
            case "uuid": return registry.contains("uuid4") ? "uuid4" : nil
            case "colorPicker": return nil // color lives outside DevTools
            case "qrURL", "qrEmail": return nil // QR lives outside DevTools
            default: continue
            }
        }
        return nil
    }

    /// JSON Query extras: structure stats for the pasted JSON + Copy-as
    /// menu for the last hit of the current query. Stats parse leniently
    /// (shown even before Run); Copy-as needs a successful run.
    private var jsonQueryExtras: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let statsLine = jsonStatsLine {
                Text(statsLine)
                    .font(UXFont.shortcut())
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .accessibilityLabel("JSON structure: \(statsLine)")
            }
            if let hit = lastJsonHit {
                Menu("Copy as…") {
                    ForEach(JsonPathEngine.CopyKind.allCases, id: \.self) { kind in
                        Button(copyKindLabel(kind)) {
                            copyJsonAs(hit: hit, kind: kind)
                        }
                    }
                }
                .font(compact ? UXFont.micro() : UXFont.caption())
                .foregroundColor(UXColors.ember)
                .padding(.horizontal, 8)
                .help("Copy this value as path, jq, python, csv, types, or schema")
                .accessibilityLabel("Copy JSON value in another format")
            }
        }
    }

    /// JSON Diff extras: tolerance + ignore-array-order toggles. Stored as
    /// view state (session-only, like the input); the diff tool reads them
    /// at run time via the shared DiffOptions store above.
    private var jsonDiffExtras: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Ignore array order", isOn: $jsonDiffIgnoreOrder)
                .font(compact ? UXFont.micro() : UXFont.caption())
                .foregroundColor(.secondary)
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: jsonDiffIgnoreOrder) { DiffOptionsStore.ignoreArrayOrder = $0 }
            HStack(spacing: 6) {
                Text("Number tolerance")
                    .font(compact ? UXFont.micro() : UXFont.caption())
                    .foregroundColor(.secondary)
                TextField("0", value: $jsonDiffTolerance, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .font(compact ? UXFont.shortcut() : UXFont.mono())
                    .frame(width: 64)
                    .help("Floats within this distance count as equal")
                    .accessibilityLabel("Number tolerance for JSON diff")
                    .onChange(of: jsonDiffTolerance) { DiffOptionsStore.numericTolerance = max(0, $0) }
                Spacer()
            }
        }
        .padding(.horizontal, 8)
    }

    /// Stats line for the JSON half of the QUERY---JSON input (nil when the
    /// JSON half doesn't parse, the tool error already says so on Run).
    private var jsonStatsLine: String? {
        let parts = input.components(separatedBy: JsonPathEngine.separator)
        let jsonText = parts.count > 1 ? parts[1...].joined(separator: JsonPathEngine.separator) : input
        guard let data = jsonText.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else {
            return nil
        }
        let stats = JsonPathEngine.stats(root)
        return "depth \(stats.depth) · \(stats.totalKeys) keys · \(stats.arrayCount) arrays · types: \(stats.types.joined(separator: ", "))"
    }

    /// Last hit of the current query against the current input (nil unless
    /// the query parses and hits, Copy-as needs a concrete value + path).
    private var lastJsonHit: JsonHit? {
        let parts = input.components(separatedBy: JsonPathEngine.separator)
        guard parts.count > 1 else { return nil }
        let query = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonText = parts[1...].joined(separator: JsonPathEngine.separator)
        guard let root = try? JsonPathEngine.parse(jsonText),
              let hit = try? JsonPathEngine.query(root, query),
              let first = hit.first else { return nil }
        // Resolve the hit's value for Copy-as (preview alone is lossy).
        guard let value = try? JsonPathEngine.valueAt(root: root, path: first.path) else { return nil }
        return JsonHit(path: first.path, preview: first.preview, value: value)
    }

    private func copyKindLabel(_ kind: JsonPathEngine.CopyKind) -> String {
        switch kind {
        case .path: return "Path ($.a.b)"
        case .jq: return "jq filter"
        case .python: return "Python accessor"
        case .csv: return "CSV"
        case .typeScript: return "TypeScript interface"
        case .schema: return "JSON schema"
        }
    }

    private func copyJsonAs(hit: JsonHit, kind: JsonPathEngine.CopyKind) {
        do {
            let text = try JsonPathEngine.copyAs(value: hit.value, path: hit.path, kind: kind)
            utilities.copyToClipboard(text, addToHistory: false)
        } catch {
            errors["json_path"] = error.localizedDescription
        }
    }

    /// Runs the chain field through PipelineRunner against the live tool
    /// registry (same closures the rows use, no parallel registry to rot).
    private func runChain() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            chainError = "Input is empty"
            return
        }
        do {
            let steps = try PipelineRunner.parseSteps(chainSteps)
            let registry = Dictionary(uniqueKeysWithValues: DevTools.tools.map { ($0.id, $0.run) })
            latestOutput = try PipelineRunner.run(trimmed, steps: steps, tools: registry)
            chainError = nil
            copiedResult = nil
        } catch {
            latestOutput = nil
            chainError = error.localizedDescription
        }
    }

    private func run(_ tool: DevTool) {        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errors[tool.id] = "Input is empty"
            return
        }
        do {
            let output = try tool.run(trimmed)
            results[tool.id] = output
            errors[tool.id] = nil
            latestOutput = output
            copiedResult = nil
        } catch {
            results[tool.id] = nil
            errors[tool.id] = error.localizedDescription
            latestOutput = nil
        }
    }

    private func resultCard(_ output: String) -> some View {
        let isCopied = copiedResult == output
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Result")
                    .font(UXFont.captionEmphasis())
                    .foregroundColor(.secondary)
                Spacer()
                Menu("Send to…") {
                    Button("Temp Note", systemImage: "square.and.pencil") {
                        _ = utilities.sendToTempNote(output)
                    }
                    Button("New Snippet", systemImage: "note.text") {
                        _ = utilities.sendToSnippet(output)
                    }
                    Button("Auto Type draft", systemImage: "keyboard") {
                        // Draft + jump: routeOutput validates + stores, the
                        // caller navigates (DevToolsPane has no router).
                        let source = OutputSource(utilityID: "devtools", label: "DevTools")
                        if utilities.routeOutput(output, to: .autoType, source: source) {
                            FeatureRouter.post(.openPaletteUtility(PaletteUtilityRoute(
                                utilityID: UtilitySection.autoTyping.paletteUtilityID)))
                        }
                    }
                    Button("Translate input", systemImage: "character.bubble") {
                        let source = OutputSource(utilityID: "devtools", label: "DevTools")
                        if utilities.routeOutput(output, to: .translate, source: source) {
                            FeatureRouter.post(.openPaletteUtility(PaletteUtilityRoute(
                                utilityID: UtilitySection.translate.paletteUtilityID)))
                        }
                    }
                }
                .font(UXFont.caption())
                .foregroundColor(.secondary)
                Button(action: {
                    // Transient: preview copies must not spam history (the
                    // explicit Send-to menu covers saving).
                    utilities.copyToClipboard(output, addToHistory: false)
                    copiedResult = output
                    clearTask?.cancel()
                    let task = DispatchWorkItem {
                        if copiedResult == output {
                            copiedResult = nil
                        }
                    }
                    clearTask = task
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(UXFont.micro())
                        Text(isCopied ? "Copied" : "Copy")
                            .font(UXFont.caption())
                    }
                    .foregroundColor(isCopied ? UXColors.accentSuccess : UXColors.ember)
                }
                .buttonStyle(PlainButtonStyle())
                .animation(UXAnimation.snappy, value: isCopied)
            }
            Text(output)
                .font(UXFont.mono())
                .foregroundColor(.primary)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: UXRadius.sm)
                        .fill(UXColors.adaptiveCard)
                )
        }
    }
}
