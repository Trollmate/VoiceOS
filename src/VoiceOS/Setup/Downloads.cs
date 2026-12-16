using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;
using Microsoft.Win32;
using VoiceOS.Data;
using VoiceOS.Interop;

namespace VoiceOS.Setup;

/// <summary>
/// Everything the app fetches after installing: speech models and, on NVIDIA
/// PCs, the CUDA build of whisper.cpp. All of it comes from the official
/// sources and is checked against a pinned SHA-256 before it is used.
/// </summary>
public static class Downloads
{
    /// <summary>whisper.cpp release the bundled CPU runtime and the GPU pack both come from.</summary>
    public const string WhisperBuild = "b5907";

    public const string GpuPackUrl =
        $"https://github.com/ggml-org/whisper.cpp/releases/download/{WhisperBuild}/whisper-bin-win-cuda-12.4.0-x64.zip";
    public const string GpuPackSha256 = "34f872ce724ca1ff0a4afca481853e5ee74250f8cb22153e499f953562846039";
    public const long GpuPackBytes = 735_571_214;

    /// <summary>Per-user and writable, unlike an install under Program Files.</summary>
    public static string DataDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VoiceOS");

    public static string ModelsDirectory => Path.Combine(DataDirectory, "models");

    public static string GpuPackDirectory => Path.Combine(DataDirectory, "runtime-cuda");

    public static bool GpuPackInstalled =>
        File.Exists(Path.Combine(GpuPackDirectory, "whisper-server.exe")) &&
        File.Exists(Path.Combine(GpuPackDirectory, "ggml-cuda.dll"));

    internal static readonly HttpClient Http = CreateClient();

    private static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("VoiceOS-Windows");
        return client;
    }

    public static HardwareInfo DetectHardware()
    {
        var ramGb = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / (double)(1L << 30);
        var cpu = Registry.GetValue(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\CentralProcessor\0",
                      "ProcessorNameString", null) as string ?? "Unknown CPU";
        var gpu = GpuMemory.Describe();
        return new HardwareInfo(ramGb, Environment.ProcessorCount, cpu.Trim(), gpu?.Name, gpu?.TotalMb ?? 0);
    }

    public static Task DownloadModelAsync(ModelInfo model, IProgress<double> progress, CancellationToken ct) =>
        DownloadVerifiedAsync(model.Url, Path.Combine(ModelsDirectory, model.File), model.Bytes, model.Sha256, progress, ct);

    /// <summary>Downloads the CUDA build and keeps only what whisper-server needs.</summary>
    public static async Task DownloadGpuPackAsync(IProgress<double> progress, CancellationToken ct)
    {
        var zip = Path.Combine(DataDirectory, "whisper-cuda.zip");
        await DownloadVerifiedAsync(GpuPackUrl, zip, GpuPackBytes, GpuPackSha256, progress, ct).ConfigureAwait(false);

        var staging = GpuPackDirectory + ".new";
        if (Directory.Exists(staging)) Directory.Delete(staging, true);
        Directory.CreateDirectory(staging);

        using (var archive = ZipFile.OpenRead(zip))
        {
            foreach (var entry in archive.Entries)
            {
                var name = Path.GetFileName(entry.FullName);
                if (name.EndsWith(".dll", StringComparison.OrdinalIgnoreCase) || name == "whisper-server.exe")
                    entry.ExtractToFile(Path.Combine(staging, name), true);
            }
        }

        // Swapped in whole so a half-extracted pack is never picked up.
        if (Directory.Exists(GpuPackDirectory)) Directory.Delete(GpuPackDirectory, true);
        Directory.Move(staging, GpuPackDirectory);
        File.Delete(zip);
    }

    /// <summary>
    /// Streams to a .part file while hashing, and only moves it into place when
    /// size and SHA-256 both match. A bad or truncated file never reaches whisper.
    /// </summary>
    public static async Task DownloadVerifiedAsync(string url, string destination, long bytes, string sha256,
                                                   IProgress<double>? progress, CancellationToken ct)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        var partial = destination + ".part";

        using (var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false))
        {
            response.EnsureSuccessStatusCode();
            await using var source = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            await using var target = File.Create(partial);
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);

            var buffer = new byte[1 << 20];
            long done = 0;
            int read;
            while ((read = await source.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
            {
                hash.AppendData(buffer, 0, read);
                await target.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                done += read;
                progress?.Report(bytes > 0 ? Math.Min(1, (double)done / bytes) : 0);
            }

            var actual = Convert.ToHexString(hash.GetHashAndReset());
            if (done != bytes || !actual.Equals(sha256, StringComparison.OrdinalIgnoreCase))
            {
                target.Close();
                File.Delete(partial);
                throw new InvalidDataException(
                    $"Download of {Path.GetFileName(destination)} failed verification ({done:N0} bytes, SHA-256 {actual}).");
            }
        }

        File.Move(partial, destination, true);
        Log.Write($"Downloaded and verified {destination}");
    }
}
