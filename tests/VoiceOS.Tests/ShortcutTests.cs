using System.IO;
using VoiceOS.Data;
using VoiceOS.Input;
using Xunit;

namespace VoiceOS.Tests;

public class KeyCombinationTests
{
    [Theory]
    [InlineData("Ctrl+Alt+Space")]
    [InlineData("Ctrl+Shift+D")]
    [InlineData("Alt+7")]
    [InlineData("Super+F9")]
    [InlineData("F8")]
    [InlineData("F24")]
    [InlineData("Ctrl+Alt+Shift+Super+PageDown")]
    [InlineData("Ctrl+Insert")]
    [InlineData("Alt+Home")]
    [InlineData("Ctrl+End")]
    [InlineData("Ctrl+PageUp")]
    public void RoundTripsThroughTheSettingsText(string text)
    {
        Assert.Equal(text, KeyCombination.Parse(text).SettingsName);
    }

    [Theory]
    [InlineData("ctrl + alt + space", "Ctrl+Alt+Space")]
    [InlineData("Control+Alt+d", "Ctrl+Alt+D")]
    [InlineData("Win+Alt+K", "Alt+Super+K")]
    [InlineData("Meta+F2", "Super+F2")]
    [InlineData("alt+ctrl+pageup", "Ctrl+Alt+PageUp")]
    [InlineData("f12", "F12")]
    public void ReadsOtherSpellingsAndWritesTheLinuxOne(string text, string expected)
    {
        Assert.Equal(expected, KeyCombination.Parse(text).SettingsName);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("RightAlt")]       // what the push-to-talk versions saved
    [InlineData("CapsLock")]
    [InlineData("NumpadPlus")]
    [InlineData("rightCommand")]   // the macOS app's value
    [InlineData("Ctrl+Alt")]       // no key
    [InlineData("Ctrl+Alt+")]
    [InlineData("Hyper+Space")]    // unknown modifier
    [InlineData("Ctrl+Alt+Esc")]   // not a key a shortcut may end in
    [InlineData("Ctrl+F25")]
    [InlineData("Ctrl+F0")]
    [InlineData("Ctrl+F01")]
    [InlineData("Ctrl+Alt+Space+X")]
    [InlineData("Space")]          // allowed keys, but alone they would stop typing
    [InlineData("A")]
    [InlineData("Shift+A")]
    public void AnythingUnreadableOrNotAllowedGivesTheDefault(string? text)
    {
        Assert.Equal(KeyCombination.Default, KeyCombination.Parse(text));
    }

    [Fact]
    public void DefaultIsCtrlAltSpace()
    {
        Assert.Equal("Ctrl+Alt+Space", KeyCombination.Default.SettingsName);
        Assert.Equal("Ctrl+Alt+Space", new Settings().Shortcut);
    }

    [Theory]
    [InlineData("Ctrl+A", true)]
    [InlineData("Alt+A", true)]
    [InlineData("Super+A", true)]
    [InlineData("F1", true)]
    [InlineData("Shift+F5", true)]
    [InlineData("Shift+A", false)]
    [InlineData("Space", false)]
    [InlineData("Shift+Home", false)]
    [InlineData("7", false)]
    public void NeedsCtrlAltOrWinUnlessAnFKey(string text, bool allowed)
    {
        var combination = KeyCombination.TryParse(text);
        Assert.NotNull(combination);
        Assert.Equal(allowed, combination.IsAllowed);
    }

    [Fact]
    public void LabelCallsTheWindowsKeyWin()
    {
        var combination = KeyCombination.Parse("Super+Shift+F3");
        Assert.Equal("Shift+Super+F3", combination.SettingsName);
        Assert.Equal("Shift+Win+F3", combination.Label);
    }

    [Theory]
    [InlineData("Ctrl+Alt+Space", 0x20, 0x3u)]
    [InlineData("Ctrl+A", 0x41, 0x2u)]
    [InlineData("Alt+Z", 0x5A, 0x1u)]
    [InlineData("Alt+0", 0x30, 0x1u)]
    [InlineData("Shift+F1", 0x70, 0x4u)]
    [InlineData("Super+F24", 0x87, 0x8u)]
    [InlineData("Ctrl+PageUp", 0x21, 0x2u)]
    [InlineData("Ctrl+PageDown", 0x22, 0x2u)]
    [InlineData("Ctrl+End", 0x23, 0x2u)]
    [InlineData("Ctrl+Home", 0x24, 0x2u)]
    [InlineData("Ctrl+Insert", 0x2D, 0x2u)]
    public void MapsToWhatRegisterHotKeyWants(string text, int virtualKey, uint modifiers)
    {
        var combination = KeyCombination.Parse(text);
        Assert.Equal(virtualKey, combination.VirtualKey);
        Assert.Equal(modifiers, combination.Modifiers);
    }

    [Theory]
    [InlineData(0x20, "Space")]
    [InlineData(0x44, "D")]
    [InlineData(0x35, "5")]
    [InlineData(0x7B, "F12")]
    [InlineData(0x87, "F24")]
    [InlineData(0x22, "PageDown")]
    public void RecordsAKeyPress(int virtualKey, string key)
    {
        var combination = KeyCombination.FromKeyPress(virtualKey, ctrl: true, alt: false, shift: true, win: false);

        Assert.NotNull(combination);
        Assert.Equal($"Ctrl+Shift+{key}", combination.SettingsName);
        Assert.Equal(virtualKey, combination.VirtualKey);
    }

    [Theory]
    [InlineData(0x1B)]   // Esc
    [InlineData(0x0D)]   // Return
    [InlineData(0x10)]   // Shift on its own
    [InlineData(0xA2)]   // Left Ctrl on its own
    [InlineData(0xBE)]   // full stop: depends on the layout
    [InlineData(0x6B)]   // Numpad +
    public void IgnoresKeysAShortcutCannotEndIn(int virtualKey)
    {
        Assert.Null(KeyCombination.FromKeyPress(virtualKey, ctrl: true, alt: true, shift: false, win: false));
    }

    [Fact]
    public void GestureNamesTheShortcut()
    {
        Assert.Equal("Tap Ctrl+Alt+Space to start, tap again to insert, or hold it while you speak.",
            KeyCombination.Default.Gesture);
    }

    [Fact]
    public void OldPushToTalkSettingsLoadWithTheDefaultShortcut()
    {
        var path = Path.Combine(Path.GetTempPath(), $"voiceos-settings-{Guid.NewGuid():N}.json");
        try
        {
            File.WriteAllText(path, """{"Hotkey":"CapsLock","Language":"de","Model":"ggml-base.bin"}""");
            var loaded = Settings.Load(path);

            Assert.Equal("Ctrl+Alt+Space", loaded.Shortcut);
            Assert.Equal("de", loaded.Language);          // the rest survives
            Assert.Equal("ggml-base.bin", loaded.Model);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void NumericOldHotkeyDoesNotLoseTheOtherSettings()
    {
        var path = Path.Combine(Path.GetTempPath(), $"voiceos-settings-{Guid.NewGuid():N}.json");
        try
        {
            File.WriteAllText(path, """{"Hotkey":4,"Language":"fr"}""");
            var loaded = Settings.Load(path);

            Assert.Equal("Ctrl+Alt+Space", loaded.Shortcut);
            Assert.Equal("fr", loaded.Language);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData("Ctrl+Shift+D", "Ctrl+Shift+D")]
    [InlineData("Shift+D", "Ctrl+Alt+Space")]
    [InlineData("nonsense", "Ctrl+Alt+Space")]
    public void SavedShortcutIsCheckedOnLoad(string saved, string expected)
    {
        var path = Path.Combine(Path.GetTempPath(), $"voiceos-settings-{Guid.NewGuid():N}.json");
        try
        {
            new Settings { Shortcut = saved }.Save(path);
            Assert.Equal(expected, Settings.Load(path).Shortcut);
        }
        finally
        {
            File.Delete(path);
        }
    }
}

public class TapHoldMachineTests
{
    private static TimeSpan Ms(int milliseconds) => TimeSpan.FromMilliseconds(milliseconds);

    [Fact]
    public void HoldIsPushToTalk()
    {
        var machine = new TapHoldMachine();

        Assert.Equal(ShortcutAction.Start, machine.Pressed(Ms(0), DictationActivity.Idle));
        Assert.Equal(ShortcutAction.Finish, machine.Released(Ms(1200)));
        Assert.False(machine.IsHandsFree);
    }

    [Fact]
    public void TapStartsHandsFreeAndTheNextPressEndsIt()
    {
        var machine = new TapHoldMachine();

        Assert.Equal(ShortcutAction.Start, machine.Pressed(Ms(0), DictationActivity.Idle));
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(150)));
        Assert.True(machine.IsHandsFree);

        // Speaking for a while with the key up, then the ending press...
        Assert.Equal(ShortcutAction.Finish, machine.Pressed(Ms(9000), DictationActivity.Recording));
        Assert.False(machine.IsHandsFree);

        // ...whose release is ignored, however long it was held.
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(11000)));
    }

    [Theory]
    [InlineData(379, true)]
    [InlineData(380, false)]
    [InlineData(600, false)]
    public void TapWindowIs380Milliseconds(int heldFor, bool tap)
    {
        var machine = new TapHoldMachine();
        machine.Pressed(Ms(1000), DictationActivity.Idle);

        var action = machine.Released(Ms(1000 + heldFor));

        Assert.Equal(tap ? ShortcutAction.None : ShortcutAction.Finish, action);
        Assert.Equal(tap, machine.IsHandsFree);
    }

    [Fact]
    public void TapWhileTranscribingDoesNothing()
    {
        var machine = new TapHoldMachine();

        Assert.Equal(ShortcutAction.None, machine.Pressed(Ms(0), DictationActivity.Transcribing));
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(100)));
        Assert.False(machine.IsHandsFree);
    }

    [Fact]
    public void HoldWhileTranscribingDoesNothingEither()
    {
        var machine = new TapHoldMachine();

        Assert.Equal(ShortcutAction.None, machine.Pressed(Ms(0), DictationActivity.Transcribing));
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(3000)));
    }

    [Fact]
    public void TapWhileRecordingEndsItRatherThanStartingASecond()
    {
        var machine = new TapHoldMachine();

        Assert.Equal(ShortcutAction.Finish, machine.Pressed(Ms(0), DictationActivity.Recording));
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(100)));
        Assert.False(machine.IsHandsFree);
    }

    [Fact]
    public void AfterAnEndingTapTheNextTapStartsAgain()
    {
        var machine = new TapHoldMachine();
        machine.Pressed(Ms(0), DictationActivity.Idle);
        machine.Released(Ms(100));
        machine.Pressed(Ms(5000), DictationActivity.Recording);
        machine.Released(Ms(5100));

        Assert.Equal(ShortcutAction.Start, machine.Pressed(Ms(9000), DictationActivity.Idle));
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(9100)));
        Assert.True(machine.IsHandsFree);
    }

    [Fact]
    public void EscWhileHandsFreeCancels()
    {
        var machine = new TapHoldMachine();
        machine.Pressed(Ms(0), DictationActivity.Idle);
        machine.Released(Ms(100));

        Assert.Equal(ShortcutAction.Cancel, machine.Cancel());
        Assert.False(machine.IsHandsFree);
        Assert.Equal(ShortcutAction.Start, machine.Pressed(Ms(2000), DictationActivity.Idle));
    }

    [Fact]
    public void EscWhileHoldingIgnoresTheLaterRelease()
    {
        var machine = new TapHoldMachine();
        machine.Pressed(Ms(0), DictationActivity.Idle);

        Assert.Equal(ShortcutAction.Cancel, machine.Cancel());

        // Let go long after: no push-to-talk insert for a cancelled recording.
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(2000)));
        Assert.False(machine.IsHandsFree);
    }

    [Fact]
    public void ARecordingThatEndedOnItsOwnDoesNotSwallowTheNextPress()
    {
        // Tapped into hands-free, then the model failed and the recording was
        // stopped without the shortcut. The next press must start, not "end".
        var machine = new TapHoldMachine();
        machine.Pressed(Ms(0), DictationActivity.Idle);
        machine.Released(Ms(100));

        Assert.Equal(ShortcutAction.Start, machine.Pressed(Ms(4000), DictationActivity.Idle));
    }

    [Fact]
    public void StrayReleaseDoesNothing()
    {
        var machine = new TapHoldMachine();
        Assert.Equal(ShortcutAction.None, machine.Released(Ms(50)));
    }
}
