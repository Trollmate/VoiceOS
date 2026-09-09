using System.IO;
using Microsoft.Win32;

namespace VoiceOS.Data;

/// <summary>
/// The "Start with Windows" entry: a value under the per-user Run key.
///
/// Two things make that less simple than writing the value. Windows keeps a
/// second opinion in StartupApproved, which Task Manager's Startup tab writes
/// when an entry is disabled there - the Run value stays exactly where it was,
/// so reading only that reported the app as set to start while Windows was
/// quietly refusing to launch it, and the checkbox had no way to put it right.
///
/// The value also holds an absolute path, which goes stale the moment the app
/// moves: installing over a copy that had been run from a folder leaves the
/// entry pointing at the old one.
/// </summary>
public static class StartupRegistration
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    private const string ApprovalKey =
        @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";

    private const string ValueName = "VoiceOS";

    /// <summary>What Windows should run: this executable, quoted for its spaces.</summary>
    public static string? Command =>
        Environment.ProcessPath is { } exe ? $"\"{exe}\"" : null;

    /// <summary>Set to start, and not vetoed by Windows.</summary>
    public static bool IsEnabled => StoredCommand() != null && !IsDisabledByWindows();

    public static void Enable()
    {
        var command = Command ?? throw new InvalidOperationException("Executable path unknown.");

        using var run = Registry.CurrentUser.CreateSubKey(RunKey)
                        ?? throw new InvalidOperationException($@"Cannot open HKCU\{RunKey}.");
        run.SetValue(ValueName, command);

        // Clear Windows' veto if one is recorded. Removing the value restores
        // the default, which is enabled. The user has just asked for exactly
        // that in this app's own settings, so this follows an explicit
        // instruction rather than quietly overriding one.
        using var approval = Registry.CurrentUser.OpenSubKey(ApprovalKey, writable: true);
        approval?.DeleteValue(ValueName, throwOnMissingValue: false);
    }

    public static void Disable()
    {
        using var run = Registry.CurrentUser.OpenSubKey(RunKey, writable: true);
        run?.DeleteValue(ValueName, throwOnMissingValue: false);

        // Leaving this behind would orphan a note about a value that is gone.
        using var approval = Registry.CurrentUser.OpenSubKey(ApprovalKey, writable: true);
        approval?.DeleteValue(ValueName, throwOnMissingValue: false);
    }

    /// <summary>
    /// Repoints the entry when the copy it names has gone, which is what
    /// happens when the app is moved or reinstalled elsewhere.
    ///
    /// Only when that copy has gone. Repointing whenever the paths merely
    /// differ meant whichever copy ran most recently claimed the entry, so a
    /// build folder run once for testing quietly took startup away from the
    /// installed application.
    /// </summary>
    public static void RepairIfStale()
    {
        try
        {
            if (StoredCommand() is not { } stored || Command is not { } command) return;
            if (string.Equals(stored, command, StringComparison.OrdinalIgnoreCase)) return;

            var recorded = Unquote(stored);
            if (recorded.Length > 0 && File.Exists(recorded)) return;

            using var run = Registry.CurrentUser.OpenSubKey(RunKey, writable: true);
            run?.SetValue(ValueName, command);

            Log.Write($"Startup entry repointed from {stored} (missing) to {command}.");
        }
        catch (Exception ex)
        {
            Log.Write($"Could not repair the startup entry: {ex.Message}");
        }
    }

    /// <summary>The bare path out of a Run value, which is quoted for its spaces.</summary>
    private static string Unquote(string command) => command.Trim().Trim('"');

    private static string? StoredCommand()
    {
        try
        {
            using var run = Registry.CurrentUser.OpenSubKey(RunKey);
            return run?.GetValue(ValueName) as string;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Task Manager records the state as a blob whose first byte has its low bit
    /// set when the entry is disabled - 2 for enabled, 3 for disabled. No value
    /// at all means it has never been touched there, which counts as enabled.
    /// </summary>
    private static bool IsDisabledByWindows()
    {
        try
        {
            using var approval = Registry.CurrentUser.OpenSubKey(ApprovalKey);
            return approval?.GetValue(ValueName) is byte[] { Length: > 0 } state
                   && (state[0] & 1) != 0;
        }
        catch
        {
            return false;
        }
    }
}
