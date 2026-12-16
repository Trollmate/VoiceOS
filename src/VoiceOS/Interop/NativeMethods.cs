using System.Runtime.InteropServices;

namespace VoiceOS.Interop;

internal static class NativeMethods
{
    // --- Window styles ---------------------------------------------------

    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_TRANSPARENT = 0x00000020;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int WS_EX_NOACTIVATE = 0x08000000;

    [DllImport("user32.dll", SetLastError = true)]
    public static extern int GetWindowLong(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowThreadProcessId(IntPtr hWnd, out int processId);

    // --- Window chrome (DWM) ---------------------------------------------

    /// <summary>Dark caption and border. Windows 10 2004 and later.</summary>
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;

    /// <summary>The same attribute on Windows 10 1809 to 1909, where it had a different number.</summary>
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE_PRE_20H1 = 19;

    /// <summary>Explicit border colour. Windows 11 only; older builds reject it.</summary>
    public const int DWMWA_BORDER_COLOR = 34;

    /// <summary>Explicit caption colour. Windows 11 only.</summary>
    public const int DWMWA_CAPTION_COLOR = 35;

    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    // --- Registered shortcut ----------------------------------------------
    // RegisterHotKey asks Windows to report one combination and nothing else.
    // Unlike a keyboard hook it sees no other keystroke, needs no permission,
    // and gives security software nothing that looks like a key logger.

    public const int WM_HOTKEY = 0x0312;

    /// <summary>Holding the combination does not send WM_HOTKEY again and again.</summary>
    public const uint MOD_NOREPEAT = 0x4000;

    public const int VK_ESCAPE = 0x1B;

    /// <summary>Another program already registered the same combination.</summary>
    public const int ERROR_HOTKEY_ALREADY_REGISTERED = 1409;

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    /// <summary>Parent that makes a window message-only: never shown, never in the taskbar.</summary>
    public static readonly IntPtr HWND_MESSAGE = new(-3);

    // --- SendInput --------------------------------------------------------

    public const int INPUT_KEYBOARD = 1;
    public const uint KEYEVENTF_KEYUP = 0x0002;
    public const ushort VK_CONTROL = 0x11;
    public const ushort VK_V = 0x56;

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION
    {
        [FieldOffset(0)] public KEYBDINPUT ki;
        // Padding so the union matches the largest member (MOUSEINPUT, 24 bytes on x64).
        [FieldOffset(0)] public MOUSEINPUT mi;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public int type;
        public INPUTUNION u;
    }

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    /// <summary>
    /// Whether one key is down right now. Asked about the shortcut's own key
    /// only, and only while it is held, to tell a tap from a hold.
    /// </summary>
    [DllImport("user32.dll")]
    public static extern short GetAsyncKeyState(int vKey);

    public const int VK_SHIFT = 0x10;
    public const int VK_MENU = 0x12;
    public const int VK_LWIN = 0x5B;
    public const int VK_RWIN = 0x5C;
}
