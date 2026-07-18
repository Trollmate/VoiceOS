using VoiceOS.Input;
using Xunit;

namespace VoiceOS.Tests;

public class HotkeyChoiceTests
{
    [Theory]
    [InlineData(HotkeyChoice.RightAlt, 0xA5)]      // VK_RMENU
    [InlineData(HotkeyChoice.LeftAlt, 0xA4)]       // VK_LMENU
    [InlineData(HotkeyChoice.RightControl, 0xA3)]  // VK_RCONTROL
    [InlineData(HotkeyChoice.RightShift, 0xA1)]    // VK_RSHIFT
    [InlineData(HotkeyChoice.CapsLock, 0x14)]      // VK_CAPITAL
    [InlineData(HotkeyChoice.NumpadPlus, 0x6B)]    // VK_ADD
    public void VirtualKey_MapsToTheWindowsCode(HotkeyChoice choice, int expected) =>
        Assert.Equal(expected, choice.VirtualKey());

    [Theory]
    [InlineData(HotkeyChoice.RightAlt)]     // doubles as AltGr on many layouts
    [InlineData(HotkeyChoice.CapsLock)]     // would toggle caps every dictation
    [InlineData(HotkeyChoice.NumpadPlus)]   // would type a "+" into the target app
    public void KeysThatWouldLeakAreSuppressed(HotkeyChoice choice) =>
        Assert.True(choice.ShouldSuppress());

    [Theory]
    [InlineData(HotkeyChoice.LeftAlt)]
    [InlineData(HotkeyChoice.RightControl)]
    [InlineData(HotkeyChoice.RightShift)]
    public void PlainModifiersPassThrough(HotkeyChoice choice) =>
        Assert.False(choice.ShouldSuppress());

    [Fact]
    public void EveryChoiceHasADistinctVirtualKey()
    {
        var codes = Enum.GetValues<HotkeyChoice>().Select(c => c.VirtualKey()).ToList();
        Assert.Equal(codes.Count, codes.Distinct().Count());
    }

    [Fact]
    public void EveryChoiceHasAHumanLabel()
    {
        foreach (var choice in Enum.GetValues<HotkeyChoice>())
        {
            Assert.False(string.IsNullOrWhiteSpace(choice.Label()));
            Assert.NotEqual(choice.ToString(), choice.Label());
        }
    }
}
