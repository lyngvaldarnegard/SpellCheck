using System.Net;
using System.Text.Json.Nodes;
using SpellCheck.Core;

namespace SpellCheck.Tests;

/// <summary>Answers HTTP requests from a function and records what was sent.</summary>
internal sealed class FakeHttp(Func<string, (int Status, string Body)> answer) : HttpMessageHandler
{
    public List<(HttpRequestMessage Request, string Body)> Sent { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
    {
        var body = request.Content is null ? "" : await request.Content.ReadAsStringAsync(cancel);
        Sent.Add((request, body));
        var model = body.Length > 0 ? JsonNode.Parse(body)!["model"]!.ToString() : "";
        var (status, text) = answer(model);
        return new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(text) };
    }

    public ApiClient Client => new(new HttpClient(this));
}

public class ApiTests
{
    private const string OpenAIOk = """{"choices":[{"message":{"content":"Fixed"},"finish_reason":"stop"}]}""";

    private static ApiSource Source(ApiProvider provider) => new() { BaseUrl = provider.BaseUrl, ApiKey = "secret" };
    private static Task<string> Correct(FakeHttp http, ApiSource source) =>
        http.Client.CorrectAsync(source, "m", "teh text", "Fix it", "Shared", CancellationToken.None);

    [Fact]
    public async Task MistralUsesTheEuAddressExactly()
    {
        var http = new FakeHttp(_ => (200, OpenAIOk));
        Assert.Equal("Fixed", await Correct(http, ApiSource.Default with { ApiKey = "secret" }));
        var (request, body) = Assert.Single(http.Sent);
        Assert.Equal("https://api.eu.mistral.ai/v1/chat/completions", request.RequestUri!.ToString());
        Assert.Equal("Bearer secret", request.Headers.Authorization!.ToString());
        Assert.StartsWith("spellcheck-", JsonNode.Parse(body)!["prompt_cache_key"]!.ToString());
    }

    [Fact]
    public async Task ClaudeUsesItsOwnMessagesApi()
    {
        var http = new FakeHttp(_ => (200, """{"content":[{"type":"text","text":"Fixed"}],"stop_reason":"end_turn"}"""));
        Assert.Equal("Fixed", await Correct(http, Source(ApiProvider.Anthropic)));
        var (request, body) = Assert.Single(http.Sent);
        Assert.Equal("https://api.anthropic.com/v1/messages", request.RequestUri!.ToString());
        Assert.Equal("secret", request.Headers.GetValues("x-api-key").Single());
        Assert.Equal(ApiClient.AnthropicVersion, request.Headers.GetValues("anthropic-version").Single());
        var json = JsonNode.Parse(body)!.AsObject();
        Assert.False(json.ContainsKey("temperature"));
        Assert.Contains("Fix it", json["system"]!.ToString());
        Assert.Contains("teh text", json["messages"]![0]!["content"]!.ToString());
    }

    [Fact]
    public async Task GeminiModelNamesLoseTheirPrefixAndLatestComesFirst()
    {
        var http = new FakeHttp(_ => (200, """{"data":[{"id":"models/b"},{"id":"models/z-latest"},{"id":"models/a"},{"id":"models/a"}]}"""));
        Assert.Equal(["z-latest", "a", "b"], await http.Client.FetchModelsAsync("k", ApiProvider.Gemini.BaseUrl, default));
    }

    [Theory]
    [InlineData("""{"error":{"message":"Bad key"}}""", "Bad key")]
    [InlineData("""[{"error":{"message":"Bad key"}}]""", "Bad key")]
    [InlineData("""{"detail":"Bad key"}""", "Bad key")]
    [InlineData("<html>", "The API request failed")]
    public async Task ErrorsAreShortAndReadable(string body, string expected)
    {
        var error = await Assert.ThrowsAsync<CorrectionException>(() => Correct(new FakeHttp(_ => (401, body)), Source(ApiProvider.OpenAI)));
        Assert.Equal($"The API request failed with status 401: {expected}", error.Message);
    }

    [Theory]
    [InlineData("""{"choices":[{"message":{"content":"Half"},"finish_reason":"length"}]}""", "cut off")]
    [InlineData("""{"choices":[{"message":{"content":null}}]}""", "empty")]
    [InlineData("""{"choices":[]}""", "could not be read")]
    [InlineData("not json", "could not be read")]
    public async Task UnusableAnswersAreNeverPasted(string body, string expected)
    {
        var error = await Assert.ThrowsAsync<CorrectionException>(() => Correct(new FakeHttp(_ => (200, body)), Source(ApiProvider.OpenAI)));
        Assert.Contains(expected, error.Message);
    }

    private static Settings Pool(params string[] models) =>
        new() { ApiSources = [Source(ApiProvider.OpenAI) with { WhitelistedModels = models }] };

    [Fact]
    public async Task FastestModelIsUsedAndFailuresFallThrough()
    {
        var settings = Pool("slow", "broken", "fast");
        var keys = ModelPool.Entries(settings).ToDictionary(e => e.Model, e => e.Key);
        var times = new ResponseTimes(null);
        times.Record(keys["slow"], 100, 9);
        times.Record(keys["broken"], 100, 1);
        times.Record(keys["fast"], 100, 2);
        var log = new ModelStatusLog();
        var http = new FakeHttp(m => m == "broken" ? (500, "{}") : (200, OpenAIOk));
        var corrector = new RankedCorrector(http.Client, times, log, () => 0.9999);

        await corrector.CorrectAsync(settings, new string('x', 100), "p", default);

        Assert.Equal(["broken", "fast"], http.Sent.Select(s => JsonNode.Parse(s.Body)!["model"]!.ToString()));
        Assert.Equal(keys["fast"], log.LastAnswering);
        Assert.Contains("500", log.LastFailure(keys["broken"]));
    }

    [Fact]
    public void UntimedModelsAreTriedFirst()
    {
        var pool = ModelPool.Entries(Pool("timed", "new"));
        var times = new ResponseTimes(null);
        times.Record(pool[0].Key, 100, 0.1);
        var corrector = new RankedCorrector(new FakeHttp(_ => (200, "")).Client, times, new ModelStatusLog());
        Assert.Equal(["new", "timed"], corrector.Ranked(pool).Select(e => e.Model));
    }

    [Fact]
    public async Task KeysWithoutTextAreSkippedButLocalServersWork()
    {
        var noKey = new ApiSource { BaseUrl = ApiProvider.Gemini.BaseUrl, WhitelistedModels = ["a"] };
        var local = new ApiSource { BaseUrl = ApiProvider.Ollama.BaseUrl, WhitelistedModels = ["b"] };
        Assert.False(RankedCorrector.IsReady(new Settings { ApiSources = [noKey] }));
        var http = new FakeHttp(_ => (200, OpenAIOk));
        await new RankedCorrector(http.Client, new ResponseTimes(null), new ModelStatusLog())
            .CorrectAsync(new Settings { ApiSources = [noKey, local] }, "x", "p", default);
        Assert.Equal("localhost", Assert.Single(http.Sent).Request.RequestUri!.Host);
    }
}
