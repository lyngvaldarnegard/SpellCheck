import Testing
import AppKit
import SwiftUI
import SpellCheckCore
@testable import SpellCheck

/// Prompt icons: emoji / SF Symbol / classic rendering and the icon picker.
@MainActor
struct PromptIconPickerTests {

    @Test func everyCuratedSymbolExistsOnThisMac() {
        // Catches typos in SymbolCatalog. (On older macOS versions the app
        // additionally skips anything the system cannot draw.)
        let missing = SymbolCatalog.groups.flatMap(\.items).compactMap { entry -> String? in
            guard case .symbol(let name) = PromptIconValue(stored: entry.value) else { return entry.value }
            return NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? name : nil
        }
        #expect(missing.isEmpty, "unknown SF Symbols: \(missing)")
    }

    @Test func iconsTabStartsWithTheClassicGlyphs() {
        let groups = SymbolIcons.iconsTabGroups
        #expect(groups.first?.label == "Classic")
        #expect(groups.first?.items.count == PromptIcon.allCases.count)
        #expect(groups.count > 1)
    }

    @Test func unavailableSymbolsAreSkipped() {
        #expect(SymbolIcons.isAvailable("pencil"))
        #expect(!SymbolIcons.isAvailable("definitely.not.a.symbol"))
        #expect(SymbolIcons.image("definitely.not.a.symbol", pointSize: 13) == nil)
    }

    @Test func pickerRowsDrawEveryIconKind() {
        let classic = PromptPickerRowView(prompt: Prompt(name: "A", prompt: "a", icon: "pen"))
        let field = classic.iconViewForTesting as? NSTextField
        #expect(field?.stringValue == PromptIcon.pen.glyph)

        let emoji = PromptPickerRowView(prompt: Prompt(name: "B", prompt: "b", icon: "emoji:🚀"))
        #expect((emoji.iconViewForTesting as? NSTextField)?.stringValue == "🚀")

        let symbol = PromptPickerRowView(prompt: Prompt(name: "C", prompt: "c", icon: "sf:star.fill"))
        #expect(symbol.iconViewForTesting is NSImageView)

        // Unknown symbol and unknown formats fall back to the check mark.
        let missing = PromptPickerRowView(prompt: Prompt(name: "D", prompt: "d", icon: "sf:definitely.not.a.symbol"))
        #expect((missing.iconViewForTesting as? NSTextField)?.stringValue == PromptIcon.check.glyph)
        let unknown = PromptPickerRowView(prompt: Prompt(name: "E", prompt: "e", icon: "future:thing"))
        #expect((unknown.iconViewForTesting as? NSTextField)?.stringValue == PromptIcon.check.glyph)
    }

    @Test func pickerWindowShowsPromptsWithNewIcons() {
        _ = NSApplication.shared
        let controller = PromptPickerWindowController(prompts: [
            Prompt(name: "Rocket", prompt: "1", icon: "emoji:🚀"),
            Prompt(name: "Star", prompt: "2", icon: "sf:star.fill"),
            Prompt(name: "Pen", prompt: "3", icon: "pen"),
        ])
        controller.show()
        #expect(controller.selectedPromptNameForTesting() == "Rocket")
        controller.closeForTesting()
    }

    @Test func iconPickerViewLaysOutOnBothTabs() {
        for current in ["emoji:🚀", "sf:pencil", "check"] {
            let host = NSHostingView(rootView: IconPickerView(current: current) { _ in })
            host.frame = NSRect(x: 0, y: 0, width: 344, height: 400)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
        }
    }

    @Test func editorRowAndBoxRenderEveryKind() {
        for icon in ["pen", "emoji:🇳🇴", "sf:globe", "sf:definitely.not.a.symbol"] {
            let host = NSHostingView(rootView: PromptIconView(value: PromptIconValue(stored: icon)))
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
        }
    }

    @Test func recentsKeepNewestFirstWithoutDuplicates() throws {
        let suite = "SpellCheckTests.IconRecents.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        IconRecents.add("emoji:🚀", to: defaults)
        IconRecents.add("sf:pencil", to: defaults)
        IconRecents.add("emoji:🚀", to: defaults)
        #expect(IconRecents.load(from: defaults) == ["emoji:🚀", "sf:pencil"])

        for i in 0..<40 { IconRecents.add("sf:item\(i)", to: defaults) }
        let list = IconRecents.load(from: defaults)
        #expect(list.count == IconRecents.limit)
        #expect(list.first == "sf:item39")
    }
}
