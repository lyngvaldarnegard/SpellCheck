import Foundation

/// Learns how long the AI takes to answer and produces estimates for the
/// circular progress indicator.
///
/// One sample is recorded per successful request: the captured text's length
/// and the observed response time, attributed to the model that served it.
/// The estimate fits `seconds ≈ base + rate × length`: every request carries
/// a fixed overhead (network round trip, queueing, first token) that does
/// NOT shrink with the input, so a pure seconds-per-character rate collapses
/// to near zero for short texts (a one-word edit) and the progress ring
/// would spin many revolutions per second. The rate is the INTER-QUARTILE
/// MEAN (IQM) of the pairwise slopes between samples at different lengths
/// and the base is the IQM of the residuals `seconds − rate × length`
/// (clamped at zero): the top and bottom quarters of the sorted values are
/// discarded and the middle half is averaged, which uses more of the data
/// than a plain median while still trimming slow outliers (network stalls,
/// capacity hiccups). When all samples share a single length, no slope can
/// be separated from the base and the fit falls back to the pure
/// proportional IQM-of-rates model. Samples persist across launches in a
/// small JSON file; nothing sensitive (no text, no prompts, no keys) is
/// ever stored — only numbers.
public final class ResponseTimeEstimator: @unchecked Sendable {

    private struct Sample: Codable {
        let length: Int
        let seconds: Double
    }

    private struct Store: Codable {
        var models: [String: [Sample]] = [:]
    }

    /// Most recent samples kept per model (rolling window: when a model
    /// passes this count, the oldest samples are dropped — keeps the data
    /// fresh while giving the quartiles a big enough pool). Also the sample
    /// budget behind `explorationChance`.
    private static let maxSamplesPerModel = 100

    /// Learned response-time statistics for one model, shown in Settings.
    /// All times are normalized to seconds per 100 tokens (the standard
    /// estimate of 4 characters per token) so samples of different text
    /// lengths are comparable in the units the API actually bills.
    public struct ModelStatistics: Equatable, Sendable {
        public let model: String
        public let sampleCount: Int
        public let medianSeconds: Double
        public let interQuartileMeanSeconds: Double
        public let firstQuartileSeconds: Double
        public let thirdQuartileSeconds: Double
        public let minimumSeconds: Double
        public let maximumSeconds: Double

        public init(
            model: String,
            sampleCount: Int,
            medianSeconds: Double,
            interQuartileMeanSeconds: Double,
            firstQuartileSeconds: Double,
            thirdQuartileSeconds: Double,
            minimumSeconds: Double,
            maximumSeconds: Double
        ) {
            self.model = model
            self.sampleCount = sampleCount
            self.medianSeconds = medianSeconds
            self.interQuartileMeanSeconds = interQuartileMeanSeconds
            self.firstQuartileSeconds = firstQuartileSeconds
            self.thirdQuartileSeconds = thirdQuartileSeconds
            self.minimumSeconds = minimumSeconds
            self.maximumSeconds = maximumSeconds
        }
    }

    private let lock = NSLock()
    private var store: Store
    private let fileURL: URL?

    /// - Parameters:
    ///   - fileURL: where samples persist. Nil keeps samples in memory only
    ///     (used by tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            self.store = decoded
        } else {
            self.store = Store()
        }
    }

    /// Records one observed request duration.
    public func record(model: String, inputLength: Int, seconds: Double) {
        guard seconds > 0, inputLength >= 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        var samples = store.models[model] ?? []
        samples.append(Sample(length: inputLength, seconds: seconds))
        if samples.count > Self.maxSamplesPerModel {
            samples.removeFirst(samples.count - Self.maxSamplesPerModel)
        }
        store.models[model] = samples
        persist()
    }

    /// Estimated response time in seconds for a request of the given length:
    /// the learned `base + rate × length` fit, so even a one-word edit gets
    /// the model's real fixed overhead instead of a near-zero revolution.
    /// Uses this model's own samples; a model with no samples yet falls back
    /// to the fit learned across ALL recorded models (per the user's spec),
    /// so only the very first requests ever — with no data at all — return
    /// nil (the caller then uses one full ring revolution per second).
    public func estimate(model: String, inputLength: Int) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let own = store.models[model] ?? []
        let fallback = own.isEmpty
            ? store.models.values.flatMap { $0 }.suffix(Self.maxSamplesPerModel)
            : []
        let samples = own.isEmpty ? Array(fallback) : own
        guard let fit = Self.fit(samples) else { return nil }
        // No clamping (user decision): the raw learned estimate is used.
        return fit.base + fit.rate * Double(max(inputLength, 1))
    }

    /// Robust linear fit of the samples: `seconds ≈ base + rate × length`.
    /// The rate is the IQM of the pairwise slopes between samples at
    /// different lengths; the base is the IQM of the residuals
    /// `seconds − rate × length`. Both are clamped at zero. When every
    /// sample has the same length no slope can be separated from the base,
    /// so the fit degrades to the pure proportional IQM-of-rates model
    /// (base = 0). With very few values nothing is trimmed (a plain mean),
    /// which is the IQM's natural small-n behavior.
    private static func fit(_ samples: [Sample]) -> (base: Double, rate: Double)? {
        guard !samples.isEmpty else { return nil }
        var slopes: [Double] = []
        for i in samples.indices {
            for j in samples.indices where samples[j].length > samples[i].length {
                let deltaLength = Double(samples[j].length - samples[i].length)
                slopes.append((samples[j].seconds - samples[i].seconds) / deltaLength)
            }
        }
        guard !slopes.isEmpty else {
            let rates = samples
                .map { $0.seconds / Double(max($0.length, 1)) }
                .sorted()
            let rate = Self.mean(of: Self.interQuartileRange(of: rates))
            return (0, max(rate, 0))
        }
        let rate = max(Self.mean(of: Self.interQuartileRange(of: slopes.sorted())), 0)
        let residuals = samples
            .map { $0.seconds - rate * Double($0.length) }
            .sorted()
        let base = max(Self.mean(of: Self.interQuartileRange(of: residuals)), 0)
        return (base, rate)
    }

    /// Learned statistics for every tracked model, ranked by inter-quartile
    /// mean (fastest first) so the list reads as a speed ranking.
    public func statistics() -> [ModelStatistics] {
        lock.lock()
        defer { lock.unlock() }
        let all = store.models.keys.map { model -> ModelStatistics in
            // seconds per 100 tokens: length chars ≈ length/4 tokens,
            // so per 100 tokens = seconds * 100 / (length/4) = seconds * 400 / length.
            let rates = (store.models[model] ?? [])
                .map { $0.seconds / Double(max($0.length, 1)) * 400 }
                .sorted()
            let kept = Self.interQuartileRange(of: rates)
            return ModelStatistics(
                model: model,
                sampleCount: rates.count,
                medianSeconds: rates.isEmpty ? 0 : Self.median(of: rates),
                interQuartileMeanSeconds: rates.isEmpty ? 0 : Self.mean(of: kept),
                firstQuartileSeconds: rates.isEmpty ? 0 : Self.firstQuartile(of: rates),
                thirdQuartileSeconds: rates.isEmpty ? 0 : Self.thirdQuartile(of: rates),
                minimumSeconds: rates.first ?? 0,
                maximumSeconds: rates.last ?? 0
            )
        }
        return all.sorted {
            if $0.interQuartileMeanSeconds != $1.interQuartileMeanSeconds {
                return $0.interQuartileMeanSeconds < $1.interQuartileMeanSeconds
            }
            return $0.model < $1.model
        }
    }

    /// Rate-only estimate (no base latency), used for the whitelist speed
    /// ranking, which compares models by seconds per 100 tokens — the same
    /// number shown in Settings → Response Times. Returns nil when this
    /// model has no samples of its own (no all-models fallback): models
    /// without their own measured times are explored first so they earn a
    /// real number.
    public func ownEstimate(model: String, inputLength: Int) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let samples = store.models[model], !samples.isEmpty else { return nil }
        let rates = samples
            .map { $0.seconds / Double(max($0.length, 1)) }
            .sorted()
        let trim = rates.count / 4
        let kept = trim > 0 ? rates[trim..<(rates.count - trim)] : rates[...]
        let rate = kept.reduce(0, +) / Double(kept.count)
        // No clamping (user decision): the raw learned estimate is used.
        return rate * Double(max(inputLength, 1))
    }

    /// Chance that a request explores a random whitelisted model (uniformly)
    /// instead of serving the fastest one: `1 − progress`, where progress is
    /// the total recorded samples across `models` divided by their full
    /// capacity (`models.count × maxSamplesPerModel`). 100% when nothing is
    /// recorded yet, shrinking to 0% once every whitelisted model has a full
    /// rolling window — from then on the fastest model always serves.
    public func explorationChance(models: [String]) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard !models.isEmpty, Self.maxSamplesPerModel > 0 else { return 0 }
        let total = models.reduce(0) { $0 + (store.models[$1]?.count ?? 0) }
        let capacity = models.count * Self.maxSamplesPerModel
        let progress = Double(min(total, capacity)) / Double(capacity)
        return max(0, 1 - progress)
    }

    /// Drops all samples for models NOT in `kept` (the provider's current
    /// model list), so outdated models are neither estimated from nor shown.
    public func purgeModels(notIn kept: [String]) {
        lock.lock()
        defer { lock.unlock() }
        let keep = Set(kept)
        let before = store.models.count
        store.models = store.models.filter { keep.contains($0.key) }
        if store.models.count != before {
            persist()
        }
    }

    /// Migrates samples recorded under legacy bare model keys (before
    /// multi-source, keys were plain model IDs) to "<host>/<model>" keys of
    /// the given source host, so existing learned data keeps applying after
    /// the upgrade. Bare keys that already have a host-prefixed counterpart
    /// are dropped (the prefixed one wins); bare keys are never renamed for
    /// a different host. Persists when anything changed.
    public func migrateLegacyModelKeys(toHost host: String) {
        guard !host.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        for (key, samples) in store.models where !key.contains("/") {
            let prefixed = "\(host)/\(key)"
            if store.models[prefixed] == nil {
                store.models[prefixed] = samples
            }
            store.models.removeValue(forKey: key)
            changed = true
        }
        if changed {
            persist()
        }
    }

    /// Same as `purgeModels(notIn:)`, but scoped to one API source: only keys
    /// with the given "<host>/" prefix are considered, and within them only
    /// models NOT in `kept` are dropped. Other sources' samples are untouched.
    public func purgeModels(withKeyPrefix prefix: String, notIn kept: [String]) {
        lock.lock()
        defer { lock.unlock() }
        let keep = Set(kept)
        let before = store.models.count
        store.models = store.models.filter { key, _ in
            guard key.hasPrefix(prefix + "/") else { return true }
            let model = String(key[key.index(key.startIndex, offsetBy: prefix.count + 1)...])
            return keep.contains(model)
        }
        if store.models.count != before {
            persist()
        }
    }

    // MARK: Rate helpers (seconds per 1000 characters, sorted input required)

    private static func median(of sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    private static func mean(of values: ArraySlice<Double>) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    private static func firstQuartile(of sorted: [Double]) -> Double {
        median(of: Array(sorted.prefix((sorted.count + 1) / 2)))
    }

    private static func thirdQuartile(of sorted: [Double]) -> Double {
        median(of: Array(sorted.suffix((sorted.count + 1) / 2)))
    }

    /// The middle half of the sorted rates (the values the IQM averages).
    private static func interQuartileRange(of sorted: [Double]) -> ArraySlice<Double> {
        let trim = sorted.count / 4
        return trim > 0 ? sorted[trim..<(sorted.count - trim)] : sorted[...]
    }

    private func persist() {
        guard let fileURL else { return }
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
