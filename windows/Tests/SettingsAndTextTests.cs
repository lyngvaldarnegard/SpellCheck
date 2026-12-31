using System.Text.Json;
using SpellCheck.Core;

namespace SpellCheck.Tests;

public sealed class SettingsAndTextTests : IDisposable
{
    private sealed class Reverse : ISecretProtector
    {
        public string Protect(string s) => new(s.Reverse().ToArray());
        public string? Unprotect(string s) => Protect(s);
    }

    private readonly string dir = Directory.CreateTempSubdirectory("spellcheck").FullName;
    private string SettingsFile => Path.Combine(dir, "settings.json");
    private SettingsStore Open() => new(dir, new Reverse());
    public void Dispose() => Directory.Delete(dir, true);

    [Fact]
    public void NewInstallStartsWithMistralEuAndTheMacPrompts()
    {
        var settings = Open().Current;
        Assert.Equal("https://api.eu.mistral.ai/v1", Assert.Single(settings.ApiSources).BaseUrl);
        Assert.Equal(20, settings.Prompts.Count);
        Assert.Equal("Fix Grammar", settings.Prompts[0].Name);
        Assert.Equal(HotKey.Default, settings.HotKey);
    }

    [Fact]
    public void SettingsSurviveARestartAndKeysAreNotStoredInPlainText()
    {
        var store = Open();
        store.Save(store.Current with
        {
            ApiSources = [new ApiSource { Name = "Claude", ApiKey = "sk-secret", BaseUrl = ApiProvider.Anthropic.BaseUrl, WhitelistedModels = ["m"] }],
            HotKey = new HotKey('K', HotKeyModifiers.Control | HotKeyModifiers.Shift),
            LaunchAtLogin = true,
        });
        Assert.DoesNotContain("sk-secret", File.ReadAllText(SettingsFile));
        var reopened = Open().Current;
        Assert.Equal("sk-secret", reopened.ApiSources[0].ApiKey);
        Assert.Equal(["m"], reopened.ApiSources[0].WhitelistedModels);
        Assert.Equal(new HotKey('K', HotKeyModifiers.Control | HotKeyModifiers.Shift), reopened.HotKey);
        Assert.True(reopened.LaunchAtLogin);
    }

    [Fact]
    public void OneDamagedEntryDoesNotWipeTheRest()
    {
        File.WriteAllText(SettingsFile, """
            {"apiSources":[{"id":"nope"},{"name":"Good","apiKey":null}],"prompts":[5,{"name":"Mine","prompt":"Do it"}],"windowsHotKey":"x"}
            """);
        var settings = Open().Current;
        Assert.Equal("Good", Assert.Single(settings.ApiSources).Name);
        Assert.Equal("Mine", Assert.Single(settings.Prompts).Name);
        Assert.Equal(HotKey.Default, settings.HotKey);
    }

    [Fact]
    public void UnreadableFileIsKeptAsABackup()
    {
        File.WriteAllText(SettingsFile, "{ broken");
        Assert.NotEmpty(Open().Current.Prompts);
        Assert.Single(Directory.GetFiles(dir, "settings.corrupt-*.json"));
    }

    [Fact]
    public void MacSettingsCanBeImported()
    {
        const string mac = """
            {"hotKey":{"keyCode":37,"modifiers":524288},"launchAtLogin":true,"sharedPrompt":"Shared",
             "apiSources":[{"id":"5C0E0000-0000-4000-8000-00000000E001","name":"Mistral EU","apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","whitelistedModels":["mistral-small-latest"]}],
             "prompts":[{"id":"5C0E0000-0000-4000-8000-00000000E002","name":"Mine","prompt":"Do it","icon":"sf:star.fill"}]}
            """;
        var result = SettingsStore.ImportFromMac(mac, new Settings());
        Assert.Equal("k", result.ApiSources[0].ApiKey);
        Assert.Equal("https://api.eu.mistral.ai/v1", result.ApiSources[0].BaseUrl);
        Assert.Equal("sf:star.fill", Assert.Single(result.Prompts).Icon);
        Assert.Equal("Shared", result.SharedPrompt);
        Assert.Equal(HotKey.Default, result.HotKey);
        Assert.False(result.LaunchAtLogin);
        Assert.Throws<JsonException>(() => SettingsStore.ImportFromMac("""{"a":1}""", new Settings()));
    }

    [Fact]
    public void OldSingleKeyMacSettingsCanBeImported()
    {
        var result = SettingsStore.ImportFromMac("""{"apiKey":"k","baseURL":"https://api.eu.mistral.ai/v1","model":"a","backupModel":"b"}""", new Settings());
        var source = Assert.Single(result.ApiSources);
        Assert.Equal(["a", "b"], source.WhitelistedModels);
        Assert.Equal("https://api.eu.mistral.ai/v1", source.BaseUrl);
    }

    /// <summary>Guards against the Mac app changing its prompts, rules or addresses without this app following.</summary>
    [Fact]
    public void PromptsAndAddressesMatchTheMacApp()
    {
        var core = Path.Combine(RepoRoot(), "Core", "Sources", "SpellCheckCore");
        var swift = File.ReadAllText(Path.Combine(core, "Settings.swift"));
        foreach (var prompt in Prompt.Defaults())
            Assert.Contains(prompt.Text.Replace("\\", "\\\\").Replace("\n", "\\n").Replace("\"", "\\\""), swift);
        Assert.Equal(Prompt.Defaults().Count, swift.Split("        Prompt(\n").Length - 1);
        foreach (var provider in ApiProvider.All) Assert.Contains($"\"{provider.BaseUrl}\"", swift);

        static string Flat(string s) => s.Replace("\\\n", "").Replace("            ", "").Replace("    ", "").Replace("\n", " ");
        Assert.Contains(Settings.DefaultSharedPrompt, Flat(swift));
        var builder = Flat(File.ReadAllText(Path.Combine(core, "PromptBuilder.swift")));
        var rules = PromptBuilder.System("", "").Split("\n\n")[^1];
        Assert.Contains(rules, builder);
    }

    private static string RepoRoot()
    {
        var folder = new DirectoryInfo(AppContext.BaseDirectory);
        while (!Directory.Exists(Path.Combine(folder!.FullName, "Core", "Sources"))) folder = folder.Parent;
        return folder.FullName;
    }

    [Theory]
    [InlineData("\"Hi there\"", "hi there", "Hi there")]
    [InlineData("\"Hi there\"", "\"hi there\"", "\"Hi there\"")]
    [InlineData("\"One\" and \"two\"", "x", "\"One\" and \"two\"")]
    [InlineData("<<<\nHi\n>>>", "hi", "Hi")]
    [InlineData("a < b >> c", "x", "a < b >> c")]
    public void AnswerIsCleaned(string answer, string input, string expected) => Assert.Equal(expected, ResponseCleaner.Clean(answer, input));

    [Fact]
    public void SpacesAroundTheSelectionAndLineEndingsAreKept()
    {
        Assert.Equal(" Hello ", TextShape.Restore("Hello", " helo "));
        Assert.Equal("A\r\nB\r\n", TextShape.Restore("A\nB", "a\r\nb\r\n"));
    }

    [Fact]
    public void EmojiListIsReadFromTheMacCatalog()
    {
        Assert.True(EmojiCatalog.All.Count > 1800);
        Assert.Contains(EmojiCatalog.Search("rocket"), e => e.Symbol == "🚀");
    }

    [Fact]
    public void TimingsPersistAndPurgeOnlyTouchesOneKey()
    {
        var file = Path.Combine(dir, "times.json");
        Guid a = Guid.NewGuid(), b = Guid.NewGuid();
        var times = new ResponseTimes(file);
        times.Record(ModelPool.Key(a, "old"), 400, 2);
        times.Record(ModelPool.Key(b, "old"), 400, 3);
        times.Purge(a, ["new"]);
        var reopened = new ResponseTimes(file);
        Assert.Null(reopened.Timing(ModelPool.Key(a, "old")));
        Assert.Equal(3, reopened.Timing(ModelPool.Key(b, "old"))!.Iqm, 6);
    }

    [Fact]
    public void EstimateIncludesTheFixedOverhead()
    {
        var times = new ResponseTimes(null);
        foreach (var length in new[] { 100, 200, 300, 400 }) times.Record("m", length, 1 + length * 0.01);
        Assert.Equal(1.1, times.Estimate("m", 10)!.Value, 3);
        Assert.Equal(1.1, times.Estimate("unknown", 10)!.Value, 3);
        Assert.Equal(1 - 4 / 100.0, times.ExplorationChance(["m"]), 6);
    }
}
