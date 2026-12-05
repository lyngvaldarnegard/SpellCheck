import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SpellCheckCore

/// Per-model token prices kept in a separate document in this repo
/// (`docs/model-pricing.json`), maintained by hand from the provider's
/// pricing page. The app fetches the document at runtime and shows the
/// average of input and output price next to each model in the whitelist,
/// so cost can be weighed when choosing which models to allow.
public enum ModelPricing {

    /// Raw document on `main`, fetched at runtime so price updates reach
    /// users without an app release.
    public static let documentURL = URL(string: "https://raw.githubusercontent.com/lyngvaldarnegard/SpellCheck/main/docs/model-pricing.json")!

    /// Shape of `docs/model-pricing.json`.
    public struct Document: Codable, Sendable {
        public struct Entry: Codable, Sendable {
            public var input: Double
            public var output: Double
        }
        public var currency: String?
        public var unit: String?
        public var models: [String: Entry]
    }

    /// Parses the pricing document into model ID -> input/output price.
    public static func parse(_ data: Data) throws -> [String: Document.Entry] {
        try JSONDecoder().decode(Document.self, from: data).models
    }

    /// Fetches and parses the pricing document from the repo.
    public static func fetch() async throws -> [String: Document.Entry] {
        let (data, response) = try await URLSession.shared.data(from: documentURL)
        guard let http = response as? HTTPURLResponse else {
            throw CorrectionError.backendFailed("Invalid response from GitHub")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CorrectionError.backendFailed("Could not fetch model prices (status \(http.statusCode))")
        }
        return try parse(data)
    }

    /// The single number shown in the UI: the average of input and output.
    public static func average(_ entry: Document.Entry) -> Double {
        (entry.input + entry.output) / 2
    }

    /// Formats an average price, e.g. "$1.40 / 1M tokens".
    public static func format(average: Double, unit: String = "1M tokens") -> String {
        let formatted = average >= 0.1
            ? String(format: "$%.2f", average)
            : String(format: "$%.4f", average)
        return "\(formatted) / \(unit)"
    }
}
