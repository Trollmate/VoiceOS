using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Whisper;

namespace VoiceOS.Dashboard;

/// <summary>
/// Drag-and-drop a recording, whisper transcribes it, save the text out.
/// Port of DashboardTranscribe.swift.
/// </summary>
public partial class TranscribePane : UserControl
{
    private static readonly Brush IdleBorder = new SolidColorBrush(Color.FromArgb(0x33, 0xFF, 0xFF, 0xFF));
    private static readonly Brush ActiveBorder = new SolidColorBrush(Color.FromRgb(0x5B, 0x8D, 0xEF));
    private static readonly Brush ActiveFill = new SolidColorBrush(Color.FromArgb(0x1F, 0x5B, 0x8D, 0xEF));

    private string _fileName = string.Empty;
    private string _transcript = string.Empty;
    private bool _busy;

    public TranscribePane()
    {
        InitializeComponent();
        IdleBorder.Freeze();
        ActiveBorder.Freeze();
        ActiveFill.Freeze();
    }

    // --- Drag and drop ----------------------------------------------------

    private void OnDragEnter(object sender, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
        SetDropHighlight(true);
    }

    private void OnDragLeave(object sender, DragEventArgs e) => SetDropHighlight(false);

    private void OnDrop(object sender, DragEventArgs e)
    {
        SetDropHighlight(false);

        if (e.Data.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } paths) return;
        Transcribe(paths[0]);
    }

    private void SetDropHighlight(bool active)
    {
        DropZone.BorderBrush = active ? ActiveBorder : IdleBorder;
        DropZone.Background = active ? ActiveFill : (Brush)FindResource("CardBackground");
        DropLabel.Text = active ? "Release to transcribe" : "Drag a file here";
    }

    private void OnChooseFile(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = "Choose an audio or video file",
            Filter = "Audio and video|*.mp3;*.m4a;*.wav;*.aac;*.wma;*.mp4;*.mov;*.flac;*.ogg|All files|*.*"
        };

        if (dialog.ShowDialog() == true) Transcribe(dialog.FileName);
    }

    // --- Transcription ----------------------------------------------------

    private void Transcribe(string path)
    {
        if (_busy) return;

        _busy = true;
        _fileName = Path.GetFileName(path);
        _transcript = string.Empty;

        ResultSection.Visibility = Visibility.Collapsed;
        ErrorRow.Visibility = Visibility.Collapsed;
        WorkingRow.Visibility = Visibility.Visible;
        WorkingText.Text = $"Transcribing {_fileName}…";

        Task.Run(() =>
        {
            string? text = null;
            string? error = null;
            var wavPath = Path.Combine(Path.GetTempPath(), $"voiceos-drop-{Guid.NewGuid():N}.wav");

            try
            {
                var samples = AudioFileDecoder.DecodeToSamples(path);
                if (samples.Length < 1600) throw new InvalidOperationException("File too short or silent.");

                WavWriter.Write(samples, wavPath);
                text = new WhisperTranscriber().Transcribe(wavPath);
            }
            catch (Exception ex)
            {
                error = ex.Message;
                Log.Write($"File transcription failed for {path}: {ex}");
            }
            finally
            {
                try { if (File.Exists(wavPath)) File.Delete(wavPath); } catch { /* temp file */ }
            }

            Dispatcher.Invoke(() =>
            {
                _busy = false;
                WorkingRow.Visibility = Visibility.Collapsed;

                if (error != null)
                {
                    ErrorText.Text = error;
                    ErrorRow.Visibility = Visibility.Visible;
                    return;
                }

                _transcript = string.IsNullOrWhiteSpace(text) ? "(no speech detected)" : text!;
                ResultFileName.Text = _fileName;
                ResultWordCount.Text = $"{DictationEntry.CountWords(_transcript)} words";
                ResultText.Text = _transcript;
                ResultSection.Visibility = Visibility.Visible;
            });
        });
    }

    // --- Result actions ---------------------------------------------------

    private void OnCopy(object sender, RoutedEventArgs e)
    {
        try
        {
            Clipboard.SetText(_transcript);
            CopyButton.Content = "Copied";
            Task.Delay(1200).ContinueWith(_ =>
                Dispatcher.Invoke(() => CopyButton.Content = "Copy"));
        }
        catch (Exception ex)
        {
            Log.Write($"Copy transcript failed: {ex.Message}");
        }
    }

    private void OnSave(object sender, RoutedEventArgs e)
    {
        var dialog = new SaveFileDialog
        {
            Filter = "Text file|*.txt",
            FileName = Path.GetFileNameWithoutExtension(_fileName) + ".txt"
        };

        if (dialog.ShowDialog() != true) return;

        try
        {
            File.WriteAllText(dialog.FileName, _transcript);
        }
        catch (Exception ex)
        {
            ErrorText.Text = $"Could not save: {ex.Message}";
            ErrorRow.Visibility = Visibility.Visible;
        }
    }
}
