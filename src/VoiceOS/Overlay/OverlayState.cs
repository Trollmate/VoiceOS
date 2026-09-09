namespace VoiceOS.Overlay;

public enum OverlayState
{
    Hidden,

    /// <summary>The model is loading; nothing can be transcribed yet.</summary>
    Preparing,

    Listening,
    Processing,
    Done,

    /// <summary>The model finished loading after a tap woke it up.</summary>
    Ready,

    Error
}
