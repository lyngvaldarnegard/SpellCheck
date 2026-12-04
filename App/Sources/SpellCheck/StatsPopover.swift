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
    /// The total stays at most `maxRows`; a pinned model missing from `rows`
    /// (not timed yet) is added as an untimed row.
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
        if let pinnedModel, !pinnedModel.isEmpty, !shown.contains(where: { $0.model == pinnedModel }) {
            let pinnedRow = rows.first(where: { $0.model == pinnedModel }) ?? ResponseTimeList.Row(model: pinnedModel)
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

/// One horizontal box plot on a shared seconds axis: box = Q1–Q3, line =
/// median, red dot = IQM.
struct BoxPlot: View {
    let stat: ResponseTimeEstimator.ModelStatistics
    let axisMin: Double
    let axisMax: Double
    let width: CGFloat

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
            Text(SecondsFormat.string(stat.interQuartileMeanSeconds))
                .font(.system(size: 9))
                .foregroundStyle(Color.red)
                .offset(x: iqm + 6, y: 0)
            ForEach(Self.labelledPositions(q1: q1, median: median, q3: q3, stat: stat), id: \.position) { item in
                Text(item.text)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .offset(x: item.position, y: boxTop + boxHeight + 4 + CGFloat(item.line) * 11)
            }
        }
        .frame(width: width, height: boxTop + boxHeight + 30)
    }

    private static func labelledPositions(
        q1: CGFloat, median: CGFloat, q3: CGFloat,
        stat: ResponseTimeEstimator.ModelStatistics
    ) -> [(position: CGFloat, text: String, line: Int)] {
        let all: [(CGFloat, Double)] = [
            (q1, stat.firstQuartileSeconds),
            (median, stat.medianSeconds),
            (q3, stat.thirdQuartileSeconds),
        ]
        var lineEnds: [CGFloat] = [-.greatestFiniteMagnitude, -.greatestFiniteMagnitude]
        var kept: [(position: CGFloat, text: String, line: Int)] = []
        for (position, seconds) in all.sorted(by: { $0.0 < $1.0 }) {
            var line = 0
            while line < lineEnds.count && position - lineEnds[line] < 30 {
                line += 1
            }
            if line >= lineEnds.count { line = lineEnds.count - 1 }
            lineEnds[line] = position
            kept.append((position, SecondsFormat.string(seconds), line))
        }
        return kept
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

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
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
            .frame(width: 170, alignment: .leading)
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
                .padding(8)
        } else {
            let axis = TopStats.axis(for: shown)
            GeometryReader { geo in
                let plotWidth = max(80, geo.size.width - 190)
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
                .padding(8)
            }
            .frame(height: CGFloat(shown.count) * 58 + 16)
        }
    }
}
