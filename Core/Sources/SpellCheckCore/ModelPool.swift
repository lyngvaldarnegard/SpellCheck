import Foundation

/// The pool of (API key, model) pairs the app may serve a request from: every
/// whitelisted model of every entry in `Settings.apiSources`.
///
/// Design rules (lessons from the rolled-back multi-source attempt, v1.1.16–18):
/// - Keys use the source's stable UUID, never its host, so two keys for the
///   same provider (or a renamed source) can never collide.
/// - Lookups never trap: duplicate keys are dropped, first wins.
public enum ModelPool {

    /// Every pool key is "source:<UUID>/<model>". Model ids may themselves
    /// contain "/" (OpenRouter), so only the FIRST "/" after the UUID splits.
    public static let keyPrefix = "source:"

    public struct Entry: Equatable, Sendable {
        /// Key used for ranking, response times and status messages.
        public let key: String
        public let model: String
        public let sourceID: UUID
        public let apiKey: String
        public let baseURL: String
    }

    public static func key(sourceID: UUID, model: String) -> String {
        "\(keyPrefix)\(sourceID.uuidString)/\(model)"
    }

    /// Splits a pool key into (source id, model); nil for anything else
    /// (e.g. a bare model id recorded by a single-key version).
    public static func parse(_ key: String) -> (sourceID: UUID, model: String)? {
        guard key.hasPrefix(keyPrefix) else { return nil }
        let rest = key.dropFirst(keyPrefix.count)
        guard let slash = rest.firstIndex(of: "/"),
              let id = UUID(uuidString: String(rest[..<slash])) else { return nil }
        let model = String(rest[rest.index(after: slash)...])
        guard !model.isEmpty else { return nil }
        return (id, model)
    }

    /// True for keys of the given source.
    public static func belongs(_ key: String, to sourceID: UUID) -> Bool {
        parse(key)?.sourceID == sourceID
    }

    /// Every pool entry, in Settings order. Blank and duplicate models are
    /// dropped.
    public static func entries(for settings: Settings) -> [Entry] {
        var seen = Set<String>()
        var result: [Entry] = []
        for source in settings.apiSources {
            for raw in source.whitelistedModels {
                let model = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !model.isEmpty else { continue }
                let key = key(sourceID: source.id, model: model)
                guard seen.insert(key).inserted else { continue }
                result.append(Entry(key: key, model: model, sourceID: source.id,
                                    apiKey: source.apiKey, baseURL: source.baseURL))
            }
        }
        return result
    }

    /// Human-readable label for a key: "model · Source name" when models from
    /// more than one key are in the pool, just "model" otherwise.
    public static func displayName(for key: String, settings: Settings) -> String {
        guard let parsed = parse(key) else { return key }
        let contributing = Set(entries(for: settings).map(\.sourceID))
        guard contributing.count > 1 else { return parsed.model }
        let name = settings.apiSources.first { $0.id == parsed.sourceID }?.displayName ?? "removed key"
        return "\(parsed.model) · \(name)"
    }
}
