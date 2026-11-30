/// What a prompt's stored `icon` string means.
///
/// The stored format stays a plain string so settings files from every older
/// version keep loading, and older versions keep loading newer files:
/// - the seven classic names (`"check"`, `"pen"`, …) are unchanged,
/// - `"emoji:🚀"` is an emoji,
/// - `"sf:star.fill"` is an SF Symbol name.
/// Anything else (empty, unknown, malformed) shows the classic check mark,
/// exactly as unknown values always have.
public enum PromptIconValue: Equatable, Hashable, Sendable {
    case classic(PromptIcon)
    case emoji(String)
    case symbol(String)

    public static let emojiPrefix = "emoji:"
    public static let symbolPrefix = "sf:"

    public init(stored: String) {
        if let kind = PromptIcon(rawValue: stored) {
            self = .classic(kind)
            return
        }
        if stored.hasPrefix(Self.emojiPrefix) {
            let emoji = String(stored.dropFirst(Self.emojiPrefix.count))
            if Self.isValidEmoji(emoji) {
                self = .emoji(emoji)
                return
            }
        } else if stored.hasPrefix(Self.symbolPrefix) {
            let name = String(stored.dropFirst(Self.symbolPrefix.count))
            if Self.isValidSymbolName(name) {
                self = .symbol(name)
                return
            }
        }
        self = .classic(.check)
    }

    /// The string saved in `Prompt.icon`.
    public var stored: String {
        switch self {
        case .classic(let kind): return kind.rawValue
        case .emoji(let emoji): return Self.emojiPrefix + emoji
        case .symbol(let name): return Self.symbolPrefix + name
        }
    }

    /// One or two user-perceived characters (two covers a few sequences that
    /// some systems split), no whitespace, bounded size.
    static func isValidEmoji(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 2, text.utf8.count <= 64 else { return false }
        return !text.unicodeScalars.contains { $0.properties.isWhitespace }
    }

    /// SF Symbol names are lowercase ASCII letters, digits and dots.
    static func isValidSymbolName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 100,
              name.first != ".", name.last != "." else { return false }
        return name.utf8.allSatisfy { byte in
            (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2E
        }
    }
}

extension Prompt {
    /// The prompt's icon, decoded from the stored string.
    public var iconValue: PromptIconValue { PromptIconValue(stored: icon) }
}

/// One choice in the icon picker.
public struct IconEntry: Equatable, Hashable, Sendable, Identifiable {
    /// The string stored in `Prompt.icon` when this entry is picked.
    public let value: String
    /// English name, shown as the tooltip and searched first.
    public let name: String
    /// Extra search words (lowercase).
    public let keywords: [String]

    public var id: String { value }

    public init(value: String, name: String, keywords: [String]) {
        self.value = value
        self.name = name
        self.keywords = keywords
    }
}

/// A titled group of picker entries ("Smileys & People", "Writing", …).
public struct IconGroup: Equatable, Sendable, Identifiable {
    public let label: String
    public let items: [IconEntry]

    public var id: String { label }

    public init(label: String, items: [IconEntry]) {
        self.label = label
        self.items = items
    }
}

/// Parses the compiled-in catalog text: "@Group" header lines, then one
/// "symbol<TAB>name<TAB>comma,keywords" line per entry.
enum IconCatalogParser {
    static func parse(_ raw: String, prefix: String, nameFromSymbol: Bool = false) -> [IconGroup] {
        var groups: [IconGroup] = []
        var label: String?
        var items: [IconEntry] = []
        var seen = Set<String>()
        func flush() {
            if let label, !items.isEmpty { groups.append(IconGroup(label: label, items: items)) }
            items = []
        }
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("@") {
                flush()
                label = String(line.dropFirst())
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let symbol = fields.first, !symbol.isEmpty else { continue }
            let value = prefix + symbol
            guard !seen.contains(value) else { continue }
            seen.insert(value)
            let name: String
            if fields.count > 1, !fields[1].isEmpty {
                name = fields[1]
            } else if nameFromSymbol {
                name = symbolDisplayName(symbol)
            } else {
                name = symbol
            }
            let keywords = fields.count > 2
                ? fields[2].split(separator: ",").map { $0.lowercased() }.filter { !$0.isEmpty }
                : []
            items.append(IconEntry(value: value, name: name, keywords: keywords))
        }
        flush()
        return groups
    }

    /// "arrow.triangle.2.circlepath" → "Arrow triangle 2 circlepath".
    static func symbolDisplayName(_ symbol: String) -> String {
        let words = symbol.split(separator: ".").joined(separator: " ")
        guard let first = words.first else { return words }
        return first.uppercased() + String(words.dropFirst())
    }
}

/// Notion-style matching ported from Delta's emoji picker: every search word
/// must hit the name or a keyword; a whole name word beats a name-word prefix,
/// which beats a keyword hit. Direction/function words rank lower, so "nor"
/// prefers Norway over North Korea.
public enum IconSearch {
    private static let weakWords: Set<String> = [
        "north", "south", "east", "west", "northern", "southern", "eastern", "western",
        "central", "the", "of", "and", "with", "republic", "democratic", "island", "islands", "flag"
    ]

    /// Score for one entry, or nil when any search word misses.
    public static func score(_ entry: IconEntry, terms: [String]) -> Int? {
        let name = entry.name.lowercased()
        let words = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var total = 0
        for term in terms where !term.isEmpty {
            var best: Int?
            if words.contains(term) {
                best = 200
            } else {
                let strong = words.filter { $0.hasPrefix(term) && !weakWords.contains($0) }
                if let shortest = strong.map(\.count).min() {
                    best = 120 + max(0, 40 - (shortest - term.count) * 4)
                } else if words.contains(where: { $0.hasPrefix(term) }) || name.hasPrefix(term) {
                    best = 60
                } else if name.contains(term) {
                    best = 40
                } else if entry.keywords.contains(term) {
                    best = 30
                } else if entry.keywords.contains(where: { $0.contains(term) }) {
                    best = 10
                }
            }
            guard let best else { return nil }
            total += best
        }
        return total
    }

    /// Entries matching `query` across `groups`, best first (ties keep catalog
    /// order). An empty query returns nothing.
    public static func search(_ query: String, in groups: [IconGroup], limit: Int = 300) -> [IconEntry] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }
        var hits: [(entry: IconEntry, score: Int, index: Int)] = []
        var seen = Set<String>()
        var index = 0
        for group in groups {
            for entry in group.items {
                defer { index += 1 }
                guard !seen.contains(entry.value), let s = score(entry, terms: terms) else { continue }
                seen.insert(entry.value)
                hits.append((entry: entry, score: s, index: index))
            }
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return hits.prefix(limit).map { $0.entry }
    }
}

/// The bundled emoji set (emoji-mart set 15 without Emoji 15), grouped like
/// Delta's picker. Parsed once, on first use.
public enum EmojiCatalog {
    public static let groups: [IconGroup] = IconCatalogParser.parse(raw, prefix: PromptIconValue.emojiPrefix)
}

/// The seven original glyphs, offered first on the Icons tab.
public enum ClassicIconCatalog {
    public static let group = IconGroup(
        label: "Classic",
        items: PromptIcon.allCases.map {
            IconEntry(value: $0.rawValue, name: $0.displayName, keywords: [$0.rawValue])
        }
    )
}
