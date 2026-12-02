import WidgetKit
import SwiftUI
import Foundation
import SpellCheckCore
import SpellCheckEngine
import SpellCheckStats

/// Desktop / Notification Center widget (issue #37): shows the same compact
/// stats as the menu-bar popover (#36) — the top fastest whitelisted models
/// with the box-plot axis scaled to the shown rows. Data is read from the
/// app's own persisted files (settings.json + response-times.json in
/// Application Support/SpellCheck), refreshed on a timeline.
@available(macOS 14, *)
@main
struct SpellCheckWidgetExtension: WidgetBundle {
    var body: some Widget {
        StatsWidget()
    }
}

@available(macOS 14, *)
struct StatsWidget: Widget {
    let kind: String = "io.spellcheck.app.stats"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StatsProvider()) { entry in
            StatsWidgetView(entry: entry)
        }
        .configurationDisplayName("SpellCheck stats")
        .description("The fastest whitelisted models and their learned response times.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@available(macOS 14, *)
struct StatsEntry: TimelineEntry {
    let date: Date
    let rows: [ResponseTimeList.Row]
}

@available(macOS 14, *)
struct StatsProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatsEntry {
        StatsEntry(date: Date(), rows: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (StatsEntry) -> Void) {
        completion(StatsEntry(date: Date(), rows: currentRows()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatsEntry>) -> Void) {
        let entry = StatsEntry(date: Date(), rows: currentRows())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    /// Reads the app's persisted settings + learned response times and builds
    /// the try-order rows (same computation as the app itself).
    private func currentRows() -> [ResponseTimeList.Row] {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SpellCheck", isDirectory: true)
        guard let dir else { return [] }
        let settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: dir.appendingPathComponent("settings.json"))))
            ?? .default
        let estimator = ResponseTimeEstimator(fileURL: dir.appendingPathComponent("response-times.json"))
        return ResponseTimeList.rows(
            whitelist: WhitelistKeys.keys(for: settings),
            statistics: estimator.statistics()
        )
    }
}

@available(macOS 14, *)
struct StatsWidgetView: View {
    let entry: StatsEntry

    var body: some View {
        TopStatsView(rows: entry.rows, maxRows: 5)
            .containerBackground(.fill.tertiary, for: .widget)
    }
}
