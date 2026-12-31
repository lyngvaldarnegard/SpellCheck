using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace SpellCheck.Core;

public static class SettingsJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    /// <summary>
    /// Reads settings field by field. One damaged key or prompt is skipped
    /// instead of resetting everything. Throws only when the file is not a JSON object.
    /// </summary>
    public static Settings Parse(string json)
    {
        var root = JsonNode.Parse(json) as JsonObject ?? throw new JsonException("Not a JSON object");
        var defaults = new Settings();
        return new Settings
        {
            ApiSources = ReadList<ApiSource>(root["apiSources"])?.Select(Normalize).ToList() ?? LegacySource(root) ?? defaults.ApiSources,
            Prompts = ReadList<Prompt>(root["prompts"])?.Select(Normalize).Where(p => p.Name != "" || p.Text != "").ToList() ?? defaults.Prompts,
            SharedPrompt = Read<string>(root["sharedPrompt"]) ?? defaults.SharedPrompt,
            HotKey = Read<HotKey>(root["windowsHotKey"]) ?? defaults.HotKey,
            LaunchAtLogin = Read<bool?>(root["launchAtLogin"]) ?? false,
        };
    }

    public static string Serialize(Settings settings) => JsonSerializer.Serialize(settings, Options);

    /// <summary>Single-key settings from older Mac versions. The base URL is kept exactly as written.</summary>
    private static IReadOnlyList<ApiSource>? LegacySource(JsonObject root)
    {
        var key = Read<string>(root["apiKey"]);
        var url = Read<string>(root["baseURL"]);
        if (key is null && url is null) return null;
        var models = ReadList<string>(root["whitelistedModels"])?.Where(m => !string.IsNullOrWhiteSpace(m)).ToList() ?? [];
        if (models.Count == 0)
            models = new[] { Read<string>(root["model"]), Read<string>(root["backupModel"]) }
                .Where(m => !string.IsNullOrWhiteSpace(m)).Select(m => m!).Distinct().ToList();
        url ??= ApiProvider.Mistral.BaseUrl;
        return [new ApiSource
        {
            Id = ApiSource.FirstSourceId,
            Name = url == ApiProvider.Mistral.BaseUrl ? "Mistral EU" : "",
            ApiKey = key ?? "",
            BaseUrl = url,
            WhitelistedModels = models,
        }];
    }

    // JSON null can still land in non-nullable properties, so replace it.
    private static ApiSource Normalize(ApiSource s) => s with
    {
        Name = s.Name ?? "",
        ApiKey = s.ApiKey ?? "",
        BaseUrl = s.BaseUrl ?? "",
        WhitelistedModels = s.WhitelistedModels?.Where(m => m is not null).ToList() ?? [],
    };

    private static Prompt Normalize(Prompt p) => p with { Name = p.Name ?? "", Text = p.Text ?? "", Icon = p.Icon ?? "check" };

    private static T? Read<T>(JsonNode? node)
    {
        try { return node is null ? default : node.Deserialize<T>(Options); }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return default; }
    }

    private static List<T>? ReadList<T>(JsonNode? node) where T : class =>
        (node as JsonArray)?.Select(Read<T>).Where(x => x is not null).Select(x => x!).ToList();
}

/// <summary>Encrypts API keys at rest. Windows uses DPAPI; tests use a fake.</summary>
public interface ISecretProtector
{
    string Protect(string secret);
    /// <summary>Returns null when the value cannot be decrypted (for example on another PC).</summary>
    string? Unprotect(string stored);
}

public sealed class SettingsStore
{
    private const string EncryptedPrefix = "dpapi:";
    private readonly string path;
    private readonly ISecretProtector protector;

    public Settings Current { get; private set; }
    public bool IsFirstRun { get; }

    public SettingsStore(string directory, ISecretProtector protector)
    {
        Directory.CreateDirectory(directory);
        path = Path.Combine(directory, "settings.json");
        this.protector = protector;
        IsFirstRun = !File.Exists(path);
        Current = IsFirstRun ? new Settings() : Load();
    }

    private Settings Load()
    {
        try
        {
            var loaded = SettingsJson.Parse(File.ReadAllText(path));
            return loaded with { ApiSources = loaded.ApiSources.Select(s => s with { ApiKey = Decrypt(s.ApiKey) }).ToList() };
        }
        catch (JsonException)
        {
            // Keep the unreadable file so nothing is silently lost.
            File.Move(path, Path.Combine(Path.GetDirectoryName(path)!, $"settings.corrupt-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.json"), true);
            return new Settings();
        }
    }

    public void Save(Settings settings)
    {
        var onDisk = settings with { ApiSources = settings.ApiSources.Select(s => s with { ApiKey = Encrypt(s.ApiKey) }).ToList() };
        AtomicFile.Write(path, SettingsJson.Serialize(onDisk));
        Current = settings;
    }

    /// <summary>
    /// Takes the API keys, prompts and shared prompt from a Mac settings.json.
    /// The shortcut and launch-at-login choice stay as they are on this PC.
    /// </summary>
    public static Settings ImportFromMac(string json, Settings current)
    {
        var root = JsonNode.Parse(json) as JsonObject;
        if (root is null || !(root.ContainsKey("apiSources") || root.ContainsKey("prompts") || root.ContainsKey("apiKey")))
            throw new JsonException("This is not a SpellCheck settings file.");
        var imported = SettingsJson.Parse(json);
        return current with { ApiSources = imported.ApiSources, Prompts = imported.Prompts, SharedPrompt = imported.SharedPrompt };
    }

    private string Encrypt(string key) => key.Length == 0 ? "" : EncryptedPrefix + protector.Protect(key);

    private string Decrypt(string stored) =>
        stored.StartsWith(EncryptedPrefix, StringComparison.Ordinal) ? protector.Unprotect(stored[EncryptedPrefix.Length..]) ?? "" : stored;
}

public static class AtomicFile
{
    public static void Write(string path, string content)
    {
        var temp = path + ".tmp";
        File.WriteAllText(temp, content);
        File.Move(temp, path, true);
    }
}
