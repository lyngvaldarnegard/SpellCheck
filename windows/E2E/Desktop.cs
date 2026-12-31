using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Automation;

namespace SpellCheck.E2E;

/// <summary>Real key presses, mouse clicks, screenshots and window lookups.</summary>
internal static class Desktop
{
    public const byte Alt = 0x12, Control = 0x11, Shift = 0x10, Enter = 0x0D, Escape = 0x1B, Down = 0x28;

    [DllImport("user32.dll")] private static extern void keybd_event(byte key, byte scan, uint flags, nuint extra);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, int x, int y, int data, nuint extra);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();

    public static string ScreenshotFolder = ".";

    /// <summary>Presses keys at roughly human speed: hold the modifiers, tap the last key, let go.</summary>
    public static void Press(params byte[] keys)
    {
        foreach (var key in keys) { keybd_event(key, 0, 0, 0); Thread.Sleep(40); }
        foreach (var key in keys.Reverse()) { keybd_event(key, 0, 2, 0); Thread.Sleep(40); }
    }

    public static void Type(string letters)
    {
        foreach (var letter in letters.ToUpperInvariant()) Press((byte)letter);
    }

    public static void Click(double x, double y)
    {
        SetCursorPos((int)x, (int)y);
        Thread.Sleep(80);
        mouse_event(2, 0, 0, 0, 0);
        Thread.Sleep(40);
        mouse_event(4, 0, 0, 0, 0);
    }

    public static void Click(AutomationElement element)
    {
        var box = element.Current.BoundingRectangle;
        Click(box.X + box.Width / 2, box.Y + box.Height / 2);
    }

    public static void Screenshot(string name)
    {
        var area = System.Windows.Forms.Screen.PrimaryScreen!.Bounds;
        using var image = new Bitmap(area.Width, area.Height);
        using (var graphics = Graphics.FromImage(image)) graphics.CopyFromScreen(area.Location, Point.Empty, area.Size);
        image.Save(Path.Combine(ScreenshotFolder, name + ".png"), ImageFormat.Png);
    }

    public static T WaitFor<T>(string what, Func<T?> probe, double seconds = 10) where T : class
    {
        for (var clock = Stopwatch.StartNew(); clock.Elapsed.TotalSeconds < seconds; Thread.Sleep(50))
        {
            try { if (probe() is { } found) return found; }
            catch (Exception e) when (e is ElementNotAvailableException or IOException or COMException) { }
        }
        throw new Exception($"Timed out waiting for {what}");
    }

    public static void WaitUntil(string what, Func<bool> probe, double seconds = 10) => WaitFor(what, () => probe() ? "yes" : null, seconds);

    private static AutomationElement? FindWindow(string title) =>
        AutomationElement.RootElement.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.NameProperty, title));

    public static AutomationElement Window(string title, double seconds = 10) => WaitFor($"window “{title}”", () => FindWindow(title), seconds);

    public static void WaitClosed(string title) => WaitUntil($"“{title}” to close", () => FindWindow(title) is null);

    public static AutomationElement Find(this AutomationElement parent, string name, ControlType type) =>
        WaitFor($"{type.ProgrammaticName} “{name}”", () => parent.FindFirst(TreeScope.Descendants, new AndCondition(
            new PropertyCondition(AutomationElement.NameProperty, name), new PropertyCondition(AutomationElement.ControlTypeProperty, type))));

    public static void Invoke(this AutomationElement element) => ((InvokePattern)element.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
    public static void SetValue(this AutomationElement element, string text) => ((ValuePattern)element.GetCurrentPattern(ValuePattern.Pattern)).SetValue(text);
    public static string GetValue(this AutomationElement element) => ((ValuePattern)element.GetCurrentPattern(ValuePattern.Pattern)).Current.Value;

    public static void SetTicked(this AutomationElement element, bool ticked)
    {
        var toggle = (TogglePattern)element.GetCurrentPattern(TogglePattern.Pattern);
        if (toggle.Current.ToggleState == ToggleState.On != ticked) toggle.Toggle();
    }
}
