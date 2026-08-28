using NAudio.CoreAudioApi;
using NAudio.Wave;
using VoiceOS.Data;

namespace VoiceOS.Audio;

/// <summary>
/// Records the selected microphone via WASAPI, resamples to 16 kHz mono float32,
/// and reports live levels for the waveform overlay.
/// Windows port of AudioRecorder.swift.
/// </summary>
public sealed class AudioRecorder : IDisposable
{
    /// <summary>Raised with a normalised bar height, 0..1, several times per buffer.</summary>
    public event Action<float>? Level;

    /// <summary>
    /// Waveform update granularity. WASAPI hands us ~100 ms buffers; emitting one
    /// level each would move the 26-bar waveform at 10 bars/second, taking 2.6 s
    /// to fill. Splitting each buffer into 50 ms chunks gives 20 updates/second,
    /// so the 26 bars traverse in about 1.3 s - lively enough to track speech
    /// without the frantic scroll a shorter chunk produces.
    /// </summary>
    private const int ChunkSamples = ResamplePipeline.TargetSampleRate / 20; // 800 samples = 50 ms

    private WasapiCapture? _capture;
    private ResamplePipeline? _pipeline;
    private readonly LevelMeter _meter = new();
    private readonly List<float> _samples = [];

    /// <summary>Samples converted but not yet emitted as a level chunk.</summary>
    private readonly List<float> _pendingLevelSamples = [];

    private readonly object _gate = new();
    private volatile bool _isRecording;

    public bool IsRecording => _isRecording;

    /// <summary>Friendly name of the device in use, for logs and errors.</summary>
    public string? CurrentDeviceName { get; private set; }

    public void Start()
    {
        if (_isRecording) return;

        lock (_gate)
        {
            _samples.Clear();
            _pendingLevelSamples.Clear();
        }
        _meter.Reset();

        using var enumerator = new MMDeviceEnumerator();
        var device = AudioDevices.Resolve(enumerator);
        CurrentDeviceName = device.FriendlyName;

        _capture = new WasapiCapture(device) { ShareMode = AudioClientShareMode.Shared };
        _pipeline = new ResamplePipeline(_capture.WaveFormat);

        _capture.DataAvailable += OnDataAvailable;
        _capture.RecordingStopped += OnRecordingStopped;

        _capture.StartRecording();
        _isRecording = true;

        Log.Write($"Recording from \"{CurrentDeviceName}\" at {_capture.WaveFormat}");
    }

    /// <summary>Stops recording and returns everything captured, 16 kHz mono.</summary>
    public float[] Stop()
    {
        if (!_isRecording) return [];
        _isRecording = false;

        try
        {
            _capture?.StopRecording();
        }
        catch (Exception ex)
        {
            Log.Write($"StopRecording threw: {ex.Message}");
        }

        lock (_gate)
        {
            _pipeline?.DrainInto(_samples);
            var result = _samples.ToArray();
            _samples.Clear();
            _pendingLevelSamples.Clear();
            return result;
        }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        if (e.BytesRecorded == 0 || _pipeline == null) return;

        // Levels are derived from the converted mono stream rather than the raw
        // capture buffer. That keeps one decode path instead of two, and avoids
        // averaging a stereo endpoint whose second channel is often silent -
        // which halved the reading and left the waveform flat.
        float[] fresh;

        lock (_gate)
        {
            var before = _samples.Count;
            _pipeline.Write(e.Buffer, 0, e.BytesRecorded);
            _pipeline.DrainInto(_samples);

            var added = _samples.Count - before;
            if (added <= 0) return;

            fresh = new float[added];
            _samples.CopyTo(before, fresh, 0, added);
        }

        PublishLevels(fresh);
    }

    /// <summary>
    /// Emits one level per <see cref="ChunkSamples"/> chunk, carrying the
    /// remainder forward. One buffer usually yields two levels back to back;
    /// the waveform paces them out again on the render clock.
    /// </summary>
    private void PublishLevels(float[] fresh)
    {
        var handler = Level;
        if (handler == null) return;

        List<float[]> chunks = [];

        lock (_gate)
        {
            _pendingLevelSamples.AddRange(fresh);

            while (_pendingLevelSamples.Count >= ChunkSamples)
            {
                var chunk = new float[ChunkSamples];
                _pendingLevelSamples.CopyTo(0, chunk, 0, ChunkSamples);
                _pendingLevelSamples.RemoveRange(0, ChunkSamples);
                chunks.Add(chunk);
            }
        }

        foreach (var chunk in chunks) handler(_meter.Process(chunk));
    }

    private void OnRecordingStopped(object? sender, StoppedEventArgs e)
    {
        if (e.Exception != null) Log.Write($"Capture stopped with error: {e.Exception.Message}");

        if (_capture != null)
        {
            _capture.DataAvailable -= OnDataAvailable;
            _capture.RecordingStopped -= OnRecordingStopped;
            _capture.Dispose();
            _capture = null;
        }
    }

    public void Dispose()
    {
        if (_isRecording) Stop();
        _capture?.Dispose();
        _capture = null;
    }
}
