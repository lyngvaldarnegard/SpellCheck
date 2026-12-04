import Foundation
import Testing
import SpellCheckCore
import SpellCheckEngine
@testable import SpellCheck

struct TopStatsTests {

    private func stat(_ model: String, iqm: Double, q1: Double, q3: Double) -> ResponseTimeEstimator.ModelStatistics {
        ResponseTimeEstimator.ModelStatistics(
            model: model,
            sampleCount: 10,
            medianSeconds: iqm,
            interQuartileMeanSeconds: iqm,
            firstQuartileSeconds: q1,
            thirdQuartileSeconds: q3,
            minimumSeconds: q1,
            maximumSeconds: q3
        )
    }

    @Test func shownRowsCapsAtTopOfTryOrder() {
        let rows = [
            ResponseTimeList.Row(model: "a", statistics: nil),
            ResponseTimeList.Row(model: "b", statistics: stat("b", iqm: 1, q1: 0.9, q3: 1.1)),
            ResponseTimeList.Row(model: "c", statistics: stat("c", iqm: 2, q1: 1.9, q3: 2.1)),
        ]
        #expect(TopStats.shownRows(rows, maxRows: 2).map(\.model) == ["a", "b"])
        #expect(TopStats.shownRows(rows, maxRows: 99).count == 3)
        #expect(TopStats.shownRows(rows, maxRows: 0).count == 3)
    }

    @Test func lastUsedModelIsPinnedAtBottomAndCapHolds() {
        let rows = (1...8).map { ResponseTimeList.Row(model: "m\($0)") }
        // Last-used is outside the top 5: it replaces the 5th row, stays last.
        let shown = TopStats.shownRows(rows, maxRows: 5, lastUsed: "m7")
        #expect(shown.map(\.model) == ["m1", "m2", "m3", "m4", "m7"])
        // Last-used already in the top 5: unchanged.
        #expect(TopStats.shownRows(rows, maxRows: 5, lastUsed: "m2").map(\.model) == ["m1", "m2", "m3", "m4", "m5"])
        // Unknown last-used: plain top 5.
        #expect(TopStats.shownRows(rows, maxRows: 5, lastUsed: "nope").count == 5)
    }

    @Test func axisIsScaledToShownRowsOnly() {
        // A wide model lower in the full list must not stretch the popover axis.
        let shown = [
            ResponseTimeList.Row(model: "fast", statistics: stat("fast", iqm: 1, q1: 0.9, q3: 1.1)),
            ResponseTimeList.Row(model: "mid", statistics: stat("mid", iqm: 2, q1: 1.9, q3: 2.1)),
        ]
        let wide = ResponseTimeList.Row(model: "wide", statistics: stat("wide", iqm: 3, q1: 2.9, q3: 50))
        let axisShown = TopStats.axis(for: shown)
        #expect(axisShown.min == 0.9)
        #expect(axisShown.max == 2.1)
        #expect(TopStats.axis(for: shown + [wide]).max == 50)
    }

    @Test func defaultBaseURLIsMistralEU() {
        #expect(Settings.default.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(APIProvider.mistral.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(APIProvider.matching(baseURL: "https://api.eu.mistral.ai/v1") == .mistral)
    }
}
