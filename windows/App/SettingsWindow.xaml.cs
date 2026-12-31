using System.Collections.ObjectModel;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using SpellCheck.Core;

namespace SpellCheck.App;

public partial class SettingsWindow : Window
{
    private const string ShortcutHelp = "Opens the prompt list for the selected text. Click to change it.";
    private readonly App app;
    private readonly AutoSave autoSave;
    private readonly ObservableCollection<SourceRow> sources = [];
    private bool recording;

    public SettingsWindow(App app)
    {
        this.app = app;
        autoSave = new AutoSave(Save);
        InitializeComponent();
        foreach (var source in app.Settings.ApiSources) sources.Add(new SourceRow(source, autoSave.Touch));
        Sources.ItemsSource = sources;
        SharedPrompt.Text = app.Settings.SharedPrompt;
        LaunchBox.IsChecked = app.Settings.LaunchAtLogin;
        ShowShortcut();
        // Setting the text above counts as a change; there is nothing to save yet.
        autoSave.Discard();
        Activated += (_, _) => RefreshTimings();
        Closing += (_, _) => { StopRecording(); autoSave.Flush(); };
    }

    internal void CloseWithoutSaving()
    {
        autoSave.Discard();
        Close();
    }

    private void Save()
    {
        try
        {
            app.Update(s => s with
            {
                ApiSources = sources.Select(r => r.ToSource()).ToList(),
                SharedPrompt = SharedPrompt.Text,
                LaunchAtLogin = LaunchBox.IsChecked == true,
            });
            SaveState.Text = $"Saved {DateTime.Now:HH:mm:ss}";
            RefreshTimings();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            SaveState.Text = "Not saved";
            Native.ShowError($"The settings could not be saved: {e.Message}");
        }
    }

    private void RefreshTimings() =>
        Timings.ItemsSource = TimingRow.Build(app.Settings, new RankedCorrector(app.Api, app.Times, app.ModelStatus), app.Times, app.ModelStatus);

    private static SourceRow RowOf(object sender) => (SourceRow)((FrameworkElement)sender).DataContext;

    private void OnAddSource(object sender, RoutedEventArgs e) => sources.Add(new SourceRow(new ApiSource(), autoSave.Touch));

    private void OnRemoveSource(object sender, RoutedEventArgs e)
    {
        var row = RowOf(sender);
        if (row.ApiKey.Length > 0 && MessageBox.Show(this, $"Remove the key “{row.ToSource().DisplayName}”?", "SpellCheck", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        sources.Remove(row);
        autoSave.Touch();
    }

    private void OnPreset(object sender, RoutedEventArgs e)
    {
        var button = (Button)sender;
        ((SourceRow)button.Tag).UsePreset((ApiProvider)button.DataContext);
    }

    private void OnKeyLoaded(object sender, RoutedEventArgs e)
    {
        // The password box has no binding, so fill it once by hand.
        var box = (PasswordBox)sender;
        if (box.Password != RowOf(box).ApiKey) box.Password = RowOf(box).ApiKey;
    }

    private void OnKeyChanged(object sender, RoutedEventArgs e) => RowOf(sender).ApiKey = ((PasswordBox)sender).Password;

    private async void OnFetch(object sender, RoutedEventArgs e) => await RowOf(sender).FetchAsync(app.Api, app.Times);

    private void OnToggleAll(object sender, RoutedEventArgs e) => RowOf(sender).ToggleShowAll();

    private void OnSharedPromptChanged(object sender, TextChangedEventArgs e) => autoSave.Touch();

    private void OnLaunchChanged(object sender, RoutedEventArgs e) => autoSave.Touch();

    private void OnOpenPromptEditor(object sender, RoutedEventArgs e) => app.ShowPromptEditor();

    // ---- Shortcut ----

    private void ShowShortcut(string hint = ShortcutHelp)
    {
        ShortcutButton.Content = HotKeys.Describe(app.Settings.HotKey);
        ShortcutHint.Text = hint;
    }

    private void OnRecordShortcut(object sender, RoutedEventArgs e)
    {
        recording = true;
        // Otherwise pressing the current shortcut would open the prompt list.
        app.SuspendHotKey();
        ShortcutButton.Focus();
        ShortcutButton.Content = "Press the new shortcut…";
        ShortcutHint.Text = "Use Ctrl, Alt or Win together with another key. Esc cancels.";
    }

    private void StopRecording(string hint = ShortcutHelp)
    {
        if (!recording) return;
        recording = false;
        app.ChangeHotKey(null);
        ShowShortcut(hint);
    }

    private void OnShortcutLostFocus(object sender, KeyboardFocusChangedEventArgs e) => StopRecording();

    private void OnShortcutKey(object sender, KeyEventArgs e)
    {
        if (!recording) return;
        e.Handled = true;
        // With Alt held, WPF reports the real key separately.
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftAlt or Key.RightAlt or Key.LeftCtrl or Key.RightCtrl or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
        var modifiers = HotKeyModifiers.None;
        var held = System.Windows.Input.Keyboard.Modifiers;
        if (held.HasFlag(ModifierKeys.Alt)) modifiers |= HotKeyModifiers.Alt;
        if (held.HasFlag(ModifierKeys.Control)) modifiers |= HotKeyModifiers.Control;
        if (held.HasFlag(ModifierKeys.Shift)) modifiers |= HotKeyModifiers.Shift;
        if (System.Windows.Input.Keyboard.IsKeyDown(Key.LWin) || System.Windows.Input.Keyboard.IsKeyDown(Key.RWin)) modifiers |= HotKeyModifiers.Windows;
        if (key == Key.Escape && modifiers == HotKeyModifiers.None) { StopRecording(); return; }
        if ((modifiers & ~HotKeyModifiers.Shift) == 0)
        {
            ShortcutHint.Text = "Hold Ctrl, Alt or Win while pressing the key, so normal typing still works.";
            return;
        }
        recording = false;
        ShowShortcut(app.ChangeHotKey(new HotKey(KeyInterop.VirtualKeyFromKey(key), modifiers)) ?? "Saved. The new shortcut works now.");
    }

    // ---- Import ----

    private void OnImport(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "Choose settings.json from the Mac (~/Library/Application Support/SpellCheck)",
            Filter = "SpellCheck settings (*.json)|*.json",
        };
        if (dialog.ShowDialog(this) != true) return;
        try
        {
            autoSave.Flush();
            var imported = SettingsStore.ImportFromMac(File.ReadAllText(dialog.FileName), app.Settings);
            var question = $"Replace the keys and prompts on this PC with {imported.ApiSources.Count} API keys and {imported.Prompts.Count} prompts from the Mac?";
            if (MessageBox.Show(this, question, "SpellCheck", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
            app.Update(_ => imported);
            app.ReopenWindowsAfterImport();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            Native.ShowError($"The file could not be imported: {error.Message}");
        }
    }
}
