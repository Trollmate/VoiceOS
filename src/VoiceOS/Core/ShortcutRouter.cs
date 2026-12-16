using System.Diagnostics;
using VoiceOS.Data;
using VoiceOS.Input;

namespace VoiceOS.Core;

/// <summary>
/// Connects the registered shortcut to the dictation: presses, releases and Esc
/// go through <see cref="TapHoldMachine"/>, and what it decides is done here.
///
/// Each event is stamped with its time the moment it arrives, then handled on
/// the thread pool one after another, in order. In order, so a quick tap can
/// never be acted on back to front; on the thread pool, as the keyboard hook
/// did before, so recording starts on an ordinary background thread rather
/// than the shortcut's window thread.
/// </summary>
public sealed class ShortcutRouter : IDisposable
{
    private readonly GlobalShortcut _shortcut;
    private readonly DictationController _controller;
    private readonly TapHoldMachine _machine = new();
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private readonly object _queueGate = new();
    private Task _queue = Task.CompletedTask;

    public ShortcutRouter(GlobalShortcut shortcut, DictationController controller)
    {
        _shortcut = shortcut;
        _controller = controller;

        _shortcut.Pressed += OnPressed;
        _shortcut.Released += OnReleased;
        _shortcut.Escape += OnEscape;

        // Esc belongs to VoiceOS exactly as long as the microphone is open.
        _controller.RecordingChanged += _shortcut.ClaimEscape;
    }

    private void OnPressed()
    {
        var now = _clock.Elapsed;
        Enqueue(() => Act(_machine.Pressed(now, _controller.Activity)));
    }

    private void OnReleased()
    {
        var now = _clock.Elapsed;
        Enqueue(() => Act(_machine.Released(now)));
    }

    private void OnEscape() => Enqueue(() =>
    {
        if (_controller.Activity == DictationActivity.Recording) Act(_machine.Cancel());
    });

    private void Enqueue(Action step)
    {
        lock (_queueGate)
        {
            _queue = _queue.ContinueWith(_ =>
            {
                try
                {
                    step();
                }
                catch (Exception ex)
                {
                    Log.Write($"Shortcut handling failed: {ex}");
                }
            }, TaskScheduler.Default);
        }
    }

    private void Act(ShortcutAction action)
    {
        switch (action)
        {
            case ShortcutAction.Start:
                _controller.StartListening();
                break;
            case ShortcutAction.Finish:
                _controller.StopAndTranscribe();
                break;
            case ShortcutAction.Cancel:
                _controller.Cancel();
                break;
        }
    }

    public void Dispose()
    {
        _shortcut.Pressed -= OnPressed;
        _shortcut.Released -= OnReleased;
        _shortcut.Escape -= OnEscape;
        _controller.RecordingChanged -= _shortcut.ClaimEscape;
    }
}
