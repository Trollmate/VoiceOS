using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using VoiceOS.Data;
using VoiceOS.Setup;
using VoiceOS.Whisper;

namespace VoiceOS.Voice;

/// <summary>
/// Reads replies aloud by keeping voiceos-speak.exe running in the background.
///
/// The voice itself - Kokoro, the model download, the Claude Code hook - is a
/// separate Rust program, shared with the Linux build. This class only starts
/// it, keeps it running, and passes it one-line messages over 127.0.0.1. That
/// fixed local port is also how the Claude Code hook reaches it, so a reply
/// finished in any terminal is spoken by whichever voice this app started.
///
/// Nothing here runs on the interface thread, and none of it is needed for
/// dictation: with the voice not installed or switched off, every call returns
/// at once and nothing is started.
/// </summary>
public sealed class VoiceService : IDisposable
{
    private static readonly Lazy<VoiceService> Instance = new(() => new VoiceService());

    public static VoiceService Shared => Instance.Value;

    public const string ProgramName = "voiceos-speak.exe";

    /// <summary>The download, about 330 MB.</summary>
    public const long DownloadBytes = 330_000_000;

    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromMilliseconds(500);
    private static readonly TimeSpan ReplyTimeout = TimeSpan.FromSeconds(3);

    private readonly object _gate = new();
    private readonly SemaphoreSlim _applyGate = new(1, 1);

    private Process? _process;

    /// <summary>
    /// One automatic restart if the voice dies on its own. A second crash in a
    /// row is a real fault, and restarting forever would only fill the log.
    /// Switching the voice off and on again, or a fresh download, resets it.
    /// </summary>
    private int _restartsLeft = 1;

    /// <summary>
    /// Another copy of the program already holds the port (exit code 3), for
    /// instance one started by hand. Messages still reach it, so it is used.
    /// </summary>
    private bool _otherCopy;

    private VoiceService()
    {
    }

    /// <summary>Beside the dictation models, in the per-user data folder that stays writable.</summary>
    public static string ModelDirectory => Path.Combine(Downloads.ModelsDirectory, "Kokoro-82M");

    /// <summary>Found the same way as the whisper binaries: beside the app, or in runtime\.</summary>
    public static string? ProgramPath => WhisperServer.Locate(ProgramName);

    /// <summary>Whether the voice was installed when last checked; null until the first check.</summary>
    public bool? Installed { get; private set; }

    /// <summary>It stopped on its own and the one restart did not help. The log says why.</summary>
    public bool HasFailed { get; private set; }

    /// <summary>Something is listening for messages: the copy this app started, or another one.</summary>
    public bool IsRunning
    {
        get
        {
            lock (_gate)
            {
                return _otherCopy || (_process != null && !_process.HasExited);
            }
        }
    }

    // --- Starting and stopping ---------------------------------------------

    /// <summary>
    /// Brings the running voice in line with the settings: starts it when it is
    /// installed and switched on, stops it when it is switched off, and passes
    /// on the voice, pace and muting when it is already running. Returns at
    /// once; safe to call as often as settings change.
    /// </summary>
    public void Apply(TimeSpan delay = default)
    {
        _ = Task.Run(async () =>
        {
            try
            {
                if (delay > TimeSpan.Zero) await Task.Delay(delay).ConfigureAwait(false);
                await ApplyAsync().ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                Log.Write($"Voice could not be started: {ex.Message}");
            }
        });
    }

    /// <summary>Stops the voice and starts it again from scratch, with a fresh restart allowance.</summary>
    public void Restart()
    {
        _ = Task.Run(() =>
        {
            StopProcess();
            lock (_gate) _restartsLeft = 1;
            Apply();
        });
    }

    private async Task ApplyAsync()
    {
        await _applyGate.WaitAsync().ConfigureAwait(false);
        try
        {
            var settings = Settings.Current;

            if (!settings.VoiceEnabled)
            {
                StopProcess();
                return;
            }

            if (ProgramPath == null)
            {
                Log.Write($"Voice is switched on, but {ProgramName} is missing. Reinstall VoiceOS.");
                return;
            }

            if (!await IsInstalledAsync().ConfigureAwait(false))
            {
                StopProcess();
                Log.Write("Voice is switched on, but not downloaded yet.");
                return;
            }

            if (IsRunning)
            {
                await SendAsync(VoiceProtocol.Config(settings)).ConfigureAwait(false);
                return;
            }

            StartProcess(settings);
        }
        finally
        {
            _applyGate.Release();
        }
    }

    private void StartProcess(Settings settings)
    {
        var program = ProgramPath ?? throw new FileNotFoundException($"{ProgramName} not found.");

        var startInfo = new ProcessStartInfo
        {
            FileName = program,
            UseShellExecute = false,
            CreateNoWindow = true,
            // Kept open for as long as the app runs: the program ends itself
            // when this pipe closes, so it can never outlive the app.
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Path.GetDirectoryName(program)!
        };
        foreach (var argument in VoiceProtocol.ServeArguments(ModelDirectory, settings))
        {
            startInfo.ArgumentList.Add(argument);
        }

        var process = new Process { StartInfo = startInfo, EnableRaisingEvents = true };

        // Drained, or a full pipe would eventually stall the program.
        process.OutputDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[voiceos-speak] {e.Data}"); };
        process.ErrorDataReceived += (_, e) => { if (e.Data != null) Log.Write($"[voiceos-speak] {e.Data}"); };
        process.Exited += (_, _) => OnExited(process);

        // Started and recorded under one lock, so an instant exit cannot be
        // handled before the process is known to be ours.
        lock (_gate)
        {
            process.Start();
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            _process = process;
            _otherCopy = false;
            HasFailed = false;
        }

        // Normal priority, unlike whisper: speech that stutters whenever the
        // PC is busy is worse than no speech at all.
        Log.Write($"Voice started: {settings.VoiceName} at {VoiceProtocol.FormatSpeed(settings.VoiceSpeed)}x" +
                  $"{(VoiceProtocol.IsMuted(settings) ? ", replies muted" : "")}.");
    }

    private void OnExited(Process process)
    {
        int code;
        try { code = process.ExitCode; }
        catch { code = -1; }

        bool restart;
        lock (_gate)
        {
            // Stopped on purpose, or already replaced: nothing to do.
            if (!ReferenceEquals(_process, process)) return;
            _process = null;
            restart = _restartsLeft-- > 0;

            // Port taken and no retry left: some other copy is serving it.
            if (code == 3 && !restart) _otherCopy = true;
            else if (!restart) HasFailed = true;
        }

        // Lets the last lines it printed reach the log before letting go of it.
        try { process.WaitForExit(); }
        catch { /* already released */ }
        process.Dispose();

        if (code == 3)
        {
            Log.Write(restart
                ? "Voice port is busy, trying again shortly."
                : "Another copy of the voice is already running; using that one.");
            if (restart)
            {
                // Usually the previous app's copy, still on its way out after an update.
                Apply(TimeSpan.FromSeconds(2));
            }
            else
            {
                _ = SendAsync(VoiceProtocol.Config(Settings.Current));
            }
            return;
        }

        Log.Write($"Voice exited with code {code}{(restart ? ", starting it again" : "")}.");
        if (restart) Apply(TimeSpan.FromSeconds(1));
    }

    private void StopProcess()
    {
        Process? process;
        lock (_gate)
        {
            process = _process;
            _process = null;
            _otherCopy = false;
        }

        if (process == null) return;

        try
        {
            if (!process.HasExited)
            {
                // Closing the pipe is the polite way; the kill only follows if it is ignored.
                process.StandardInput.Close();
                if (!process.WaitForExit(2000)) process.Kill(entireProcessTree: true);
            }
            Log.Write("Voice stopped.");
        }
        catch (Exception ex)
        {
            Log.Write($"Could not stop the voice: {ex.Message}");
        }
        finally
        {
            process.Dispose();
        }
    }

    // --- Speaking ---------------------------------------------------------

    /// <summary>
    /// Says something now, cutting off whatever was being said. Text from a
    /// button in the app is always spoken, even with replies muted.
    /// </summary>
    public void Speak(string text, VoiceSource source = VoiceSource.User)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        var line = VoiceProtocol.Speak(text, source);

        _ = Task.Run(async () =>
        {
            // A voice switched on a moment ago may not be listening yet, so
            // keep trying for a few seconds while it is meant to be running.
            for (var attempt = 0; attempt < 10; attempt++)
            {
                if (await SendAsync(line).ConfigureAwait(false) != null) return;
                if (!IsRunning && !Settings.Current.VoiceEnabled) break;
                await Task.Delay(300).ConfigureAwait(false);
            }
            Log.Write("Voice did not answer; nothing was spoken.");
        });
    }

    /// <summary>
    /// Stops speaking at once. Called when a dictation starts, so the app
    /// never records its own voice. Does nothing when no voice is running.
    /// </summary>
    public void Stop()
    {
        if (!IsRunning) return;
        _ = Task.Run(() => SendAsync(VoiceProtocol.Stop()));
    }

    /// <summary>
    /// Passes a changed voice, pace or muting to the running voice. Cheap enough
    /// for every step of a slider; does nothing when no voice is running.
    /// </summary>
    public void SendSettings()
    {
        if (!IsRunning) return;
        var line = VoiceProtocol.Config(Settings.Current);
        _ = Task.Run(() => SendAsync(line));
    }

    /// <summary>What the voice is doing, or null when nothing answers.</summary>
    public Task<VoiceStatus?> StatusAsync() =>
        IsRunning ? SendAsync(VoiceProtocol.Status()) : Task.FromResult<VoiceStatus?>(null);

    /// <summary>
    /// One message, one reply, connection closed. Short timeouts throughout:
    /// a voice that does not answer is reported as null, never waited on.
    /// </summary>
    private static async Task<VoiceStatus?> SendAsync(string line)
    {
        try
        {
            using var client = new TcpClient();

            using (var connect = new CancellationTokenSource(ConnectTimeout))
            {
                await client.ConnectAsync(IPAddress.Loopback, VoiceProtocol.Port, connect.Token).ConfigureAwait(false);
            }

            using var reply = new CancellationTokenSource(ReplyTimeout);
            var stream = client.GetStream();
            await stream.WriteAsync(Encoding.UTF8.GetBytes(line + "\n"), reply.Token).ConfigureAwait(false);

            using var reader = new StreamReader(stream, new UTF8Encoding(false));
            var answer = await reader.ReadLineAsync(reply.Token).ConfigureAwait(false);
            return VoiceProtocol.ParseReply(answer);
        }
        catch (Exception)
        {
            // Not running, not listening yet, or too slow: all mean no answer.
            return null;
        }
    }

    // --- Download, install check, Claude Code ----------------------------

    /// <summary>Checks the model files are all there. Cheap, but it starts a process, so never on the interface thread.</summary>
    public async Task<bool> IsInstalledAsync()
    {
        if (ProgramPath == null)
        {
            Installed = false;
            return false;
        }

        try
        {
            var result = await RunAsync(["installed", "--model-dir", ModelDirectory], null, CancellationToken.None)
                .ConfigureAwait(false);
            Installed = result.ExitCode == 0;
        }
        catch (Exception ex)
        {
            Log.Write($"Could not check the voice download: {ex.Message}");
            Installed = false;
        }
        return Installed.Value;
    }

    /// <summary>
    /// Downloads Kokoro from Hugging Face. The program pins every file to one
    /// revision and checks its SHA-256, and resumes from whatever is already
    /// there. Cancelling stops the program; the files fetched so far are kept.
    /// </summary>
    public async Task DownloadAsync(IProgress<double>? progress, CancellationToken cancellation)
    {
        string? error = null;

        var result = await RunAsync(["download", "--model-dir", ModelDirectory], line =>
        {
            switch (VoiceProtocol.ParseDownloadLine(line))
            {
                case { Kind: DownloadLineKind.Progress } step:
                    progress?.Report(step.Fraction);
                    break;
                case { Kind: DownloadLineKind.Error } failure:
                    error = failure.Message;
                    break;
            }
        }, cancellation).ConfigureAwait(false);

        if (result.ExitCode != 0)
        {
            throw new InvalidOperationException(error ?? Fallback(result, "The voice download failed."));
        }

        Installed = true;
        Log.Write($"Voice downloaded to {ModelDirectory}");
    }

    /// <summary>Claude Code has the hook that hands its replies to the voice.</summary>
    public static async Task<bool> IsClaudeConnectedAsync()
    {
        if (ProgramPath == null) return false;
        try
        {
            var result = await RunAsync(["claude-status"], null, CancellationToken.None).ConfigureAwait(false);
            return result.ExitCode == 0;
        }
        catch (Exception ex)
        {
            Log.Write($"Could not check the Claude Code connection: {ex.Message}");
            return false;
        }
    }

    /// <summary>
    /// Adds the hook to Claude Code's settings file. The program records its own
    /// path there, which is why it must stay where the installer put it.
    /// </summary>
    public static Task ConnectClaudeAsync() => RunOrThrowAsync("connect-claude", "Claude Code could not be connected.");

    /// <summary>Removes exactly that hook, and nothing else, from Claude Code's settings.</summary>
    public static Task DisconnectClaudeAsync() => RunOrThrowAsync("disconnect-claude", "Claude Code could not be disconnected.");

    private static async Task RunOrThrowAsync(string command, string fallback)
    {
        var result = await RunAsync([command], null, CancellationToken.None).ConfigureAwait(false);
        if (result.ExitCode != 0) throw new InvalidOperationException(Fallback(result, fallback));
        Log.Write($"voiceos-speak {command}: done.");
    }

    private static string Fallback(RunResult result, string message) =>
        string.IsNullOrWhiteSpace(result.Errors) ? message : result.Errors.Trim();

    private sealed record RunResult(int ExitCode, string Errors);

    /// <summary>
    /// Runs the program once, hidden, handing each line it prints to
    /// <paramref name="onLine"/>. Started from the thread pool, so even the
    /// moment it takes to create a process never lands on the interface.
    /// </summary>
    private static Task<RunResult> RunAsync(IReadOnlyList<string> arguments, Action<string>? onLine,
                                            CancellationToken cancellation) =>
        Task.Run(() => RunProgramAsync(arguments, onLine, cancellation), cancellation);

    private static async Task<RunResult> RunProgramAsync(IReadOnlyList<string> arguments, Action<string>? onLine,
                                                         CancellationToken cancellation)
    {
        var program = ProgramPath ?? throw new FileNotFoundException($"{ProgramName} is missing. Reinstall VoiceOS.");

        var startInfo = new ProcessStartInfo
        {
            FileName = program,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Path.GetDirectoryName(program)!
        };
        foreach (var argument in arguments) startInfo.ArgumentList.Add(argument);

        using var process = new Process { StartInfo = startInfo };
        var errors = new StringBuilder();

        process.OutputDataReceived += (_, e) => { if (e.Data != null) onLine?.Invoke(e.Data); };
        process.ErrorDataReceived += (_, e) =>
        {
            if (e.Data == null) return;
            lock (errors) errors.AppendLine(e.Data);
        };

        process.Start();
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();

        try
        {
            await process.WaitForExitAsync(cancellation).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            try { process.Kill(entireProcessTree: true); }
            catch { /* already gone */ }
            throw;
        }

        lock (errors)
        {
            if (errors.Length > 0) Log.Write($"[voiceos-speak {arguments[0]}] {errors.ToString().Trim()}");
            return new RunResult(process.ExitCode, errors.ToString());
        }
    }

    public void Dispose()
    {
        StopProcess();
        _applyGate.Dispose();
    }
}
