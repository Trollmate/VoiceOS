using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using VoiceOS.Data;

namespace VoiceOS.Whisper;

/// <summary>
/// Keeps whisper-server.exe running with the model resident in VRAM.
///
/// The macOS build spawned whisper-cli per dictation, which was fine for the
/// 142 MB base model. large-v3-turbo takes ~4.2 s just to load, against ~0.5 s
/// of actual inference - paying that on every push-to-talk would make the app
/// unusable. Loading once and talking HTTP to a resident process removes it.
/// </summary>
public sealed class WhisperServer : IDisposable
{
    private static readonly Lazy<WhisperServer> Instance = new(() => new WhisperServer());

    public static WhisperServer Shared => Instance.Value;

    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromMinutes(10) };
    private readonly SemaphoreSlim _startGate = new(1, 1);
    private readonly object _stateGate = new();

    private Process? _process;
    private int _port;
    private string? _loadedModel;

    /// <summary>Where the runtime lives, or null if setup hasn't been run.</summary>
    public static string? RuntimeDirectory
    {
        get
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            for (var i = 0; i < 8 && dir != null; i++)
            {
                var candidate = Path.Combine(dir.FullName, "runtime");
                if (Directory.Exists(candidate)) return candidate;
                dir = dir.Parent;
            }
            return null;
        }
    }

    public static string? Locate(string name)
    {
        var direct = Path.Combine(AppContext.BaseDirectory, name);
        if (File.Exists(direct)) return direct;

        var runtime = RuntimeDirectory;
        if (runtime == null) return null;

        var inRuntime = Path.Combine(runtime, name);
        return File.Exists(inRuntime) ? inRuntime : null;
    }

    public async Task<string> TranscribeAsync(string wavPath, CancellationToken cancellation = default)
    {
        await EnsureRunningAsync(cancellation).ConfigureAwait(false);

        using var form = new MultipartFormDataContent();
        var wavBytes = await File.ReadAllBytesAsync(wavPath, cancellation).ConfigureAwait(false);

        var fileContent = new ByteArrayContent(wavBytes);
        fileContent.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("audio/wav");
        form.Add(fileContent, "file", Path.GetFileName(wavPath));
        form.Add(new StringContent(Settings.Current.Language), "language");
        form.Add(new StringContent("json"), "response_format");
        form.Add(new StringContent("true"), "no_timestamps");

        var response = await _http
            .PostAsync($"http://127.0.0.1:{_port}/inference", form, cancellation)
            .ConfigureAwait(false);

        var body = await response.Content.ReadAsStringAsync(cancellation).ConfigureAwait(false);

        if (!response.IsSuccessStatusCode)
        {
            throw new WhisperFailedException($"whisper-server returned {(int)response.StatusCode}: {Trim(body)}");
        }

        return WhisperTranscriber.Clean(ExtractText(body));
    }

    private static string ExtractText(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.TryGetProperty("text", out var text))
            {
                return text.GetString() ?? string.Empty;
            }
            // Some builds wrap the result in a transcription array.
            if (document.RootElement.TryGetProperty("transcription", out var segments))
            {
                return string.Concat(segments.EnumerateArray()
                    .Select(s => s.TryGetProperty("text", out var t) ? t.GetString() : null));
            }
        }
        catch (JsonException)
        {
            // Older builds reply with bare text.
            return json;
        }
        return string.Empty;
    }

    // --- Process lifecycle ------------------------------------------------

    private async Task EnsureRunningAsync(CancellationToken cancellation)
    {
        if (IsHealthy()) return;

        await _startGate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            if (IsHealthy()) return;
            StopProcess();
            await StartAsync(cancellation).ConfigureAwait(false);
        }
        finally
        {
            _startGate.Release();
        }
    }

    /// <summary>Running, responsive, and holding the model the user has selected.</summary>
    private bool IsHealthy()
    {
        lock (_stateGate)
        {
            return _process is { HasExited: false }
                   && _loadedModel == Settings.Current.Model;
        }
    }

    private async Task StartAsync(CancellationToken cancellation)
    {
        var model = Settings.Current.Model;
        var serverPath = Locate("whisper-server.exe");
        var modelPath = Locate(model);

        if (serverPath == null || modelPath == null)
        {
            var missing = serverPath == null ? "whisper-server.exe" : model;
            throw new WhisperMissingException(
                $"{missing} not found. Run tools\\setup.ps1 to download the whisper runtime.");
        }

        var port = FreePort();

        var startInfo = new ProcessStartInfo
        {
            FileName = serverPath,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Path.GetDirectoryName(serverPath)!
        };

        foreach (var arg in new[]
                 {
                     "-m", modelPath,
                     "--host", "127.0.0.1",
                     "--port", port.ToString(),
                     "-t", Math.Max(4, Environment.ProcessorCount - 2).ToString()
                 })
        {
            startInfo.ArgumentList.Add(arg);
        }

        var process = new Process { StartInfo = startInfo, EnableRaisingEvents = true };

        // Drain both pipes, or a full buffer stalls the server mid-transcription.
        process.OutputDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[whisper-server] {e.Data}"); };
        process.ErrorDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[whisper-server] {e.Data}"); };

        process.Start();
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();

        lock (_stateGate)
        {
            _process = process;
            _port = port;
            _loadedModel = model;
        }

        await WaitUntilReadyAsync(process, port, cancellation).ConfigureAwait(false);
        Log.Write($"whisper-server ready on port {port} with {model}.");
    }

    /// <summary>
    /// Polls until the server accepts connections. Loading a 1.6 GB model into
    /// VRAM takes several seconds on a cold start.
    /// </summary>
    private static async Task WaitUntilReadyAsync(Process process, int port, CancellationToken cancellation)
    {
        var deadline = DateTime.UtcNow.AddSeconds(120);

        while (DateTime.UtcNow < deadline)
        {
            cancellation.ThrowIfCancellationRequested();

            if (process.HasExited)
            {
                throw new WhisperFailedException(
                    $"whisper-server exited during startup with code {process.ExitCode}. See the log for details.");
            }

            try
            {
                using var probe = new TcpClient();
                await probe.ConnectAsync("127.0.0.1", port, cancellation).ConfigureAwait(false);
                if (probe.Connected) return;
            }
            catch (SocketException)
            {
                // Not listening yet.
            }

            await Task.Delay(200, cancellation).ConfigureAwait(false);
        }

        throw new WhisperFailedException("whisper-server did not become ready within 120 seconds.");
    }

    private static int FreePort()
    {
        using var listener = new TcpListener(System.Net.IPAddress.Loopback, 0);
        listener.Start();
        var port = ((System.Net.IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }

    private void StopProcess()
    {
        Process? process;
        lock (_stateGate)
        {
            process = _process;
            _process = null;
            _loadedModel = null;
        }

        if (process == null) return;

        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
                process.WaitForExit(5000);
            }
        }
        catch (Exception ex)
        {
            Log.Write($"Could not stop whisper-server: {ex.Message}");
        }
        finally
        {
            process.Dispose();
        }
    }

    private static string Trim(string text) => text.Length > 300 ? text[..300] : text;

    public void Dispose()
    {
        StopProcess();
        _http.Dispose();
        _startGate.Dispose();
    }
}
