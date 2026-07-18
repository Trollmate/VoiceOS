# VoiceOS for Windows

Local voice dictation for Windows. Hold a key, speak, release — your words appear
in whatever app you're typing in. Powered by
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) running fully on-device.
Nothing leaves your machine.

A port of the macOS VoiceOS app, with the same pill overlay, the same dashboard,
and the same dictation flow.

## Usage

1. Run `VoiceOS.exe` — a waveform icon appears in the system tray.
2. **Hold Right Alt** and speak. A pill with a live waveform appears at the
   bottom of the screen.
3. Release the key. The pill shows processing dots, then the transcribed text is
   inserted into the focused app.
4. Press **Esc** while listening to cancel.

Right-click the tray icon to change the push-to-talk key, pick a language, or
open the dashboard.

Available push-to-talk keys: Right Alt (default), Left Alt, Right Ctrl,
Right Shift, Caps Lock, Numpad +. Keys that would otherwise type or toggle
something — Right Alt, Caps Lock, Numpad + — are swallowed while VoiceOS is
running, so they no longer perform their normal function.

Pick your microphone under **Dashboard → Settings → Input device**. It defaults
to whatever Windows considers the default.

## Setup

Requires Windows 10/11 x64 and the [.NET 10 SDK](https://dotnet.microsoft.com/download)
(`winget install Microsoft.DotNet.SDK.10`).

```powershell
# 1. Download whisper.cpp and the model (~1.7 GB, one time)
.\tools\setup.ps1

# 2. Build and run
dotnet run --project src\VoiceOS
```

`setup.ps1` fetches the official prebuilt whisper.cpp Windows binaries and the
`ggml-large-v3-turbo` model into `runtime\`. No CMake, no Visual Studio, no CUDA
toolkit needed.

To produce a standalone build:

```powershell
dotnet publish src\VoiceOS -c Release -o dist
```

Then copy `runtime\` next to `dist\VoiceOS.exe`.

## GPU acceleration

`setup.ps1` prefers the **CUDA 12** release archive, which is the only one that
bundles the cuBLAS DLLs — the CUDA 11.8 archive expects a CUDA toolkit
installation and silently falls back to CPU if it isn't there.

Check which backend you got:

```powershell
.\runtime\whisper-cli.exe -m .\runtime\ggml-large-v3-turbo.bin -f jfk.wav 2>&1 | Select-String "backend|GPU"
```

On CPU, `large-v3-turbo` takes roughly a minute for ten seconds of audio, which
is too slow for push-to-talk. If you're stuck on CPU, switch to the `small` or
`base` model in **Dashboard → Settings → Model** and re-run `setup.ps1`.

## Models

| Model | Size | Quality |
|-------|------|---------|
| base | 142 MB | good |
| small | 488 MB | better |
| medium | 1.5 GB | very good |
| large-v3-turbo | 1.6 GB | best (default) |

Pick one in the dashboard, then re-run `setup.ps1` to download it.

## Differences from the macOS version

- **No Fn key option.** On Windows the Fn key is handled in keyboard firmware and
  never reaches the OS, so it can't be hooked. Right Alt is the default; Left
  Alt, Right Ctrl, Right Shift, Caps Lock, and Numpad + are also available.
- **Right Alt is swallowed while VoiceOS runs.** On layouts where Right Alt is
  AltGr, that means AltGr won't type special characters. Switch the push-to-talk
  key to Right Ctrl if you need AltGr.
- **No Accessibility permission.** Windows has no equivalent, so that whole setup
  step disappears. Microphone privacy settings still apply — the dashboard links
  to them.
- **Start with Windows** toggle in Settings, which the macOS build didn't have.

## First run

The executable is unsigned, so SmartScreen shows a warning the first time.
Choose **More info → Run anyway**.

## Troubleshooting

Logs are at `%APPDATA%\VoiceOS\log.txt` — reachable from **Settings → Log file**.

| Symptom | Cause |
|---|---|
| "Model not found — run setup.ps1" | `runtime\` is missing or incomplete |
| "Microphone unavailable" | No input device, or mic access is blocked in Windows privacy settings |
| "Copied to clipboard" instead of pasting | The target window closed during transcription; the text is on the clipboard |
| Hotkey stops working | Another app installed a conflicting hook, or VoiceOS was blocked by a security tool. Restart VoiceOS. |
| Very slow transcription | Running on CPU — see GPU acceleration above |

## Architecture

```
src/VoiceOS/
  App.xaml.cs              entry point, wires hook -> controller -> overlay
  Core/DictationController record -> transcribe -> insert cycle
  Input/                   low-level keyboard hook, push-to-talk key mapping
  Audio/                   WASAPI capture, 16 kHz mono resample, WAV writer, file decoder
  Overlay/                 floating pill: waveform / processing / done / error
  Whisper/                 runs whisper-cli.exe, cleans the transcript
  Text/                    clipboard + synthetic Ctrl+V, restores clipboard
  Data/                    settings, history, stats, logging
  Dashboard/               overview, history, file transcription, settings
  Tray/                    tray icon and menu
```
