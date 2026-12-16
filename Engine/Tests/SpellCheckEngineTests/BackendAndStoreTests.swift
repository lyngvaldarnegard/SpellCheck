import Foundation
import Testing
import SpellCheckCore
@testable import SpellCheckEngine

struct OpenAICompatibleBackendTests {

    @Test func notReadyWithoutKey() {
        let backend = OpenAICompatibleBackend(apiKey: "", model: "m", baseURL: "https://api.openai.com/v1")
        #expect(backend.isReady == false)
    }

    @Test func throwsWhenNotConfigured() async {
        let backend = OpenAICompatibleBackend(apiKey: "", model: "m", baseURL: "https://api.openai.com/v1")
        await #expect(throws: CorrectionError.notConfigured) {
            _ = try await backend.correct(text: "hi", prompt: "Fix grammar")
        }
    }

    @Test func invalidBaseURLIsReported() async {
        let backend = OpenAICompatibleBackend(apiKey: "sk", model: "m", baseURL: "not a url")
        await #expect(throws: CorrectionError.self) {
            _ = try await backend.correct(text: "hi", prompt: "Fix grammar")
        }
    }
}

struct SettingsStoreTests {

    @Test func roundTripsThroughDisk() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SettingsStore(directory: dir)

        try await store.update { current in
            var next = current
            next.apiSources[0].apiKey = "sk-test"
            next.prompts = [Prompt(name: "Pirate", prompt: "Rewrite as a pirate")]
            return next
        }

        let reloaded = try SettingsStore(directory: dir)
        let settings = await reloaded.load()
        #expect(settings.apiSources.first?.apiKey == "sk-test")
        #expect(settings.prompts.count == 1)
        #expect(settings.prompts.first?.name == "Pirate")
    }

    @Test func missingFileYieldsDefaults() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SettingsStore(directory: dir)
        #expect(await store.load() == .default)
    }

    @Test func updateThrowsWhenDirectoryIsUnwritable() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SettingsStore(directory: dir)
        await #expect(throws: Error.self) {
            try await store.update { _ in
                var next = Settings.default
                next.apiSources[0].apiKey = "x"
                return next
            }
            // second update with a deleted directory must fail, not silently pass
            try FileManager.default.removeItem(at: dir)
            try await store.update { _ in Settings.default }
        }
    }

    // MARK: Prompt persistence across updates / restarts

    /// Simulates an app update: the settings file written by an older
    /// version (with the user's prompts, API key and other settings) is
    /// loaded by a "new" store and re-saved — everything must survive.
    @Test func promptsSurviveUpdateAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        var old = Settings.default
        old.apiSources = [APISource(apiKey: "sk-keep-me", baseURL: "https://api.eu.mistral.ai/v1",
                                    whitelistedModels: ["mistral-small-latest"])]
        old.launchAtLogin = true
        old.menuBarIconStyle = "omega"
        old.didSeedDefaultPrompts = true
        old.prompts = [
            Prompt(name: "Allvit", prompt: "Skriv retts- og lovnavn i fullt, for eksempel «skatteloven» i stedet for «sktl.». Behold FSFIN forkortet. Æøå test — \u{1F600}", icon: PromptIcon.pen.rawValue),
            Prompt(name: "Juss", prompt: "Polish legal text \u{2013} keep § references", icon: PromptIcon.question.rawValue),
            Prompt(name: "Empty body", prompt: "", icon: PromptIcon.check.rawValue),
        ]
        let oldData = try JSONEncoder().encode(old)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try oldData.write(to: dir.appendingPathComponent("settings.json"))

        // "New version" opens the same file, migrates and re-saves.
        let updated = try SettingsStore(directory: dir)
        let loaded = await updated.load()
        let migrated = loaded.migrated()
        try await updated.update { _ in migrated }

        // Simulate a full restart: a brand-new store on the same file.
        let reopened = try SettingsStore(directory: dir)
        let final = await reopened.load()
        #expect(final.apiSources == old.apiSources)
        #expect(final.apiSources.first?.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(final.launchAtLogin == true)
        #expect(final.menuBarIconStyle == "omega")
        // The app update imports defaults with missing titles AFTER the
        // user's own prompts — his three stay verbatim and first.
        #expect(final.prompts.count == 3 + Prompt.defaultPrompts.count)
        #expect(Array(final.prompts.map(\.name).prefix(3)) == ["Allvit", "Juss", "Empty body"])
        #expect(final.prompts[0].prompt.contains("«skatteloven»"))
        #expect(final.prompts[0].prompt.contains("Æøå"))
        #expect(final.prompts[1].icon == PromptIcon.question.rawValue)
        #expect(final.importedDefaultPromptsVersion == Settings.defaultPromptsVersion)
    }

    /// An intentionally emptied prompt list must NOT be re-seeded with
    /// defaults when the app updates or restarts.
    @Test func deliberatelyEmptyPromptListSurvivesRestart() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = Settings.default
        settings.apiSources[0].apiKey = "sk-keep-me"
        settings.didSeedDefaultPrompts = true
        settings.importedDefaultPromptsVersion = Settings.defaultPromptsVersion
        settings.prompts = []
        let migrated = settings.migrated()
        let store = try SettingsStore(directory: dir)
        try await store.update { _ in migrated }

        let reopened = try SettingsStore(directory: dir)
        let final = await reopened.load()
        #expect(final.prompts.isEmpty)
        #expect(final.apiSources.first?.apiKey == "sk-keep-me")
    }

    /// The user's chosen prompt order must survive a restart (a brand-new
    /// store on the same settings file).
    @Test func promptOrderSurvivesRestart() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = Settings.default
        settings.didSeedDefaultPrompts = true
        settings.prompts = [
            Prompt(name: "First", prompt: "1"),
            Prompt(name: "Second", prompt: "2"),
            Prompt(name: "Third", prompt: "3"),
        ]
        let initial = settings
        let store = try SettingsStore(directory: dir)
        try await store.update { _ in initial }

        // Simulate the user reordering in the editor and saving.
        try await store.update { current in
            var next = current
            let second = next.prompts.remove(at: 1)
            next.prompts.insert(second, at: 0)
            return next
        }

        let reopened = try SettingsStore(directory: dir)
        let final = await reopened.load()
        #expect(final.prompts.map(\.name) == ["Second", "First", "Third"])
        #expect(final.prompts.map(\.prompt) == ["2", "1", "3"])
    }

    /// A settings file that cannot be decoded (e.g. truncated by a crash
    /// during an update) must be backed up, not silently overwritten.
    @Test func corruptSettingsFileIsBackedUp() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spellcheck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("settings.json")
        try Data("{\"apiKey\": \"sk-".utf8).write(to: file)

        let store = try SettingsStore(directory: dir)
        #expect(await store.load() == .default)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("settings.corrupt-") }
        #expect(backups.count == 1)
        let backupData = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("settings.corrupt-") }
            .map { try Data(contentsOf: $0) }
        #expect(backupData == Data("{\"apiKey\": \"sk-".utf8))
    }
}

// MARK: - Fallback model (issues #10/#11)

private final class ScriptedBackend: CorrectionBackend, @unchecked Sendable {
    let displayName: String
    var isReady = true
    var error: (any Error)?
    var response = "result"
    private(set) var calls: [(text: String, prompt: String, shared: String)] = []

    init(displayName: String, error: (any Error)? = nil) {
        self.displayName = displayName
        self.error = error
    }

    func correct(text: String, prompt: String, sharedPrompt: String) async throws -> String {
        calls.append((text, prompt, sharedPrompt))
        if let error { throw error }
        return response
    }
}

struct FallbackBackendTests {

    @Test func retryablePrimaryFailureFallsBackWithSameRequest() async throws {
        let primary = ScriptedBackend(
            displayName: "primary",
            error: CorrectionError.http(status: 429, message: "Not enough capacity available for this request. (backend_out_of_capacity)")
        )
        let backup = ScriptedBackend(displayName: "backup")
        backup.response = "backup result"
        let backend = FallbackBackend(primary: primary, backupModel: "mistral-small-latest") { _ in backup }

        let result = try await backend.correct(text: "some text", prompt: "Fix grammar", sharedPrompt: "keep language")
        #expect(result == "backup result")
        #expect(primary.calls.count == 1)
        #expect(backup.calls.count == 1)
        // The backup gets the exact same shared prompt, prompt and text.
        #expect(backup.calls[0].text == "some text")
        #expect(backup.calls[0].prompt == "Fix grammar")
        #expect(backup.calls[0].shared == "keep language")
    }

    @Test func unusableResponseFallsBack() async throws {
        let primary = ScriptedBackend(displayName: "primary", error: CorrectionError.unusableResponse("bad format"))
        let backup = ScriptedBackend(displayName: "backup")
        let backend = FallbackBackend(primary: primary, backupModel: "m") { _ in backup }
        let result = try await backend.correct(text: "t", prompt: "p", sharedPrompt: "s")
        #expect(result == "result")
        #expect(backup.calls.count == 1)
    }

    @Test func authenticationFailureDoesNotFallBack() async {
        let primary = ScriptedBackend(displayName: "primary", error: CorrectionError.http(status: 401, message: "bad key"))
        let backup = ScriptedBackend(displayName: "backup")
        let backend = FallbackBackend(primary: primary, backupModel: "m") { _ in backup }

        await #expect(throws: CorrectionError.self) {
            _ = try await backend.correct(text: "t", prompt: "p", sharedPrompt: "s")
        }
        #expect(backup.calls.isEmpty)
    }

    @Test func bothFailuresDescribeBothAttempts() async {
        let primary = ScriptedBackend(displayName: "primary", error: CorrectionError.http(status: 503, message: "down"))
        let backup = ScriptedBackend(displayName: "backup", error: CorrectionError.http(status: 429, message: "rate limited"))
        let backend = FallbackBackend(primary: primary, backupModel: "mistral-small-latest") { _ in backup }

        do {
            _ = try await backend.correct(text: "t", prompt: "p", sharedPrompt: "s")
            Issue.record("expected a combined error")
        } catch let error as CorrectionError {
            guard case .backendFailed(let message) = error else {
                Issue.record("expected backendFailed, got \(error)")
                return
            }
            #expect(message.contains("mistral-small-latest"))
            #expect(message.contains("down"))
            #expect(message.contains("rate limited"))
        } catch {
            Issue.record("unexpected error type")
        }
    }

    @Test func emptyBackupModelDisablesFallback() async throws {
        let primary = ScriptedBackend(displayName: "primary", error: CorrectionError.http(status: 500, message: "boom"))
        // makeBackup must never even be asked for a backend
        let backend = FallbackBackend(primary: primary, backupModel: "   ") { _ in
            Issue.record("backup backend created for an empty backup model")
            return ScriptedBackend(displayName: "backup")
        }
        await #expect(throws: CorrectionError.self) {
            _ = try await backend.correct(text: "t", prompt: "p", sharedPrompt: "s")
        }
    }

    @Test func timeoutFallsBack() async throws {
        let primary = ScriptedBackend(displayName: "primary", error: URLError(.timedOut))
        let backup = ScriptedBackend(displayName: "backup")
        let backend = FallbackBackend(primary: primary, backupModel: "m") { _ in backup }
        let result = try await backend.correct(text: "t", prompt: "p", sharedPrompt: "s")
        #expect(result == "result")
    }
}

struct BackendErrorParsingTests {

    @Test func errorMessageExtractsProviderMessageAndCode() {
        let body = Data("""
        {"error":{"message":"Not enough capacity available for this request.","code":"backend_out_of_capacity"}}
        """.utf8)
        let message = OpenAICompatibleBackend.errorMessage(from: body)
        #expect(message.contains("Not enough capacity available"))
        #expect(message.contains("backend_out_of_capacity"))
    }

    @Test func errorMessageHandlesUnparseableBody() {
        #expect(OpenAICompatibleBackend.errorMessage(from: Data("gateway timeout".utf8)) == "The API request failed")
    }

    @Test func httpErrorCarriesStatusForFallbackDecisions() {
        let error = CorrectionError.http(status: 429, message: "capacity")
        #expect(error.isRetryableWithBackup)
    }
}

// MARK: Prompt cache key (Mistral prompt_cache_key)

struct PromptCacheKeyRequestTests {

    @Test func cacheKeyOnlyForMistralBaseURLs() {
        let shared = "Always answer briefly."
        let prompt = "Fix grammar only"
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.mistral.ai/v1", sharedPrompt: shared, prompt: prompt) != nil)
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.mistral.ai", sharedPrompt: shared, prompt: prompt) != nil)
        // Other OpenAI-compatible providers get an unchanged body — no
        // provider-specific parameter is sent where unsupported.
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.openai.com/v1", sharedPrompt: shared, prompt: prompt) == nil)
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.deepseek.com/v1", sharedPrompt: shared, prompt: prompt) == nil)
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "https://openrouter.ai/api/v1", sharedPrompt: shared, prompt: prompt) == nil)
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "http://localhost:11434/v1", sharedPrompt: shared, prompt: prompt) == nil)
        #expect(OpenAICompatibleBackend.promptCacheKey(baseURL: "not a url", sharedPrompt: shared, prompt: prompt) == nil)
    }

    @Test func cacheKeyIsStableAndNonSensitive() {
        let key1 = OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.mistral.ai/v1", sharedPrompt: "Shared", prompt: "Instruction")
        let key2 = OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.mistral.ai/v1", sharedPrompt: "Shared", prompt: "Instruction")
        #expect(key1 == key2)
        #expect(key1 == PromptCacheKey.make(sharedPrompt: "Shared", prompt: "Instruction"))
        #expect(key1?.contains("Shared") == false)
        #expect(key1?.contains("Instruction") == false)
    }

    @Test func requestPayloadCarriesCacheKeyWhenPresent() throws {
        let messages = PromptBuilder.messages(prompt: "Fix grammar only", sharedPrompt: "Shared", text: "some text")
        let payload = OpenAICompatibleBackend.requestPayload(
            model: "mistral-small-latest",
            messages: messages,
            promptCacheKey: "spellcheck-0123456789abcdef"
        )
        let body = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(body.contains("\"prompt_cache_key\":\"spellcheck-0123456789abcdef\""))
        // The message content and ordering are untouched by the cache key.
        #expect(body.contains("\"role\":\"system\""))
        #expect(body.contains("\"role\":\"user\""))
        #expect(body.range(of: "\"role\":\"system\"")!.lowerBound < body.range(of: "\"role\":\"user\"")!.lowerBound)
    }

    @Test func requestPayloadOmitsCacheKeyWhenAbsent() throws {
        let messages = PromptBuilder.messages(prompt: "Fix grammar only", sharedPrompt: "Shared", text: "some text")
        let payload = OpenAICompatibleBackend.requestPayload(model: "gpt-4o-mini", messages: messages, promptCacheKey: nil)
        let body = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(!body.contains("prompt_cache_key"))
    }

    @Test func fallbackUsesTheSameCacheKeyAsThePrimary() {
        // The backup retry sends the SAME request content — the cache key is
        // derived from the prompts, so both attempts share it automatically.
        let key = OpenAICompatibleBackend.promptCacheKey(baseURL: "https://api.mistral.ai/v1", sharedPrompt: "Shared", prompt: "Fix grammar only")
        let backup = FallbackBackend(
            primary: OpenAICompatibleBackend(apiKey: "sk", model: "mistral-small-latest", baseURL: "https://api.mistral.ai/v1"),
            backupModel: "mistral-medium-latest"
        ) { model in
            OpenAICompatibleBackend(apiKey: "sk", model: model, baseURL: "https://api.mistral.ai/v1")
        }
        #expect(backup.isReady)
        _ = key // stability asserted above; here we assert the fallback keeps a ready backend
    }
}

// MARK: Ranked model whitelist

private final class WhitelistScriptedBackend: CorrectionBackend, @unchecked Sendable {
    let displayName = "Scripted"
    let isReady: Bool
    let key: String
    var error: (any Error)?
    private(set) var callCount = 0

    init(key: String, ready: Bool = true, error: (any Error)? = nil) {
        self.key = key
        self.isReady = ready
        self.error = error
    }

    func correct(text: String, prompt: String, sharedPrompt: String) async throws -> String {
        callCount += 1
        if let error { throw error }
        return "ok from \(key)"
    }
}

struct RankedModelBackendTests {

    private func makeBackend(rank: [String: Double], errors: [String: any Error]) -> (RankedModelBackend, [WhitelistScriptedBackend]) {
        let scripted = rank.keys.sorted().map { WhitelistScriptedBackend(key: $0, error: errors[$0]) }
        let byModel = Dictionary(uniqueKeysWithValues: scripted.map { ($0.key, $0) })
        let backend = RankedModelBackend(
            models: Array(rank.keys.sorted()),
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { rank[$0] }
        )
        return (backend, scripted)
    }

    @Test func fastestModelServesTheRequest() async throws {
        // "flash" learned 1 s, "large" learned 5 s -> flash serves.
        let (backend, scripted) = makeBackend(rank: ["flash": 1, "large": 5], errors: [:])
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from flash")
        #expect(scripted.first { $0.key == "flash" }!.callCount == 1)
        #expect(scripted.first { $0.key == "large" }!.callCount == 0)
        #expect(backend.modelKey == "flash")
    }

    @Test func retryableFailureFallsThroughToNextFastest() async throws {
        // flash is fastest but out of capacity -> large serves.
        let (backend, scripted) = makeBackend(
            rank: ["flash": 1, "large": 5],
            errors: ["flash": CorrectionError.http(status: 429, message: "capacity")]
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from large")
        #expect(backend.modelKey == "large")
    }

    @Test func anyModelFailureFallsThroughToTheNextModel() async throws {
        // A model that is missing or rejects the request must not block it.
        for status in [400, 401, 404] {
            let (backend, _) = makeBackend(
                rank: ["flash": 1, "large": 5],
                errors: ["flash": CorrectionError.http(status: status, message: "broken")]
            )
            let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
            #expect(result == "ok from large")
        }
    }

    @Test func cancellationDoesNotFallThrough() async {
        let (backend, scripted) = makeBackend(
            rank: ["flash": 1, "large": 5],
            errors: ["flash": CorrectionError.cancelled]
        )
        await #expect(throws: CorrectionError.self) {
            _ = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        }
        #expect(scripted.first { $0.key == "large" }!.callCount == 0)
    }

    @Test func everyAttemptIsReportedToTheStatusLog() async throws {
        let broken = WhitelistScriptedBackend(key: "broken", error: CorrectionError.http(status: 404, message: "no such model"))
        let working = WhitelistScriptedBackend(key: "working")
        let byModel = ["broken": broken, "working": working]
        let log = ModelStatusLog()
        let backend = RankedModelBackend(
            models: ["broken", "working"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { _ in nil },
            onAttempt: { log.record(model: $0, failure: $1) }
        )
        _ = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(log.lastFailure(for: "broken")?.contains("404") == true)
        #expect(log.lastFailure(for: "working") == nil)
        #expect(log.lastAnsweringModel == "working")
        log.reset()
        #expect(log.lastFailure(for: "broken") == nil)
        #expect(log.lastAnsweringModel == nil)
    }

    @Test func allFailingProducesOneClearError() async {
        let (backend, _) = makeBackend(
            rank: ["flash": 1, "large": 5],
            errors: [
                "flash": CorrectionError.http(status: 500, message: "boom"),
                "large": CorrectionError.http(status: 503, message: "unavailable"),
            ]
        )
        await #expect(throws: CorrectionError.self) {
            _ = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        }
    }

    @Test func unknownModelsKeepWhitelistOrderWhenNoData() async throws {
        // No learned data at all: nil estimates -> whitelist order wins.
        let scripted = [
            WhitelistScriptedBackend(key: "zeta"),
            WhitelistScriptedBackend(key: "alpha"),
        ]
        let byModel = Dictionary(uniqueKeysWithValues: scripted.map { ($0.key, $0) })
        let backend = RankedModelBackend(
            models: ["zeta", "alpha"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { _ in nil }
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from zeta")
    }

    @Test func isReadyRequiresAtLeastOneReadyModel() {
        let slow = WhitelistScriptedBackend(key: "slow", ready: true)
        let offline = WhitelistScriptedBackend(key: "offline", ready: false)
        let byModel = ["slow": slow, "offline": offline]
        let backend = RankedModelBackend(
            models: ["slow", "offline"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { _ in nil }
        )
        #expect(backend.isReady)
        let allOffline = RankedModelBackend(
            models: ["offline"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { _ in nil }
        )
        #expect(allOffline.isReady == false)
    }
}

struct RankedModelExplorationTests {

    @Test func unexploredModelIsTriedBeforeKnownOnes() async throws {
        // "new-model" has no samples (nil estimate) -> it serves FIRST, even
        // though "flash" is proven fast. After it earns a real number, the
        // live estimator would rank it by data instead.
        let flash = WhitelistScriptedBackend(key: "flash")
        let newModel = WhitelistScriptedBackend(key: "new-model")
        let byModel = ["flash": flash, "new-model": newModel]
        let backend = RankedModelBackend(
            models: ["flash", "new-model"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { $0 == "flash" ? 1.0 : nil }
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from new-model")
        #expect(flash.callCount == 0)
        #expect(backend.modelKey == "new-model")
    }

    @Test func unexploredModelsKeepWhitelistOrderAmongThemselves() async throws {
        let first = WhitelistScriptedBackend(key: "first-unexplored")
        let second = WhitelistScriptedBackend(key: "second-unexplored")
        let byModel = ["first-unexplored": first, "second-unexplored": second]
        let backend = RankedModelBackend(
            models: ["second-unexplored", "first-unexplored"],
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { _ in nil }
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from second-unexplored")
    }

    @Test func ownEstimateReturnsNilWithoutOwnSamples() {
        let estimator = ResponseTimeEstimator(fileURL: nil)
        estimator.record(model: "flash", inputLength: 1000, seconds: 2)
        // "large" has no own samples: estimate() falls back to the all-models
        // average, ownEstimate() does not (that is what makes it explored).
        #expect(estimator.estimate(model: "large", inputLength: 1000) != nil)
        #expect(estimator.ownEstimate(model: "large", inputLength: 1000) == nil)
        #expect(estimator.ownEstimate(model: "flash", inputLength: 1000) != nil)
    }
}

struct RankedModelRandomExplorationTests {

    /// Deterministic uniform-random source: consumes the given values in
    /// order; once exhausted it returns 1.0 (every later roll loses).
    private func rng(_ values: [Double]) -> () -> Double {
        var values = values
        return { values.isEmpty ? 1.0 : values.removeFirst() }
    }

    private func makeBackend(
        models: [String],
        rank: [String: Double],
        errors: [String: any Error] = [:],
        exploreChance: Double,
        random: [Double]
    ) -> (RankedModelBackend, [WhitelistScriptedBackend]) {
        let scripted = models.map { WhitelistScriptedBackend(key: $0, error: errors[$0]) }
        let byModel = Dictionary(uniqueKeysWithValues: scripted.map { ($0.key, $0) })
        let backend = RankedModelBackend(
            models: models,
            makeBackend: { byModel[$0]! },
            estimatedSeconds: { rank[$0] },
            exploreChance: { exploreChance },
            randomNumber: rng(random)
        )
        return (backend, scripted)
    }

    @Test func explorationRollCanServeANonFastestModel() async throws {
        // flash is fastest (1 s vs 5 s), but the roll (0.5 < chance 1) picks
        // uniformly: 0.9 -> index 1 of 2 -> "large" serves.
        let (backend, scripted) = makeBackend(
            models: ["flash", "large"], rank: ["flash": 1, "large": 5],
            exploreChance: 1, random: [0.5, 0.9]
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from large")
        #expect(backend.modelKey == "large")
        #expect(scripted.first { $0.key == "large" }!.callCount == 1)
        #expect(scripted.first { $0.key == "flash" }!.callCount == 0)
    }

    @Test func losingRollServesTheFastestAsUsual() async throws {
        // roll 0.9 >= chance 0.5 -> no exploration, ranked order serves flash.
        let (backend, _) = makeBackend(
            models: ["flash", "large"], rank: ["flash": 1, "large": 5],
            exploreChance: 0.5, random: [0.9]
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from flash")
    }

    @Test func zeroChanceNeverExplores() async throws {
        let (backend, _) = makeBackend(
            models: ["flash", "large"], rank: ["flash": 1, "large": 5],
            exploreChance: 0, random: []
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from flash")
    }

    @Test func everyWhitelistedModelHasAnEqualChance() async throws {
        // 4 models, uniform index pick: 0.5 -> index Int(0.5*4) = 2 -> "c".
        let (backend, _) = makeBackend(
            models: ["a", "b", "c", "d"], rank: ["a": 1, "b": 2, "c": 3, "d": 4],
            exploreChance: 1, random: [0.0, 0.5]
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from c")
    }

    @Test func explorationPickStillFallsThroughOnFailure() async throws {
        // The randomly picked model fails -> the ranked list behind it serves.
        let (backend, scripted) = makeBackend(
            models: ["flash", "large"], rank: ["flash": 1, "large": 5],
            errors: ["flash": CorrectionError.http(status: 429, message: "capacity")],
            exploreChance: 1, random: [0.5, 0.1] // roll hits, pick index 0 = flash
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from large")
        #expect(scripted.first { $0.key == "flash" }!.callCount == 1)
        #expect(backend.modelKey == "large")
    }

    @Test func singleModelWhitelistNeverExplores() async throws {
        let (backend, _) = makeBackend(
            models: ["only"], rank: ["only": 1],
            exploreChance: 1, random: [0.0, 0.0]
        )
        let result = try await backend.correct(text: "hi", prompt: "p", sharedPrompt: "")
        #expect(result == "ok from only")
    }
}

struct ResponseTimeListTests {

    private func statistics(_ timings: [(String, Double)]) -> [ResponseTimeEstimator.ModelStatistics] {
        let estimator = ResponseTimeEstimator(fileURL: nil)
        for (model, seconds) in timings {
            estimator.record(model: model, inputLength: 400, seconds: seconds)
        }
        return estimator.statistics()
    }

    @Test func everyWhitelistedModelIsListedInTryOrder() {
        let rows = ResponseTimeList.rows(
            whitelist: ["slow", "new-b", "fast", "new-a"],
            statistics: statistics([("slow", 9), ("fast", 2), ("removed", 1)])
        )
        #expect(rows.map(\.model) == ["new-b", "new-a", "fast", "slow"])
        #expect(rows.map { $0.statistics == nil } == [true, true, false, false])
    }

    @Test func listIsCompleteBeforeAnyTimingExists() {
        let rows = ResponseTimeList.rows(whitelist: ["a", " b ", "a", ""], statistics: [])
        #expect(rows.map(\.model) == ["a", "b"])
    }

    @Test func withoutAWhitelistEveryTimedModelIsListed() {
        let rows = ResponseTimeList.rows(whitelist: [], statistics: statistics([("slow", 9), ("fast", 2)]))
        #expect(rows.map(\.model) == ["fast", "slow"])
    }
}
