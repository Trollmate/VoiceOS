using NAudio.CoreAudioApi;
using NAudio.Wave;
using VoiceOS.Data;

namespace VoiceOS.Audio;

/// <summary>
/// Records the default microphone via WASAPI, resamples to 16 kHz mono float32,
/// and reports live RMS levels for the waveform overlay.
/// Windows port of AudioRecorder.swift.
/// </summary>
public sealed class AudioRecorder : IDisposable
{
    /// <summary>Raised per capture buffer with the raw RMS level (0..1).</summary>
    public event Action<float>? Level;

    private WasapiCapture? _capture;
    private ResamplePipeline? _pipeline;
    private readonly List<float> _samples = [];
    private readonly object _gate = new();
    private volatile bool _isRecording;

    public bool IsRecording => _isRecording;

    public void Start()
    {
        if (_isRecording) return;

        lock (_gate) _samples.Clear();

        using var enumerator = new MMDeviceEnumerator();
        if (!enumerator.HasDefaultAudioEndpoint(DataFlow.Capture, Role.Communications))
        {
            throw new InvalidOperationException("No microphone found.");
        }

        var device = enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
        _capture = new WasapiCapture(device) { ShareMode = AudioClientShareMode.Shared };
        _pipeline = new ResamplePipeline(_capture.WaveFormat);

        _capture.DataAvailable += OnDataAvailable;
        _capture.RecordingStopped += OnRecordingStopped;

        _capture.StartRecording();
        _isRecording = true;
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
            return result;
        }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        if (e.BytesRecorded == 0 || _pipeline == null) return;

        PublishLevel(e.Buffer, e.BytesRecorded);

        lock (_gate)
        {
            _pipeline.Write(e.Buffer, 0, e.BytesRecorded);
            _pipeline.DrainInto(_samples);
        }
    }

    /// <summary>RMS of the incoming buffer, decoded per the capture format.</summary>
    private void PublishLevel(byte[] buffer, int bytes)
    {
        var handler = Level;
        if (handler == null || _capture == null) return;

        var format = _capture.WaveFormat;
        double sum = 0;
        var count = 0;

        if (format.Encoding == WaveFormatEncoding.IeeeFloat && format.BitsPerSample == 32)
        {
            for (var i = 0; i + 4 <= bytes; i += 4)
            {
                var v = BitConverter.ToSingle(buffer, i);
                sum += v * v;
                count++;
            }
        }
        else if (format.BitsPerSample == 16)
        {
            for (var i = 0; i + 2 <= bytes; i += 2)
            {
                var v = BitConverter.ToInt16(buffer, i) / 32768f;
                sum += v * v;
                count++;
            }
        }
        else
        {
            return;
        }

        if (count == 0) return;
        handler((float)Math.Sqrt(sum / count));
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
