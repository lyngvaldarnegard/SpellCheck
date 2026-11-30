import Testing
import Foundation
@testable import SpellCheckCore

struct PromptIconValueTests {

    @Test func classicNamesAreUnchanged() {
        for kind in PromptIcon.allCases {
            let value = PromptIconValue(stored: kind.rawValue)
            #expect(value == .classic(kind))
            #expect(value.stored == kind.rawValue)
        }
    }

    @Test func emojiValuesRoundTrip() {
        for emoji in ["🚀", "❤️", "🇳🇴", "👍🏽", "✨"] {
            let value = PromptIconValue(stored: "emoji:" + emoji)
            #expect(value == .emoji(emoji))
            #expect(value.stored == "emoji:" + emoji)
        }
    }

    @Test func symbolValuesRoundTrip() {
        let value = PromptIconValue(stored: "sf:arrow.triangle.2.circlepath")
        #expect(value == .symbol("arrow.triangle.2.circlepath"))
        #expect(value.stored == "sf:arrow.triangle.2.circlepath")
    }

    @Test func malformedValuesFallBackToCheck() {
        for stored in ["", "not-an-icon", "emoji:", "emoji:hello", "emoji: ", "sf:", "sf:Star", "sf:star fill",
                       "sf:.star", "sf:star.", "sf:" + String(repeating: "a", count: 101), "SF:star"] {
            #expect(PromptIconValue(stored: stored) == .classic(.check), "\(stored) should fall back")
        }
    }

    @Test func promptKeepsTheStoredStringThroughJSON() throws {
        for icon in ["emoji:🚀", "sf:star.fill", "pen", "some-future-format:x"] {
            let prompt = Prompt(name: "P", prompt: "p", icon: icon)
            let decoded = try JSONDecoder().decode(Prompt.self, from: JSONEncoder().encode(prompt))
            #expect(decoded.icon == icon)
        }
    }

    @Test func iconValueAndIconKindAgreeForClassicIcons() {
        let prompt = Prompt(name: "P", prompt: "p", icon: PromptIcon.bolt.rawValue)
        #expect(prompt.iconValue == .classic(.bolt))
        #expect(prompt.iconKind == .bolt)
        // New icon kinds still give old callers the safe default.
        #expect(Prompt(name: "P", prompt: "p", icon: "emoji:🚀").iconKind == .check)
    }
}

struct IconCatalogTests {

    @Test func emojiCatalogHasAllGroupsInOrder() {
        #expect(EmojiCatalog.groups.map(\.label) == [
            "Smileys & People", "Animals & Nature", "Food & Drink", "Activities",
            "Travel & Places", "Objects", "Symbols", "Flags",
        ])
        let all = EmojiCatalog.groups.flatMap(\.items)
        #expect(all.count == 1849)
        #expect(Set(all.map(\.value)).count == all.count)
    }

    @Test func everyEmojiEntryDecodesAsAnEmoji() {
        for entry in EmojiCatalog.groups.flatMap(\.items) {
            guard case .emoji = PromptIconValue(stored: entry.value) else {
                Issue.record("\(entry.value) (\(entry.name)) does not decode as an emoji")
                continue
            }
            #expect(!entry.name.isEmpty)
        }
    }

    @Test func emoji15IsLeftOut() {
        // Shaking Face (Emoji 15) cannot be drawn on macOS 13.0-13.2.
        let values = Set(EmojiCatalog.groups.flatMap(\.items).map(\.value))
        #expect(!values.contains("emoji:🫨"))
        #expect(values.contains("emoji:🚀"))
    }

    @Test func everySymbolEntryDecodesAsASymbol() {
        let all = SymbolCatalog.groups.flatMap(\.items)
        #expect(all.count >= 250)
        #expect(Set(all.map(\.value)).count == all.count)
        for entry in all {
            guard case .symbol = PromptIconValue(stored: entry.value) else {
                Issue.record("\(entry.value) does not decode as a symbol")
                continue
            }
            #expect(!entry.name.isEmpty)
        }
    }

    @Test func symbolNamesAreDerivedReadably() {
        #expect(IconCatalogParser.symbolDisplayName("arrow.triangle.2.circlepath") == "Arrow triangle 2 circlepath")
        let pencil = SymbolCatalog.groups.flatMap(\.items).first { $0.value == "sf:pencil" }
        #expect(pencil?.name == "Pencil")
    }

    @Test func classicGroupOffersTheSevenGlyphs() {
        #expect(ClassicIconCatalog.group.items.map(\.value) == PromptIcon.allCases.map(\.rawValue))
    }
}

struct IconSearchTests {

    @Test func rocketFindsTheRocketFirst() {
        #expect(IconSearch.search("rocket", in: EmojiCatalog.groups).first?.value == "emoji:🚀")
    }

    @Test func heartFindsTheRedHeart() {
        let hits = IconSearch.search("heart", in: EmojiCatalog.groups).map(\.value)
        #expect(hits.contains("emoji:❤️"))
    }

    @Test func norwayFindsTheNorwegianFlagFirst() {
        #expect(IconSearch.search("norway", in: EmojiCatalog.groups).first?.value == "emoji:🇳🇴")
        #expect(IconSearch.search("nor", in: EmojiCatalog.groups).first?.value == "emoji:🇳🇴")
    }

    @Test func keywordsMatchToo() {
        // "launch" is only a keyword of Rocket.
        #expect(IconSearch.search("launch", in: EmojiCatalog.groups).map(\.value).contains("emoji:🚀"))
    }

    @Test func everyWordMustMatch() {
        let hits = IconSearch.search("red heart", in: EmojiCatalog.groups)
        #expect(hits.first?.value == "emoji:❤️")
        #expect(IconSearch.search("rocket zzzz", in: EmojiCatalog.groups).isEmpty)
    }

    @Test func emptyQueryReturnsNothing() {
        #expect(IconSearch.search("   ", in: EmojiCatalog.groups).isEmpty)
    }

    @Test func symbolSearchRanksNameMatchesFirst() {
        #expect(IconSearch.search("pencil", in: SymbolCatalog.groups).first?.value == "sf:pencil")
        #expect(IconSearch.search("translate", in: SymbolCatalog.groups).map(\.value).contains("sf:translate"))
    }

    @Test func resultsAreUnique() {
        let hits = IconSearch.search("face", in: EmojiCatalog.groups + EmojiCatalog.groups)
        #expect(Set(hits.map(\.value)).count == hits.count)
    }
}
