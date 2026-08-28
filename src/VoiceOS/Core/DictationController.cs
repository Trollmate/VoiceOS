using System.Diagnostics;
using System.IO;
using System.Windows;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Overlay;
using VoiceOS.Text;
using VoiceOS.Whisper;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Core;

/// <summary>
/// Orchestrates one dictation cycle: record while the key is held, transcribe on
/// release, insert the result into the window that had focus.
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

    /// <summary>Minimum viable capture: 0.3 s and 4800 samples, as on macOS.</summary>
    private const double MinDurationSeconds = 0.3;
    private const int MinSamples = 4800;

    public DictationController(OverlayWindow overlay)
    {
        _overlay = overlay;
        _recorder.Level += OnLevel;
    }

    public void StartListening()
    {
        if (_busy || _recorder.IsRecording) return;

        // Capture the paste target now, while the user's app still has focus.
        _targetWindow = GetForegroundWindow();
        _targetAppName = ResolveAppName(_targetWindow);

        try
        {
            _recorder.Start();
            _startedAt = DateTime.Now;
            OnUi(() => _overlay.ShowState(OverlayState.Listening));

            // Usually a no-op, since the model is loaded at startup. It matters
            // when the model has just been changed in Settings: loading it now
            // hides the wait behind the user speaking, rather than adding it to
            // the pause after they release the key.
            WhisperServer.Shared.Prewarm();
        }
        catch (Exception ex)
        {
            Log.Write($"Recording failed to start: {ex}");
            OnUi(() =>
            {
                _overlay.ShowState(OverlayState.Error, "Microphone unavailable");
                _overlay.HideAfter(1.6);
            });
        }
    }

    public void StopAndTranscribe()
    {
        if (!_recorder.IsRecording) return;

        var samples = _recorder.Stop();
        var duration = (DateTime.Now - _startedAt).TotalSeconds;

        // Ignore accidental taps.
        if (duration < MinDurationSeconds || samples.Length < MinSamples)
        {
            OnUi(() => _overlay.HideAfter());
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
                errorMessage = "Model not found - run setup.ps1";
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
        if (!_recorder.IsRecording) return;
        _recorder.Stop();
        OnUi(() => _overlay.HideAfter());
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
