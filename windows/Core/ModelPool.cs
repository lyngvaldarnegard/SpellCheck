namespace SpellCheck.Core;

public sealed record PoolEntry(string Key, string Model, ApiSource Source);

/// <summary>Every ticked model from every API key. Keys use the source id, never the host, so two keys for one provider cannot collide.</summary>
public static class ModelPool
{
    public static string Key(Guid source, string model) => $"source:{source.ToString().ToUpperInvariant()}/{model}";

    public static bool Belongs(string key, Guid source) => key.StartsWith(Key(source, ""), StringComparison.Ordinal);

    public static IReadOnlyList<PoolEntry> Entries(Settings settings) => settings.ApiSources
        .SelectMany(s => s.WhitelistedModels.Select(m => m.Trim()).Where(m => m.Length > 0).Select(m => new PoolEntry(Key(s.Id, m), m, s)))
        .DistinctBy(e => e.Key)
        .ToList();

    public static string DisplayName(PoolEntry entry, IReadOnlyList<PoolEntry> pool) =>
        pool.Select(e => e.Source.Id).Distinct().Count() > 1 ? $"{entry.Model} · {entry.Source.DisplayName}" : entry.Model;
}

/// <summary>Which model answered last and which failed, for this session only. Never holds user text.</summary>
public sealed class ModelStatusLog
{
    private readonly Lock gate = new();
    private readonly Dictionary<string, string> failures = [];
    private string? lastAnswering;

    public string? LastAnswering { get { lock (gate) return lastAnswering; } }
    public string? LastFailure(string key) { lock (gate) return failures.GetValueOrDefault(key); }

    public void Answered(string key) { lock (gate) { failures.Remove(key); lastAnswering = key; } }
    public void Failed(string key, string message) { lock (gate) failures[key] = message; }
}

/// <summary>
/// Sends a request to the fastest ticked model and falls through to the next one
/// when a model fails. Models without timings go first so each gets measured, and
/// while samples are still being collected a random model is sometimes tried first.
/// </summary>
public sealed class RankedCorrector(ApiClient api, ResponseTimes times, ModelStatusLog log, Func<double>? random = null)
{
    private const int ReferenceLength = 1000;
    private readonly Func<double> random = random ?? Random.Shared.NextDouble;

    public static bool IsReady(Settings settings) => ModelPool.Entries(settings).Any(HasKey);

    /// <summary>Local servers such as Ollama need no key.</summary>
    private static bool HasKey(PoolEntry e) =>
        e.Source.ApiKey.Trim().Length > 0 || (Uri.TryCreate(e.Source.BaseUrl.Trim(), UriKind.Absolute, out var uri) && uri.IsLoopback);

    public IReadOnlyList<PoolEntry> Ranked(IReadOnlyList<PoolEntry> pool) => pool
        .OrderBy(e => times.OwnEstimate(e.Key, ReferenceLength) ?? double.MinValue)
        .ToList();

    /// <summary>Expected seconds for the progress ring; null when nothing has been measured yet.</summary>
    public double? Estimate(Settings settings, int length)
    {
        var first = Ranked(Usable(settings)).FirstOrDefault();
        return first is null ? null : times.Estimate(first.Key, length);
    }

    private static List<PoolEntry> Usable(Settings settings) => ModelPool.Entries(settings).Where(HasKey).ToList();

    public async Task<string> CorrectAsync(Settings settings, string text, string instruction, CancellationToken cancel)
    {
        var pool = Usable(settings);
        if (pool.Count == 0) throw new CorrectionException("No API key configured. Add one in SpellCheck Settings and tick at least one model.");
        var order = Ranked(pool).ToList();
        if (order.Count > 1 && random() < times.ExplorationChance(pool.Select(e => e.Key).ToList()))
        {
            var pick = pool[Math.Min((int)(random() * pool.Count), pool.Count - 1)];
            order.Remove(pick);
            order.Insert(0, pick);
        }

        CorrectionException? last = null;
        foreach (var entry in order)
        {
            var clock = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                var answer = await api.CorrectAsync(entry.Source, entry.Model, text, instruction, settings.SharedPrompt, cancel).ConfigureAwait(false);
                times.Record(entry.Key, text.Length, clock.Elapsed.TotalSeconds);
                log.Answered(entry.Key);
                return answer;
            }
            catch (CorrectionException e)
            {
                log.Failed(entry.Key, e.Message);
                last = e;
            }
        }
        throw order.Count == 1 ? last! : new CorrectionException($"None of the ticked models could serve the request. {last!.Message}");
    }
}
