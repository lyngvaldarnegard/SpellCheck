using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SpellCheck.Core;

/// <summary>Provider presets. The base URLs must match APIProvider in the Mac app.</summary>
public sealed record ApiProvider(string DisplayName, string BaseUrl, string DefaultModel)
{
    /// <summary>EU endpoint on purpose: the global Mistral URL does not work for the owner.</summary>
    public static readonly ApiProvider Mistral = new("Mistral", "https://api.eu.mistral.ai/v1", "mistral-small-latest");
    public static readonly ApiProvider Anthropic = new("Claude", "https://api.anthropic.com/v1", "claude-haiku-5-5");
    public static readonly ApiProvider Gemini = new("Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-flash-latest");
    public static readonly ApiProvider OpenAI = new("OpenAI", "https://api.openai.com/v1", "gpt-4o-mini");
    public static readonly ApiProvider DeepSeek = new("DeepSeek", "https://api.deepseek.com/v1", "deepseek-chat");
    public static readonly ApiProvider OpenRouter = new("OpenRouter", "https://openrouter.ai/api/v1", "mistralai/mistral-small-latest");
    public static readonly ApiProvider Ollama = new("Ollama (local)", "http://localhost:11434/v1", "llama3.2");

    public static readonly IReadOnlyList<ApiProvider> All = [Mistral, Anthropic, Gemini, OpenAI, DeepSeek, OpenRouter, Ollama];

    public static ApiProvider? Matching(string baseUrl) => All.FirstOrDefault(p => p.BaseUrl == baseUrl.Trim());
}

/// <summary>One API key with its own base URL and ticked models. Same JSON shape as the Mac app.</summary>
public sealed record ApiSource
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; init; } = "";
    public string ApiKey { get; init; } = "";
    [JsonPropertyName("baseURL")] public string BaseUrl { get; init; } = "";
    public IReadOnlyList<string> WhitelistedModels { get; init; } = [];

    /// <summary>The fixed id the Mac app gives the first key; kept so both apps agree.</summary>
    public static readonly Guid FirstSourceId = new("5C0E0000-0000-4000-8000-00000000E001");

    public static ApiSource Default => new()
    {
        Id = FirstSourceId,
        Name = "Mistral EU",
        BaseUrl = ApiProvider.Mistral.BaseUrl,
        WhitelistedModels = [ApiProvider.Mistral.DefaultModel],
    };

    [JsonIgnore]
    public string DisplayName
    {
        get
        {
            if (Name.Trim().Length > 0) return Name.Trim();
            if (ApiProvider.Matching(BaseUrl) is { } provider) return provider.DisplayName;
            return Uri.TryCreate(BaseUrl.Trim(), UriKind.Absolute, out var uri) && uri.Host.Length > 0 ? uri.Host : "API key";
        }
    }
}

public sealed record Prompt
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; init; } = "";
    [JsonPropertyName("prompt")] public string Text { get; init; } = "";
    /// <summary>"check", "emoji:🚀" or "sf:star.fill" (a Mac symbol). Unknown values are kept but drawn as a check mark.</summary>
    public string Icon { get; init; } = "check";

    [JsonIgnore]
    public string Glyph => Icon switch
    {
        "pen" => "✎",
        "bolt" => "⚡",
        "question" => "?",
        "lines" => "≡",
        "translate" => "→",
        "sparkle" => "✨",
        _ when Icon.StartsWith("emoji:", StringComparison.Ordinal) && Icon.Length is > 6 and < 40 => Icon[6..],
        _ => "✓",
    };

    public static IReadOnlyList<Prompt> Defaults()
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("DefaultPrompts.json")!;
        return JsonSerializer.Deserialize<List<Prompt>>(stream, SettingsJson.Options)!;
    }
}

[Flags]
public enum HotKeyModifiers { None = 0, Alt = 1, Control = 2, Shift = 4, Windows = 8 }

/// <summary>Global shortcut: a Windows virtual-key code plus RegisterHotKey modifier bits.</summary>
public sealed record HotKey(int Key, HotKeyModifiers Modifiers)
{
    public static readonly HotKey Default = new('L', HotKeyModifiers.Alt);
    public static readonly HotKey None = new(0, HotKeyModifiers.None);

    [JsonIgnore] public bool IsSet => Key != 0 && Modifiers != HotKeyModifiers.None;
}

public sealed record Settings
{
    public const string DefaultSharedPrompt =
        "Follow the instruction exactly. Respond in the text's original language " +
        "unless the instruction explicitly asks for a translation or another language. " +
        "Return only the finished text — no explanations, preambles, apologies, " +
        "or artificial delimiters around it.";

    public IReadOnlyList<ApiSource> ApiSources { get; init; } = [ApiSource.Default];
    public string SharedPrompt { get; init; } = DefaultSharedPrompt;
    public IReadOnlyList<Prompt> Prompts { get; init; } = Prompt.Defaults();
    /// <summary>Named differently from the Mac field because key codes differ between the systems.</summary>
    [JsonPropertyName("windowsHotKey")] public HotKey HotKey { get; init; } = HotKey.Default;
    public bool LaunchAtLogin { get; init; }
}
