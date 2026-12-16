using System.Diagnostics;
using System.IO;
using System.Windows;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Overlay;
using VoiceOS.Text;
using VoiceOS.Voice;
using VoiceOS.Whisper;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Core;

/// <summary>
/// Orchestrates one dictation cycle: record, transcribe, insert the result into
/// the window that had focus. When recording starts and stops is decided by the
/// shortcut (see <see cref="ShortcutRouter"/>): held, or tapped on and off.
/// Port of DictationController.swift.
/// </summary>
public sealed class DictationController : IDisposable
{
    private readonly AudioRecorder _recorder = new();
    private readonly OverlayWindow _overlay;
    private WhisperTranscriber? _transcriber;

    private DateTime _startedAt;
    private IntPtr _targetWindow;
    private string _targetAppName = "Unknown";
    private volatile bool _busy;

    /// <summary>
    /// Identifies the current wait for the model, so a later key press takes
    /// ownership of the pill and an earlier wait finishing cannot reopen it.
    /// </summary>
    private int _prepareToken;

    /// <summary>Minimum viable capture: 0.3 s and 4800 samples, as on macOS.</summary>
    private const double MinDurationSeconds = 0.3;
    private const int MinSamples = 4800;

    public DictationController(OverlayWindow overlay)
    {
        _overlay = overlay;
        _recorder.Level += OnLevel;
    }

    /// <summary>
    /// The microphone opened (true) or closed (false), for whatever reason.
    /// Esc is claimed for exactly that long.
    /// </summary>
    public event Action<bool>? RecordingChanged;

    /// <summary>What a press of the shortcut would find going on.</summary>
    public DictationActivity Activity =>
        _busy ? DictationActivity.Transcribing
        : _recorder.IsRecording ? DictationActivity.Recording
        : DictationActivity.Idle;

    public void StartListening()
    {
        // Recording always silences the voice first, so a reply being read out
        // never ends up in the dictation. Returns at once; does nothing when
        // the voice is not installed or switched off.
        VoiceService.Shared.Stop();

        if (_busy || _recorder.IsRecording) return;

        // Capture the paste target now, while the user's app still has focus.
        _targetWindow = GetForegroundWindow();
        _targetAppName = ResolveAppName(_targetWindow);

        try
        {
            _recorder.Start();
            _startedAt = DateTime.Now;
            RecordingChanged?.Invoke(true);
        }
        catch (Exception ex)
        {
            Log.Write($"Recording failed to start: {ex}");
            OnUi(() =>
            {
                _overlay.ShowState(OverlayState.Error, "Microphone unavailable");
                _overlay.HideAfter(1.6);
            });
            return;
        }

        // Recording begins either way, so nothing said while the model loads is
        // lost. What differs is what the pill shows: the waveform when a
        // transcription could happen now, the loading spinner when it could not.
        if (WhisperServer.Shared.IsModelReady)
        {
            OnUi(() => _overlay.ShowState(OverlayState.Listening));
            return;
        }

        OnUi(() => _overlay.ShowState(OverlayState.Preparing));
        WaitForModel();
    }

    /// <summary>
    /// Loads the model and moves the pill on once it answers: into the waveform
    /// if the key is still down, or a brief "Model ready" if the key was only
    /// tapped to wake the app up.
    /// </summary>
    private void WaitForModel()
    {
        var token = Interlocked.Increment(ref _prepareToken);

        Task.Run(async () =>
        {
            string? failure = null;

            try
            {
                await WhisperServer.Shared.EnsureReadyAsync().ConfigureAwait(false);
            }
            catch (WhisperMissingException ex)
            {
                failure = "No model yet - see Settings";
                Log.Write(ex.Message);
            }
            catch (Exception ex)
            {
                failure = "Model failed to load";
                Log.Write($"Model load failed: {ex}");
            }

            OnUi(() => OnModelSettled(token, failure));
        });
    }

    private void OnModelSettled(int token, string? failure)
    {
        // A later press owns the pill now; this wait has been superseded.
        if (Volatile.Read(ref _prepareToken) != token) return;

        if (failure != null)
        {
            // Nothing can come of the recording now, so end it here rather than
            // letting the key release start a transcription bound to fail too.
            if (_recorder.IsRecording) StopRecording();

            _overlay.UpdateState(OverlayState.Error, failure);
            _overlay.HideAfter(2.5);
            return;
        }

        // Still holding the key: hand the pill over to the waveform.
        if (_recorder.IsRecording)
        {
            _overlay.UpdateState(OverlayState.Listening);
            return;
        }

        // Only a tap, and the pill has shown the wait ever since. Say the wait
        // is over rather than just vanishing.
        if (_overlay.State == OverlayState.Preparing)
        {
            _overlay.UpdateState(OverlayState.Ready);
            _overlay.HideAfter(1.2);
        }
    }

    public void StopAndTranscribe()
    {
        if (!_recorder.IsRecording) return;

        var samples = StopRecording();
        var duration = (DateTime.Now - _startedAt).TotalSeconds;

        // Ignore a recording too short to hold words - tapped on and straight
        // off again. During a load that is how the user asks for the model to
        // be woken up, so the pill stays on the wait and OnModelSettled closes
        // it with "Model ready".
        if (duration < MinDurationSeconds || samples.Length < MinSamples)
        {
            OnUi(() =>
            {
                if (_overlay.State != OverlayState.Preparing) _overlay.HideAfter();
            });
            return;
        }

        _busy = true;
        OnUi(() => _overlay.UpdateState(OverlayState.Processing));

        var targetWindow = _targetWindow;
        var targetApp = _targetAppName;

        Task.Run(() =>
        {
            string? text = null;
            string? errorMessage = null;
            var hideDelay = 1.6;

            var wavPath = Path.Combine(Path.GetTempPath(), $"voiceos-{Guid.NewGuid():N}.wav");

            try
            {
                _transcriber ??= new WhisperTranscriber();
                WavWriter.Write(samples, wavPath);
                text = _transcriber.Transcribe(wavPath);
            }
            catch (WhisperMissingException ex)
            {
                errorMessage = "No model yet - see Settings";
                hideDelay = 2.5;
                Log.Write(ex.Message);
            }
            catch (Exception ex)
            {
                errorMessage = "Transcription failed";
                Log.Write($"Transcription error: {ex}");
            }
            finally
            {
                try { if (File.Exists(wavPath)) File.Delete(wavPath); } catch { /* temp file */ }
            }

            OnUi(() =>
            {
                _busy = false;

                if (errorMessage != null)
                {
                    _overlay.UpdateState(OverlayState.Error, errorMessage);
                    _overlay.HideAfter(hideDelay);
                    return;
                }

                if (string.IsNullOrWhiteSpace(text))
                {
                    _overlay.UpdateState(OverlayState.Error, "No speech detected");
                    _overlay.HideAfter(1.4);
                    return;
                }

                var pasted = TextInserter.Insert(text, targetWindow);
                HistoryStore.Shared.Add(text, targetApp, duration);

                if (pasted)
                {
                    _overlay.UpdateState(OverlayState.Done);
                    _overlay.HideAfter(0.7);
                }
                else
                {
                    _overlay.UpdateState(OverlayState.Error, "Copied to clipboard");
                    _overlay.HideAfter(1.6);
                }
            });
        });
    }

    public void Cancel()
    {
        var wasRecording = _recorder.IsRecording;
        if (wasRecording) StopRecording();

        // Whatever the model does now, it no longer owns the pill.
        Interlocked.Increment(ref _prepareToken);

        OnUi(() =>
        {
            if (wasRecording || _overlay.State == OverlayState.Preparing) _overlay.HideAfter();
        });
    }

    private float[] StopRecording()
    {
        var samples = _recorder.Stop();
        RecordingChanged?.Invoke(false);
        return samples;
    }

    private void OnLevel(float level) => OnUi(() => _overlay.PushLevel(level));

    /// <summary>Friendly name of the process owning a window, for history.</summary>
    private static string ResolveAppName(IntPtr window)
    {
        if (window == IntPtr.Zero) return "Unknown";

        try
        {
            GetWindowThreadProcessId(window, out var pid);
            if (pid == 0) return "Unknown";

            using var process = Process.GetProcessById(pid);
            var description = process.MainModule?.FileVersionInfo.FileDescription;
            return !string.IsNullOrWhiteSpace(description) ? description : process.ProcessName;
        }
        catch
        {
            // Access is denied for elevated processes; the name isn't worth failing over.
            return "Unknown";
        }
    }

    private static void OnUi(Action action)
    {
        var dispatcher = Application.Current?.Dispatcher;
        if (dispatcher == null) return;
        if (dispatcher.CheckAccess()) action();
        else dispatcher.BeginInvoke(action);
    }

    public void Dispose()
    {
        _recorder.Level -= OnLevel;
        _recorder.Dispose();
    }
}
