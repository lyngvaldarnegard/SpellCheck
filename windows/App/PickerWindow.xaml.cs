using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using SpellCheck.Core;

namespace SpellCheck.App;

internal enum PickerResult { Chosen, Cancelled, ClickedOutside }

/// <summary>The popup where the user picks a prompt with the keyboard or mouse.</summary>
public partial class PickerWindow : Window
{
    private readonly IReadOnlyList<Prompt> prompts;
    private readonly TaskCompletionSource<(Prompt?, PickerResult)> result = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private bool ready;

    private PickerWindow(IReadOnlyList<Prompt> prompts)
    {
        this.prompts = prompts;
        InitializeComponent();
        Filter("");
        PreviewKeyDown += OnKey;
        Deactivated += (_, _) => { if (ready) Finish(null, PickerResult.ClickedOutside); };
        Closed += (_, _) => result.TrySetResult((null, PickerResult.Cancelled));
    }

    internal static async Task<(Prompt? Prompt, PickerResult Reason)> PickAsync(IReadOnlyList<Prompt> prompts)
    {
        var window = new PickerWindow(prompts);
        var (_, work, scale) = Native.CurrentScreen();
        var handle = new WindowInteropHelper(window).EnsureHandle();
        Native.Move(handle, (work.Left + work.Right - (int)(window.Width * scale)) / 2, work.Top + (int)((work.Bottom - work.Top) * 0.2));
        window.Show();
        window.Activate();
        window.SearchBox.Focus();
        // Focus can bounce while Windows moves it here; only later changes mean "clicked outside".
        if (!await Native.FocusAsync(handle) && !window.result.Task.IsCompleted)
        {
            window.Close();
            throw new CorrectionException("The prompt list could not be opened in front of the other app. Try again.");
        }
        window.SearchBox.Focus();
        window.ready = true;
        return await window.result.Task;
    }

    private void Filter(string query)
    {
        var matches = prompts.Where(p => p.Name.Contains(query.Trim(), StringComparison.CurrentCultureIgnoreCase)).ToList();
        PromptList.ItemsSource = matches;
        PromptList.SelectedIndex = matches.Count > 0 ? 0 : -1;
        EmptyText.Text = prompts.Count == 0 ? "No prompts yet. Add one in the Prompt Editor." : "No prompts match your search";
        EmptyText.Visibility = matches.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnSearch(object sender, System.Windows.Controls.TextChangedEventArgs e) => Filter(SearchBox.Text);

    private void OnKey(object sender, KeyEventArgs e)
    {
        switch (e.Key)
        {
            case Key.Escape: Finish(null, PickerResult.Cancelled); break;
            case Key.Enter: if (PromptList.SelectedItem is Prompt prompt) Finish(prompt, PickerResult.Chosen); break;
            case Key.Down: Move(1); break;
            case Key.Up: Move(-1); break;
            default: return;
        }
        e.Handled = true;
    }

    private void Move(int step)
    {
        if (PromptList.Items.Count == 0) return;
        PromptList.SelectedIndex = Math.Clamp(PromptList.SelectedIndex + step, 0, PromptList.Items.Count - 1);
        PromptList.ScrollIntoView(PromptList.SelectedItem);
    }

    private void OnItemClicked(object sender, MouseButtonEventArgs e) => Finish((Prompt)((FrameworkElement)sender).DataContext, PickerResult.Chosen);

    private void Finish(Prompt? prompt, PickerResult reason)
    {
        if (!result.TrySetResult((prompt, reason))) return;
        ready = false;
        Close();
    }
}
