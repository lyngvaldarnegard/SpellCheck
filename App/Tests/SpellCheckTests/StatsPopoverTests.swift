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

    @Test func shownRowsAreSortedByIQMFastestFirst() {
        let rows = [
            ResponseTimeList.Row(model: "slow", statistics: stat("slow", iqm: 9, q1: 8, q3: 10)),
            ResponseTimeList.Row(model: "untimed", statistics: nil),
            ResponseTimeList.Row(model: "fast", statistics: stat("fast", iqm: 1, q1: 0.9, q3: 1.1)),
            ResponseTimeList.Row(model: "mid", statistics: stat("mid", iqm: 5, q1: 4, q3: 6)),
        ]
        // IQM ascending, untimed last; cap holds.
        #expect(TopStats.shownRows(rows, maxRows: 3).map(\.model) == ["fast", "mid", "slow"])
        #expect(TopStats.shownRows(rows, maxRows: 99).map(\.model) == ["fast", "mid", "slow", "untimed"])
        #expect(TopStats.shownRows(rows, maxRows: 0).count == 4)
    }

    @Test func pinnedLastUsedModelIsIncludedAtItsIQMPosition() {
        let rows = (1...8).map { n in
            ResponseTimeList.Row(model: "m\(n)", statistics: stat("m\(n)", iqm: Double(n), q1: Double(n) - 0.1, q3: Double(n) + 0.1))
        }
        // Pinned model m7 is outside the fastest 5: swapped in, sorted by IQM.
        let shown = TopStats.shownRows(rows, maxRows: 5, pinnedModel: "m7")
        #expect(shown.map(\.model) == ["m1", "m2", "m3", "m4", "m7"])
        // Pinned model already among the fastest: pure IQM order, still 5.
        #expect(TopStats.shownRows(rows, maxRows: 5, pinnedModel: "m2").map(\.model) == ["m1", "m2", "m3", "m4", "m5"])
        // Unknown pinned model: plain fastest-5.
        #expect(TopStats.shownRows(rows, maxRows: 5, pinnedModel: "nope").map(\.model) == ["m1", "m2", "m3", "m4", "m5"])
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
        #expect(Settings.default.apiSources.first?.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(APIProvider.mistral.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(APIProvider.matching(baseURL: "https://api.eu.mistral.ai/v1") == .mistral)
    }
}

struct PlotLabelsTests {

    @Test func rightmostBoundLabelEndsAtThePlotEdge() {
        let placements = PlotLabels.placements(
            for: [PlotLabel(anchor: 0, width: 30), PlotLabel(anchor: 120, width: 30)],
            containerWidth: 120
        )
        #expect(placements[0].x == 0)
        #expect(placements[1].x == 90)
    }

    @Test func everyLabelStaysInsideThePlot() {
        let labels = [
            PlotLabel(anchor: 0, width: 30),
            PlotLabel(anchor: 95, width: 30),
            PlotLabel(anchor: 120, width: 30),
        ]
        let placements = PlotLabels.placements(for: labels, containerWidth: 120)
        for (label, placement) in zip(labels, placements) {
            #expect(placement.x >= 0)
            #expect(placement.x + label.width <= 120)
        }
    }

    @Test func placementsFollowTheGivenOrderNotTheAxisOrder() {
        let placements = PlotLabels.placements(
            for: [PlotLabel(anchor: 120, width: 30), PlotLabel(anchor: 0, width: 30)],
            containerWidth: 120
        )
        #expect(placements[0].x == 90)
        #expect(placements[1].x == 0)
    }

    @Test func closeLabelsStackOnSeparateLines() {
        let placements = PlotLabels.placements(
            for: [PlotLabel(anchor: 100, width: 30), PlotLabel(anchor: 102, width: 30)],
            containerWidth: 120
        )
        // The right label is pulled back to 90, so both land close together and
        // the second one moves to the next line instead of overlapping.
        #expect(placements[0].x == 90)
        #expect(placements[0].line != placements[1].line)
    }

    @Test func labelsThatDoNotTouchShareOneLine() {
        let placements = PlotLabels.placements(
            for: [PlotLabel(anchor: 0, width: 30), PlotLabel(anchor: 60, width: 30)],
            containerWidth: 200
        )
        #expect(placements[0].line == 0)
        #expect(placements[1].line == 0)
    }

    @Test func narrowPlotsKeepLabelsAtTheLeftEdge() {
        #expect(PlotLabels.leadingX(for: 50, width: 30, containerWidth: 20) == 0)
    }

    @Test func valueLabelFlipsLeftOfTheDotNearTheRightEdge() {
        // 115 + 6 + 30 overflows the plot, so it goes left of the dot instead.
        #expect(PlotLabels.valueLabelX(for: 115, width: 30, containerWidth: 120) == 79)
        #expect(PlotLabels.valueLabelX(for: 10, width: 30, containerWidth: 120) == 16)
        // No room on either side: it is pulled back inside anyway.
        let squeezed = PlotLabels.valueLabelX(for: 58, width: 60, containerWidth: 60)
        #expect(squeezed >= 0)
        #expect(squeezed + 60 <= 60)
    }
}
