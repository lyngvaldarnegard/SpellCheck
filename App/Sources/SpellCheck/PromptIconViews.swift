import AppKit
import SwiftUI
import SpellCheckCore

/// The green used for classic glyphs and SF Symbols (emojis keep their own colors).
enum PromptIconStyle {
    static let swiftUIGreen = Color.green
    static let pickerGreen = NSColor(red: 0.4, green: 0.8, blue: 0.5, alpha: 1)
}

/// SF Symbols the running macOS can actually draw. Names missing on this
/// system are skipped, so the picker never shows an empty cell.
@MainActor
enum SymbolIcons {
    static func isAvailable(_ name: String) -> Bool {
        if let cached = cache[name] { return cached }
        let ok = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        cache[name] = ok
        return ok
    }

    private static var cache: [String: Bool] = [:]

    /// The curated symbol groups, filtered to what this system can draw.
    static var availableGroups: [IconGroup] {
        if let groups = availableGroupsCache { return groups }
        let groups = SymbolCatalog.groups.compactMap { group -> IconGroup? in
            let items = group.items.filter { entry in
                guard case .symbol(let name) = PromptIconValue(stored: entry.value) else { return false }
                return isAvailable(name)
            }
            return items.isEmpty ? nil : IconGroup(label: group.label, items: items)
        }
        availableGroupsCache = groups
        return groups
    }

    private static var availableGroupsCache: [IconGroup]?

    /// Classic glyphs first, then the symbols.
    static var iconsTabGroups: [IconGroup] { [ClassicIconCatalog.group] + availableGroups }

    /// NSImage for a symbol at picker-row size, or nil when unavailable.
    static func image(_ name: String, pointSize: CGFloat) -> NSImage? {
        guard isAvailable(name),
              let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        return image.withSymbolConfiguration(config) ?? image
    }
}

/// Recently picked icons (stored values), newest first. App-local UI state
/// in UserDefaults — not part of the settings file.
@MainActor
enum IconRecents {
    static let key = "PromptIconRecents"
    static let limit = 30

    static func load(from defaults: UserDefaults = .standard) -> [String] {
        (defaults.array(forKey: key) as? [String]) ?? []
    }

    static func add(_ value: String, to defaults: UserDefaults = .standard) {
        var list = load(from: defaults).filter { $0 != value }
        list.insert(value, at: 0)
        defaults.set(Array(list.prefix(limit)), forKey: key)
    }
}

/// The icon itself, without a background (grid cells and the boxed view).
struct PromptIconGlyph: View {
    let value: PromptIconValue
    var classicSize: CGFloat = 13
    var emojiSize: CGFloat = 15

    var body: some View {
        switch value {
        case .classic(let kind):
            classic(kind)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: emojiSize))
        case .symbol(let name):
            if SymbolIcons.isAvailable(name) {
                Image(systemName: name)
                    .font(.system(size: classicSize, weight: .semibold))
                    .foregroundStyle(PromptIconStyle.swiftUIGreen)
            } else {
                classic(.check)
            }
        }
    }

    private func classic(_ kind: PromptIcon) -> some View {
        Text(kind.glyph)
            .font(.system(size: classicSize, weight: .bold))
            .foregroundStyle(PromptIconStyle.swiftUIGreen)
    }
}

/// A prompt's icon in its rounded green box (Prompt Editor list and the
/// editor's icon button). Same metrics as the original glyph box.
struct PromptIconView: View {
    let value: PromptIconValue
    var size: CGFloat = 26

    var body: some View {
        PromptIconGlyph(value: value)
            .frame(width: size, height: size)
            .background(Color.green.opacity(0.18))
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// AppKit version for the prompt picker's rows.
@MainActor
enum PromptIconNSView {
    static func make(for value: PromptIconValue) -> NSView {
        switch value {
        case .classic(let kind):
            return label(kind.glyph, size: 13, weight: .bold, color: PromptIconStyle.pickerGreen)
        case .emoji(let emoji):
            return label(emoji, size: 15, weight: .regular, color: .labelColor)
        case .symbol(let name):
            guard let image = SymbolIcons.image(name, pointSize: 13) else {
                return label(PromptIcon.check.glyph, size: 13, weight: .bold, color: PromptIconStyle.pickerGreen)
            }
            let view = NSImageView(image: image)
            view.contentTintColor = PromptIconStyle.pickerGreen
            view.imageScaling = .scaleProportionallyDown
            return view
        }
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = color
        field.font = .systemFont(ofSize: size, weight: weight)
        field.alignment = .center
        return field
    }
}

/// Delta-style icon picker: Emojis / Icons tabs, search, a Recent row and the
/// full grouped grid. Picking hands back the value to store in `Prompt.icon`.
struct IconPickerView: View {
    enum Tab: String, CaseIterable {
        case emojis = "Emojis"
        case icons = "Icons"
    }

    let current: String
    let onPick: (String) -> Void

    @State private var tab: Tab
    @State private var query = ""
    @State private var recents: [String] = []

    init(current: String, onPick: @escaping (String) -> Void) {
        self.current = current
        self.onPick = onPick
        let isEmoji: Bool
        if case .emoji = PromptIconValue(stored: current) { isEmoji = true } else { isEmoji = false }
        _tab = State(initialValue: isEmoji ? .emojis : .icons)
    }

    private static let columns = Array(repeating: GridItem(.fixed(32), spacing: 4), count: 9)

    private var groups: [IconGroup] {
        tab == .emojis ? EmojiCatalog.groups : SymbolIcons.iconsTabGroups
    }

    /// Recent picks that belong on the current tab.
    private var recentEntries: [IconEntry] {
        let lookup = Dictionary(groups.flatMap(\.items).map { ($0.value, $0) }, uniquingKeysWith: { first, _ in first })
        return recents.compactMap { lookup[$0] }
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tab == .emojis ? "Search emojis" : "Search icons", text: $query)
                    .textFieldStyle(.plain)
            }
            .padding(6)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            ScrollView {
                grid
                    .padding(.vertical, 4)
            }
        }
        .padding(10)
        .frame(width: 344, height: 400)
        .onAppear { recents = IconRecents.load() }
    }

    @ViewBuilder
    private var grid: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 4) {
                if !recentEntries.isEmpty {
                    Section(header: header("Recent")) {
                        ForEach(recentEntries) { cell($0) }
                    }
                }
                ForEach(groups) { group in
                    Section(header: header(group.label)) {
                        ForEach(group.items) { cell($0) }
                    }
                }
            }
        } else {
            let hits = IconSearch.search(trimmed, in: groups)
            if hits.isEmpty {
                Text(tab == .emojis ? "No emoji matches" : "No icon matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 4) {
                    ForEach(hits) { cell($0) }
                }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }

    private func cell(_ entry: IconEntry) -> some View {
        Button {
            onPick(entry.value)
        } label: {
            PromptIconGlyph(value: PromptIconValue(stored: entry.value), classicSize: 16, emojiSize: 20)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(entry.value == current ? Color.green.opacity(0.25) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.name)
    }
}
