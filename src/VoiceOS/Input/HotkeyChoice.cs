namespace VoiceOS.Input;

/// <summary>
/// Push-to-talk key options. The macOS `fn` option is absent: on Windows the Fn
/// key is handled in keyboard firmware and never reaches the OS, so it cannot
/// be hooked.
/// </summary>
public enum HotkeyChoice
{
    RightAlt,
    LeftAlt,
    RightControl,
    RightShift,
    CapsLock,
    NumpadPlus
}

public static class HotkeyChoiceExtensions
{
    /// <summary>Virtual-key code reported by the low-level keyboard hook.</summary>
    public static int VirtualKey(this HotkeyChoice choice) => choice switch
    {
        HotkeyChoice.RightAlt => 0xA5,      // VK_RMENU
        HotkeyChoice.LeftAlt => 0xA4,       // VK_LMENU
        HotkeyChoice.RightControl => 0xA3,  // VK_RCONTROL
        HotkeyChoice.RightShift => 0xA1,    // VK_RSHIFT
        HotkeyChoice.CapsLock => 0x14,      // VK_CAPITAL
        HotkeyChoice.NumpadPlus => 0x6B,    // VK_ADD
        _ => 0xA5
    };

    public static string Label(this HotkeyChoice choice) => choice switch
    {
        HotkeyChoice.RightAlt => "Right Alt",
        HotkeyChoice.LeftAlt => "Left Alt",
        HotkeyChoice.RightControl => "Right Ctrl",
        HotkeyChoice.RightShift => "Right Shift",
        HotkeyChoice.CapsLock => "Caps Lock",
        HotkeyChoice.NumpadPlus => "Numpad +",
        _ => choice.ToString()
    };

    /// <summary>
    /// Whether the key must be swallowed while dictating so it does not reach
    /// the focused application. Right Alt doubles as AltGr on many non-US
    /// layouts, Caps Lock would toggle on every dictation, and Numpad + is a
    /// printing key that would otherwise type a "+" into the target app.
    /// </summary>
    public static bool ShouldSuppress(this HotkeyChoice choice) =>
        choice is HotkeyChoice.RightAlt or HotkeyChoice.CapsLock or HotkeyChoice.NumpadPlus;
}
