using System.Windows.Input;
using System.Windows.Interop;
using SpellCheck.Core;

namespace SpellCheck.App;

/// <summary>Registers the global shortcut on an invisible window.</summary>
internal sealed class HotKeys : IDisposable
{
    private const int Id = 1;
    private static readonly IntPtr MessageOnly = -3;
    private readonly HwndSource source = new(new HwndSourceParameters("SpellCheck messages") { ParentWindow = MessageOnly, WindowStyle = 0 });
    private bool registered;

    public event Action? Pressed;
    public IntPtr Window => source.Handle;

    public HotKeys() => source.AddHook((IntPtr _, int message, IntPtr _, IntPtr _, ref bool handled) =>
    {
        if (message == Native.WM_HOTKEY) { handled = true; Pressed?.Invoke(); }
        return IntPtr.Zero;
    });

    /// <summary>Replaces the current shortcut. Returns null, or why Windows refused it.</summary>
    public string? Register(HotKey key)
    {
        Suspend();
        if (!key.IsSet) return null;
        registered = Native.RegisterHotKey(source.Handle, Id, (uint)key.Modifiers | Native.MOD_NOREPEAT, (uint)key.Key);
        return registered ? null : $"The shortcut {Describe(key)} could not be registered, probably because another program uses it. Choose another one in Settings. ({Native.LastError()})";
    }

    public void Suspend()
    {
        if (registered) Native.UnregisterHotKey(source.Handle, Id);
        registered = false;
    }

    public static string Describe(HotKey key)
    {
        if (!key.IsSet) return "None";
        var parts = new List<string>();
        if (key.Modifiers.HasFlag(HotKeyModifiers.Control)) parts.Add("Ctrl");
        if (key.Modifiers.HasFlag(HotKeyModifiers.Alt)) parts.Add("Alt");
        if (key.Modifiers.HasFlag(HotKeyModifiers.Shift)) parts.Add("Shift");
        if (key.Modifiers.HasFlag(HotKeyModifiers.Windows)) parts.Add("Win");
        parts.Add(key.Key is >= '0' and <= '9' ? ((char)key.Key).ToString() : KeyInterop.KeyFromVirtualKey(key.Key).ToString());
        return string.Join("+", parts);
    }

    public void Dispose()
    {
        Suspend();
        source.Dispose();
    }
}
