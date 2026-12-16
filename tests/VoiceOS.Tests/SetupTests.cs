using VoiceOS.Setup;
using Xunit;

namespace VoiceOS.Tests;

public class ModelCatalogTests
{
    private static HardwareInfo Pc(long vramMb, int threads = 16, double ram = 32, string? gpu = "RTX") =>
        new(ram, threads, "CPU", vramMb > 0 ? gpu : null, vramMb);

    [Theory]
    [InlineData(10240, "ggml-large-v3-turbo.bin", true)]
    [InlineData(4096, "ggml-large-v3-turbo.bin", true)]
    [InlineData(3072, "ggml-large-v3-turbo-q5_0.bin", true)]
    [InlineData(1024, "ggml-small.bin", false)]
    [InlineData(0, "ggml-small.bin", false)]
    public void RecommendsByVram(long vram, string expected, bool gpuPack)
    {
        var advice = ModelCatalog.Recommend(Pc(vram));
        Assert.Equal(expected, advice.Model.File);
        Assert.Equal(gpuPack, advice.WantsGpuPack);
        Assert.False(string.IsNullOrWhiteSpace(advice.Reason));
    }

    [Fact]
    public void WeakCpuGetsBase()
    {
        Assert.Equal("ggml-base.bin", ModelCatalog.Recommend(Pc(0, threads: 4, ram: 8)).Model.File);
        Assert.Equal("ggml-base.bin", ModelCatalog.Recommend(Pc(0, threads: 16, ram: 4)).Model.File);
    }

    [Fact]
    public void CatalogIsPinned()
    {
        foreach (var m in ModelCatalog.Models)
        {
            Assert.Matches("^[0-9a-f]{64}$", m.Sha256);
            Assert.True(m.Bytes > 50_000_000);
            Assert.StartsWith("https://huggingface.co/ggerganov/whisper.cpp/", m.Url);
        }
        Assert.Contains(ModelCatalog.Models, m => m.File == new VoiceOS.Data.Settings().Model);
    }
}

public class UpdaterTests
{
    private const string Release = """
        {"tag_name":"v1.2.0","html_url":"https://github.com/x/y/releases/tag/v1.2.0","assets":[
          {"name":"notes.txt","size":1,"browser_download_url":"https://x/notes.txt","digest":"sha256:00"},
          {"name":"VoiceOS-1.2.0-setup.exe","size":123,"browser_download_url":"https://x/setup.exe",
           "digest":"sha256:abc123"}]}
        """;

    [Fact]
    public void OffersNewerRelease()
    {
        var update = Updater.Parse(Release, new Version(1, 1, 0));
        Assert.NotNull(update);
        Assert.Equal(new Version(1, 2, 0), update!.Version);
        Assert.Equal("https://x/setup.exe", update.SetupUrl);
        Assert.Equal("abc123", update.Sha256);
        Assert.Equal(123, update.Bytes);
    }

    [Theory]
    [InlineData(1, 2, 0)]
    [InlineData(1, 3, 0)]
    public void IgnoresSameOrOlder(int major, int minor, int build) =>
        Assert.Null(Updater.Parse(Release, new Version(major, minor, build)));

    [Fact]
    public void RefusesInstallerWithoutDigest() =>
        Assert.Null(Updater.Parse(Release.Replace("\"digest\":\"sha256:abc123\"", "\"x\":1"), new Version(1, 0, 0)));

    [Theory]
    [InlineData("v1.0.1", "1.0.1")]
    [InlineData("1.2", "1.2.0")]
    [InlineData("v2.0.0-beta", "2.0.0")]
    public void ParsesTags(string tag, string expected)
    {
        Assert.True(Updater.TryParseVersion(tag, out var v));
        Assert.Equal(Version.Parse(expected), v);
    }

    [Fact]
    public void VersionCompareIsNumeric() =>
        Assert.NotNull(Updater.Parse(Release.Replace("v1.2.0", "v1.10.0"), new Version(1, 9, 0)));
}
