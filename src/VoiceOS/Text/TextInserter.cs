using System.Windows;
using VoiceOS.Data;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Text;

/// <summary>
/// Inserts text into the target window: puts it on the clipboard, synthesises
/// Ctrl+V, then restores the previous clipboard contents.
/// Port of TextInserter.swift (which used CGEvent Cmd+V).
/// </summary>
public static class TextInserter
{
    /// <summary>
    /// Returns true if the text was pasted, false if it was only left on the
    /// clipboard because the target window was gone.
    /// </summary>
    public static bool Insert(string text, IntPtr targetWindow)
    {
        var previous = CaptureClipboard();

        if (!TrySetClipboardText(text))
        {
            Log.Write("Could not write to the clipboard.");
            return false;
        }

        var focused = RestoreFocus(targetWindow);
        if (!focused)
        {
            Log.Write("Target window is gone; text left on the clipboard.");
            return false;
        }

        // Give the target a moment to actually take focus before the keystroke.
        Thread.Sleep(40);
        WaitForModifiersUp();
        SendCtrlV();

        // Restore the old clipboard once the paste has been consumed.
        Task.Delay(600).ContinueWith(_ =>
        {
            Application.Current?.Dispatcher.Invoke(() => RestoreClipboard(previous));
        });

        return true;
    }

    /// <summary>
    /// The shortcut is a combination such as Ctrl+Alt+Space. Someone who lets
    /// go of Space first may still be holding Ctrl and Alt when a short
    /// dictation is ready, and the paste would then arrive as Ctrl+Alt+V. Waits
    /// briefly for every modifier to be up; usually they already are.
    /// </summary>
    private static void WaitForModifiersUp()
    {
        int[] modifiers = [VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN];
        for (var waited = 0; waited < 1500; waited += 15)
        {
            if (!modifiers.Any(vk => (GetAsyncKeyState(vk) & 0x8000) != 0)) return;
            Thread.Sleep(15);
        }
        Log.Write("A modifier key was still held; pasting anyway.");
    }

    private static void SendCtrlV()
    {
        var inputs = new INPUT[4];

        inputs[0].type = INPUT_KEYBOARD;
        inputs[0].u.ki = new KEYBDINPUT { wVk = VK_CONTROL };

        inputs[1].type = INPUT_KEYBOARD;
        inputs[1].u.ki = new KEYBDINPUT { wVk = VK_V };

        inputs[2].type = INPUT_KEYBOARD;
        inputs[2].u.ki = new KEYBDINPUT { wVk = VK_V, dwFlags = KEYEVENTF_KEYUP };

        inputs[3].type = INPUT_KEYBOARD;
        inputs[3].u.ki = new KEYBDINPUT { wVk = VK_CONTROL, dwFlags = KEYEVENTF_KEYUP };

        var sent = SendInput((uint)inputs.Length,
            inputs,
            System.Runtime.InteropServices.Marshal.SizeOf<INPUT>());

        if (sent != inputs.Length) Log.Write($"SendInput sent {sent}/{inputs.Length} events.");
    }

    private static bool RestoreFocus(IntPtr target)
    {
        if (target == IntPtr.Zero || !IsWindow(target)) return false;
        if (GetForegroundWindow() == target) return true;

        SetForegroundWindow(target);
        Thread.Sleep(30);
        return GetForegroundWindow() == target;
    }

    // --- Clipboard --------------------------------------------------------
    //
    // The clipboard is a shared, single-owner resource. Another process can hold
    // it briefly, so every access retries.

    private static bool TrySetClipboardText(string text)
    {
        return WithRetries(() =>
        {
            Clipboard.SetText(text);
            return true;
        });
    }

    private static string? CaptureClipboard()
    {
        string? saved = null;
        WithRetries(() =>
        {
            saved = Clipboard.ContainsText() ? Clipboard.GetText() : null;
            return true;
        });
        return saved;
    }

    private static void RestoreClipboard(string? previous)
    {
        WithRetries(() =>
        {
            if (previous == null) Clipboard.Clear();
            else Clipboard.SetText(previous);
            return true;
        });
    }

    private static bool WithRetries(Func<bool> action, int attempts = 5)
    {
        for (var i = 0; i < attempts; i++)
        {
            try
            {
                return action();
            }
            catch (Exception ex) when (i < attempts - 1)
            {
                _ = ex;
                Thread.Sleep(100);
            }
            catch (Exception ex)
            {
                Log.Write($"Clipboard access failed: {ex.Message}");
            }
        }
        return false;
    }
}
