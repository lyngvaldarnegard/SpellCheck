using System.Runtime.InteropServices;

namespace SpellCheck.App;

/// <summary>Sends key presses to the app in front.</summary>
internal static class Keyboard
{
    public const ushort C = 0x43, V = 0x56;
    private const ushort Control = 0x11, Insert = 0x2D, Unassigned = 0xE8;
    private const uint KeyUp = 2, ExtendedKey = 1;
    private static readonly ushort[] ModifierKeys = [0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C];

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyInput { public ushort Key, Scan; public uint Flags, Time; public IntPtr Extra; }

    // The union in the real struct is as large as MOUSEINPUT, hence the explicit size.
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct Input { [FieldOffset(0)] public uint Type; [FieldOffset(8)] public KeyInput Key; }

    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, Input[] inputs, int size);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] private static extern uint MapVirtualKeyW(uint code, uint type);

    private static bool Send(params (ushort Key, uint Flags)[] keys)
    {
        var inputs = keys.Select(k => new Input
        {
            Type = 1,
            Key = new KeyInput { Key = k.Key, Scan = (ushort)MapVirtualKeyW(k.Key, 0), Flags = k.Flags },
        }).ToArray();
        return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>()) == inputs.Length;
    }

    public static bool SendControl(ushort key) => Send((Control, 0), (key, 0), (key, KeyUp), (Control, KeyUp));

    public static bool SendControlInsert() =>
        Send((Control, 0), (Insert, ExtendedKey), (Insert, ExtendedKey | KeyUp), (Control, KeyUp));

    /// <summary>
    /// A key that does nothing. Sent while Alt is held so that letting go of Alt
    /// does not open the target app's menu bar, which would lose the selection.
    /// </summary>
    public static void SendMaskKey() => Send((Unassigned, 0), (Unassigned, KeyUp));

    /// <summary>
    /// Waits until the user has let go of the shortcut. Pressing Ctrl+C while Alt is
    /// down would be a different shortcut, and a held letter would be typed over the selection.
    /// </summary>
    public static async Task<bool> WaitForReleaseAsync(int alsoKey = 0)
    {
        for (var waited = 0; waited < 4000; waited += 10)
        {
            if (!ModifierKeys.Any(k => IsDown(k)) && (alsoKey == 0 || !IsDown(alsoKey))) return true;
            await Task.Delay(10);
        }
        return false;
    }

    private static bool IsDown(int key) => (GetAsyncKeyState(key) & 0x8000) != 0;
}
