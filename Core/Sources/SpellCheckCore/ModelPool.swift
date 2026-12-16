import Foundation

/// The pool of (API source, model) pairs the app may serve a request from.
///
/// Design rules (lessons from the rolled-back multi-source attempt, v1.1.16–18):
/// - The MAIN source (the original `apiKey`/`baseURL`/`model`/whitelist
///   fields) keeps BARE model ids as keys, exactly as before. Its learned
///   response times therefore apply unchanged — no key migration, nothing to
///   undo when downgrading.
/// - Additional sources are keyed by their stable UUID, never by host, so two
///   keys for the same provider (or a renamed source) can never collide.
/// - Lookups never trap: duplicate keys are dropped, first wins.
public enum ModelPool {

    /// Marks a key that belongs to an additional source:
    /// "source:<UUID>/<model>". Model ids may themselves contain "/"
    /// (OpenRouter, Gemini), so only the FIRST "/" after the UUID splits.
    public static let extraKeyPrefix = "source:"

    public struct Entry: Equatable, Sendable {
        /// Key used for ranking, response times and status messages.
        public let key: String
        public let model: String
        /// Nil for the main source.
        public let sourceID: UUID?
        public let apiKey: String
        public let baseURL: String
    }

    /// Key for a model served by an additional source.
    public static func key(sourceID: UUID, model: String) -> String {
        "\(extraKeyPrefix)\(sourceID.uuidString)/\(model)"
    }

    /// Splits a key into (source id, model). Main-source keys return a nil
    /// source id and the key itself as the model.
    public static func parse(_ key: String) -> (sourceID: UUID?, model: String) {
        guard key.hasPrefix(extraKeyPrefix) else { return (nil, key) }
        let rest = key.dropFirst(extraKeyPrefix.count)
        guard let slash = rest.firstIndex(of: "/"),
              let id = UUID(uuidString: String(rest[..<slash])) else { return (nil, key) }
        let model = String(rest[rest.index(after: slash)...])
        guard !model.isEmpty else { return (nil, key) }
        return (id, model)
    }

    /// True for keys that belong to the main source (bare model ids).
    public static func isMainSourceKey(_ key: String) -> Bool {
        parse(key).sourceID == nil
    }

    /// True for keys of the given additional source.
    public static func belongs(_ key: String, to sourceID: UUID) -> Bool {
        parse(key).sourceID == sourceID
    }

    /// Whether the pool spans more than the main source — i.e. at least one
    /// additional source contributes a model. When false, the app behaves
    /// exactly like the single-key version.
    public static func hasExtraModels(_ settings: Settings) -> Bool {
        settings.extraSources.contains { !cleaned($0.whitelistedModels).isEmpty }
    }

    /// The main source's models: its whitelist, or — when the whitelist is
    /// empty — the Model and Backup model fields (same as the single-key
    /// fallback behaviour, but as pool members).
    public static func mainModels(_ settings: Settings) -> [String] {
        let whitelist = cleaned(settings.whitelistedModels)
        if !whitelist.isEmpty { return whitelist }
        return cleaned([settings.model, settings.backupModel])
    }

    /// Every pool entry, main source first, then each additional source in
    /// Settings order. Duplicate keys are dropped.
    public static func entries(for settings: Settings) -> [Entry] {
        var seen = Set<String>()
        var result: [Entry] = []
        for model in mainModels(settings) where seen.insert(model).inserted {
            result.append(Entry(key: model, model: model, sourceID: nil,
                                apiKey: settings.apiKey, baseURL: settings.baseURL))
        }
        for source in settings.extraSources {
            for model in cleaned(source.whitelistedModels) {
                let key = key(sourceID: source.id, model: model)
                guard seen.insert(key).inserted else { continue }
                result.append(Entry(key: key, model: model, sourceID: source.id,
                                    apiKey: source.apiKey, baseURL: source.baseURL))
            }
        }
        return result
    }

    /// Human-readable label for a key: "model" for the main source,
    /// "model · Source name" for additional sources.
    public static func displayName(for key: String, settings: Settings) -> String {
        let parsed = parse(key)
        guard let id = parsed.sourceID else { return key }
        let name = settings.extraSources.first { $0.id == id }?.displayName ?? "removed source"
        return "\(parsed.model) · \(name)"
    }

    private static func cleaned(_ models: [String]) -> [String] {
        var seen = Set<String>()
        return models
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
