using System.Runtime.InteropServices;
using VoiceOS.Data;

namespace VoiceOS.Interop;

/// <summary>
/// Reads free VRAM from NVML, the management library that ships with the
/// NVIDIA driver.
///
/// Used to decide whether the whisper model is still welcome on the card. On
/// Windows a CUDA allocation that no longer fits does not fail - the driver
/// quietly backs it with system memory across PCIe instead, which turns a half
/// second of inference into minutes and drags the whole desktop down with it.
/// Handing the memory back before that happens is cheaper than living with it.
/// </summary>
internal static class GpuMemory
{
    private static bool _unavailable;
    private static bool _initialised;
    private static readonly object Gate = new();

    /// <summary>
    /// Free VRAM in MiB, or null when there is no NVIDIA GPU to ask - another
    /// vendor's card, a driver too old for NVML, or no GPU at all.
    /// </summary>
    public static long? FreeMebibytes()
    {
        lock (Gate)
        {
            if (_unavailable) return null;

            try
            {
                if (!_initialised)
                {
                    // Reference counted by the driver, so this is left open for
                    // the life of the process rather than paired with a shutdown.
                    if (NvmlInit() != 0) return Disable();
                    _initialised = true;
                }

                if (NvmlGetHandle(0, out var device) != 0) return Disable();
                if (NvmlGetMemoryInfo(device, out var memory) != 0) return Disable();

                return (long)(memory.Free / (1024 * 1024));
            }
            catch (DllNotFoundException)
            {
                return Disable();
            }
            catch (EntryPointNotFoundException)
            {
                return Disable();
            }
            catch (Exception ex)
            {
                Log.Write($"Could not read GPU memory: {ex.Message}");
                return Disable();
            }
        }
    }

    /// <summary>Name and total VRAM (MiB) of the first NVIDIA GPU, or null when there is none.</summary>
    public static (string Name, long TotalMb)? Describe()
    {
        lock (Gate)
        {
            if (FreeMebibytes() == null) return null;
            try
            {
                if (NvmlGetHandle(0, out var device) != 0 || NvmlGetMemoryInfo(device, out var memory) != 0) return null;
                var name = new System.Text.StringBuilder(96);
                var label = NvmlGetName(device, name, (uint)name.Capacity) == 0 ? name.ToString() : "NVIDIA GPU";
                return (label, (long)(memory.Total / (1024 * 1024)));
            }
            catch (Exception ex)
            {
                Log.Write($"Could not describe the GPU: {ex.Message}");
                return null;
            }
        }
    }

    /// <summary>Stops asking; the answer will not start working later.</summary>
    private static long? Disable()
    {
        _unavailable = true;
        return null;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NvmlMemory
    {
        public ulong Total;
        public ulong Free;
        public ulong Used;
    }

    [DllImport("nvml.dll", EntryPoint = "nvmlInit_v2")]
    private static extern int NvmlInit();

    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetHandleByIndex_v2")]
    private static extern int NvmlGetHandle(uint index, out IntPtr device);

    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetName", CharSet = CharSet.Ansi)]
    private static extern int NvmlGetName(IntPtr device, System.Text.StringBuilder name, uint length);

    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetMemoryInfo")]
    private static extern int NvmlGetMemoryInfo(IntPtr device, out NvmlMemory memory);
}
