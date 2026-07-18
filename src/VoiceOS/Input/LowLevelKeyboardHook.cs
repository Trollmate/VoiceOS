using System.Runtime.InteropServices;
using VoiceOS.Data;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Input;

/// <summary>
/// Watches globally for the push-to-talk key being held. Escape while held
/// cancels. Windows equivalent of the macOS NSEvent flagsChanged monitor.
///
/// The hook runs on its own thread with a dedicated message loop. The callback
/// does no real work - Windows silently removes a low-level hook whose callback
/// exceeds LowLevelHooksTimeout (300 ms by default), which would kill dictation
/// permanently.
/// </summary>
public sealed class LowLevelKeyboardHook : IDisposable
{
    public event Action? KeyDown;
    public event Action? KeyUp;
    public event Action? Cancel;

    private const int VkEscape = 0x1B;
    private const int VkLeftControl = 0xA2;

    private IntPtr _hookHandle;
    private LowLevelKeyboardProc? _proc; // held to stop the GC collecting the delegate
    private Thread? _thread;
    private uint _threadId;
    private volatile bool _isHeld;
    private volatile bool _disposed;

    public bool IsHeld => _isHeld;

    public void Start()
    {
        _thread = new Thread(HookThread)
        {
            IsBackground = true,
            Name = "VoiceOS.KeyboardHook"
        };
        _thread.SetApartmentState(ApartmentState.STA);
        _thread.Start();
    }

    private void HookThread()
    {
        _threadId = GetCurrentThreadId();
        _proc = HookCallback;
        _hookHandle = SetWindowsHookEx(WH_KEYBOARD_LL, _proc, GetModuleHandle(null), 0);

        if (_hookHandle == IntPtr.Zero)
        {
            Log.Write($"SetWindowsHookEx failed, error {Marshal.GetLastWin32Error()}");
            return;
        }

        // Pump messages so the hook stays alive; GetMessage returns 0 on WM_QUIT.
        while (!_disposed && GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0)
        {
            TranslateMessage(ref msg);
            DispatchMessage(ref msg);
        }

        if (_hookHandle != IntPtr.Zero)
        {
            UnhookWindowsHookEx(_hookHandle);
            _hookHandle = IntPtr.Zero;
        }
    }

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode < 0) return CallNextHookEx(_hookHandle, nCode, wParam, lParam);

        var data = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
        var message = (int)wParam;
        var isDown = message is WM_KEYDOWN or WM_SYSKEYDOWN;
        var isUp = message is WM_KEYUP or WM_SYSKEYUP;
        var injected = (data.flags & LLKHF_INJECTED) != 0;

        var choice = Settings.Current.Hotkey;
        var hotkeyVk = (uint)choice.VirtualKey();

        // Escape while held cancels the in-flight dictation.
        if (isDown && data.vkCode == VkEscape && _isHeld)
        {
            _isHeld = false;
            Raise(Cancel);
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        // On layouts where Right Alt is AltGr, Windows injects a synthetic Left
        // Ctrl alongside it. Swallow that too, otherwise the target app sees a
        // Ctrl that never comes back up.
        if (choice == HotkeyChoice.RightAlt && injected && data.vkCode == VkLeftControl)
        {
            return 1;
        }

        if (data.vkCode != hotkeyVk)
        {
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        // Ignore our own synthetic events (TextInserter uses SendInput).
        if (injected) return CallNextHookEx(_hookHandle, nCode, wParam, lParam);

        if (isDown && !_isHeld)
        {
            _isHeld = true;
            Raise(KeyDown);
        }
        else if (isUp && _isHeld)
        {
            _isHeld = false;
            Raise(KeyUp);
        }

        // Suppress keys that would otherwise type something or toggle state.
        return choice.ShouldSuppress() ? 1 : CallNextHookEx(_hookHandle, nCode, wParam, lParam);
    }

    /// <summary>
    /// Hands the event off the hook thread immediately. Anything slow running
    /// inline here would get the hook uninstalled by Windows.
    /// </summary>
    private static void Raise(Action? handler)
    {
        if (handler == null) return;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try { handler(); }
            catch (Exception ex) { Log.Write($"Hotkey handler threw: {ex}"); }
        });
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        if (_threadId != 0) PostThreadMessage(_threadId, WM_QUIT, IntPtr.Zero, IntPtr.Zero);
        _thread?.Join(TimeSpan.FromSeconds(1));
    }
}
