using NAudio.CoreAudioApi;
using VoiceOS.Data;

namespace VoiceOS.Audio;

/// <summary>A selectable microphone.</summary>
public sealed record AudioInputDevice(string Id, string Name)
{
    /// <summary>Sentinel id meaning "whatever Windows considers the default".</summary>
    public const string SystemDefaultId = "";

    public bool IsSystemDefault => Id == SystemDefaultId;

    public override string ToString() => Name;
}

public static class AudioDevices
{
    /// <summary>
    /// Active capture devices, with a "System default" entry first.
    /// </summary>
    public static List<AudioInputDevice> List()
    {
        var devices = new List<AudioInputDevice>
        {
            new(AudioInputDevice.SystemDefaultId, "System default")
        };

        try
        {
            using var enumerator = new MMDeviceEnumerator();
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active))
            {
                devices.Add(new AudioInputDevice(device.ID, device.FriendlyName));
            }
        }
        catch (Exception ex)
        {
            Log.Write($"Could not enumerate capture devices: {ex.Message}");
        }

        return devices;
    }

    /// <summary>
    /// Resolves the configured device, falling back to the system default if it
    /// has been unplugged or disabled since it was chosen.
    /// </summary>
    public static MMDevice Resolve(MMDeviceEnumerator enumerator)
    {
        var id = Settings.Current.InputDeviceId;

        if (!string.IsNullOrEmpty(id))
        {
            try
            {
                var device = enumerator.GetDevice(id);
                if (device.State == DeviceState.Active) return device;
                Log.Write($"Selected input device is {device.State}; falling back to the system default.");
            }
            catch (Exception ex)
            {
                Log.Write($"Selected input device unavailable ({ex.Message}); falling back to the system default.");
            }
        }

        if (!enumerator.HasDefaultAudioEndpoint(DataFlow.Capture, Role.Communications))
        {
            throw new InvalidOperationException("No microphone found.");
        }

        return enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
    }
}
