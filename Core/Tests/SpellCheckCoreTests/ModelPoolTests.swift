import Foundation
import Testing
@testable import SpellCheckCore

struct ModelPoolTests {

    private let claudeID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let geminiID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    /// The user's real single-key setup must decode, keep the EU URL and
    /// gain no extra sources.
    @Test func legacySingleKeyFileDecodesUnchanged() throws {
        let json = """
        {"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","model":"mistral-small-latest",
         "backupModel":"","whitelistedModels":["mistral-small-latest","mistral-medium-latest"]}
        """
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(settings.apiKey == "k")
        #expect(settings.extraSources.isEmpty)
        #expect(!ModelPool.hasExtraModels(settings))
    }

    /// Downgrade safety: the main key, URL and models stay as top-level
    /// fields, so an older app version reading the file keeps working.
    @Test func encodingKeepsMainSourceFieldsAtTopLevel() throws {
        var settings = Settings(apiKey: "main", baseURL: "https://api.eu.mistral.ai/v1")
        settings.extraSources = [APISource(id: claudeID, name: "Claude", apiKey: "c",
                                           baseURL: APIProvider.anthropic.baseURL,
                                           whitelistedModels: ["claude-haiku-5-5"])]
        let data = try JSONEncoder().encode(settings)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["apiKey"] as? String == "main")
        #expect(object["baseURL"] as? String == "https://api.eu.mistral.ai/v1")
        #expect(object["extraSources"] != nil)
        let decoded = try JSONDecoder().decode(Settings.self, from: data)
        #expect(decoded == settings)
    }

    @Test func malformedExtraSourceIsDroppedNotFatal() throws {
        let json = """
        {"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1",
         "extraSources":[{"id":"not-a-uuid","apiKey":3},{"name":"Gemini","apiKey":"g"}]}
        """
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.apiKey == "k")
        #expect(settings.extraSources.map(\.name) == ["Gemini"])
    }

    @Test func poolKeepsBareMainKeysAndPrefixesExtraKeys() {
        var settings = Settings(apiKey: "m", whitelistedModels: ["mistral-small-latest"], baseURL: "https://api.eu.mistral.ai/v1")
        settings.extraSources = [
            APISource(id: claudeID, name: "Claude", apiKey: "c", baseURL: APIProvider.anthropic.baseURL,
                      whitelistedModels: ["claude-haiku-5-5", " claude-haiku-5-5 ", ""]),
            APISource(id: geminiID, name: "", apiKey: "g", baseURL: APIProvider.gemini.baseURL,
                      whitelistedModels: ["gemini-flash-latest"]),
        ]
        let entries = ModelPool.entries(for: settings)
        #expect(entries.map(\.key) == [
            "mistral-small-latest",
            "source:11111111-1111-1111-1111-111111111111/claude-haiku-5-5",
            "source:22222222-2222-2222-2222-222222222222/gemini-flash-latest",
        ])
        #expect(entries[0].baseURL == "https://api.eu.mistral.ai/v1")
        #expect(entries[1].apiKey == "c")
        #expect(ModelPool.hasExtraModels(settings))
        #expect(ModelPool.displayName(for: entries[1].key, settings: settings) == "claude-haiku-5-5 · Claude")
        // Unnamed source falls back to the preset name.
        #expect(ModelPool.displayName(for: entries[2].key, settings: settings) == "gemini-flash-latest · Gemini")
    }

    /// Two keys for the same provider must stay distinct (the rolled-back
    /// attempt keyed by host and crashed on exactly this).
    @Test func twoKeysForTheSameProviderNeverCollide() {
        var settings = Settings(apiKey: "m", baseURL: "https://api.eu.mistral.ai/v1")
        settings.extraSources = [
            APISource(id: claudeID, apiKey: "a", baseURL: APIProvider.anthropic.baseURL, whitelistedModels: ["claude-haiku-5-5"]),
            APISource(id: geminiID, apiKey: "b", baseURL: APIProvider.anthropic.baseURL, whitelistedModels: ["claude-haiku-5-5"]),
        ]
        let extra = ModelPool.entries(for: settings).filter { $0.sourceID != nil }
        #expect(extra.count == 2)
        #expect(Set(extra.map(\.key)).count == 2)
        #expect(Set(extra.map(\.apiKey)) == ["a", "b"])
    }

    @Test func emptyMainWhitelistUsesModelAndBackup() {
        let settings = Settings(model: "mistral-small-latest", backupModel: "mistral-medium-latest")
        #expect(ModelPool.mainModels(settings) == ["mistral-small-latest", "mistral-medium-latest"])
    }

    @Test func extraSourceWithoutTickedModelsDoesNotSwitchModes() {
        var settings = Settings(apiKey: "m")
        settings.extraSources = [APISource(apiKey: "c", baseURL: APIProvider.anthropic.baseURL)]
        #expect(!ModelPool.hasExtraModels(settings))
    }

    @Test func parseHandlesSlashesInModelIDsAndBareKeys() {
        let key = ModelPool.key(sourceID: claudeID, model: "mistralai/mistral-small-latest")
        let parsed = ModelPool.parse(key)
        #expect(parsed.sourceID == claudeID)
        #expect(parsed.model == "mistralai/mistral-small-latest")
        #expect(ModelPool.parse("mistral-small-latest").sourceID == nil)
        #expect(ModelPool.isMainSourceKey("mistralai/mistral-small-latest"))
        #expect(ModelPool.isMainSourceKey("source:not-a-uuid/x"))
        #expect(ModelPool.belongs(key, to: claudeID))
        #expect(!ModelPool.belongs(key, to: geminiID))
    }
}
