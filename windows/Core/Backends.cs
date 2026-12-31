using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace SpellCheck.Core;

public sealed class CorrectionException(string message) : Exception(message);

/// <summary>Talks to one API: Claude's own Messages API, or anything OpenAI-compatible.</summary>
public sealed class ApiClient(HttpClient http)
{
    public const string AnthropicVersion = "2026-10-21";
    private const int AnthropicMaxTokens = 16_000;
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(120);
    private static readonly TimeSpan ModelListTimeout = TimeSpan.FromSeconds(30);

    public static bool IsAnthropic(string baseUrl) =>
        Uri.TryCreate(baseUrl.Trim(), UriKind.Absolute, out var uri)
        && uri.Host.EndsWith(".anthropic.com", StringComparison.OrdinalIgnoreCase);

    private static bool IsMistral(string baseUrl) =>
        Uri.TryCreate(baseUrl.Trim(), UriKind.Absolute, out var uri)
        && uri.Host.EndsWith("mistral.ai", StringComparison.OrdinalIgnoreCase);

    /// <summary>Appends the path unless the user already typed the full address.</summary>
    public static Uri Endpoint(string baseUrl, string path)
    {
        var trimmed = baseUrl.Trim().TrimEnd('/');
        var full = trimmed.EndsWith(path, StringComparison.Ordinal) ? trimmed : trimmed + path;
        return Uri.TryCreate(full, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https"
            ? uri
            : throw new CorrectionException("The API base URL is not valid");
    }

    public async Task<string> CorrectAsync(ApiSource source, string model, string text, string instruction, string sharedPrompt, CancellationToken cancel)
    {
        var system = PromptBuilder.System(instruction, sharedPrompt);
        var user = PromptBuilder.User(text);
        var anthropic = IsAnthropic(source.BaseUrl);
        JsonObject body;
        if (anthropic)
        {
            // No temperature: this API version rejects it.
            body = new JsonObject
            {
                ["model"] = model,
                ["max_tokens"] = AnthropicMaxTokens,
                ["system"] = system,
                ["messages"] = new JsonArray(Message("user", user)),
            };
        }
        else
        {
            body = new JsonObject
            {
                ["model"] = model,
                ["messages"] = new JsonArray(Message("system", system), Message("user", user)),
                ["temperature"] = 0.2,
            };
            if (IsMistral(source.BaseUrl)) body["prompt_cache_key"] = PromptBuilder.CacheKey(sharedPrompt, instruction);
        }

        using var request = new HttpRequestMessage(HttpMethod.Post, Endpoint(source.BaseUrl, anthropic ? "/messages" : "/chat/completions"))
        {
            Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json"),
        };
        var (status, payload) = await SendAsync(request, source, RequestTimeout, cancel);
        if (!IsSuccess(status)) throw HttpFailure(status, payload);
        return anthropic ? ReadAnthropic(payload, model) : ReadOpenAI(payload, model);
    }

    /// <summary>The provider's model ids: "latest" names first, then alphabetical.</summary>
    public async Task<IReadOnlyList<string>> FetchModelsAsync(string apiKey, string baseUrl, CancellationToken cancel)
    {
        var endpoint = Endpoint(baseUrl, "/models");
        if (IsAnthropic(baseUrl)) endpoint = new UriBuilder(endpoint) { Query = "limit=1000" }.Uri;
        using var request = new HttpRequestMessage(HttpMethod.Get, endpoint);
        var (status, payload) = await SendAsync(request, new ApiSource { ApiKey = apiKey, BaseUrl = baseUrl }, ModelListTimeout, cancel);
        if (!IsSuccess(status)) throw HttpFailure(status, payload);
        try
        {
            return JsonNode.Parse(payload)!["data"]!.AsArray()
                .Select(m => m!["id"]!.GetValue<string>())
                // Gemini lists "models/<id>" but its chat endpoint takes the bare id.
                .Select(id => id.StartsWith("models/", StringComparison.Ordinal) ? id["models/".Length..] : id)
                .Where(id => id.Length > 0)
                .Distinct()
                .OrderBy(id => !id.Contains("latest", StringComparison.OrdinalIgnoreCase))
                .ThenBy(id => id, StringComparer.Ordinal)
                .ToList();
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NullReferenceException)
        {
            throw new CorrectionException("The model list could not be read. Check the base URL.");
        }
    }

    private async Task<(HttpStatusCode Status, string Body)> SendAsync(HttpRequestMessage request, ApiSource source, TimeSpan timeout, CancellationToken cancel)
    {
        var key = source.ApiKey.Trim();
        if (IsAnthropic(source.BaseUrl))
        {
            request.Headers.TryAddWithoutValidation("x-api-key", key);
            request.Headers.Add("anthropic-version", AnthropicVersion);
        }
        else if (key.Length > 0)
        {
            request.Headers.TryAddWithoutValidation("Authorization", "Bearer " + key);
        }
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));

        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(timeout);
        try
        {
            using var response = await http.SendAsync(request, limit.Token).ConfigureAwait(false);
            return (response.StatusCode, await response.Content.ReadAsStringAsync(limit.Token).ConfigureAwait(false));
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
        {
            throw new CorrectionException($"No answer from {request.RequestUri!.Host} within {timeout.TotalSeconds:0} seconds");
        }
        catch (HttpRequestException e)
        {
            throw new CorrectionException($"Could not reach {request.RequestUri!.Host}: {e.Message}");
        }
    }

    private static JsonObject Message(string role, string content) => new() { ["role"] = role, ["content"] = content };

    private static bool IsSuccess(HttpStatusCode status) => (int)status is >= 200 and < 300;

    /// <summary>A short summary only: the full body may repeat the user's text.</summary>
    private static CorrectionException HttpFailure(HttpStatusCode status, string body)
    {
        var message = "The API request failed";
        try
        {
            // Gemini wraps its error object in an array.
            var node = JsonNode.Parse(body);
            var root = (node is JsonArray { Count: > 0 } array ? array[0] : node) as JsonObject;
            var found = (root?["error"] as JsonObject)?["message"] ?? root?["message"] ?? root?["detail"];
            if (found is JsonValue value && value.TryGetValue<string>(out var text) && text.Length > 0)
                message = text.Length > 200 ? text[..200] : text;
        }
        catch (JsonException) { }
        return new CorrectionException($"The API request failed with status {(int)status}: {message}");
    }

    private static CorrectionException Unreadable(string model) =>
        new($"The response from the model “{model}” could not be read. Check the model name and base URL in Settings, or try a different model.");

    private static string ReadOpenAI(string payload, string model)
    {
        try
        {
            var choice = JsonNode.Parse(payload)!["choices"]![0]!;
            var content = choice["message"]!["content"];
            // Some providers send a list of text parts instead of one string.
            var text = content is JsonArray parts
                ? string.Concat(parts.Select(p => (p as JsonObject)?["text"]?.GetValue<string>()))
                : content?.GetValue<string>();
            if (choice["finish_reason"]?.ToString() == "length") throw CutOff(model);
            return NotEmpty(text);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NullReferenceException or ArgumentOutOfRangeException)
        {
            throw Unreadable(model);
        }
    }

    private static string ReadAnthropic(string payload, string model)
    {
        try
        {
            var root = JsonNode.Parse(payload)!;
            switch (root["stop_reason"]?.ToString())
            {
                case "refusal": throw new CorrectionException($"The model “{model}” declined this request.");
                case "max_tokens": throw CutOff(model);
            }
            return NotEmpty(string.Concat(root["content"]!.AsArray()
                .Where(b => b?["type"]?.ToString() == "text")
                .Select(b => b!["text"]?.GetValue<string>())));
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NullReferenceException)
        {
            throw Unreadable(model);
        }
    }

    /// <summary>Half an answer must never replace the whole text.</summary>
    private static CorrectionException CutOff(string model) => new($"The answer from “{model}” was cut off because the text is too long.");

    private static string NotEmpty(string? text) =>
        string.IsNullOrWhiteSpace(text) ? throw new CorrectionException("The API returned an empty result") : text;
}
