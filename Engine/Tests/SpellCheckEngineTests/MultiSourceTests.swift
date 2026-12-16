import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SpellCheckCore
@testable import SpellCheckEngine

struct MultiSourceTests {

    @Test func protocolIsDetectedFromTheBaseURL() {
        #expect(APIProtocol.detect(baseURL: "https://api.anthropic.com/v1") == .anthropicMessages)
        #expect(APIProtocol.detect(baseURL: " https://api.anthropic.com/v1/ ") == .anthropicMessages)
        #expect(APIProtocol.detect(baseURL: "https://api.eu.mistral.ai/v1") == .openAICompatible)
        #expect(APIProtocol.detect(baseURL: "https://generativelanguage.googleapis.com/v1beta/openai") == .openAICompatible)
        #expect(APIProtocol.detect(baseURL: "") == .openAICompatible)
    }

    /// The EU Mistral URL must keep going to the OpenAI-compatible backend,
    /// untouched.
    @Test func euMistralStaysOnTheOpenAICompatibleBackend() {
        let backend = SourceBackend.make(apiKey: "k", model: "mistral-small-latest", baseURL: "https://api.eu.mistral.ai/v1")
        let openAI = backend as? OpenAICompatibleBackend
        #expect(openAI?.baseURL == "https://api.eu.mistral.ai/v1")
        #expect(SourceBackend.make(apiKey: "k", model: "claude-haiku-5-5", baseURL: "https://api.anthropic.com/v1") is AnthropicBackend)
    }

    @Test func anthropicPayloadMovesSystemPromptToTopLevel() {
        let messages = PromptBuilder.messages(prompt: "Fix grammar", sharedPrompt: "Be brief", text: "teh text")
        let payload = AnthropicBackend.requestPayload(model: "claude-haiku-5-5", messages: messages)
        #expect(payload.model == "claude-haiku-5-5")
        #expect(payload.max_tokens == AnthropicBackend.maxTokens)
        #expect(payload.system?.contains("Fix grammar") == true)
        #expect(payload.messages.allSatisfy { $0.role != "system" })
        #expect(payload.messages.first?.role == "user")
        #expect(payload.messages.first?.content.contains("teh text") == true)
    }

    @Test func anthropicURLAndTextExtraction() throws {
        #expect(AnthropicBackend.messagesURL("https://api.anthropic.com/v1/")?.absoluteString == "https://api.anthropic.com/v1/messages")
        let json = """
        {"content":[{"type":"thinking","thinking":""},{"type":"text","text":"Hello "},{"type":"text","text":"world"}],"stop_reason":"end_turn"}
        """
        let response = try JSONDecoder().decode(AnthropicBackend.Response.self, from: Data(json.utf8))
        #expect(AnthropicBackend.text(from: response) == "Hello world")
        let empty = try JSONDecoder().decode(AnthropicBackend.Response.self, from: Data(#"{"content":[]}"#.utf8))
        #expect(AnthropicBackend.text(from: empty) == nil)
    }

    @Test func anthropicErrorBodyIsSummarised() {
        let body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        #expect(OpenAICompatibleBackend.errorMessage(from: body).contains("invalid x-api-key"))
    }

    @Test func modelListRequestUsesTheRightAuthPerProvider() {
        let claude = ModelCatalog.modelsRequest(apiKey: "c", baseURL: "https://api.anthropic.com/v1")
        #expect(claude?.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(claude?.value(forHTTPHeaderField: "x-api-key") == "c")
        #expect(claude?.value(forHTTPHeaderField: "anthropic-version") == AnthropicBackend.apiVersion)
        #expect(claude?.value(forHTTPHeaderField: "Authorization") == nil)

        let mistral = ModelCatalog.modelsRequest(apiKey: "m", baseURL: "https://api.eu.mistral.ai/v1")
        #expect(mistral?.url?.absoluteString == "https://api.eu.mistral.ai/v1/models")
        #expect(mistral?.value(forHTTPHeaderField: "Authorization") == "Bearer m")
        #expect(mistral?.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test func geminiModelsPrefixIsStripped() throws {
        let json = #"{"object":"list","data":[{"id":"models/gemini-flash-latest"},{"id":"models/gemini-2.5-pro"}]}"#
        let ids = try ModelCatalog.parseModelIDs(from: Data(json.utf8))
        #expect(ids.contains("gemini-flash-latest"))
        #expect(ids.contains("gemini-2.5-pro"))
        #expect(!ids.contains { $0.hasPrefix("models/") })
    }

    /// Fetching one provider's model list must never delete another
    /// provider's learned response times.
    @Test func scopedPurgeOnlyTouchesItsOwnKey() {
        let eu = UUID()
        let claude = UUID()
        let estimator = ResponseTimeEstimator(fileURL: nil)
        let euKey = ModelPool.key(sourceID: eu, model: "mistral-small-latest")
        let euOld = ModelPool.key(sourceID: eu, model: "mistral-retired")
        let claudeKey = ModelPool.key(sourceID: claude, model: "claude-haiku-5-5")
        for key in [euKey, euOld, claudeKey] {
            estimator.record(model: key, inputLength: 1000, seconds: 2)
        }
        estimator.purgeModels(notIn: [euKey], scope: { ModelPool.belongs($0, to: eu) })
        #expect(Set(estimator.statistics().map(\.model)) == [euKey, claudeKey])
    }

    /// Migration copies the single-key history to the first API key and
    /// leaves the old entries for a possible rollback; it runs only once.
    @Test func bareSamplesAreCopiedOnceToTheMigratedKey() {
        let estimator = ResponseTimeEstimator(fileURL: nil)
        estimator.record(model: "mistral-small-latest", inputLength: 1000, seconds: 2)
        let id = APISource.migratedSourceID
        let migratedKey = ModelPool.key(sourceID: id, model: "mistral-small-latest")
        estimator.copyBareModelSamples(toSourceID: id)
        #expect(Set(estimator.statistics().map(\.model)) == ["mistral-small-latest", migratedKey])
        #expect(estimator.ownEstimate(model: migratedKey, inputLength: 1000) != nil)

        // Later: the user purges the migrated model; a relaunch must not
        // bring it back from the bare entry.
        estimator.record(model: ModelPool.key(sourceID: id, model: "mistral-medium-latest"), inputLength: 1000, seconds: 3)
        estimator.purgeModels(notIn: [ModelPool.key(sourceID: id, model: "mistral-medium-latest")], scope: { ModelPool.belongs($0, to: id) })
        estimator.copyBareModelSamples(toSourceID: id)
        #expect(estimator.ownEstimate(model: migratedKey, inputLength: 1000) == nil)
    }

    @Test func rowsCarryDisplayLabels() {
        let row = ResponseTimeList.Row(model: "source:x/claude").labeled("claude · Claude")
        #expect(row.title == "claude · Claude")
        #expect(row.model == "source:x/claude")
        #expect(ResponseTimeList.Row(model: "mistral-small-latest").title == "mistral-small-latest")
    }
}
