using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.Win32;
using SpellCheck.Core;

namespace SpellCheck.App;

/// <summary>Encrypts API keys so that only this Windows user can read them.</summary>
internal sealed class DpapiProtector : ISecretProtector
{
    public string Protect(string secret) =>
        Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(secret), null, DataProtectionScope.CurrentUser));

    public string? Unprotect(string stored)
    {
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(stored), null, DataProtectionScope.CurrentUser)); }
        catch (Exception e) when (e is CryptographicException or FormatException) { return null; }
    }
}

internal static class LaunchAtLogin
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    /// <summary>Also corrects the stored path when the .exe has been moved.</summary>
    public static void Apply(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled) key.SetValue("SpellCheck", $"\"{Environment.ProcessPath}\"");
        else key.DeleteValue("SpellCheck", false);
    }
}

internal static class Updates
{
    private const string TagPrefix = "windows-v";
    private const string Releases = "https://api.github.com/repos/lyngvaldarnegard/SpellCheck/releases?per_page=50";

    public static Version Current => Assembly.GetExecutingAssembly().GetName().Version!;

    /// <summary>The newest Windows release, or null when this one is the latest. Mac releases use other tags.</summary>
    public static async Task<(string Version, string Page)?> FindNewerAsync(HttpClient http)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, Releases);
        request.Headers.UserAgent.ParseAdd("SpellCheck");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var response = await http.SendAsync(request, limit.Token);
        response.EnsureSuccessStatusCode();
        var newest = JsonNode.Parse(await response.Content.ReadAsStringAsync(limit.Token))!.AsArray()
            .Where(r => !r!["draft"]!.GetValue<bool>() && !r["prerelease"]!.GetValue<bool>())
            .Select(r => (Tag: r!["tag_name"]!.ToString(), Page: r["html_url"]!.ToString()))
            .Where(r => r.Tag.StartsWith(TagPrefix, StringComparison.Ordinal))
            .Select(r => (Version: Version.TryParse(r.Tag[TagPrefix.Length..], out var v) ? v : new Version(0, 0), r.Page))
            .OrderByDescending(r => r.Version)
            .FirstOrDefault();
        return newest.Version is { } version && version > new Version(Current.Major, Current.Minor, Current.Build)
            ? (version.ToString(), newest.Page)
            : null;
    }

    public static void OpenPage(string url) => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
}
