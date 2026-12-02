import Foundation
import Testing
@testable import SpellCheckEngine

struct ModelPricingTests {

    @Test func parsesModelPrices() throws {
        let json = """
        {
          "source": "https://docs.mistral.ai/inference/pricing",
          "currency": "USD",
          "unit": "per 1M tokens",
          "models": {
            "mistral-large-latest": { "input": 0.7, "output": 2.1 },
            "ministral-3b-latest": { "input": 0.1, "output": 0.1 }
          }
        }
        """
        let prices = try ModelPricing.parse(Data(json.utf8))
        #expect(prices.count == 2)
        #expect(prices["mistral-large-latest"]?.input == 0.7)
        #expect(prices["mistral-large-latest"]?.output == 2.1)
        #expect(prices["ministral-3b-latest"]?.input == 0.1)
    }

    @Test func parsesEmptyModelList() throws {
        let prices = try ModelPricing.parse(Data(#"{"models":{}}"#.utf8))
        #expect(prices.isEmpty)
    }

    @Test func invalidJSONThrows() {
        #expect(throws: Error.self) {
            try ModelPricing.parse(Data("not json".utf8))
        }
    }

    @Test func missingPricesThrow() {
        #expect(throws: Error.self) {
            try ModelPricing.parse(Data(#"{"models":{"x":{"input":1.0}}}"#.utf8))
        }
    }

    @Test func averageIsMeanOfInputAndOutput() {
        let entry = ModelPricing.Document.Entry(input: 0.7, output: 2.1)
        #expect(ModelPricing.average(entry) == 1.4)
        let even = ModelPricing.Document.Entry(input: 0.1, output: 0.1)
        #expect(ModelPricing.average(even) == 0.1)
    }

    @Test func formatsAveragePrice() {
        #expect(ModelPricing.format(average: 1.4) == "$1.40 / 1M tokens")
        #expect(ModelPricing.format(average: 0.1) == "$0.10 / 1M tokens")
        #expect(ModelPricing.format(average: 0.075) == "$0.0750 / 1M tokens")
        #expect(ModelPricing.format(average: 2.5, unit: "1M chars") == "$2.50 / 1M chars")
    }

    @Test func documentURLPointsAtRepoDocument() {
        #expect(ModelPricing.documentURL.absoluteString == "https://raw.githubusercontent.com/lyngvaldarnegard/SpellCheck/main/docs/model-pricing.json")
    }
}

struct ModelPricingProviderTests {

    private let documentJSON = """
    {
      "currency": "USD",
      "unit": "per 1M tokens",
      "models": {
        "deepseek-v4-1-flash-1017": { "input": 0.3, "output": 1.2 },
        "mistral-small-latest": { "input": 0.15, "output": 0.6 }
      },
      "providers": {
        "deepSeek": {
          "models": {
            "deepseek-flash": { "input": 0.15, "output": 0.6 }
          }
        }
      }
    }
    """

    @Test func providerSectionOverridesDefaultForThatProvider() throws {
        let doc = try ModelPricing.parseDocument(Data(documentJSON.utf8))
        // deepseek-flash exists only in the deepSeek provider section.
        let entry = ModelPricing.entry(for: "deepseek-flash", providerKey: "deepSeek", in: doc)
        #expect(entry?.input == 0.15)
        #expect(entry?.output == 0.6)
        // A model in the default list still resolves for any provider without
        // its own entry.
        #expect(ModelPricing.entry(for: "mistral-small-latest", providerKey: "deepSeek", in: doc)?.input == 0.15)
        // Unknown model + unknown provider -> nil.
        #expect(ModelPricing.entry(for: "nope", providerKey: "nope", in: doc) == nil)
        // Same model id hosted by two providers can differ: default entry for
        // deepseek-v4-1-flash-1017 is the Mistral-hosted price.
        #expect(ModelPricing.entry(for: "deepseek-v4-1-flash-1017", providerKey: "mistral", in: doc)?.input == 0.3)
    }

    @Test func documentWithoutProvidersSectionStillParses() throws {
        let doc = try ModelPricing.parseDocument(Data(#"{"models":{"x":{"input":1,"output":2}}}"#.utf8))
        #expect(doc.providers == nil)
        #expect(ModelPricing.entry(for: "x", providerKey: "anything", in: doc)?.output == 2)
    }
}
