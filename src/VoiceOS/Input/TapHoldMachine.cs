namespace VoiceOS.Input;

/// <summary>What the dictation is doing when the shortcut goes down.</summary>
public enum DictationActivity
{
    Idle,
    Recording,
    Transcribing
}

/// <summary>What the dictation should do about a press, a release or Esc.</summary>
public enum ShortcutAction
{
    None,

    /// <summary>Start recording.</summary>
    Start,

    /// <summary>Stop recording, transcribe and insert.</summary>
    Finish,

    /// <summary>Stop recording and throw it away.</summary>
    Cancel
}

/// <summary>
/// Turns the shortcut's presses and releases into dictation actions. Pure: it
/// is told the time and what the dictation is doing, so it can be tested
/// without a keyboard or a clock.
///
/// One shortcut, two ways to use it:
/// - Tap it (up again within <see cref="TapWindow"/>): recording starts and
///   stays open after the key is up - hands-free. The next press ends it,
///   transcribes and inserts; the release of that ending press is ignored.
/// - Hold it: push-to-talk. Recording runs while it is held and is inserted
///   on release.
///
/// Recording always starts on the press, whichever it turns out to be, so
/// nothing said in the first moment is lost while waiting to find out.
/// </summary>
public sealed class TapHoldMachine
{
    /// <summary>Up again within this is a tap; held longer is push-to-talk.</summary>
    public static readonly TimeSpan TapWindow = TimeSpan.FromMilliseconds(380);

    private enum Phase
    {
        /// <summary>Key up, nothing of ours going on.</summary>
        Idle,

        /// <summary>Pressed from idle and still down: a tap or a hold, not known yet.</summary>
        Held,

        /// <summary>Tapped: recording with the key up, until the next press.</summary>
        HandsFree,

        /// <summary>Down after a press that only ended something or was turned away; its release means nothing.</summary>
        IgnoringRelease
    }

    private Phase _phase = Phase.Idle;
    private TimeSpan _pressedAt;

    /// <summary>A tap has left a recording running with the key up.</summary>
    public bool IsHandsFree => _phase == Phase.HandsFree;

    public ShortcutAction Pressed(TimeSpan now, DictationActivity activity)
    {
        switch (activity)
        {
            case DictationActivity.Transcribing:
                // Still busy with the last one: never start a second.
                _phase = Phase.IgnoringRelease;
                return ShortcutAction.None;

            case DictationActivity.Recording:
                // The press that ends a hands-free recording.
                _phase = Phase.IgnoringRelease;
                return ShortcutAction.Finish;

            default:
                _phase = Phase.Held;
                _pressedAt = now;
                return ShortcutAction.Start;
        }
    }

    public ShortcutAction Released(TimeSpan now)
    {
        if (_phase != Phase.Held)
        {
            // The release of an ending or turned-away press, or a stray one.
            if (_phase == Phase.IgnoringRelease) _phase = Phase.Idle;
            return ShortcutAction.None;
        }

        if (now - _pressedAt < TapWindow)
        {
            _phase = Phase.HandsFree;
            return ShortcutAction.None;
        }

        _phase = Phase.Idle;
        return ShortcutAction.Finish;
    }

    /// <summary>Esc while recording. If the shortcut is still down, its release is ignored.</summary>
    public ShortcutAction Cancel()
    {
        _phase = _phase is Phase.Held or Phase.IgnoringRelease ? Phase.IgnoringRelease : Phase.Idle;
        return ShortcutAction.Cancel;
    }
}
