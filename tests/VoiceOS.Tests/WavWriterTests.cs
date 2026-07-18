using System.Text;
using VoiceOS.Audio;
using Xunit;

namespace VoiceOS.Tests;

public class WavWriterTests
{
    [Fact]
    public void Build_WritesCorrectHeaderLength()
    {
        var bytes = WavWriter.Build(new float[100]);
        Assert.Equal(44 + 100 * 2, bytes.Length);
    }

    [Fact]
    public void Build_WritesRiffWaveMagic()
    {
        var bytes = WavWriter.Build(new float[10]);
        Assert.Equal("RIFF", Encoding.ASCII.GetString(bytes, 0, 4));
        Assert.Equal("WAVE", Encoding.ASCII.GetString(bytes, 8, 4));
        Assert.Equal("fmt ", Encoding.ASCII.GetString(bytes, 12, 4));
        Assert.Equal("data", Encoding.ASCII.GetString(bytes, 36, 4));
    }

    [Fact]
    public void Build_DeclaresSixteenKilohertzMono16Bit()
    {
        var bytes = WavWriter.Build(new float[10]);

        Assert.Equal(1, BitConverter.ToUInt16(bytes, 20));       // PCM
        Assert.Equal(1, BitConverter.ToUInt16(bytes, 22));       // channels
        Assert.Equal(16000u, BitConverter.ToUInt32(bytes, 24));  // sample rate
        Assert.Equal(32000u, BitConverter.ToUInt32(bytes, 28));  // byte rate
        Assert.Equal(2, BitConverter.ToUInt16(bytes, 32));       // block align
        Assert.Equal(16, BitConverter.ToUInt16(bytes, 34));      // bits per sample
    }

    [Fact]
    public void Build_ClampsSamplesOutsideUnitRange()
    {
        var bytes = WavWriter.Build([2.0f, -2.0f, 0f]);

        Assert.Equal(32767, BitConverter.ToInt16(bytes, 44));
        Assert.Equal(-32767, BitConverter.ToInt16(bytes, 46));
        Assert.Equal(0, BitConverter.ToInt16(bytes, 48));
    }

    [Fact]
    public void Build_DeclaresDataSizeMatchingSampleCount()
    {
        var bytes = WavWriter.Build(new float[64]);
        Assert.Equal(128u, BitConverter.ToUInt32(bytes, 40));
        Assert.Equal(36u + 128u, BitConverter.ToUInt32(bytes, 4));
    }
}
