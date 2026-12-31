using System.Runtime.InteropServices;

namespace SpellCheck.App;

/// <summary>
/// Direct clipboard access. Every method retries for a moment, because other
/// programs often hold the clipboard open right after a copy.
/// </summary>
internal sealed class ClipboardAccess(IntPtr owner)
{
    private const uint UnicodeText = 13;
    private const uint Movable = 2;

    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] private static extern bool EmptyClipboard();
    [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardData(uint format);
    [DllImport("user32.dll")] private static extern IntPtr SetClipboardData(uint format, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint RegisterClipboardFormatW(string name);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalAlloc(uint flags, nuint size);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern nuint GlobalSize(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalFree(IntPtr memory);

    /// <summary>
    /// Text, pictures and files. App-private formats are left out: asking Excel or
    /// Word for all of theirs can take seconds.
    /// </summary>
    private static readonly uint[] SavedFormats =
    [
        UnicodeText, 8 /* DIB */, 17 /* DIBV5 */, 15 /* files */,
        RegisterClipboardFormatW("HTML Format"), RegisterClipboardFormatW("Rich Text Format"),
        RegisterClipboardFormatW("PNG"), RegisterClipboardFormatW("Preferred DropEffect"),
    ];

    /// <summary>Keeps the restored content from showing up twice in Windows' clipboard history (Win+V).</summary>
    private static readonly uint SkipHistory = RegisterClipboardFormatW("ExcludeClipboardContentFromMonitorProcessing");

    public async Task<List<(uint Format, byte[] Data)>> SaveAsync()
    {
        var saved = new List<(uint, byte[])>();
        await WithClipboard(() =>
        {
            foreach (var format in SavedFormats)
                if (Read(format) is { } data) saved.Add((format, data));
            return true;
        });
        return saved;
    }

    public Task RestoreAsync(List<(uint Format, byte[] Data)> saved) => WithClipboard(() =>
    {
        EmptyClipboard();
        foreach (var (format, data) in saved) Write(format, data);
        if (saved.Count > 0) Write(SkipHistory, [0]);
        return true;
    });

    public Task<bool> SetTextAsync(string text) => WithClipboard(() =>
        EmptyClipboard() && Write(UnicodeText, MemoryMarshal.AsBytes((text + "\0").AsSpan()).ToArray()));

    /// <summary>
    /// Runs a copy command and returns the text it put on the clipboard, or null
    /// when nothing was copied. The caller decides what the clipboard holds afterwards.
    /// </summary>
    public async Task<string?> CaptureCopyAsync(Func<bool> sendCopy, TimeSpan limit)
    {
        var before = GetClipboardSequenceNumber();
        if (!sendCopy()) return null;
        for (var clock = System.Diagnostics.Stopwatch.StartNew(); clock.Elapsed < limit; await Task.Delay(15))
        {
            if (GetClipboardSequenceNumber() == before) continue;
            string? text = null;
            await WithClipboard(() =>
            {
                if (Read(UnicodeText) is not { } data) return false;
                var all = new string(MemoryMarshal.Cast<byte, char>(data));
                var end = all.IndexOf('\0');
                text = end < 0 ? all : all[..end];
                return true;
            });
            return string.IsNullOrEmpty(text) ? null : text;
        }
        return null;
    }

    private async Task<bool> WithClipboard(Func<bool> action)
    {
        for (var attempt = 0; attempt < 25; attempt++)
        {
            if (OpenClipboard(owner))
            {
                try { if (action()) return true; }
                finally { CloseClipboard(); }
            }
            await Task.Delay(20);
        }
        return false;
    }

    private static unsafe byte[]? Read(uint format)
    {
        if (!IsClipboardFormatAvailable(format)) return null;
        var memory = GetClipboardData(format);
        if (memory == IntPtr.Zero) return null;
        var pointer = GlobalLock(memory);
        if (pointer == IntPtr.Zero) return null;
        try { return new ReadOnlySpan<byte>((void*)pointer, checked((int)GlobalSize(memory))).ToArray(); }
        finally { GlobalUnlock(memory); }
    }

    private static bool Write(uint format, byte[] data)
    {
        var memory = GlobalAlloc(Movable, (nuint)data.Length);
        if (memory == IntPtr.Zero) return false;
        Marshal.Copy(data, 0, GlobalLock(memory), data.Length);
        GlobalUnlock(memory);
        // Windows owns the memory once this succeeds.
        if (SetClipboardData(format, memory) != IntPtr.Zero) return true;
        GlobalFree(memory);
        return false;
    }
}
