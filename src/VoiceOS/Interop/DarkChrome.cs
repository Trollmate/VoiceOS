using System.Windows.Media;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Interop;

/// <summary>
/// Paints a window's title bar and outer border dark.
///
/// WPF only styles the client area. The caption and the frame around it are
/// drawn by the desktop window manager and follow the Windows theme, so on a
/// light-themed system the dashboard sat inside a white title bar and a white
/// hairline however dark its contents were.
/// </summary>
internal static class DarkChrome
{
    /// <summary>
    /// Applies dark chrome to a window that already has a handle - call it from
    /// SourceInitialized or later. Every attribute here is best-effort: older
    /// Windows builds reject the ones they do not know and keep their default
    /// chrome, which is why the results are not checked beyond the fallback.
    /// </summary>
    public static void Apply(IntPtr handle, Color caption, Color border)
    {
        if (handle == IntPtr.Zero) return;

        var enabled = 1;

        if (DwmSetWindowAttribute(handle, DWMWA_USE_IMMERSIVE_DARK_MODE, ref enabled, sizeof(int)) != 0)
        {
            DwmSetWindowAttribute(handle, DWMWA_USE_IMMERSIVE_DARK_MODE_PRE_20H1,
                ref enabled, sizeof(int));
        }

        // Windows 11 can colour the caption and border outright, so the frame
        // matches the app rather than merely being dark.
        var captionRef = ToColorRef(caption);
        DwmSetWindowAttribute(handle, DWMWA_CAPTION_COLOR, ref captionRef, sizeof(int));

        var borderRef = ToColorRef(border);
        DwmSetWindowAttribute(handle, DWMWA_BORDER_COLOR, ref borderRef, sizeof(int));
    }

    /// <summary>COLORREF packs the channels backwards, as 0x00BBGGRR.</summary>
    private static int ToColorRef(Color color) => color.R | (color.G << 8) | (color.B << 16);
}
