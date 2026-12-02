import Foundation
import Testing
import SpellCheckCore
import SpellCheckEngine
import SpellCheckStats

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

    @Test func axisIsScaledToShownRowsOnly() {
        // The full list contains one very wide model; the compact view must
        // NOT let its Q3 stretch the axis (issue #36 decision).
        let shown = [
            ResponseTimeList.Row(model: "fast", statistics: stat("fast", iqm: 1, q1: 0.9, q3: 1.1)),
            ResponseTimeList.Row(model: "mid", statistics: stat("mid", iqm: 2, q1: 1.9, q3: 2.1)),
        ]
        let wide = ResponseTimeList.Row(model: "wide", statistics: stat("wide", iqm: 3, q1: 2.9, q3: 50))
        let axisShown = TopStats.axis(for: shown)
        #expect(axisShown.min == 0.9)
        #expect(axisShown.max == 2.1)
        let axisWithWide = TopStats.axis(for: shown + [wide])
        #expect(axisWithWide.max == 50)
    }

    @Test func whitelistKeysSpanAllSourcesWithHostPrefix() {
        var settings = Settings.default
        settings.apiSources = [
            APISource(baseURL: "https://api.mistral.ai/v1", whitelistedModels: ["mistral-small-latest", " deepseek-v4-1-flash-1017 "]),
            APISource(baseURL: "https://api.deepseek.com/v1", whitelistedModels: ["deepseek-v4-1-flash-1017"]),
        ]
        let keys = WhitelistKeys.keys(for: settings)
        #expect(keys == [
            "api.mistral.ai/mistral-small-latest",
            "api.mistral.ai/deepseek-v4-1-flash-1017",
            "api.deepseek.com/deepseek-v4-1-flash-1017",
        ])
    }
}
