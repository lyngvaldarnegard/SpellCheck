using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;

namespace SpellCheck.E2E;

/// <summary>A local stand-in for the AI provider. It corrects "are a" to "is a".</summary>
internal sealed class FakeApi
{
    public const string Url = "http://localhost:18765/v1";
    private readonly HttpListener listener = new();

    public ConcurrentQueue<(string Model, string System, string Text)> Requests { get; } = new();
    public volatile int DelayMilliseconds = 300;

    public FakeApi()
    {
        listener.Prefixes.Add("http://localhost:18765/");
        listener.Start();
        _ = Task.Run(async () => { while (true) _ = AnswerAsync(await listener.GetContextAsync()); });
    }

    private async Task AnswerAsync(HttpListenerContext context)
    {
        var (status, answer) = (200, """{"data":[{"id":"good-model"},{"id":"broken-model"},{"id":"other-model"}]}""");
        if (context.Request.Headers["Authorization"] != "Bearer test-key") (status, answer) = (401, """{"error":{"message":"Wrong key"}}""");
        else if (context.Request.HttpMethod == "POST")
        {
            var body = JsonNode.Parse(await new StreamReader(context.Request.InputStream, Encoding.UTF8).ReadToEndAsync())!;
            var model = body["model"]!.ToString();
            var user = body["messages"]![1]!["content"]!.ToString();
            var text = user[(user.IndexOf("<<<\n", StringComparison.Ordinal) + 4)..user.LastIndexOf("\n>>>", StringComparison.Ordinal)];
            Requests.Enqueue((model, body["messages"]![0]!["content"]!.ToString(), text));
            await Task.Delay(DelayMilliseconds);
            (status, answer) = model == "broken-model"
                ? (500, """{"error":{"message":"Out of order"}}""")
                : (200, new JsonObject { ["choices"] = new JsonArray(new JsonObject { ["message"] = new JsonObject { ["content"] = text.Replace("are a", "is a") } }) }.ToJsonString());
        }
        var bytes = Encoding.UTF8.GetBytes(answer);
        context.Response.StatusCode = status;
        context.Response.ContentType = "application/json";
        await context.Response.OutputStream.WriteAsync(bytes);
        context.Response.Close();
    }
}
