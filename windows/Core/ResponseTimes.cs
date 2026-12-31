using System.Text.Json;

namespace SpellCheck.Core;

public sealed record ModelTiming(int Samples, double Median, double Iqm, double Q1, double Q3);

/// <summary>
/// Learned response times per model. Port of ResponseTimeEstimator.swift: the last
/// 100 samples per model, averaged over the middle half so slow outliers count less.
/// Only lengths and seconds are stored, never text.
/// </summary>
public sealed class ResponseTimes
{
    private const int MaxSamples = 100;
    private const double CharactersPer100Tokens = 400;

    private sealed record Sample(int Length, double Seconds);

    private readonly Lock gate = new();
    private readonly string? path;
    private readonly Dictionary<string, List<Sample>> models = [];

    public ResponseTimes(string? path)
    {
        this.path = path;
        if (path is null || !File.Exists(path)) return;
        try { models = JsonSerializer.Deserialize<Dictionary<string, List<Sample>>>(File.ReadAllText(path)) ?? []; }
        catch (JsonException) { }
    }

    public void Record(string key, int length, double seconds)
    {
        if (seconds <= 0) return;
        lock (gate)
        {
            if (!models.TryGetValue(key, out var samples)) models[key] = samples = [];
            samples.Add(new Sample(length, seconds));
            if (samples.Count > MaxSamples) samples.RemoveRange(0, samples.Count - MaxSamples);
            Persist();
        }
    }

    /// <summary>Speed-only estimate used for ranking; null when the model has no samples.</summary>
    public double? OwnEstimate(string key, int length)
    {
        lock (gate)
            return models.TryGetValue(key, out var samples) && samples.Count > 0
                ? MiddleMean(samples.Select(s => s.Seconds / Math.Max(s.Length, 1))) * Math.Max(length, 1)
                : null;
    }

    /// <summary>Expected seconds including the fixed overhead every request has: seconds ≈ base + rate × length.</summary>
    public double? Estimate(string key, int length)
    {
        lock (gate)
        {
            var samples = models.GetValueOrDefault(key) is { Count: > 0 } own ? own : models.Values.SelectMany(s => s).TakeLast(MaxSamples).ToList();
            if (samples.Count == 0) return null;
            var slopes = (from a in samples from b in samples where b.Length > a.Length select (b.Seconds - a.Seconds) / (b.Length - a.Length)).ToList();
            if (slopes.Count == 0) return MiddleMean(samples.Select(s => s.Seconds / Math.Max(s.Length, 1))) * Math.Max(length, 1);
            var rate = Math.Max(MiddleMean(slopes), 0);
            var overhead = Math.Max(MiddleMean(samples.Select(s => s.Seconds - rate * s.Length)), 0);
            return overhead + rate * Math.Max(length, 1);
        }
    }

    /// <summary>100% while nothing is measured, 0% once every model has a full set of samples.</summary>
    public double ExplorationChance(IReadOnlyList<string> keys)
    {
        lock (gate)
            return keys.Count == 0 ? 0 : 1 - (double)keys.Sum(k => models.GetValueOrDefault(k)?.Count ?? 0) / (keys.Count * MaxSamples);
    }

    /// <summary>Seconds per 100 tokens, as shown in Settings.</summary>
    public ModelTiming? Timing(string key)
    {
        lock (gate)
        {
            if (models.GetValueOrDefault(key) is not { Count: > 0 } samples) return null;
            var rates = samples.Select(s => s.Seconds / Math.Max(s.Length, 1) * CharactersPer100Tokens).Order().ToList();
            var half = (rates.Count + 1) / 2;
            return new ModelTiming(rates.Count, Median(rates), MiddleMean(rates), Median(rates.Take(half).ToList()), Median(rates.TakeLast(half).ToList()));
        }
    }

    /// <summary>Drops samples for models one API key no longer offers. Other keys are untouched.</summary>
    public void Purge(Guid source, IReadOnlyCollection<string> offered)
    {
        lock (gate)
        {
            var keep = offered.Select(m => ModelPool.Key(source, m)).ToHashSet();
            var stale = models.Keys.Where(k => ModelPool.Belongs(k, source) && !keep.Contains(k)).ToList();
            foreach (var key in stale) models.Remove(key);
            if (stale.Count > 0) Persist();
        }
    }

    private static double Median(IReadOnlyList<double> sorted) =>
        sorted.Count % 2 == 1 ? sorted[sorted.Count / 2] : (sorted[sorted.Count / 2 - 1] + sorted[sorted.Count / 2]) / 2;

    private static double MiddleMean(IEnumerable<double> values)
    {
        var sorted = values.Order().ToList();
        var trim = sorted.Count / 4;
        return sorted.Skip(trim).Take(sorted.Count - 2 * trim).Average();
    }

    private void Persist()
    {
        if (path is null) return;
        // Timings are a nicety: a locked file must not fail the correction.
        try { AtomicFile.Write(path, JsonSerializer.Serialize(models)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
