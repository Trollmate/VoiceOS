using System.Globalization;

namespace VoiceOS.Input;

/// <summary>
/// The dictation shortcut: one key combination, registered with Windows like
/// any other app's shortcut.
///
/// Stored as text in the same form as the Linux app, so the two read each
/// other's settings: the modifiers Ctrl, Alt, Shift and Super joined with "+",
/// then the key - "Ctrl+Alt+Space". The key is a letter, a digit, F1-F24,
/// Space, Insert, Home, End, PageUp or PageDown: keys that carry the same name
/// on every keyboard layout.
/// </summary>
public sealed record KeyCombination(bool Ctrl, bool Alt, bool Shift, bool Win, string Key)
{
    /// <summary>Ctrl+Alt+Space: free in Windows and in common apps, and reachable with one hand.</summary>
    public static readonly KeyCombination Default = new(Ctrl: true, Alt: true, Shift: false, Win: false, Key: "Space");

    // RegisterHotKey's modifier flags.
    private const uint ModAlt = 0x1;
    private const uint ModControl = 0x2;
    private const uint ModShift = 0x4;
    private const uint ModWin = 0x8;

    /// <summary>
    /// Reads the settings value. Anything unreadable or not allowed - including
    /// the push-to-talk key names older versions saved, such as "RightAlt" -
    /// gives the default.
    /// </summary>
    public static KeyCombination Parse(string? text) =>
        TryParse(text) is { IsAllowed: true } combination ? combination : Default;

    /// <summary>The combination the text names, allowed or not, or null if it names none.</summary>
    public static KeyCombination? TryParse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;

        var parts = text.Split('+', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0) return null;

        bool ctrl = false, alt = false, shift = false, win = false;
        foreach (var modifier in parts[..^1])
        {
            switch (modifier.ToLowerInvariant())
            {
                case "ctrl" or "control": ctrl = true; break;
                case "alt": alt = true; break;
                case "shift": shift = true; break;
                case "super" or "win" or "meta": win = true; break;
                default: return null;
            }
        }

        var key = KeyName(parts[^1]);
        return key == null ? null : new KeyCombination(ctrl, alt, shift, win, key);
    }

    /// <summary>
    /// What a key press in the shortcut recorder makes, or null for a key a
    /// shortcut cannot end in (a modifier on its own, Esc, punctuation...).
    /// </summary>
    public static KeyCombination? FromKeyPress(int virtualKey, bool ctrl, bool alt, bool shift, bool win) =>
        KeyNameFromVirtualKey(virtualKey) is { } key ? new KeyCombination(ctrl, alt, shift, win, key) : null;

    /// <summary>
    /// Without Ctrl, Alt or Win the shortcut would take a key away from typing
    /// altogether. F-keys are the exception: nothing types them.
    /// </summary>
    public bool IsAllowed => Ctrl || Alt || Win || FunctionNumber(Key) != null;

    /// <summary>As stored in the settings, in the Linux app's spelling: "Ctrl+Alt+Space", "Super+F9".</summary>
    public string SettingsName => Join("Super");

    /// <summary>As shown to a Windows user: the same, with the Windows key called Win.</summary>
    public string Label => Join("Win");

    public override string ToString() => SettingsName;

    /// <summary>The whole gesture in one line, for the overlay, the dashboard and the settings.</summary>
    public string Gesture => $"Tap {Label} to start, tap again to insert, or hold it while you speak.";

    /// <summary>RegisterHotKey's modifier flags for this combination (MOD_NOREPEAT is added on registering).</summary>
    public uint Modifiers =>
        (Alt ? ModAlt : 0) | (Ctrl ? ModControl : 0) | (Shift ? ModShift : 0) | (Win ? ModWin : 0);

    /// <summary>The Windows virtual-key code of the main key, for registering it and watching it come up.</summary>
    public int VirtualKey => Key switch
    {
        "Space" => 0x20,
        "PageUp" => 0x21,    // VK_PRIOR
        "PageDown" => 0x22,  // VK_NEXT
        "End" => 0x23,
        "Home" => 0x24,
        "Insert" => 0x2D,
        _ when FunctionNumber(Key) is { } n => 0x6F + n,  // VK_F1 is 0x70
        _ => Key[0]                                        // 'A'-'Z' and '0'-'9' are their own codes
    };

    private string Join(string winName)
    {
        var parts = new List<string>(5);
        if (Ctrl) parts.Add("Ctrl");
        if (Alt) parts.Add("Alt");
        if (Shift) parts.Add("Shift");
        if (Win) parts.Add(winName);
        parts.Add(Key);
        return string.Join("+", parts);
    }

    /// <summary>The canonical spelling of a key name, or null if a shortcut cannot end in it.</summary>
    private static string? KeyName(string name)
    {
        var lower = name.Trim().ToLowerInvariant();

        if (lower.Length == 1 && lower[0] is >= 'a' and <= 'z') return lower.ToUpperInvariant();
        if (lower.Length == 1 && lower[0] is >= '0' and <= '9') return lower;
        if (FunctionNumber(lower.ToUpperInvariant()) is { } n) return $"F{n}";

        return lower switch
        {
            "space" => "Space",
            "insert" => "Insert",
            "home" => "Home",
            "end" => "End",
            "pageup" => "PageUp",
            "pagedown" => "PageDown",
            _ => null
        };
    }

    private static string? KeyNameFromVirtualKey(int virtualKey) => virtualKey switch
    {
        >= 0x41 and <= 0x5A or >= 0x30 and <= 0x39 => ((char)virtualKey).ToString(),
        >= 0x70 and <= 0x87 => $"F{virtualKey - 0x6F}",
        0x20 => "Space",
        0x21 => "PageUp",
        0x22 => "PageDown",
        0x23 => "End",
        0x24 => "Home",
        0x2D => "Insert",
        _ => null
    };

    /// <summary>1-24 for "F1" to "F24", otherwise null.</summary>
    private static int? FunctionNumber(string key) =>
        key.Length is 2 or 3 && key[0] == 'F' &&
        int.TryParse(key.AsSpan(1), NumberStyles.None, CultureInfo.InvariantCulture, out var n) &&
        n is >= 1 and <= 24 && key[1] != '0'
            ? n
            : null;
}
