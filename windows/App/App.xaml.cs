using System.Windows;
using SpellCheck.Core;
using Forms = System.Windows.Forms;

namespace SpellCheck.App;

/// <summary>Starts the app, owns the tray icon and runs one correction from shortcut to replaced text.</summary>
public partial class App : Application
{
    private const string ShowSignal = "SpellCheck.ShowSettings";

    private readonly HttpClient http = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly ModelStatusLog modelStatus = new();
    private RingWindow ring = null!;
    private Mutex? singleInstance;
    private string dataFolder = "";
    private SettingsStore store = null!;
    private ResponseTimes times = null!;
    private RankedCorrector corrector = null!;
    private ApiClient api = null!;
    private HotKeys hotKeys = null!;
    private TextTarget textTarget = null!;
    private Forms.NotifyIcon tray = null!;
    private Forms.ToolStripMenuItem status = null!, cancelItem = null!;
    private SettingsWindow? settingsWindow;
    private PromptEditorWindow? promptEditor;
    private CancellationTokenSource? running;
    private bool sessionActive;

    internal Settings Settings => store.Current;
    internal ApiClient Api => api;
    internal ResponseTimes Times => times;
    internal ModelStatusLog ModelStatus => modelStatus;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var showSettings = new EventWaitHandle(false, EventResetMode.AutoReset, ShowSignal);
        singleInstance = new Mutex(true, "SpellCheck.SingleInstance", out var isFirst);
        if (!isFirst)
        {
            // Starting the app again is how people look for a tray app, so open its window.
            showSettings.Set();
            Shutdown();
            return;
        }

        dataFolder = Environment.GetEnvironmentVariable("SPELLCHECK_DATA_DIR") is { Length: > 0 } custom
            ? custom
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SpellCheck");
        DispatcherUnhandledException += (_, args) =>
        {
            LogCrash(args.Exception);
            args.Handled = true;
            Native.ShowError($"Something went wrong: {args.Exception.Message}\n\nDetails are in {Path.Combine(dataFolder, "error.log")}");
        };
        AppDomain.CurrentDomain.UnhandledException += (_, args) => LogCrash(args.ExceptionObject);

        store = new SettingsStore(dataFolder, new DpapiProtector());
        times = new ResponseTimes(Path.Combine(dataFolder, "response-times.json"));
        api = new ApiClient(http);
        corrector = new RankedCorrector(api, times, modelStatus);
        hotKeys = new HotKeys();
        textTarget = new TextTarget(new ClipboardAccess(hotKeys.Window));
        hotKeys.Pressed += OnShortcut;
        ring = new RingWindow();
        CreateTray();
        ThreadPool.RegisterWaitForSingleObject(showSettings, (_, _) => Dispatcher.InvokeAsync(ShowSettings), null, Timeout.Infinite, false);

        if (store.IsFirstRun)
        {
            store.Save(store.Current);
            ShowSettings();
            Notify($"SpellCheck is running here. Select text in any app and press {HotKeys.Describe(Settings.HotKey)}.");
        }
        else if (Settings.LaunchAtLogin)
        {
            LaunchAtLogin.Apply(true);
        }
        if (hotKeys.Register(Settings.HotKey) is { } problem) Native.ShowError(problem);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        tray?.Dispose();
        hotKeys?.Dispose();
        base.OnExit(e);
    }

    private void LogCrash(object error)
    {
        try { File.AppendAllText(Path.Combine(dataFolder, "error.log"), $"{DateTime.Now:u} v{Updates.Current}\n{error}\n\n"); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // ---- One correction ----

    private async void OnShortcut()
    {
        // Must be sent at once, while Alt is still down.
        Keyboard.SendMaskKey();
        if (running is not null)
        {
            Notify("A correction is still running. Wait for it to finish, or cancel it from the tray menu.");
            return;
        }
        if (sessionActive) return;
        sessionActive = true;
        var window = Native.GetForegroundWindow();
        try
        {
            var captured = await textTarget.CaptureAsync(window, Settings.HotKey.Key);
            var (prompt, reason) = await PickerWindow.PickAsync(Settings.Prompts);
            // After a click elsewhere, focus belongs where the user clicked.
            if (reason != PickerResult.ClickedOutside) await Native.FocusAsync(window);
            if (prompt is not null) await RunAsync(captured, prompt);
        }
        catch (CorrectionException e)
        {
            SetStatus(e.Message);
            Native.ShowError(e.Message);
        }
        finally
        {
            sessionActive = false;
        }
    }

    private async Task RunAsync(CapturedText captured, Prompt prompt)
    {
        using var cancel = running = new CancellationTokenSource();
        cancelItem.Enabled = true;
        SetStatus($"Running “{prompt.Name}”…");
        ring.Start(corrector.Estimate(Settings, captured.Text.Length));
        try
        {
            var input = TextShape.Normalize(captured.Text).Trim();
            var answer = ResponseCleaner.Clean(await corrector.CorrectAsync(Settings, input, prompt.Text, cancel.Token), input);
            if (answer.Length == 0) throw new CorrectionException("The API returned an empty result");
            if (await textTarget.ReplaceAsync(captured, TextShape.Restore(answer, captured.Text)) is { } problem)
            {
                SetStatus(problem);
                Notify(problem);
            }
            else
            {
                SetStatus($"Done: {prompt.Name}");
            }
        }
        catch (OperationCanceledException)
        {
            SetStatus("Cancelled");
        }
        finally
        {
            ring.Stop();
            running = null;
            cancelItem.Enabled = false;
        }
    }

    // ---- Settings ----

    /// <summary>Saves a change. The caller passes a function so that two open windows never overwrite each other's part.</summary>
    internal void Update(Func<Settings, Settings> change)
    {
        var old = store.Current;
        store.Save(change(old));
        if (old.LaunchAtLogin != Settings.LaunchAtLogin) LaunchAtLogin.Apply(Settings.LaunchAtLogin);
    }

    internal void SuspendHotKey() => hotKeys.Suspend();

    /// <summary>Tries a new shortcut and keeps the old one when Windows refuses it. Null puts the saved one back.</summary>
    internal string? ChangeHotKey(HotKey? wanted)
    {
        var problem = wanted is null ? null : hotKeys.Register(wanted);
        if (wanted is not null && problem is null) Update(s => s with { HotKey = wanted });
        else hotKeys.Register(Settings.HotKey);
        return problem;
    }

    internal void ShowSettings()
    {
        if (settingsWindow is null)
        {
            settingsWindow = new SettingsWindow(this);
            settingsWindow.Closed += (_, _) => settingsWindow = null;
        }
        BringUp(settingsWindow);
    }

    internal void ShowPromptEditor()
    {
        if (promptEditor is null)
        {
            promptEditor = new PromptEditorWindow(this);
            promptEditor.Closed += (_, _) => promptEditor = null;
        }
        BringUp(promptEditor);
    }

    /// <summary>After an import, open windows would still show (and save) the old values.</summary>
    internal void ReopenWindowsAfterImport()
    {
        promptEditor?.CloseWithoutSaving();
        settingsWindow?.CloseWithoutSaving();
        ShowSettings();
    }

    private static void BringUp(Window window)
    {
        window.Show();
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
        _ = Native.FocusAsync(new System.Windows.Interop.WindowInteropHelper(window).Handle);
    }

    // ---- Tray ----

    private void CreateTray()
    {
        status = new Forms.ToolStripMenuItem("Ready") { Enabled = false };
        cancelItem = new Forms.ToolStripMenuItem("Cancel correction", null, (_, _) => running?.Cancel()) { Enabled = false };
        var menu = new Forms.ContextMenuStrip();
        menu.Items.AddRange([
            status,
            cancelItem,
            new Forms.ToolStripSeparator(),
            new Forms.ToolStripMenuItem("Settings…", null, (_, _) => ShowSettings()),
            new Forms.ToolStripMenuItem("Prompt Editor…", null, (_, _) => ShowPromptEditor()),
            new Forms.ToolStripMenuItem("Check for Updates…", null, (_, _) => CheckForUpdates()),
            new Forms.ToolStripSeparator(),
            new Forms.ToolStripMenuItem("Quit SpellCheck", null, (_, _) => Quit()),
        ]);
        using var icon = GetResourceStream(new Uri("pack://application:,,,/SpellCheck.ico")).Stream;
        tray = new Forms.NotifyIcon
        {
            Icon = new System.Drawing.Icon(icon, Forms.SystemInformation.SmallIconSize),
            Text = "SpellCheck",
            ContextMenuStrip = menu,
            Visible = true,
        };
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) ShowSettings(); };
    }

    private void Quit()
    {
        // Closing saves anything typed in the last half second.
        settingsWindow?.Close();
        promptEditor?.Close();
        Shutdown();
    }

    private void SetStatus(string text) => status.Text = text.Length > 90 ? text[..90] + "…" : text;

    private void Notify(string text) => tray.ShowBalloonTip(6000, "SpellCheck", text, Forms.ToolTipIcon.Info);

    private async void CheckForUpdates()
    {
        try
        {
            if (await Updates.FindNewerAsync(http) is not { } update)
                MessageBox.Show($"You have the latest version ({Updates.Current.ToString(3)}).", "SpellCheck");
            else if (MessageBox.Show($"Version {update.Version} is available. Open the download page?", "SpellCheck", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                Updates.OpenPage(update.Page);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or System.Text.Json.JsonException)
        {
            Native.ShowError($"Could not check for updates: {e.Message}");
        }
    }
}
