import Foundation
import SwiftUI
import SpellCheckCore
import SpellCheckEngine

/// The whitelist try-order keys for a settings snapshot: every source's
/// whitelisted models keyed "<host>/<model>", de-duplicated.
public enum WhitelistKeys {
    public static func keys(for settings: SpellCheckCore.Settings) -> [String] {
        var seen = Set<String>()
        return settings.apiSources.flatMap { source in
            source.whitelistedModels
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { source.modelKey($0) }
        }
        .filter { seen.insert($0).inserted }
    }
}

/// Pure helpers behind the compact stats list (top-N rows, axis scaled to
/// the shown rows only) — shared by the menu-bar popover (issue #36), the
/// desktop widget (issue #37) and unit tests.
public enum TopStats {
    /// The rows to show: the top of the try-order list, capped at `maxRows`.
    public static func shownRows(_ rows: [ResponseTimeList.Row], maxRows: Int) -> [ResponseTimeList.Row] {
        guard maxRows > 0 else { return rows }
        return Array(rows.prefix(maxRows))
    }

    /// Shared Q1–Q3 axis computed over the SHOWN rows only, so one wide
    /// outlier in the full list cannot stretch the compact diagram.
    public static func axis(for rows: [ResponseTimeList.Row]) -> (min: Double, max: Double) {
        let timed = rows.compactMap(\.statistics)
        let min = timed.map(\.firstQuartileSeconds).min() ?? 0
        let max = Swift.max(timed.map(\.thirdQuartileSeconds).max() ?? 1, min + 0.1)
        return (min, max)
    }
}

/// One way of writing a duration, using the system's decimal separator.
public enum SecondsFormat {
    public static func string(_ seconds: Double) -> String {
        String(format: "%.1f s", locale: Locale.current, seconds)
    }
}

/// One horizontal box plot on a shared seconds axis: the box spans Q1–Q3,
/// the line is the median and the red dot marks the inter-quartile mean.
public struct BoxPlot: View {
    let stat: ResponseTimeEstimator.ModelStatistics
    let axisMin: Double
    let axisMax: Double
    let width: CGFloat

    public init(stat: ResponseTimeEstimator.ModelStatistics, axisMin: Double, axisMax: Double, width: CGFloat) {
        self.stat = stat
        self.axisMin = axisMin
        self.axisMax = axisMax
        self.width = width
    }

    private func x(_ seconds: Double) -> CGFloat {
        let clamped = min(max(seconds, axisMin), axisMax)
        return CGFloat((clamped - axisMin) / Swift.max(axisMax - axisMin, 0.001)) * width
    }

    public var body: some View {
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

/// One row of the compact stats list: model name + host label + optional
/// box plot on the shared axis.
public struct StatsRowView: View {
    let row: ResponseTimeList.Row
    let axisMin: Double
    let axisMax: Double
    let plotWidth: CGFloat

    public init(row: ResponseTimeList.Row, axisMin: Double, axisMax: Double, plotWidth: CGFloat) {
        self.row = row
        self.axisMin = axisMin
        self.axisMax = axisMax
        self.plotWidth = plotWidth
    }

    public var body: some View {
        let parsed = APISource.parseModelKey(row.model)
        let modelName = parsed?.model ?? row.model
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(modelName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let host = parsed?.host {
                    Text("hosted by \(host)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
            .frame(width: 150, alignment: .leading)
            if let stat = row.statistics {
                BoxPlot(stat: stat, axisMin: axisMin, axisMax: axisMax, width: plotWidth)
            } else {
                Spacer(minLength: 0)
            }
        }
    }
}

/// The compact statistics list shown by the menu-bar popover (#36) and the
/// desktop widget (#37): the top `maxRows` models of the whitelist try-order,
/// with the box-plot axis scaled to the shown rows only.
public struct TopStatsView: View {
    let rows: [ResponseTimeList.Row]
    let maxRows: Int

    public init(rows: [ResponseTimeList.Row], maxRows: Int = 5) {
        self.rows = rows
        self.maxRows = maxRows
    }

    public var body: some View {
        let shown = TopStats.shownRows(rows, maxRows: maxRows)
        if shown.isEmpty {
            Text("No response times learned yet — they are collected automatically as you use the app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(8)
        } else {
            let axis = TopStats.axis(for: shown)
            GeometryReader { geo in
                let plotWidth = max(80, geo.size.width - 170)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shown) { row in
                        StatsRowView(row: row, axisMin: axis.min, axisMax: axis.max, plotWidth: plotWidth)
                            .frame(height: 50)
                    }
                }
                .padding(8)
            }
            .frame(height: CGFloat(shown.count) * 58 + 16)
        }
    }
}
