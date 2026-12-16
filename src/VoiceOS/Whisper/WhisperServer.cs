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

    /// <summary>
    /// How long the model may sit unused before it is handed back. Resident, it
    /// holds just under 2 GB of VRAM - measured at 1975 MiB for large-v3-turbo -
    /// which is a quarter of an 8 GB card that a game would rather have.
    /// Reloading costs a few seconds, and StartListening asks for it on
    /// key-down, so that wait lands while the user is still speaking.
    /// </summary>
    private static readonly TimeSpan IdleTimeout = TimeSpan.FromMinutes(5);

    /// <summary>
    /// The same, once something else on the GPU is short of memory. Waiting out
    /// the full timeout there is what makes everything stutter, so the model
    /// leaves promptly instead - but not so promptly that dictating twice in a
    /// row while a game runs reloads it each time.
    /// </summary>
    private static readonly TimeSpan PressuredIdleTimeout = TimeSpan.FromSeconds(45);

    /// <summary>
    /// Free VRAM below which the card counts as under pressure. Comfortably
    /// more than the model needs to load, so the decision is about other
    /// applications wanting memory rather than about our own.
    /// </summary>
    private const long PressureFreeMebibytes = 1500;

    private static readonly TimeSpan IdleCheckInterval = TimeSpan.FromSeconds(20);

    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromMinutes(10) };
    private readonly SemaphoreSlim _startGate = new(1, 1);
    private readonly object _stateGate = new();
    private readonly System.Threading.Timer _idleTimer;

    private Process? _process;
    private int _port;
    private string? _loadedModel;

    /// <summary>
    /// Whether the server is actually listening. Distinct from holding a
    /// Process: spawning one is instant, and the model behind it takes five to
    /// eleven seconds to load. Treating the two as the same meant a dictation
    /// that overlapped a prewarm sailed past the wait and posted to a port
    /// nothing was listening on yet, which surfaced as "Transcription failed"
    /// until the load happened to finish.
    /// </summary>
    private bool _ready;

    /// <summary>When the model was last loaded or used, for the idle release.</summary>
    private DateTime _lastUsedUtc = DateTime.UtcNow;

    /// <summary>Transcriptions in flight; the model is never released under one.</summary>
    private int _inFlight;

    private WhisperServer()
    {
        _idleTimer = new System.Threading.Timer(_ => ReleaseIfIdle(), null, IdleCheckInterval, IdleCheckInterval);
    }

    /// <summary>The CUDA build is used only while an NVIDIA GPU is actually there to run it.</summary>
    public static bool UsesGpuPack => Setup.Downloads.GpuPackInstalled && Interop.GpuMemory.FreeMebibytes() != null;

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
        // Downloaded models and the GPU pack live in %LOCALAPPDATA%\VoiceOS, which stays writable.
        if (name.EndsWith(".bin", StringComparison.OrdinalIgnoreCase))
        {
            var downloaded = Path.Combine(Setup.Downloads.ModelsDirectory, name);
            if (File.Exists(downloaded)) return downloaded;
        }
        if (name == "whisper-server.exe" && UsesGpuPack) return Path.Combine(Setup.Downloads.GpuPackDirectory, name);

        var direct = Path.Combine(AppContext.BaseDirectory, name);
        if (File.Exists(direct)) return direct;

        var runtime = RuntimeDirectory;
        if (runtime == null) return null;

        var inRuntime = Path.Combine(runtime, name);
        return File.Exists(inRuntime) ? inRuntime : null;
    }

    /// <summary>
    /// Starts the server and loads the model without transcribing anything, so
    /// that the wait lands somewhere the user is not watching for it. Loading
    /// large-v3-turbo measures around 11 s, and it used to be paid in full on
    /// the first push-to-talk, after the key was released.
    ///
    /// Safe to call repeatedly and from anywhere: it returns at once, does
    /// nothing if the model is already resident, and leaves any failure for the
    /// next real transcription to report properly through the overlay.
    /// </summary>
    public void Prewarm(TimeSpan delay = default)
    {
        _ = Task.Run(async () =>
        {
            try
            {
                if (delay > TimeSpan.Zero) await Task.Delay(delay).ConfigureAwait(false);
                await EnsureRunningAsync(CancellationToken.None).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                Log.Write($"Model prewarm failed: {ex.Message}");
            }
        });
    }

    /// <summary>Restarts on whatever is now installed (a new model, or the GPU pack), unless a dictation is running.</summary>
    public void Reload()
    {
        if (Volatile.Read(ref _inFlight) == 0) StopProcess();
        Prewarm();
    }

    /// <summary>Loaded, listening, and holding the model the user has selected.</summary>
    public bool IsModelReady => IsHealthy();

    /// <summary>
    /// Completes once the model is loaded and answering, starting it if needed.
    /// Unlike <see cref="Prewarm"/> this can be awaited and reports failure, so
    /// the overlay can show the wait and say if it came to nothing.
    /// </summary>
    public Task EnsureReadyAsync(CancellationToken cancellation = default) =>
        EnsureRunningAsync(cancellation);

    public async Task<string> TranscribeAsync(string wavPath, CancellationToken cancellation = default)
    {
        Interlocked.Increment(ref _inFlight);

        try
        {
            return await SendAsync(wavPath, cancellation).ConfigureAwait(false);
        }
        finally
        {
            _lastUsedUtc = DateTime.UtcNow;
            Interlocked.Decrement(ref _inFlight);
        }
    }

    private async Task<string> SendAsync(string wavPath, CancellationToken cancellation)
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

    /// <summary>
    /// Unloads the model once it has gone unused, so its VRAM goes back to
    /// whatever else wants the card. The next dictation reloads it; the
    /// key-down prewarm means that reload overlaps the user speaking.
    /// </summary>
    private void ReleaseIfIdle()
    {
        // Never interrupt a transcription, and never race a start already under way.
        if (Volatile.Read(ref _inFlight) > 0) return;
        if (!_startGate.Wait(0)) return;

        try
        {
            if (Volatile.Read(ref _inFlight) > 0) return;

            lock (_stateGate)
            {
                if (_process is null) return;
            }

            var free = Interop.GpuMemory.FreeMebibytes();
            var pressured = free is not null && free < PressureFreeMebibytes;
            var timeout = pressured ? PressuredIdleTimeout : IdleTimeout;
            var idleFor = DateTime.UtcNow - _lastUsedUtc;

            if (idleFor < timeout) return;

            StopProcess();

            Log.Write($"Model unloaded after {idleFor.TotalMinutes:0.0} min idle" +
                      $"{(pressured ? $" (only {free} MiB VRAM free)" : "")}, releasing its VRAM.");
        }
        catch (Exception ex)
        {
            Log.Write($"Idle release failed: {ex.Message}");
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
            return _ready
                   && _process is { HasExited: false }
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
                $"{missing} not found. Download a model under Dashboard > Settings.");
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
                     "-t", ThreadCount(UsesGpuPack).ToString()
                 })
        {
            startInfo.ArgumentList.Add(arg);
        }

        var process = new Process { StartInfo = startInfo, EnableRaisingEvents = true };

        // Drain both pipes, or a full buffer stalls the server mid-transcription.
        process.OutputDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[whisper-server] {e.Data}"); };
        process.ErrorDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[whisper-server] {e.Data}"); };

        var startedAt = Stopwatch.StartNew();

        process.Start();
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();

        try
        {
            // Dictation is an errand run on the user's behalf; it must never
            // outrank what they are actually doing. This costs nothing on the
            // GPU path and keeps the desktop responsive if it ever falls back
            // to the CPU, where a transcription takes minutes.
            process.PriorityClass = ProcessPriorityClass.BelowNormal;
        }
        catch (Exception ex)
        {
            // Racing a process that exited immediately; StartAsync reports that.
            Log.Write($"Could not lower whisper-server priority: {ex.Message}");
        }

        lock (_stateGate)
        {
            _process = process;
            _port = port;
            _loadedModel = model;
            _ready = false;
        }

        await WaitUntilReadyAsync(process, port, cancellation).ConfigureAwait(false);

        lock (_stateGate)
        {
            // Only now will IsHealthy let a transcription through.
            if (ReferenceEquals(_process, process)) _ready = true;
        }

        _lastUsedUtc = DateTime.UtcNow;
        Log.Write($"whisper-server ready on port {port} with {model} " +
                  $"in {startedAt.Elapsed.TotalSeconds:0.0}s.");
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

    /// <summary>
    /// CPU threads for whisper. The model runs on the GPU, where encoding ten
    /// seconds of audio measures about half a second - the same with four
    /// threads as with fourteen. The old ProcessorCount - 2 therefore bought
    /// nothing and claimed all but two cores of the machine, which is what left
    /// the desktop crawling whenever a dictation ran.
    /// </summary>
    // On the GPU a few threads are plenty; on the CPU they are the whole speed.
    private static int ThreadCount(bool gpu) => Math.Clamp(Environment.ProcessorCount - 2, 2, gpu ? 4 : 8);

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
            _ready = false;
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
        _idleTimer.Dispose();
        StopProcess();
        _http.Dispose();
        _startGate.Dispose();
    }
}
