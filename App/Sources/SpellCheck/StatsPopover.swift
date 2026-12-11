import AppKit
import Foundation
import SwiftUI
import SpellCheckEngine

/// Pure helpers behind the compact stats popover (issue #36): top-N rows,
/// box-plot axis scaled to the shown rows only.
enum TopStats {
    /// The rows to show: sorted by IQM ascending (fastest first; untimed
    /// models last, in try-order), capped at `maxRows`. `pinnedModel` (the
    /// last-used model) is always included — swapped in for the slowest shown
    /// row when it is not among the fastest `maxRows` — and keeps its own IQM
    /// position (it is marked with the green icon, not forced to the bottom).
    /// The total stays at most `maxRows`; a pinned model that is not in
    /// `rows` at all is ignored (it would displace a real row).
    static func shownRows(_ rows: [ResponseTimeList.Row], maxRows: Int, pinnedModel: String? = nil) -> [ResponseTimeList.Row] {
        guard maxRows > 0 else { return rows }
        let sorted = rows.enumerated().sorted { lhs, rhs in
            switch (lhs.element.statistics, rhs.element.statistics) {
            case let (a?, b?):
                if a.interQuartileMeanSeconds != b.interQuartileMeanSeconds {
                    return a.interQuartileMeanSeconds < b.interQuartileMeanSeconds
                }
                return lhs.offset < rhs.offset
            case (nil, nil): return lhs.offset < rhs.offset
            case (.some, nil): return true
            case (nil, .some): return false
            }
        }.map { $0.element }
        var shown = Array(sorted.prefix(maxRows))
        if let pinnedModel, !pinnedModel.isEmpty, !shown.contains(where: { $0.model == pinnedModel }),
           let pinnedRow = rows.first(where: { $0.model == pinnedModel }) {
            if !shown.isEmpty { shown.removeLast() }
            shown.append(pinnedRow)
            // Re-sort so the pinned row sits at its own IQM position.
            shown = shown.enumerated().sorted { lhs, rhs in
                switch (lhs.element.statistics, rhs.element.statistics) {
                case let (a?, b?): return a.interQuartileMeanSeconds < b.interQuartileMeanSeconds
                case (nil, nil): return lhs.offset < rhs.offset
                case (.some, nil): return true
                case (nil, .some): return false
                }
            }.map { $0.element }
        }
        return shown
    }

    /// Shared Q1–Q3 axis computed over the SHOWN rows only, so one wide
    /// outlier in the full list cannot stretch the compact diagram.
    static func axis(for rows: [ResponseTimeList.Row]) -> (min: Double, max: Double) {
        let timed = rows.compactMap(\.statistics)
        let min = timed.map(\.firstQuartileSeconds).min() ?? 0
        let max = Swift.max(timed.map(\.thirdQuartileSeconds).max() ?? 1, min + 0.1)
        return (min, max)
    }
}

/// One way of writing a duration, using the system's decimal separator.
enum SecondsFormat {
    static func string(_ seconds: Double) -> String {
        String(format: "%.1f s", locale: Locale.current, seconds)
    }
}

/// One label to place under a box plot: the axis position of its value and the
/// measured width of the text that will be drawn.
struct PlotLabel: Equatable {
    let anchor: CGFloat
    let width: CGFloat
}

/// Where one label's text is drawn: leading x offset of its own left edge and
/// which of the stacked label lines it sits on (0 is closest to the box).
struct PlotLabelPlacement: Equatable {
    let x: CGFloat
    let line: Int
}

/// Label geometry for the compact box plot (issue #36). Close values are still
/// stacked on separate lines so they never overlap, but every label is also
/// kept inside the plot: a bound sitting at the right end of the axis, or an
/// IQM dot near it, used to be drawn past the plot edge and was cut off by the
/// popover window.
enum PlotLabels {
    static let maximumLines = 2
    static let minimumGap: CGFloat = 4
    static let valueLabelGap: CGFloat = 6

    /// Leading x that keeps a text of `width` inside `0...containerWidth`,
    /// as close to its anchor as that allows.
    static func leadingX(for anchor: CGFloat, width: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let rightmost = Swift.max(containerWidth - width, 0)
        return Swift.min(Swift.max(anchor, 0), rightmost)
    }

    /// Placement for every label, in the order given. Labels claim a line in
    /// anchor order: the first line whose previous label ends at least
    /// `minimumGap` to the left, otherwise the line that ends earliest.
    static func placements(
        for labels: [PlotLabel],
        containerWidth: CGFloat,
        maxLines: Int = PlotLabels.maximumLines,
        minimumGap: CGFloat = PlotLabels.minimumGap
    ) -> [PlotLabelPlacement] {
        let lineCount = Swift.max(maxLines, 1)
        var lineEnds = [CGFloat](repeating: -.greatestFiniteMagnitude, count: lineCount)
        var placed = [PlotLabelPlacement](repeating: PlotLabelPlacement(x: 0, line: 0), count: labels.count)
        let order = labels.indices.sorted { labels[$0].anchor < labels[$1].anchor }
        for index in order {
            let label = labels[index]
            let x = leadingX(for: label.anchor, width: label.width, containerWidth: containerWidth)
            let free = lineEnds.firstIndex { x - $0 >= minimumGap }
            let line = free ?? lineEnds.indices.min { lineEnds[$0] < lineEnds[$1] } ?? 0
            lineEnds[line] = x + label.width
            placed[index] = PlotLabelPlacement(x: x, line: line)
        }
        return placed
    }

    /// Leading x for the value printed above the IQM dot: right of the dot when
    /// it fits, otherwise left of it, otherwise as far inside as possible.
    static func valueLabelX(
        for dot: CGFloat,
        width: CGFloat,
        containerWidth: CGFloat,
        gap: CGFloat = PlotLabels.valueLabelGap
    ) -> CGFloat {
        if dot + gap + width <= containerWidth { return dot + gap }
        if dot - gap - width >= 0 { return dot - gap - width }
        return leadingX(for: dot + gap, width: width, containerWidth: containerWidth)
    }
}

/// One horizontal box plot on a shared seconds axis: box = Q1–Q3, line =
/// median, red dot = IQM.
struct BoxPlot: View {
    let stat: ResponseTimeEstimator.ModelStatistics
    let axisMin: Double
    let axisMax: Double
    let width: CGFloat

    private static let labelSize: CGFloat = 9

    private static var labelFont: Font { Font.system(size: BoxPlot.labelSize) }

    private static var labelAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: BoxPlot.labelSize)]
    }

    private static func textWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: BoxPlot.labelAttributes).width
    }

    private func x(_ seconds: Double) -> CGFloat {
        let clamped = min(max(seconds, axisMin), axisMax)
        return CGFloat((clamped - axisMin) / Swift.max(axisMax - axisMin, 0.001)) * width
    }

    var body: some View {
        let boxTop: CGFloat = 9
        let boxHeight: CGFloat = 14
        let midY = boxTop + boxHeight / 2
        let q1 = x(stat.firstQuartileSeconds)
        let median = x(stat.medianSeconds)
        let q3 = x(stat.thirdQuartileSeconds)
        let iqm = x(stat.interQuartileMeanSeconds)
        let labels = Self.boundLabels(
            q1: q1, median: median, q3: q3,
            stat: stat
        )
        let placements = PlotLabels.placements(
            for: labels.map { PlotLabel(anchor: $0.position, width: Self.textWidth($0.text)) },
            containerWidth: width
        )
        let iqmText = SecondsFormat.string(stat.interQuartileMeanSeconds)
        let iqmLabelX = PlotLabels.valueLabelX(
            for: iqm,
            width: Self.textWidth(iqmText),
            containerWidth: width
        )
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.green.opacity(0.25))
                .frame(width: Swift.max(q3 - q1, 2), height: boxHeight)
                .offset(x: q1, y: boxTop)
            Path { p in
                p.move(to: CGPoint(x: median, y: boxTop))
                p.addLine(to: CGPoint(x: median, y: boxTop + boxHeight))
            }
            .stroke(Color.primary, lineWidth: 1.5)
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(Color.primary.opacity(0.6), lineWidth: 1))
                .offset(x: iqm - 4, y: midY - 4)
            Text(iqmText)
                .font(Self.labelFont)
                .foregroundStyle(Color.red)
                .offset(x: iqmLabelX, y: 0)
            ForEach(labels.indices, id: \.self) { index in
                Text(labels[index].text)
                    .font(Self.labelFont)
                    .foregroundStyle(.secondary)
                    .offset(
                        x: placements[index].x,
                        y: boxTop + boxHeight + 4 + CGFloat(placements[index].line) * 11
                    )
            }
        }
        .frame(width: width, height: boxTop + boxHeight + 30)
    }

    private struct BoundLabel {
        let position: CGFloat
        let text: String
    }

    private static func boundLabels(
        q1: CGFloat, median: CGFloat, q3: CGFloat,
        stat: ResponseTimeEstimator.ModelStatistics
    ) -> [BoundLabel] {
        [
            BoundLabel(position: q1, text: SecondsFormat.string(stat.firstQuartileSeconds)),
            BoundLabel(position: median, text: SecondsFormat.string(stat.medianSeconds)),
            BoundLabel(position: q3, text: SecondsFormat.string(stat.thirdQuartileSeconds)),
        ]
    }
}

/// One row of the compact stats list: model name + optional box plot.
struct StatsRowView: View {
    let row: ResponseTimeList.Row
    let axisMin: Double
    let axisMax: Double
    let plotWidth: CGFloat
    /// Same green "Answered the last request" marker as the Settings list.
    let isLastUsed: Bool

    static let labelColumnWidth: CGFloat = 170
    static let columnSpacing: CGFloat = 8
    static let contentPadding: CGFloat = 8

    var body: some View {
        HStack(alignment: .center, spacing: Self.columnSpacing) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(row.model)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isLastUsed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                            .help("Answered the last request")
                    }
                }
                if let stat = row.statistics {
                    Text("\(stat.sampleCount) samples · IQM \(SecondsFormat.string(stat.interQuartileMeanSeconds))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not timed yet")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: Self.labelColumnWidth, alignment: .leading)
            if let stat = row.statistics {
                BoxPlot(stat: stat, axisMin: axisMin, axisMax: axisMax, width: plotWidth)
            } else {
                Spacer(minLength: 0)
            }
        }
    }
}

/// The compact statistics popover shown on two-finger click (issue #36):
/// the top `maxRows` models of the whitelist try-order (the last-used model
/// always included and marked with a green check), with the box-plot axis scaled to the shown
/// rows only.
struct TopStatsView: View {
    let rows: [ResponseTimeList.Row]
    let maxRows: Int
    /// The model that answered last — always included when set, marked with a green check.
    let pinnedModel: String?

    init(rows: [ResponseTimeList.Row], maxRows: Int = 5, pinnedModel: String? = nil) {
        self.rows = rows
        self.maxRows = maxRows
        self.pinnedModel = pinnedModel
    }

    var body: some View {
        let shown = TopStats.shownRows(rows, maxRows: maxRows, pinnedModel: pinnedModel)
        if shown.isEmpty {
            Text("No response times learned yet — they are collected automatically as you use the app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(StatsRowView.contentPadding)
        } else {
            let axis = TopStats.axis(for: shown)
            GeometryReader { geo in
                let plotWidth = max(
                    80,
                    geo.size.width - StatsRowView.contentPadding * 2
                        - StatsRowView.labelColumnWidth - StatsRowView.columnSpacing
                )
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shown) { row in
                        StatsRowView(
                            row: row,
                            axisMin: axis.min,
                            axisMax: axis.max,
                            plotWidth: plotWidth,
                            isLastUsed: row.model == pinnedModel
                        )
                        .frame(height: 50)
                    }
                }
                .padding(StatsRowView.contentPadding)
            }
            .frame(height: CGFloat(shown.count) * 58 + 16)
        }
    }
}
