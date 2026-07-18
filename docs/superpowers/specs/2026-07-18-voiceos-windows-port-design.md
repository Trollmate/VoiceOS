# VoiceOS for Windows — Design

**Date:** 2026-07-18
**Status:** Approved

Port of the macOS VoiceOS dictation app to Windows, preserving its behaviour and
visual design. Source app: `S:\Claude\Code\app files\VoiceOS WIN\VoiceOS WIN`
(12 Swift files, ~1500 lines).

## Goal

Hold a key anywhere in Windows, speak, release — the transcribed text is inserted
into whatever app has focus. Transcription runs fully on-device via whisper.cpp.
Feature parity with the macOS app: tray icon, floating pill overlay, and a
dashboard with statistics, history, file transcription, and settings.

## Stack

- **.NET 10, WPF, C#** — published self-contained x64.
- **NAudio** — WASAPI microphone capture and Media Foundation file decoding.
- **whisper.cpp** — official prebuilt CUDA win-x64 release binaries, invoked as a
  subprocess (`whisper-cli.exe`), exactly as the macOS app does.
- **H.NotifyIcon.Wpf** — tray icon and context menu.

The app runs with no taskbar button and no main window until the dashboard is
opened, mirroring the macOS `.accessory` activation policy.

## Component map

Each macOS component has one Windows counterpart with the same responsibility.

| macOS source | Windows source | Responsibility |
|---|---|---|
| `main.swift`, `AppDelegate.swift` | `App.xaml.cs`, `Tray/TrayIconController.cs` | Entry point, tray icon, menu, lifecycle |
| `HotkeyManager.swift` | `Input/LowLevelKeyboardHook.cs`, `Input/HotkeyChoice.cs` | Global push-to-talk detection |
| `AudioRecorder.swift` | `Audio/AudioRecorder.cs`, `Audio/WavWriter.cs` | Mic capture, 16 kHz mono resample, RMS levels, WAV output |
| `AudioFileDecoder.swift` | `Audio/AudioFileDecoder.cs` | Decode audio/video files to 16 kHz mono float |
| `Overlay.swift` | `Overlay/OverlayWindow.xaml(.cs)`, `Overlay/WaveformControl.cs` | Floating pill: waveform, processing, done, error |
| `WhisperTranscriber.swift` | `Whisper/WhisperTranscriber.cs` | Run whisper-cli, clean transcript |
| `TextInserter.swift` | `Text/TextInserter.cs` | Clipboard + synthetic paste, restore clipboard |
| `HistoryStore.swift` | `Data/HistoryStore.cs`, `Data/DictationEntry.cs` | Persist history, compute stats |
| `AppDelegate.Settings` | `Data/Settings.cs` | Persisted user preferences |
| `DictationController.swift` | `Core/DictationController.cs` | Orchestrate one dictation cycle |
| `DashboardWindow.swift` | `Dashboard/DashboardWindow.xaml(.cs)` | Sidebar shell, pane switching |
| `DashboardPanes.swift` | `Dashboard/OverviewView`, `HistoryView`, `SettingsView` | Stats, history, settings panes |
| `DashboardTranscribe.swift` | `Dashboard/TranscribeView` | Drag-and-drop file transcription |

## Project layout

```
VoiceOS-Windows/
  VoiceOS.sln
  src/VoiceOS/
    VoiceOS.csproj
    App.xaml, App.xaml.cs
    Core/DictationController.cs
    Input/LowLevelKeyboardHook.cs, HotkeyChoice.cs
    Audio/AudioRecorder.cs, WavWriter.cs, AudioFileDecoder.cs
    Overlay/OverlayWindow.xaml(.cs), WaveformControl.cs, OverlayState.cs
    Whisper/WhisperTranscriber.cs
    Text/TextInserter.cs
    Tray/TrayIconController.cs
    Data/Settings.cs, HistoryStore.cs, DictationEntry.cs
    Dashboard/DashboardWindow.xaml(.cs), Panes/*.xaml(.cs)
    Interop/NativeMethods.cs
    Assets/tray.ico
  tools/setup.ps1          downloads whisper runtime + model
  runtime/                 whisper-cli.exe, DLLs, model (gitignored)
  tests/VoiceOS.Tests/
  README.md
```

## Data flow

One dictation cycle:

1. Low-level keyboard hook sees the push-to-talk key transition to down. It
   records the current foreground window handle and signals key-down on a
   background thread. The hook callback itself returns immediately.
2. `DictationController.StartListening` starts `AudioRecorder` and shows the
   overlay in `Listening` state.
3. Capture callbacks compute RMS per buffer and push levels to the overlay; the
   resampler appends 16 kHz mono float samples to a buffer.
4. Key-up: recording stops. Cycles shorter than 0.3 s or with fewer than 4800
   samples are discarded as accidental taps.
5. Overlay switches to `Processing`. Samples are written to a temp WAV and
   `whisper-cli.exe` runs on a worker thread.
6. On success the transcript is cleaned, inserted into the recorded foreground
   window, appended to history, and the overlay shows `Done` then fades out.
7. Escape during listening cancels: recording stops, nothing is inserted.

File transcription reuses steps 5–6 with `AudioFileDecoder` as the sample source.

## Overlay design

Ported to match the macOS pill exactly.

- Window: 380 × 130, positioned bottom-centre of the working area of the screen
  containing the cursor. Borderless, transparent, topmost, click-through.
- Capsule: height 40, horizontal padding 22, fill `#17171C` at 94 % opacity,
  1 px border white at 8 %, drop shadow blur 18 offset y 6 black at 35 %.
  (`#17171C` is the macOS `Color(red: 0.09, green: 0.09, blue: 0.11)`.)
  Sits 36 px above the window bottom so the shadow is not clipped.
- Waveform: 26 bars, width 2.5, gap 3, height `max(3, level * 26)`, opacity
  `0.55 + 0.45 * level`. Newest sample on the right; the array shifts left.
- Level curve: `min(1, pow(rms * 14, 0.7))` — identical to the macOS boost.
- Processing: three 6 px dots pulsing between scale 0.55 and 1.0, 0.45 s
  ease-in-out, staggered 0.15 s, repeating.
- Done: green check (`#59D98C`). Error: amber warning glyph plus one line of text.
- Fade in 0.18 s, fade out 0.25 s.

Icons come from the Segoe Fluent Icons font, present on Windows 11.

## Windows-specific decisions

**Push-to-talk key.** The macOS `fn` key has no Windows equivalent — it is
handled in keyboard firmware and never reaches the OS. `fn` is dropped from the
choices. Available: Right Alt (default), Left Alt, Right Ctrl, Right Shift,
Caps Lock.

**AltGr.** On layouts where Right Alt is AltGr, Windows injects a synthetic
Left Ctrl key-down immediately before the Right Alt event. The hook ignores
key events whose `LLKHF_INJECTED` flag is set when correlating this pair, and
suppresses the Right Alt event (returns 1 from the hook) while dictation is
active, so no character is produced in the target application.

**Hook responsiveness.** Windows silently unhooks a low-level keyboard hook whose
callback exceeds the `LowLevelHooksTimeout` threshold. The callback therefore
only sets state and queues work; recording, transcription, and UI updates happen
elsewhere. The hook is installed on a dedicated thread with its own message loop.

**Click-through overlay.** The overlay window sets
`WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW` and
`ShowActivated = false`. It must never take focus: if it did, the synthetic
paste would land in the overlay instead of the target application.

**Text insertion.** The transcript is placed on the clipboard and Ctrl+V is
synthesised with `SendInput`. Before sending, the controller restores focus to
the foreground window captured at key-down and verifies it is still valid. The
previous clipboard contents are captured before the write and restored 600 ms
after the paste. Clipboard access is retried on failure — another process may
hold the clipboard lock briefly.

**Permissions.** Windows has no equivalent of the macOS Accessibility
permission, so that entire flow is removed. Microphone privacy settings still
apply: if capture fails with access denied, the app surfaces an error and offers
a deep link to `ms-settings:privacy-microphone`.

**Code signing.** The produced executable is unsigned, so SmartScreen will warn
on first launch. Documented in the README; not solved in this version.

## Whisper runtime

`tools/setup.ps1` downloads, into `runtime/`:

- The official whisper.cpp win-x64 CUDA release archive (`whisper-cli.exe` plus
  its ggml and CUDA DLLs).
- `ggml-large-v3-turbo.bin` (~1.6 GB) from the Hugging Face whisper.cpp repo.

Both are verified by checksum and skipped if already present. No C++ toolchain,
CMake, or Visual Studio installation is required.

`WhisperTranscriber` locates `whisper-cli.exe` and the model by searching, in
order: the directory next to the executable, `runtime/` relative to the
executable, and `runtime/` relative to the repository root (so the app runs from
`dotnet run` during development). The hardcoded developer path in the macOS
version is not carried over.

whisper-cli arguments match the macOS app: `-m <model> -f <wav> -l <language>
-t <threads> --no-timestamps --no-prints`.

Transcript cleaning is ported verbatim: strip bracketed and parenthesised
non-speech annotations, collapse runs of spaces and tabs, trim each line, drop
empty lines.

## Settings and persistence

Stored as JSON in `%APPDATA%\VoiceOS\`:

- `settings.json` — push-to-talk key, language, model file name.
- `history.json` — array of dictation entries.

`DictationEntry` carries id, text, timestamp, target application name, word
count, and duration — the same shape as the macOS version, so history files are
conceptually compatible.

Statistics are computed as in the macOS app: total dictations, total words, and
time saved (`words / 40 wpm` typing time minus actual speaking time, floored at
zero), plus per-application usage counts.

## Error handling

Failures surface in the overlay as a one-line message and are logged to
`%APPDATA%\VoiceOS\log.txt`.

| Condition | Behaviour |
|---|---|
| No input device / capture denied | Overlay: "Microphone unavailable", 1.6 s |
| Recording shorter than 0.3 s | Overlay hides silently, nothing inserted |
| Empty transcript | Overlay: "No speech detected", 1.4 s |
| whisper-cli non-zero exit | Overlay: "Transcription failed", 1.6 s; stderr tail logged |
| whisper-cli or model missing | Overlay: "Model not found — run setup.ps1", 2.5 s |
| Target window lost before paste | Text left on clipboard; overlay: "Copied to clipboard" |
| Clipboard locked | Retry up to 5 times over 500 ms, then report failure |
| Corrupt history.json | Backed up to `history.json.bak`, fresh store started |

## Testing

Unit tests (xUnit) cover the logic that can run without a UI or a microphone:

- `WavWriter` — header fields, byte length, sample clamping at ±1.
- `WhisperTranscriber.Clean` — annotation stripping, whitespace collapse, line
  trimming, using fixture strings captured from real whisper output.
- `HistoryStore` — add, delete, clear, persistence round-trip, stat
  calculations, corrupt-file recovery. Runs against a temp directory.
- `Settings` — defaults, persistence, unknown-value fallback.
- `AudioRecorder` resample path — feeding a synthetic buffer at 44.1 kHz and
  48 kHz yields the expected 16 kHz sample count and RMS.
- `HotkeyChoice` — virtual key code mapping.

Manual verification, documented as a checklist in the README, covers the parts
that need real hardware and focus behaviour: hold-to-dictate into Notepad and a
browser, Escape cancellation, clipboard restoration, AltGr layout behaviour,
overlay never stealing focus, and drag-and-drop file transcription.

## Out of scope

- Code signing and installer packaging.
- Streaming or partial transcription — the macOS app transcribes on release.
- Voice commands, punctuation post-processing, or custom vocabulary.
- Multi-monitor overlay preferences beyond "screen containing the cursor".
- Automatic model downloading from inside the app; `setup.ps1` handles it.
