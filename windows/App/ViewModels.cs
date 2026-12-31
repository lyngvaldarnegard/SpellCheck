using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Threading;
using SpellCheck.Core;

namespace SpellCheck.App;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected bool Set<T>(ref T field, T value, [CallerMemberName] string name = "")
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    protected void Raise(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

/// <summary>Runs a save half a second after the last change, or at once when flushed.</summary>
internal sealed class AutoSave
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private readonly Action save;

    public AutoSave(Action save)
    {
        this.save = save;
        timer.Tick += (_, _) => Flush();
    }

    public void Touch() { timer.Stop(); timer.Start(); }
    public void Discard() => timer.Stop();

    public void Flush()
    {
        if (!timer.IsEnabled) return;
        timer.Stop();
        save();
    }
}

public sealed class ModelRow(string name, bool ticked, Action changed) : Observable
{
    private bool isTicked = ticked;
    public string Name { get; } = name;
    public bool IsTicked { get => isTicked; set { if (Set(ref isTicked, value)) changed(); } }
}

/// <summary>One API key as edited in Settings.</summary>
public sealed class SourceRow : Observable
{
    private readonly Guid id;
    private readonly Action changed;
    private string name, apiKey, baseUrl, message = "";
    private bool showAll, fetching;
    private List<ModelRow> all;

    public SourceRow(ApiSource source, Action changed)
    {
        id = source.Id;
        this.changed = changed;
        (name, apiKey, baseUrl) = (source.Name, source.ApiKey, source.BaseUrl);
        all = source.WhitelistedModels.Select(m => Row(m, true)).ToList();
        Refresh();
    }

    public IReadOnlyList<ApiProvider> Presets => ApiProvider.All;
    public string Name { get => name; set { if (Set(ref name, value)) changed(); } }
    public string ApiKey { get => apiKey; set { if (Set(ref apiKey, value)) changed(); } }
    public string BaseUrl { get => baseUrl; set { if (Set(ref baseUrl, value)) changed(); } }
    public ObservableCollection<ModelRow> Models { get; } = [];
    public string Message { get => message; private set => Set(ref message, value); }
    public bool CanFetch => !fetching;
    public string FetchText => fetching ? "Fetching…" : "Fetch models";
    public string ToggleText => showAll ? "Show ticked only" : $"Show all models ({all.Count})";
    public Visibility ToggleVisibility => all.Any(m => !m.IsTicked) ? Visibility.Visible : Visibility.Collapsed;

    public ApiSource ToSource() => new()
    {
        Id = id,
        Name = Name,
        ApiKey = ApiKey.Trim(),
        BaseUrl = BaseUrl.Trim(),
        WhitelistedModels = all.Where(m => m.IsTicked).Select(m => m.Name).ToList(),
    };

    public void UsePreset(ApiProvider preset)
    {
        BaseUrl = preset.BaseUrl;
        if (Name.Trim().Length == 0) Name = preset.DisplayName;
    }

    public void ToggleShowAll()
    {
        showAll = !showAll;
        Refresh();
    }

    internal async Task FetchAsync(ApiClient api, ResponseTimes times)
    {
        SetFetching(true);
        try
        {
            var offered = await api.FetchModelsAsync(ApiKey, BaseUrl, CancellationToken.None);
            // An empty list is more likely a hiccup than a provider without models.
            if (offered.Count == 0) throw new CorrectionException("The provider returned no models.");
            var ticked = all.Where(m => m.IsTicked).Select(m => m.Name).ToHashSet();
            var gone = ticked.Except(offered).ToList();
            all = offered.Select(m => Row(m, ticked.Contains(m))).ToList();
            times.Purge(id, offered);
            showAll = true;
            Refresh();
            if (gone.Count > 0) Message = $"No longer offered, so removed: {string.Join(", ", gone)}";
            changed();
        }
        catch (CorrectionException e)
        {
            Message = e.Message;
        }
        finally
        {
            SetFetching(false);
        }
    }

    private void SetFetching(bool value)
    {
        fetching = value;
        Raise(nameof(CanFetch));
        Raise(nameof(FetchText));
    }

    private ModelRow Row(string model, bool ticked) => new(model, ticked, () => { UpdateSummary(); changed(); });

    private void Refresh()
    {
        Models.Clear();
        foreach (var model in all.Where(m => showAll || m.IsTicked)) Models.Add(model);
        UpdateSummary();
    }

    private void UpdateSummary()
    {
        var count = all.Count(m => m.IsTicked);
        Message = count == 0
            ? "Fetch models and tick the ones you accept. This key is not used until at least one is ticked."
            : $"{count} {(count == 1 ? "model" : "models")} ticked. The fastest one is used automatically.";
        Raise(nameof(ToggleText));
        Raise(nameof(ToggleVisibility));
    }
}

/// <summary>One line in the Response times list, with box-plot positions in pixels.</summary>
public sealed record TimingRow(string Name, string Detail, string Note, Visibility PlotVisibility, Thickness Box, double BoxWidth, Thickness Median, Thickness Iqm)
{
    private const double PlotWidth = 220;

    internal static IReadOnlyList<TimingRow> Build(Settings settings, RankedCorrector corrector, ResponseTimes times, ModelStatusLog log)
    {
        var pool = ModelPool.Entries(settings);
        var rows = corrector.Ranked(pool).Select(e => (Entry: e, Timing: times.Timing(e.Key))).ToList();
        var timed = rows.Where(r => r.Timing is not null).Select(r => r.Timing!).ToList();
        // One shared axis from the lowest Q1 to the highest Q3, so rows can be compared.
        var low = timed.Count > 0 ? timed.Min(t => t.Q1) : 0;
        var span = timed.Count > 0 ? Math.Max(timed.Max(t => t.Q3) - low, 0.1) : 1;
        double X(double seconds) => Math.Clamp((seconds - low) / span, 0, 1) * PlotWidth;

        return rows.Select(r =>
        {
            var name = ModelPool.DisplayName(r.Entry, pool);
            var failure = log.LastFailure(r.Entry.Key);
            var note = log.LastAnswering == r.Entry.Key ? "Answered the last request" : failure is null ? "" : $"Last try failed: {failure}";
            return r.Timing is not { } t
                ? new TimingRow(name, "Not timed yet", note, Visibility.Collapsed, default, 0, default, default)
                : new TimingRow(name, $"{t.Samples} samples · {t.Iqm:0.00} s", note, Visibility.Visible,
                    new Thickness(X(t.Q1), 0, 0, 0), Math.Max(X(t.Q3) - X(t.Q1), 3),
                    new Thickness(X(t.Median), 0, 0, 0), new Thickness(Math.Max(X(t.Iqm) - 3, 0), 0, 0, 0));
        }).ToList();
    }
}

/// <summary>One prompt as edited in the Prompt Editor.</summary>
public sealed class PromptRow(Prompt prompt, Action changed) : Observable
{
    private Prompt current = prompt;

    public Prompt Current => current;
    public string Name { get => current.Name; set => Change(current with { Name = value }, nameof(Name)); }
    public string Text { get => current.Text; set => Change(current with { Text = value }, nameof(Text)); }
    public string Glyph => current.Glyph;

    public void SetIcon(string icon) => Change(current with { Icon = icon }, nameof(Glyph));

    private void Change(Prompt next, string property)
    {
        if (next == current) return;
        current = next;
        Raise(property);
        changed();
    }
}
