using System.Diagnostics;
using System.Windows.Automation;
using System.Windows.Forms;
using Microsoft.Win32;
using SpellCheck.Core;
using static SpellCheck.E2E.Desktop;

namespace SpellCheck.E2E;

/// <summary>
/// Drives the finished SpellCheck.exe the way a person does: real key presses in
/// real windows, with a local stand-in for the AI provider.
/// Usage: SpellCheck.E2E path\to\SpellCheck.exe folder-for-screenshots
/// </summary>
internal static class Program
{
    private const string PickerTitle = "SpellCheck prompts", SettingsTitle = "SpellCheck Settings", EditorTitle = "SpellCheck Prompt Editor";
    private const string Original = "This are a test. Second sentence.";
    private const string Corrected = "This is a test. Second sentence.";

    private static readonly string DataFolder = Directory.CreateTempSubdirectory("spellcheck-e2e").FullName;
    private static readonly string SettingsFile = Path.Combine(DataFolder, "settings.json");
    private static readonly List<string> Failures = [];
    private static string exe = "";
    private static Process app = null!;
    private static FakeApi api = null!;
    private static Form form = null!;
    private static TextBox box = null!, otherBox = null!;

    [STAThread]
    private static int Main(string[] args)
    {
        exe = Path.GetFullPath(args[0]);
        ScreenshotFolder = Directory.CreateDirectory(args[1]).FullName;
        api = new FakeApi();
        form = new Form { Text = "Test document", Width = 700, Height = 300, StartPosition = FormStartPosition.Manual, Left = 40, Top = 40 };
        box = new TextBox { Multiline = true, Dock = DockStyle.Fill, Font = new System.Drawing.Font("Segoe UI", 14), HideSelection = false };
        otherBox = new TextBox { Dock = DockStyle.Bottom };
        form.Controls.AddRange([box, otherBox]);
        // Like most Windows programs, this one has a menu that a lone Alt press opens.
        form.MainMenuStrip = new MenuStrip { Items = { new ToolStripMenuItem("&File"), new ToolStripMenuItem("&Edit") } };
        form.Controls.Add(form.MainMenuStrip);
        form.Shown += (_, _) => new Thread(() =>
        {
            RunAll();
            form.Invoke(form.Close);
        }).Start();
        Application.Run(form);
        Console.WriteLine(Failures.Count == 0 ? "ALL PASSED" : $"FAILED: {string.Join("; ", Failures)}");
        return Failures.Count == 0 ? 0 : 1;
    }

    private static void RunAll()
    {
        Test("First start opens Settings with the EU Mistral address", FirstStart);
        Test("Key, address and models can be set in Settings", ConfigureKey);
        Test("The shortcut replaces the selected text", CorrectSelection);
        Test("Spaces and line breaks around the selection are kept", KeepShape);
        Test("Esc changes nothing and restores the clipboard", CancelWithEscape);
        Test("Clicking a prompt runs it", ClickPrompt);
        Test("Clicking outside closes the prompt list", ClickOutside);
        Test("Nothing is pasted when the selection has changed", SelectionChanged);
        Test("Nothing is pasted into another field", OtherField);
        Test("Without a selection there is a clear message", NoSelection);
        Test("Another model takes over when one fails", Fallback);
        Test("The prompt editor adds a prompt that can be used", PromptEditor);
        Test("The shortcut can be changed", ChangeShortcut);
        Test("Start with Windows can be turned on and off", StartWithWindows);
        Test("Settings survive a restart", Restart);
        Test("Works in Notepad", Notepad);
        Test("Works in a web page (Edge)", Edge);
        Test("No crash was logged", () => Check(!File.Exists(Path.Combine(DataFolder, "error.log")), "error.log exists"));
        app.Kill();
    }

    private static void Test(string name, Action body)
    {
        try
        {
            body();
            Console.WriteLine($"PASS  {name}");
        }
        catch (Exception e)
        {
            Failures.Add(name);
            Console.WriteLine($"FAIL  {name}: {e}");
            Screenshot($"FAIL-{Failures.Count}");
            // Leave a clean desk for the next test.
            Press(Escape);
        }
    }

    private static void Check(bool condition, string problem) { if (!condition) throw new Exception(problem); }

    private static Process StartApp()
    {
        var info = new ProcessStartInfo(exe) { UseShellExecute = false };
        info.Environment["SPELLCHECK_DATA_DIR"] = DataFolder;
        return Process.Start(info)!;
    }

    private static AutomationElement OpenSettings()
    {
        // Starting the app a second time opens the window of the one already running.
        Check(StartApp().WaitForExit(20000), "the second copy did not exit");
        return Window(SettingsTitle);
    }

    private static void Close(string title)
    {
        ((WindowPattern)Window(title).GetCurrentPattern(WindowPattern.Pattern)).Close();
        WaitClosed(title);
    }

    private static Settings Saved() => SettingsJson.Parse(File.ReadAllText(SettingsFile));

    private static T Ui<T>(Func<T> read) => form.Invoke(read);

    /// <summary>Puts text in the test window, selects part of it and brings the window to the front.</summary>
    private static void Prepare(string text, int start, int length, string clipboard = "my clipboard")
    {
        form.Invoke(() =>
        {
            Clipboard.SetText(clipboard);
            box.Text = text;
            form.Activate();
            box.Focus();
            box.Select(start, length);
        });
        WaitUntil("the test window to be in front", () => GetForegroundWindow() == Ui(() => form.Handle));
        Thread.Sleep(150);
    }

    private static AutomationElement OpenPicker(params byte[] shortcut)
    {
        Press(shortcut.Length > 0 ? shortcut : [Alt, (byte)'L']);
        var picker = Window(PickerTitle);
        WaitUntil("the prompt list to have focus", () => GetForegroundWindow() == picker.Current.NativeWindowHandle);
        Thread.Sleep(200);
        return picker;
    }

    private static void WaitForText(string expected)
    {
        try { WaitUntil("the text", () => Ui(() => box.Text) == expected, 8); }
        catch (Exception) { throw new Exception($"Expected “{expected}” but the text is “{Ui(() => box.Text)}”"); }
    }

    private static void FirstStart()
    {
        app = StartApp();
        var window = Window(SettingsTitle, 60);
        Check(window.Find("Base URL", ControlType.Edit).GetValue() == "https://api.eu.mistral.ai/v1", "wrong address");
        Thread.Sleep(500);
        Screenshot("1-settings-first-start");
    }

    private static void ConfigureKey()
    {
        var window = Window(SettingsTitle);
        window.Find("Base URL", ControlType.Edit).SetValue(FakeApi.Url);
        window.Find("API key", ControlType.Edit).SetValue("test-key");
        window.Find("Fetch models", ControlType.Button).Invoke();
        window.Find("good-model", ControlType.CheckBox).SetTicked(true);
        WaitUntil("the settings to be saved", () => Saved().ApiSources[0] is { WhitelistedModels: ["good-model"], BaseUrl: FakeApi.Url });
        Check(!File.ReadAllText(SettingsFile).Contains("test-key"), "the key is stored in plain text");
        Screenshot("2-settings-models");
        Close(SettingsTitle);
    }

    private static void CorrectSelection()
    {
        api.DelayMilliseconds = 1200;
        Prepare(Original, 0, 16);
        OpenPicker();
        Screenshot("3-picker");
        Type("gram");
        Thread.Sleep(200);
        Screenshot("4-picker-search");
        Press(Enter);
        Thread.Sleep(700);
        Screenshot("5-working");
        WaitForText(Corrected);
        Screenshot("6-corrected");
        api.DelayMilliseconds = 300;
        var request = api.Requests.Last();
        Check(request.Text == "This are a test.", $"sent “{request.Text}”");
        Check(request.System.Contains("fixing grammar"), "the wrong prompt was sent");
        Check(Ui(Clipboard.GetText) == "This is a test.", "the result is not on the clipboard");
        Check(Ui(() => box.Focused), "focus did not return to the text");
    }

    private static void KeepShape()
    {
        Prepare("One\r\nThis are a test. \r\nThree", 5, 19);
        OpenPicker();
        Press(Enter);
        WaitForText("One\r\nThis is a test. \r\nThree");
    }

    private static void CancelWithEscape()
    {
        var before = api.Requests.Count;
        Prepare(Original, 0, 16);
        OpenPicker();
        Press(Escape);
        WaitClosed(PickerTitle);
        WaitUntil("focus to return", () => GetForegroundWindow() == Ui(() => form.Handle));
        Check(Ui(() => box.Text) == Original, "the text changed");
        Check(Ui(() => box.SelectedText) == "This are a test.", "the selection was lost");
        Check(Ui(Clipboard.GetText) == "my clipboard", $"the clipboard is “{Ui(Clipboard.GetText)}”");
        Check(api.Requests.Count == before, "a request was sent");
    }

    private static void ClickPrompt()
    {
        Prepare(Original, 0, 16);
        Click(OpenPicker().Find("Improve Writing", ControlType.ListItem));
        WaitForText(Corrected);
        Check(api.Requests.Last().System.Contains("polished writing"), "the wrong prompt was sent");
    }

    private static void ClickOutside()
    {
        Prepare(Original, 0, 16);
        OpenPicker();
        // Left of the prompt list, which opens in the middle of the screen.
        var corner = Ui(() => box.PointToScreen(new System.Drawing.Point(100, 60)));
        Click(corner.X, corner.Y);
        WaitClosed(PickerTitle);
        Check(Ui(() => box.Text) == Original, "the text changed");
    }

    private static void SelectionChanged()
    {
        api.DelayMilliseconds = 1200;
        Prepare(Original, 0, 16);
        OpenPicker();
        Press(Enter);
        Thread.Sleep(500);
        form.Invoke(() => box.Select(17, 6));
        WaitUntil("the result on the clipboard", () => Ui(Clipboard.GetText) == "This is a test.");
        Thread.Sleep(500);
        Screenshot("7-selection-changed");
        api.DelayMilliseconds = 300;
        Check(Ui(() => box.Text) == Original, "something was pasted");
    }

    private static void OtherField()
    {
        api.DelayMilliseconds = 1200;
        Prepare(Original, 0, 16);
        OpenPicker();
        Press(Enter);
        Thread.Sleep(500);
        form.Invoke(() => { otherBox.Focus(); });
        WaitUntil("the result on the clipboard", () => Ui(Clipboard.GetText) == "This is a test.");
        Thread.Sleep(500);
        api.DelayMilliseconds = 300;
        Check(Ui(() => box.Text) == Original && Ui(() => otherBox.Text) == "", "something was pasted");
    }

    private static void NoSelection()
    {
        Prepare(Original, 3, 0);
        Press(Alt, (byte)'L');
        var message = Window("SpellCheck");
        Thread.Sleep(300);
        Screenshot("8-no-selection");
        Check(message.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, "No text found. Select some text and try again.")) is not null, "wrong message");
        Press(Enter);
        WaitClosed("SpellCheck");
        Check(Ui(Clipboard.GetText) == "my clipboard", "the clipboard changed");
    }

    private static void Fallback()
    {
        var window = OpenSettings();
        window.Find("Fetch models", ControlType.Button).Invoke();
        window.Find("broken-model", ControlType.CheckBox).SetTicked(true);
        WaitUntil("the settings to be saved", () => Saved().ApiSources[0].WhitelistedModels.Count == 2);
        Close(SettingsTitle);
        // While models are being measured the first pick is partly random, so allow a few rounds.
        for (var round = 0; round < 8 && api.Requests.All(r => r.Model != "broken-model"); round++)
        {
            Prepare(Original, 0, 16);
            OpenPicker();
            Press(Enter);
            WaitForText(Corrected);
        }
        Check(api.Requests.Any(r => r.Model == "broken-model"), "the broken model was never tried");
        window = OpenSettings();
        window.Find("broken-model", ControlType.CheckBox).SetTicked(false);
        WaitUntil("the settings to be saved", () => Saved().ApiSources[0].WhitelistedModels.Count == 1);
    }

    private static void PromptEditor()
    {
        Window(SettingsTitle).Find("Prompt Editor…", ControlType.Button).Invoke();
        var editor = Window(EditorTitle);
        editor.Find("Add prompt", ControlType.Button).Invoke();
        editor.Find("Prompt name", ControlType.Edit).SetValue("Zebra prompt");
        editor.Find("Prompt text", ControlType.Edit).SetValue("Do the zebra thing");
        editor.Find("Icon", ControlType.Button).Invoke();
        // The icon list is its own small window, so search from the desktop.
        var app = AutomationElement.RootElement;
        WaitFor("the icon search", () => app.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, "Search icons"))).SetValue("rocket");
        var rocket = WaitFor("the rocket", () => app.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, "Rocket")));
        Thread.Sleep(300);
        Screenshot("9-prompt-editor-icons");
        rocket.Invoke();
        WaitUntil("the prompt to be saved", () => Saved().Prompts[^1] is { Name: "Zebra prompt", Text: "Do the zebra thing", Icon: "emoji:🚀" });
        Check(Saved().Prompts.Count == 21, "other prompts were lost");
        Thread.Sleep(300);
        Screenshot("10-prompt-editor");
        Close(EditorTitle);
        Close(SettingsTitle);

        Prepare(Original, 0, 16);
        OpenPicker();
        Type("zebra");
        Press(Enter);
        WaitForText(Corrected);
        Check(api.Requests.Last().System.Contains("Do the zebra thing"), "the new prompt was not sent");
    }

    private static void ChangeShortcut()
    {
        void Record(params byte[] keys)
        {
            var window = OpenSettings();
            WaitUntil("Settings to be in front", () => GetForegroundWindow() == window.Current.NativeWindowHandle);
            window.Find("Shortcut", ControlType.Button).Invoke();
            Thread.Sleep(300);
            Press(keys);
            Thread.Sleep(300);
        }

        Record(Desktop.Control, Shift, (byte)'K');
        Check(Saved().HotKey == new HotKey('K', HotKeyModifiers.Control | HotKeyModifiers.Shift), "the shortcut was not saved");
        Screenshot("11-shortcut");
        Close(SettingsTitle);
        Prepare(Original, 0, 16);
        OpenPicker(Desktop.Control, Shift, (byte)'K');
        Press(Enter);
        WaitForText(Corrected);
        Record(Alt, (byte)'L');
        Check(Saved().HotKey == HotKey.Default, "Alt+L could not be chosen again");
    }

    private static void StartWithWindows()
    {
        static string? Entry() => Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run")?.GetValue("SpellCheck") as string;
        var box = Window(SettingsTitle).Find("Start SpellCheck when I sign in to Windows", ControlType.CheckBox);
        box.SetTicked(true);
        WaitUntil("the startup entry", () => Entry() == $"\"{exe}\"");
        box.SetTicked(false);
        WaitUntil("the startup entry to go away", () => Entry() is null);
        Close(SettingsTitle);
    }

    private static void Restart()
    {
        app.Kill();
        app.WaitForExit();
        app = StartApp();
        Thread.Sleep(4000);
        Prepare(Original, 0, 16);
        OpenPicker();
        Type("zebra");
        Press(Enter);
        WaitForText(Corrected);
        var window = OpenSettings();
        var page = window.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.IsScrollPatternAvailableProperty, true)).Cast<AutomationElement>()
            .Select(e => (ScrollPattern)e.GetCurrentPattern(ScrollPattern.Pattern)).First(p => p.Current.VerticallyScrollable);
        page.SetScrollPercent(ScrollPattern.NoScroll, 100);
        Thread.Sleep(500);
        Screenshot("12-settings-after-use");
        Close(SettingsTitle);
    }

    private static void Notepad()
    {
        var file = Path.Combine(DataFolder, "note.txt");
        File.WriteAllText(file, "This are a test.");
        using var notepad = Process.Start("notepad.exe", file);
        WaitFor("Notepad", () => AutomationElement.RootElement.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.ClassNameProperty, "Notepad")));
        Thread.Sleep(1500);
        Press(Desktop.Control, (byte)'A');
        OpenPicker();
        Press(Enter);
        Thread.Sleep(2500);
        Screenshot("13-notepad");
        Press(Desktop.Control, (byte)'S');
        WaitUntil("the corrected file", () => File.ReadAllText(file) == "This is a test.");
        notepad.Kill();
    }

    private static void Edge()
    {
        var page = Path.Combine(DataFolder, "page.html");
        File.WriteAllText(page, """
            <!doctype html><title>waiting</title><body><div id=e contenteditable style="font:20px sans-serif">This are a test.</div>
            <script>e.focus();getSelection().selectAllChildren(e);e.oninput=()=>document.title='got:'+e.innerText</script>
            """);
        var path = new[] { @"C:\Program Files (x86)", @"C:\Program Files" }.Select(p => Path.Combine(p, @"Microsoft\Edge\Application\msedge.exe")).First(File.Exists);
        using var edge = Process.Start(path, $"--app=\"file:///{page.Replace('\\', '/')}\" --user-data-dir=\"{Path.Combine(DataFolder, "edge")}\" --no-first-run --window-size=800,500");
        try
        {
            Window("waiting", 40);
            Thread.Sleep(3000);
            OpenPicker();
            Press(Enter);
            Thread.Sleep(2000);
            Screenshot("14-edge");
            Window("got:This is a test.", 5);
        }
        finally { edge.Kill(true); }
    }
}
