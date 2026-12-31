using System.ComponentModel;
using System.Runtime.InteropServices;

namespace SpellCheck.App;

/// <summary>The Win32 calls the app needs, with small helpers around them.</summary>
internal static class Native
{
    public const int WM_HOTKEY = 0x0312;
    public const uint MOD_NOREPEAT = 0x4000;
    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80, WS_EX_NOACTIVATE = 0x08000000;
    private const uint SWP_NOSIZE = 1, SWP_NOZORDER = 4, SWP_NOACTIVATE = 0x10;
    private const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000, TOKEN_QUERY = 8;
    private const int TokenElevation = 20;

    [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr window, int id);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] private static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref GuiThreadInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassNameW(IntPtr window, char[] name, int max);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(Point point, uint flags);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfoW(IntPtr monitor, ref MonitorInfo info);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] private static extern IntPtr GetWindowLongPtrW(IntPtr window, int index);
    [DllImport("user32.dll")] private static extern IntPtr SetWindowLongPtrW(IntPtr window, int index, IntPtr value);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int MessageBoxW(IntPtr owner, string text, string caption, uint type);
    [DllImport("kernel32.dll")] private static extern IntPtr OpenProcess(uint access, bool inherit, uint process);
    [DllImport("advapi32.dll")] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll")] private static extern bool GetTokenInformation(IntPtr token, int kind, out int value, int size, out int needed);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);

    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MonitorInfo { public int Size; public Rect Monitor, Work; public uint Flags; }
    [StructLayout(LayoutKind.Sequential)]
    private struct GuiThreadInfo { public int Size; public uint Flags; public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret; public Rect CaretRect; }

    public static string LastError() => new Win32Exception(Marshal.GetLastWin32Error()).Message;

    public static string ClassName(IntPtr window)
    {
        var buffer = new char[256];
        return new string(buffer, 0, GetClassNameW(window, buffer, buffer.Length));
    }

    /// <summary>The control with keyboard focus inside the given window.</summary>
    public static IntPtr FocusedControl(IntPtr window)
    {
        var info = new GuiThreadInfo { Size = Marshal.SizeOf<GuiThreadInfo>() };
        return GetGUIThreadInfo(GetWindowThreadProcessId(window, out _), ref info) ? info.Focus : IntPtr.Zero;
    }

    /// <summary>
    /// Brings a window to the front. Windows may refuse this for a background app,
    /// so it falls back to sending a harmless key and then to sharing input state
    /// with the app that is in front.
    /// </summary>
    public static async Task<bool> FocusAsync(IntPtr window)
    {
        for (var attempt = 0; attempt < 15; attempt++)
        {
            var front = GetForegroundWindow();
            if (front == window) return true;
            if (!IsWindow(window)) return false;
            if (attempt > 1) Keyboard.SendMaskKey();
            if (attempt > 3 && front != IntPtr.Zero)
            {
                var other = GetWindowThreadProcessId(front, out _);
                var own = GetCurrentThreadId();
                var attached = other != own && AttachThreadInput(own, other, true);
                BringWindowToTop(window);
                SetForegroundWindow(window);
                if (attached) AttachThreadInput(own, other, false);
            }
            else
            {
                SetForegroundWindow(window);
            }
            await Task.Delay(attempt == 0 ? 15 : 60);
        }
        return GetForegroundWindow() == window;
    }

    /// <summary>Windows blocks a normal app from sending keys to one that runs as administrator.</summary>
    public static bool IsBlockedByElevation(IntPtr window)
    {
        if (Environment.IsPrivilegedProcess) return false;
        GetWindowThreadProcessId(window, out var id);
        var process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, id);
        if (process == IntPtr.Zero) return true;
        try
        {
            if (!OpenProcessToken(process, TOKEN_QUERY, out var token)) return true;
            var known = GetTokenInformation(token, TokenElevation, out var elevated, sizeof(int), out _);
            CloseHandle(token);
            return known && elevated != 0;
        }
        finally { CloseHandle(process); }
    }

    /// <summary>The mouse position plus the usable area and scale of the screen it is on, in real pixels.</summary>
    public static (Point Mouse, Rect Work, double Scale) CurrentScreen()
    {
        GetCursorPos(out var mouse);
        var monitor = MonitorFromPoint(mouse, 2);
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        GetMonitorInfoW(monitor, ref info);
        var scale = GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi / 96.0 : 1;
        return (mouse, info.Work, scale);
    }

    public static void Move(IntPtr window, int x, int y) => SetWindowPos(window, IntPtr.Zero, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);

    /// <summary>Makes a window ignore the mouse and never take keyboard focus.</summary>
    public static void MakeClickThrough(IntPtr window) => SetWindowLongPtrW(window, GWL_EXSTYLE,
        GetWindowLongPtrW(window, GWL_EXSTYLE) | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE);

    /// <summary>A warning that is always shown in front, even though the app normally has no window.</summary>
    public static void ShowError(string message) => MessageBoxW(IntPtr.Zero, message, "SpellCheck", 0x30 | 0x10000 | 0x40000);
}
