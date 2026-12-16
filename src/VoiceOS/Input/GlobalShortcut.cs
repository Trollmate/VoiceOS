using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Threading;
using VoiceOS.Data;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Input;

/// <summary>
/// The dictation shortcut, registered with Windows through RegisterHotKey.
///
/// Nothing here watches the keyboard. Windows reports this one combination -
/// and only it - with WM_HOTKEY; every other keystroke goes past unseen. No
/// keyboard hook means no permission to ask for, no key that is swallowed
/// while VoiceOS runs, and nothing for antivirus software to mistake for a key
/// logger.
///
/// WM_HOTKEY only says the combination went down. To tell a tap from a hold,
/// the shortcut's own key is checked every 15 ms until it is up again, and
/// only while it is held.
///
/// Escape cancels, but it is registered only while a recording runs and given
/// back the moment it stops, so it is never taken from other apps otherwise.
///
/// Everything runs on one thread of its own with a message-only window, so
/// presses, releases and Esc arrive in order and never wait on the interface.
/// </summary>
public sealed class GlobalShortcut : IDisposable
{
    private static readonly Lazy<GlobalShortcut> Instance = new(() => new GlobalShortcut());

    public static GlobalShortcut Shared => Instance.Value;

    private const int ShortcutId = 1;
    private const int EscapeId = 2;

    /// <summary>How often a held shortcut's key is checked for being up again.</summary>
    private static readonly TimeSpan ReleasePoll = TimeSpan.FromMilliseconds(15);

    /// <summary>The combination went down. Raised on the shortcut thread.</summary>
    public event Action? Pressed;

    /// <summary>Its key came up again. Raised on the shortcut thread.</summary>
    public event Action? Released;

    /// <summary>Esc while a recording runs. Raised on the shortcut thread.</summary>
    public event Action? Escape;

    private readonly ManualResetEventSlim _ready = new(false);
    private Thread? _thread;
    private Dispatcher? _dispatcher;
    private HwndSource? _window;
    private DispatcherTimer? _releasePoll;
    private int _heldKey;
    private bool _registered;
    private bool _escapeClaimed;

    private GlobalShortcut()
    {
    }

    /// <summary>The combination in use, or wanted if it could not be registered.</summary>
    public KeyCombination Current { get; private set; } = KeyCombination.Default;

    /// <summary>Why the shortcut does not work right now, in plain words; null while it does.</summary>
    public string? Problem { get; private set; }

    /// <summary>Starts the shortcut thread and registers <paramref name="combination"/>.</summary>
    public void Start(KeyCombination combination)
    {
        if (_thread == null)
        {
            _thread = new Thread(Run) { IsBackground = true, Name = "VoiceOS.Shortcut" };
            _thread.SetApartmentState(ApartmentState.STA);
            _thread.Start();
            _ready.Wait(TimeSpan.FromSeconds(5));
        }

        Current = combination;
        OnThread(() => Register(combination));
    }

    /// <summary>
    /// Switches to another combination. Returns null when it took; when Windows
    /// refuses it - another program owns it - the previous one is put back and
    /// the reason comes back in plain words.
    /// </summary>
    public string? TryChange(KeyCombination combination)
    {
        var previous = Current;
        if (OnThread(() => Register(combination)))
        {
            Current = combination;
            return null;
        }

        var refusal = Problem;
        OnThread(() => Register(previous));
        return refusal;
    }

    /// <summary>
    /// Lets go of the shortcut for a moment, so the settings can record a new
    /// one - including pressing the current one again - without dictating.
    /// </summary>
    public void Suspend() => OnThread(() =>
    {
        UnregisterHotKey(Handle, ShortcutId);
        _registered = false;
        return true;
    });

    /// <summary>Takes the current shortcut back after <see cref="Suspend"/>.</summary>
    public void Resume()
    {
        var combination = Current;
        OnThread(() => _registered || Register(combination));
    }

    /// <summary>
    /// Takes Esc while a recording runs, and gives it back when it stops. Safe
    /// to call from any thread.
    /// </summary>
    public void ClaimEscape(bool claim) => _dispatcher?.InvokeAsync(() =>
    {
        if (claim == _escapeClaimed) return;

        if (claim)
        {
            _escapeClaimed = RegisterHotKey(Handle, EscapeId, MOD_NOREPEAT, VK_ESCAPE);
            if (!_escapeClaimed) Log.Write($"Esc could not be claimed for cancelling (error {Marshal.GetLastWin32Error()}).");
        }
        else
        {
            UnregisterHotKey(Handle, EscapeId);
            _escapeClaimed = false;
        }
    });

    // --- The shortcut thread ----------------------------------------------

    private IntPtr Handle => _window?.Handle ?? IntPtr.Zero;

    private void Run()
    {
        try
        {
            var dispatcher = Dispatcher.CurrentDispatcher;

            // A message-only window: it exists to receive WM_HOTKEY and is never shown.
            var window = new HwndSource(0, 0, 0, 0, 0, "VoiceOS.Shortcut", HWND_MESSAGE);
            window.AddHook(WndProc);

            _releasePoll = new DispatcherTimer(DispatcherPriority.Input, dispatcher) { Interval = ReleasePoll };
            _releasePoll.Tick += (_, _) => CheckReleased();

            _window = window;
            _dispatcher = dispatcher;
        }
        catch (Exception ex)
        {
            // Without the window there is nothing to register with; say so
            // rather than leave callers waiting on a thread that never runs.
            Log.Write($"Shortcut window could not be created: {ex}");
            Problem = "The shortcut could not be set up. Restart VoiceOS.";
            return;
        }
        finally
        {
            _ready.Set();
        }

        Dispatcher.Run();
    }

    private bool Register(KeyCombination combination)
    {
        UnregisterHotKey(Handle, ShortcutId);
        _registered = RegisterHotKey(Handle, ShortcutId, combination.Modifiers | MOD_NOREPEAT,
                                     (uint)combination.VirtualKey);
        if (_registered)
        {
            Problem = null;
            Log.Write($"Shortcut registered: {combination.Label}");
            return true;
        }

        var error = Marshal.GetLastWin32Error();
        Problem = error == ERROR_HOTKEY_ALREADY_REGISTERED
            ? $"{combination.Label} is already used by another program. Choose another shortcut."
            : $"{combination.Label} could not be set up (Windows error {error}). Choose another shortcut.";
        Log.Write($"Shortcut {combination.Label} not registered, error {error}.");
        return false;
    }

    private IntPtr WndProc(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message != WM_HOTKEY) return IntPtr.Zero;
        handled = true;

        switch (wParam.ToInt32())
        {
            case ShortcutId:
                // MOD_NOREPEAT means one message per press; a second while the
                // first is still held would be a press whose release was missed.
                if (_releasePoll!.IsEnabled) Raise(Released);
                _heldKey = Current.VirtualKey;
                Raise(Pressed);
                _releasePoll.Start();
                break;

            case EscapeId:
                Raise(Escape);
                break;
        }

        return IntPtr.Zero;
    }

    private void CheckReleased()
    {
        if ((GetAsyncKeyState(_heldKey) & 0x8000) != 0) return;
        _releasePoll!.Stop();
        Raise(Released);
    }

    private static void Raise(Action? handler)
    {
        try
        {
            handler?.Invoke();
        }
        catch (Exception ex)
        {
            Log.Write($"Shortcut handler threw: {ex}");
        }
    }

    /// <summary>Runs on the shortcut thread, which owns the window the hotkeys belong to.</summary>
    private bool OnThread(Func<bool> action)
    {
        if (_dispatcher == null) return false;
        return _dispatcher.CheckAccess() ? action() : _dispatcher.Invoke(action);
    }

    public void Dispose()
    {
        if (_dispatcher == null) return;

        OnThread(() =>
        {
            _releasePoll?.Stop();
            UnregisterHotKey(Handle, ShortcutId);
            UnregisterHotKey(Handle, EscapeId);
            _window?.Dispose();
            return true;
        });
        _dispatcher.InvokeShutdown();
        _thread?.Join(TimeSpan.FromSeconds(1));
        _ready.Dispose();
    }
}
