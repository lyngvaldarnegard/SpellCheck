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
