import Foundation
import Testing
@testable import SpellCheckCore

struct APIKeyMigrationTests {

    /// Sigurd's real single-key setup: becomes the first API key, with the
    /// EU URL kept exactly.
    @Test func singleKeyFileMigratesIntoTheFirstAPIKey() throws {
        let json = """
        {"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","model":"mistral-small-latest",
         "backupModel":"","whitelistedModels":["mistral-small-latest","mistral-medium-latest"]}
        """
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.apiSources.count == 1)
        let source = try #require(settings.apiSources.first)
        #expect(source.id == APISource.migratedSourceID)
        #expect(source.apiKey == "k")
        #expect(source.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(source.whitelistedModels == ["mistral-small-latest", "mistral-medium-latest"])
        #expect(source.displayName == "Mistral EU")
    }

    @Test func emptyWhitelistIsSeededFromModelAndBackup() throws {
        let json = #"{"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","model":"mistral-small-latest","backupModel":"mistral-medium-latest","whitelistedModels":[]}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.apiSources.first?.whitelistedModels == ["mistral-small-latest", "mistral-medium-latest"])
    }

    @Test func migrationIsStableAcrossDecodes() throws {
        let json = Data(#"{"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","model":"m"}"#.utf8)
        let first = try JSONDecoder().decode(Settings.self, from: json)
        let second = try JSONDecoder().decode(Settings.self, from: json)
        #expect(first == second)
    }

    /// Rollback safety: an older version reads the top-level single-key
    /// fields, mirrored from the first API key on every save.
    @Test func savingMirrorsTheFirstKeyIntoTheOldFields() throws {
        var settings = Settings.default
        settings.apiSources = [
            APISource(name: "Mistral EU", apiKey: "eu", baseURL: "https://api.eu.mistral.ai/v1", whitelistedModels: ["mistral-small-latest"]),
            APISource(name: "Claude", apiKey: "c", baseURL: APIProvider.anthropic.baseURL, whitelistedModels: ["claude-haiku-5-5"]),
        ]
        let data = try JSONEncoder().encode(settings)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["apiKey"] as? String == "eu")
        #expect(object["baseURL"] as? String == "https://api.eu.mistral.ai/v1")
        #expect(object["model"] as? String == "mistral-small-latest")
        #expect(object["whitelistedModels"] as? [String] == ["mistral-small-latest"])
        // The new app reads apiSources and ignores the mirror.
        let decoded = try JSONDecoder().decode(Settings.self, from: data)
        #expect(decoded == settings)
    }

    @Test func malformedAPIKeyIsDroppedNotFatal() throws {
        let json = """
        {"apiSources":[{"id":"not-a-uuid","apiKey":3},{"name":"Gemini","apiKey":"g"}],"sharedPrompt":"keep"}
        """
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.apiSources.map(\.name) == ["Gemini"])
        #expect(settings.sharedPrompt == "keep")
    }

    @Test func freshInstallDefaultsToMistralEU() {
        let source = Settings.default.apiSources.first
        #expect(source?.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(source?.whitelistedModels == ["mistral-small-latest"])
    }
}

struct ModelPoolTests {

    private let euID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let claudeID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    @Test func poolSpansEveryKeyInOrder() {
        var settings = Settings.default
        settings.apiSources = [
            APISource(id: euID, name: "Mistral EU", apiKey: "m", baseURL: "https://api.eu.mistral.ai/v1",
                      whitelistedModels: ["mistral-small-latest"]),
            APISource(id: claudeID, name: "", apiKey: "c", baseURL: APIProvider.anthropic.baseURL,
                      whitelistedModels: ["claude-haiku-5-5", " claude-haiku-5-5 ", ""]),
        ]
        let entries = ModelPool.entries(for: settings)
        #expect(entries.map(\.key) == [
            "source:11111111-1111-1111-1111-111111111111/mistral-small-latest",
            "source:22222222-2222-2222-2222-222222222222/claude-haiku-5-5",
        ])
        #expect(entries[0].baseURL == "https://api.eu.mistral.ai/v1")
        #expect(entries[1].apiKey == "c")
        #expect(ModelPool.displayName(for: entries[0].key, settings: settings) == "mistral-small-latest · Mistral EU")
        // Unnamed key falls back to the preset name.
        #expect(ModelPool.displayName(for: entries[1].key, settings: settings) == "claude-haiku-5-5 · Claude")
    }

    @Test func singleKeyPoolShowsPlainModelNames() {
        var settings = Settings.default
        settings.apiSources = [APISource(id: euID, apiKey: "m", baseURL: "https://api.eu.mistral.ai/v1", whitelistedModels: ["mistral-small-latest"])]
        let key = ModelPool.key(sourceID: euID, model: "mistral-small-latest")
        #expect(ModelPool.displayName(for: key, settings: settings) == "mistral-small-latest")
    }

    /// Two keys for the same provider must stay distinct (the rolled-back
    /// attempt keyed by host and crashed on exactly this).
    @Test func twoKeysForTheSameProviderNeverCollide() {
        var settings = Settings.default
        settings.apiSources = [
            APISource(id: euID, apiKey: "a", baseURL: APIProvider.anthropic.baseURL, whitelistedModels: ["claude-haiku-5-5"]),
            APISource(id: claudeID, apiKey: "b", baseURL: APIProvider.anthropic.baseURL, whitelistedModels: ["claude-haiku-5-5"]),
        ]
        let entries = ModelPool.entries(for: settings)
        #expect(entries.count == 2)
        #expect(Set(entries.map(\.key)).count == 2)
        #expect(Set(entries.map(\.apiKey)) == ["a", "b"])
    }

    @Test func parseHandlesSlashesInModelIDsAndForeignKeys() {
        let key = ModelPool.key(sourceID: claudeID, model: "mistralai/mistral-small-latest")
        #expect(ModelPool.parse(key)?.sourceID == claudeID)
        #expect(ModelPool.parse(key)?.model == "mistralai/mistral-small-latest")
        #expect(ModelPool.parse("mistral-small-latest") == nil)
        #expect(ModelPool.parse("source:not-a-uuid/x") == nil)
        #expect(ModelPool.belongs(key, to: claudeID))
        #expect(!ModelPool.belongs(key, to: euID))
    }
}
