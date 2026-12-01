import Foundation
import SpellCheckCore

/// Serves each request from a user-approved whitelist of models, ordered by
/// learned speed: the model with the fastest estimated response time serves
/// the request; if it fails for any reason other than cancellation, the next
/// one is tried, and so on. The user chooses which models are acceptable (quality/cost); the
/// app chooses which one to actually use (speed), from its own measured data.
///
/// The ranking is recomputed per request from the estimator, so it always
/// reflects the newest learned times. Ranking is independent of the request
/// size (all models scale with the same text), so a fixed reference length is
/// used. Models with no samples of their own are considered UNEXPLORED and
/// are tried first (in whitelist order), so every whitelisted model earns a
/// real measured number before the data-driven ranking takes over.
///
/// On top of that, each request may EXPLORE: with probability `exploreChance`
/// (1 − overall sample progress, so ~100% while the models are still being
/// sampled and 0% once every whitelisted model has a full rolling window), a
/// uniformly random whitelisted model is moved to the front of the serving
/// order — every whitelisted model has an equal chance. This keeps gathering
/// fresh samples for all models instead of only ever serving the fastest.
/// The rest of the ranked list stays behind the pick as the failure fallback.
public final class RankedModelBackend: CorrectionBackend, @unchecked Sendable {

    private let models: [String]
    private let makeBackend: (String) -> any CorrectionBackend
    private let estimatedSeconds: (String) -> Double?
    private let onAttempt: (String, String?) -> Void
    private let exploreChance: () -> Double
    private let randomNumber: () -> Double
    private let lock = NSLock()
    private var lastServingModel: String?

    /// - Parameters:
    ///   - models: the user's whitelist, in their chosen order (the tiebreak
    ///     for models with equal estimates).
    ///   - makeBackend: builds a concrete backend for one model id.
    ///   - estimatedSeconds: learned response-time estimate for one model at
    ///     a fixed reference length (nil = no data at all).
    ///   - onAttempt: told the outcome of every attempt: the model, and a
    ///     failure message (nil when the model answered).
    ///   - exploreChance: probability that this request explores a random
    ///     whitelisted model instead of the fastest (0 = never explore).
    ///   - randomNumber: uniform random in [0, 1); injectable for tests.
    public init(
        models: [String],
        makeBackend: @escaping (String) -> any CorrectionBackend,
        estimatedSeconds: @escaping (String) -> Double?,
        onAttempt: @escaping (String, String?) -> Void = { _, _ in },
        exploreChance: @escaping () -> Double = { 0 },
        randomNumber: @escaping () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.models = models
        self.makeBackend = makeBackend
        self.estimatedSeconds = estimatedSeconds
        self.onAttempt = onAttempt
        self.exploreChance = exploreChance
        self.randomNumber = randomNumber
    }

    public var displayName: String { "Ranked model whitelist" }

    public var isReady: Bool {
        models.contains { makeBackend($0).isReady }
    }

    /// The model that served the last request (for response-time
    /// attribution); before the first request, the model that would be
    /// tried first.
    public var modelKey: String {
        lock.lock()
        let last = lastServingModel
        lock.unlock()
        if let last { return last }
        return rankedModels().first ?? ""
    }

    public func correct(text: String, prompt: String, sharedPrompt: String) async throws -> String {
        var ordered = rankedModels()
        if let pick = explorationPick() {
            ordered.removeAll { $0 == pick }
            ordered.insert(pick, at: 0)
        }
        guard !ordered.isEmpty else { throw CorrectionError.notConfigured }
        var lastError: Error = CorrectionError.notConfigured
        for model in ordered {
            do {
                let result = try await makeBackend(model).correct(text: text, prompt: prompt, sharedPrompt: sharedPrompt)
                recordServing(model)
                onAttempt(model, nil)
                return result
            } catch {
                if Self.isCancellation(error) { throw error }
                lastError = error
                onAttempt(model, CorrectionEngine.message(for: error))
                // A broken model must not stop the request: try the next one.
            }
        }
        throw CorrectionError.backendFailed(
            "None of the whitelisted models could serve the request: \(CorrectionEngine.message(for: lastError))"
        )
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        return (error as? CorrectionError) == .cancelled
    }

    /// NSLock is unavailable in async contexts; this synchronous helper is.
    private func recordServing(_ model: String) {
        lock.lock()
        lastServingModel = model
        lock.unlock()
    }

    /// Uniformly random whitelisted model when the exploration roll succeeds
    /// (every whitelisted model has an equal chance); nil when exploration is
    /// disabled or the roll loses. The picked model is only moved to the front
    /// of the order — the ranked list behind it still serves as fallback.
    private func explorationPick() -> String? {
        guard models.count > 1 else { return nil }
        let chance = min(max(exploreChance(), 0), 1)
        guard chance > 0, randomNumber() < chance else { return nil }
        let index = min(Int(randomNumber() * Double(models.count)), models.count - 1)
        return models[index]
    }

    /// Whitelist ordered for serving: models WITHOUT their own measured
    /// times come FIRST (in whitelist order) so each is tried once and earns
    /// a real number; after that, data wins. Models with samples follow,
    /// fastest first. Swift's sort is not stable, so the whitelist index
    /// breaks ties explicitly.
    private func rankedModels() -> [String] {
        let entries = models.enumerated().map { entry -> (index: Int, model: String, seconds: Double?) in
            (entry.offset, entry.element, estimatedSeconds(entry.element))
        }
        let unexplored = entries.filter { $0.seconds == nil }.sorted { $0.index < $1.index }
        let explored = entries.compactMap { entry -> (index: Int, model: String, seconds: Double)? in
            guard let seconds = entry.seconds else { return nil }
            return (entry.index, entry.model, seconds)
        }
        let ranked = explored.sorted { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
            return lhs.index < rhs.index
        }
        return (unexplored + ranked).map(\.model)
    }
}
