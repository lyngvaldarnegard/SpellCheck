import Foundation

/// Model prices in USD per 1M tokens, loaded from a JSON document checked into
/// the repo (`App/Sources/SpellCheck/Resources/model-prices.json`, bundled with
/// the app) so prices can be updated in that document without touching code.
/// Keys are the model IDs exactly as the provider's `GET /models` returns them.
public struct ModelPriceList: Sendable {

    public struct Price: Codable, Equatable, Sendable {
        public let inputPerMillion: Double
        public let outputPerMillion: Double
        /// Recorded for completeness; NOT part of the displayed average.
        public let cachedInputPerMillion: Double?

        public init(inputPerMillion: Double, outputPerMillion: Double, cachedInputPerMillion: Double? = nil) {
            self.inputPerMillion = inputPerMillion
            self.outputPerMillion = outputPerMillion
            self.cachedInputPerMillion = cachedInputPerMillion
        }
    }

    private struct File: Codable {
        let models: [String: Price]
    }

    private let prices: [String: Price]

    public init(prices: [String: Price]) {
        self.prices = prices
    }

    /// Decodes the checked-in JSON document. Unknown top-level keys (such as
    /// the `_note` documentation field) are ignored.
    public init(data: Data) throws {
        self.prices = try JSONDecoder().decode(File.self, from: data).models
    }

    public func price(for model: String) -> Price? {
        prices[model]
    }

    /// The displayed cost: the average of the input and output price per 1M
    /// tokens. Cached-input pricing is deliberately NOT averaged in (user
    /// decision) — it is only recorded in the document.
    public func averageCostPerMillion(for model: String) -> Double? {
        guard let price = prices[model] else { return nil }
        return (price.inputPerMillion + price.outputPerMillion) / 2
    }

    /// "$0.38 / 1M tok" style label for the Settings whitelist rows.
    public static func format(costPerMillion: Double) -> String {
        String(format: "$%.2f / 1M tok", costPerMillion)
    }
}
