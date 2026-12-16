import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SpellCheckCore

/// Which wire protocol a base URL speaks. Detected from the URL itself, so a
/// source can never be configured with a protocol that disagrees with it.
public enum APIProtocol: Equatable, Sendable {
    /// Anthropic's own Messages API (`POST /v1/messages`, `x-api-key`).
    case anthropicMessages
    /// OpenAI-compatible chat completions (Mistral, OpenAI, Gemini's
    /// OpenAI endpoint, DeepSeek, OpenRouter, Ollama, …).
    case openAICompatible

    public static func detect(baseURL: String) -> APIProtocol {
        let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() ?? ""
        if host == "api.anthropic.com" || host.hasSuffix(".anthropic.com") {
            return .anthropicMessages
        }
        return .openAICompatible
    }
}

/// Builds the right backend for one (key, base URL, model) — the single
/// place the protocol choice is made.
public enum SourceBackend {
    public static func make(apiKey: String, model: String, baseURL: String) -> any CorrectionBackend {
        switch APIProtocol.detect(baseURL: baseURL) {
        case .anthropicMessages:
            return AnthropicBackend(apiKey: apiKey, model: model, baseURL: baseURL)
        case .openAICompatible:
            return OpenAICompatibleBackend(apiKey: apiKey, model: model, baseURL: baseURL)
        }
    }
}

/// Backend for Claude via Anthropic's Messages API (raw HTTP — there is no
/// official Swift SDK). The shared + selected prompt go in the top-level
/// `system` field, the marked user text in one user message.
public struct AnthropicBackend: CorrectionBackend {
    public let apiKey: String
    public let model: String
    public let baseURL: String

    public static let apiVersion = "2026-10-21"
    /// Generous: a correction is roughly as long as its input, and hitting the
    /// cap would cut the corrected text off mid-sentence.
    public static let maxTokens = 16_000

    public var displayName: String { "Anthropic Messages API" }
    public var isReady: Bool { !apiKey.isEmpty }
    public var modelKey: String { model }

    public init(apiKey: String, model: String, baseURL: String) {
        self.apiKey = apiKey
        self.model = model
        self.baseURL = baseURL
    }

    struct Request: Encodable, Equatable {
        struct Message: Encodable, Equatable {
            let role: String
            let content: String
        }
        let model: String
        let max_tokens: Int
        let system: String?
        let messages: [Message]
    }

    struct Response: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        let content: [Block]?
        let stop_reason: String?
    }

    static func messagesURL(_ baseURL: String) -> URL? {
        guard let base = APIEndpoint.normalizeBaseURL(baseURL, fallback: APIProvider.anthropic.baseURL) else { return nil }
        if base.hasSuffix("/messages") { return URL(string: base) }
        return URL(string: base + "/messages")
    }

    /// Maps the provider-neutral messages onto the Messages API shape:
    /// system messages join into `system`, the rest stay in order.
    static func requestPayload(model: String, messages: [ChatMessage]) -> Request {
        let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        let turns = messages
            .filter { $0.role != .system }
            .map { Request.Message(role: $0.role.rawValue, content: $0.content) }
        return Request(model: model, max_tokens: maxTokens, system: system.isEmpty ? nil : system, messages: turns)
    }

    /// The text of every text block, joined; nil when there is none.
    static func text(from response: Response) -> String? {
        let text = (response.content ?? [])
            .filter { $0.type == "text" }
            .compactMap(\.text)
            .joined()
        return text.isEmpty ? nil : text
    }

    public func correct(text: String, prompt: String, sharedPrompt: String) async throws -> String {
        guard isReady else { throw CorrectionError.notConfigured }
        guard let url = Self.messagesURL(baseURL) else {
            throw CorrectionError.backendFailed("The API base URL is not valid")
        }
        let messages = PromptBuilder.messages(prompt: prompt, sharedPrompt: sharedPrompt, text: text)
        let payload = Self.requestPayload(model: model.isEmpty ? APIProvider.anthropic.defaultModel : model, messages: messages)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.timeoutInterval = OpenAICompatibleBackend.requestTimeout
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CorrectionError.backendFailed("Invalid response from the API server")
        }
        guard (200..<300).contains(http.statusCode) else {
            // Anthropic errors are {"type":"error","error":{"type","message"}},
            // which the shared sanitizer already reads.
            throw CorrectionError.http(status: http.statusCode, message: OpenAICompatibleBackend.errorMessage(from: data))
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw CorrectionError.unusableResponse(
                "The response from the model “\(model)” could not be read — it is not in the expected format."
            )
        }
        if decoded.stop_reason == "refusal" {
            throw CorrectionError.unusableResponse("The model “\(model)” declined this request.")
        }
        guard let content = Self.text(from: decoded) else {
            throw CorrectionError.emptyResponse
        }
        return content
    }
}
