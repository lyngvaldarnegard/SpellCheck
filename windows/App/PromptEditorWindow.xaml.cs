using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Controls;
using SpellCheck.Core;

namespace SpellCheck.App;

public partial class PromptEditorWindow : Window
{
    private const string ClassicGroup = "Simple icons";
    private static readonly string[] ClassicIcons = ["check", "pen", "bolt", "question", "lines", "translate", "sparkle"];

    private readonly App app;
    private readonly AutoSave autoSave;
    private readonly ObservableCollection<PromptRow> prompts;

    public PromptEditorWindow(App app)
    {
        this.app = app;
        autoSave = new AutoSave(Save);
        InitializeComponent();
        prompts = new(app.Settings.Prompts.Select(p => new PromptRow(p, autoSave.Touch)));
        List.ItemsSource = prompts;
        List.SelectedIndex = prompts.Count > 0 ? 0 : -1;
        OnSelected(this, null);
        IconGroup.ItemsSource = EmojiCatalog.All.Select(e => e.Group).Distinct().Prepend(ClassicGroup).ToList();
        IconGroup.SelectedIndex = 0;
        Closing += (_, _) => autoSave.Flush();
    }

    internal void CloseWithoutSaving()
    {
        autoSave.Discard();
        Close();
    }

    private PromptRow? Selected => List.SelectedItem as PromptRow;
    private bool IsSearching => SearchBox.Text.Trim().Length > 0;

    private void Save()
    {
        try
        {
            app.Update(s => s with { Prompts = prompts.Select(p => p.Current).ToList() });
            SaveState.Text = $"Saved {DateTime.Now:HH:mm:ss}";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            SaveState.Text = "Not saved";
            Native.ShowError($"The prompts could not be saved: {e.Message}");
        }
    }

    private void OnSearch(object sender, TextChangedEventArgs e)
    {
        var query = SearchBox.Text.Trim();
        var selected = Selected;
        List.ItemsSource = query.Length == 0
            ? prompts
            : prompts.Where(p => p.Name.Contains(query, StringComparison.CurrentCultureIgnoreCase) || p.Text.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToList();
        List.SelectedItem = selected;
        if (List.SelectedItem is null && List.Items.Count > 0) List.SelectedIndex = 0;
    }

    private void OnSelected(object sender, SelectionChangedEventArgs? e)
    {
        Editor.DataContext = Selected;
        Editor.Visibility = Selected is null ? Visibility.Collapsed : Visibility.Visible;
        EmptyText.Visibility = Selected is null ? Visibility.Visible : Visibility.Collapsed;
        // The order of a filtered list says nothing about the real order.
        UpButton.IsEnabled = !IsSearching && List.SelectedIndex > 0;
        DownButton.IsEnabled = !IsSearching && Selected is not null && List.SelectedIndex < prompts.Count - 1;
    }

    private void OnAdd(object sender, RoutedEventArgs e)
    {
        SearchBox.Text = "";
        prompts.Add(new PromptRow(new Prompt { Name = "New Prompt", Icon = "sparkle" }, autoSave.Touch));
        List.SelectedIndex = prompts.Count - 1;
        List.ScrollIntoView(List.SelectedItem);
        NameBox.Focus();
        NameBox.SelectAll();
        autoSave.Touch();
    }

    private void OnDelete(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } row) return;
        if (MessageBox.Show(this, $"Delete the prompt “{row.Name}”?", "SpellCheck", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        var index = List.SelectedIndex;
        prompts.Remove(row);
        OnSearch(this, null!);
        List.SelectedIndex = Math.Min(index, List.Items.Count - 1);
        autoSave.Touch();
    }

    private void OnMoveUp(object sender, RoutedEventArgs e) => Move(-1);
    private void OnMoveDown(object sender, RoutedEventArgs e) => Move(1);

    private void Move(int step)
    {
        var index = List.SelectedIndex;
        prompts.Move(index, index + step);
        List.SelectedIndex = index + step;
        List.ScrollIntoView(List.SelectedItem);
        OnSelected(this, null);
        autoSave.Touch();
    }

    // ---- Icons ----

    private void OnIcon(object sender, RoutedEventArgs e)
    {
        IconPopup.IsOpen = true;
        IconSearch.Focus();
    }

    private void OnIconFilter(object sender, RoutedEventArgs e)
    {
        var query = IconSearch.Text.Trim();
        var group = IconGroup.SelectedItem as string;
        Icons.ItemsSource = query.Length > 0 ? EmojiCatalog.Search(query).Take(200).ToList()
            : group == ClassicGroup ? ClassicIcons.Select(i => new EmojiEntry(new Prompt { Icon = i }.Glyph, i, "", ClassicGroup)).ToList()
            : EmojiCatalog.All.Where(i => i.Group == group).ToList();
    }

    private void OnIconPicked(object sender, RoutedEventArgs e)
    {
        var entry = (EmojiEntry)((FrameworkElement)sender).DataContext;
        Selected?.SetIcon(entry.Group == ClassicGroup ? entry.Name : "emoji:" + entry.Symbol);
        IconPopup.IsOpen = false;
    }
}
