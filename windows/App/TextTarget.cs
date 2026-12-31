using SpellCheck.Core;

namespace SpellCheck.App;

/// <summary>Selected text together with the window and control it came from.</summary>
internal sealed record CapturedText(IntPtr Window, IntPtr Control, string Text);

/// <summary>Reads the selected text in any app and later replaces it, using the app's own copy and paste.</summary>
internal sealed class TextTarget(ClipboardAccess clipboard)
{
    private static readonly TimeSpan CopyLimit = TimeSpan.FromSeconds(1.5);

    /// <summary>In a terminal, Ctrl+C without a selection stops the running program.</summary>
    private static readonly HashSet<string> Terminals = ["ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS", "mintty"];

    public async Task<CapturedText> CaptureAsync(IntPtr window, int heldKey)
    {
        if (!await Keyboard.WaitForReleaseAsync(heldKey)) throw new CorrectionException("Let go of the shortcut keys and try again.");
        var before = ClipboardAccess.GetClipboardSequenceNumber();
        var saved = await clipboard.SaveAsync();
        var text = await CopyAsync(window);
        if (ClipboardAccess.GetClipboardSequenceNumber() != before) await clipboard.RestoreAsync(saved);
        if (!string.IsNullOrWhiteSpace(text)) return new CapturedText(window, Native.FocusedControl(window), text);
        throw new CorrectionException(Native.IsBlockedByElevation(window)
            ? "That app runs as administrator, so Windows does not let SpellCheck read its text. Start SpellCheck as administrator too if you need it there."
            : "No text found. Select some text and try again.");
    }

    /// <summary>
    /// Pastes the result over the original selection, once. Copies the selection
    /// again first: if it is no longer the same text, nothing is pasted. Either
    /// way the result is left on the clipboard. Returns null, or why it was not pasted.
    /// </summary>
    public async Task<string?> ReplaceAsync(CapturedText target, string corrected)
    {
        var problem = await ProblemBeforePasteAsync(target);
        if (!await clipboard.SetTextAsync(corrected)) return "Another program is blocking the clipboard, so nothing was replaced.";
        if (problem is null && Native.GetForegroundWindow() == target.Window && Keyboard.SendControl(Keyboard.V)) return null;
        return $"{problem ?? "The text could not be pasted."} Nothing was replaced. The result is on the clipboard, so you can paste it yourself.";
    }

    private async Task<string?> ProblemBeforePasteAsync(CapturedText target)
    {
        if (!Native.IsWindow(target.Window)) return "The window the text came from is closed.";
        if (!await Native.FocusAsync(target.Window)) return "The window the text came from could not be brought back.";
        if (!await Keyboard.WaitForReleaseAsync()) return "A key was held down.";
        // Give the app a moment to put focus back in the right field.
        for (var i = 0; i < 20 && Native.FocusedControl(target.Window) != target.Control; i++) await Task.Delay(25);
        if (Native.FocusedControl(target.Window) != target.Control) return "Another field is active now.";
        var current = await CopyAsync(target.Window);
        return current is not null && TextShape.Normalize(current) == TextShape.Normalize(target.Text) ? null : "The selection has changed.";
    }

    private Task<string?> CopyAsync(IntPtr window) => clipboard.CaptureCopyAsync(
        () => Terminals.Contains(Native.ClassName(window)) ? Keyboard.SendControlInsert() : Keyboard.SendControl(Keyboard.C), CopyLimit);
}
