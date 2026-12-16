# VoiceOS for Windows

Local voice dictation for Windows. Hold a key, speak, release — your words appear
in whatever app you're typing in. Powered by
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) running fully on-device.
Nothing leaves your machine.

A port of the macOS VoiceOS app, with the same pill overlay, the same dashboard,
and the same dictation flow.

## Install

1. Download `VoiceOS-<version>-setup.exe` from the
   [latest release](https://github.com/Trollmate/VoiceOS-releases/releases/latest) and run it.
   No administrator rights needed. Windows SmartScreen may warn that the
   publisher is unknown (the installer is not code-signed): choose
   **More info → Run anyway**.
2. On first start VoiceOS opens **Settings**. It checks your PC (RAM, CPU,
   NVIDIA GPU and its video memory), preselects the model that suits it and
   says why. Click **Download**.
3. With an NVIDIA GPU, also download **GPU acceleration** (the official
   whisper.cpp CUDA build, ~735 MB). Without it whisper runs on the CPU.

Every download comes from its official source (Hugging Face for models, the
whisper.cpp GitHub release for the runtime) and is checked against a pinned
SHA-256 before use.

**Updates:** VoiceOS checks GitHub for a new release when it starts (and under
Settings → Check for updates). Say yes and it downloads the installer, verifies
it, updates and restarts.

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

## Voice

VoiceOS can also read your AI's replies aloud, with
[Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) running on your PC.
Nothing is sent anywhere.

1. **Dashboard → Settings → Voice → Download voice** (about 330 MB, once). It
   comes from Hugging Face and is checked against pinned SHA-256 hashes. The
   voice switches itself on when the download is done.
2. Pick a voice and a speed. **Test voice** says one sentence.
3. **Connect Claude Code**: from then on every finished reply in a *new*
   Claude Code session is read out. Code, tables and links are skipped.
   **Read my AI's replies aloud** mutes this without disconnecting.
4. For ChatGPT or any other AI: copy the answer, then **Speak the clipboard**.

Pressing the push-to-talk key always stops the voice first, so it never ends
up in your dictation. Kokoro speaks English: a German reply is announced
rather than read. Without the voice downloaded, nothing of this runs and
dictation works exactly as before.

The voice is a small separate program, `runtime\voiceos-speak.exe`, that the
app starts in the background and that ends with the app. Connecting Claude Code
adds one Stop hook pointing at it to `%USERPROFILE%\.claude\settings.json`;
Disconnect (or uninstalling VoiceOS) removes exactly that entry.

## Build from source

Requires Windows 10/11 x64 and the [.NET 10 SDK](https://dotnet.microsoft.com/download)
(`winget install Microsoft.DotNet.SDK.10`).

```powershell
.\tools\setup.ps1                  # whisper.cpp CUDA build + large-v3-turbo into runtime\
dotnet run --project src\VoiceOS
dotnet test tests\VoiceOS.Tests
```

`setup.ps1 -Cpu -NoModel` fetches only the small CPU build, which is what the
installer ships. `tools\build-installer.ps1 -Version 1.2.3` builds the installer
(needs Inno Setup 6.3+).

The voice program is Rust and lives in `speak\` on the `linux` branch. Build it
with `cargo build --release` there and copy `voiceos-speak.exe` into `runtime\`;
without it the app runs normally and the Voice section says it is missing.

**Releasing:** push a tag `v1.2.3`. GitHub Actions runs the tests, builds
`voiceos-speak.exe` from the `linux` branch, and builds the installer as a run
artifact. Publishing stays a deliberate step, so no token
with write access to another repository lives here:

```powershell
gh run download <run-id> --repo Trollmate/VoiceOS --name installer
gh release create v1.2.3 --repo Trollmate/VoiceOS-releases VoiceOS-1.2.3-setup.exe --title "VoiceOS 1.2.3"
```

Installed copies read `releases/latest` of VoiceOS-releases and offer the update.

## Models

| Model | Size | Quality |
|-------|------|---------|
| base | 142 MB | good |
| small | 488 MB | better |
| medium | 1.5 GB | very good |
| large-v3-turbo-q5_0 | 574 MB | near-best (GPUs with 2-4 GB) |
| large-v3-turbo | 1.6 GB | best (NVIDIA GPU with 4 GB+) |

Pick one under **Dashboard → Settings** and click **Download**.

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

## Troubleshooting

Logs are at `%APPDATA%\VoiceOS\log.txt` — reachable from **Settings → Log file**.

| Symptom | Cause |
|---|---|
| "No model yet - see Settings" | No model downloaded: Dashboard → Settings → Download |
| "Microphone unavailable" | No input device, or mic access is blocked in Windows privacy settings |
| "Copied to clipboard" instead of pasting | The target window closed during transcription; the text is on the clipboard |
| Hotkey stops working | Another app installed a conflicting hook, or VoiceOS was blocked by a security tool. Restart VoiceOS. |
| Very slow transcription | Running on CPU: download GPU acceleration (NVIDIA) or pick a smaller model |
| Claude Code replies are not read out | The session was started before connecting: start a new one. Check **Voice on** and **Read my AI's replies aloud** |

## Architecture

```
src/VoiceOS/
  App.xaml.cs              entry point, wires hook -> controller -> overlay
  Core/DictationController record -> transcribe -> insert cycle
  Input/                   low-level keyboard hook, push-to-talk key mapping
  Audio/                   WASAPI capture, 16 kHz mono resample, WAV writer, file decoder
  Overlay/                 floating pill: waveform / processing / done / error
  Whisper/                 runs whisper-cli.exe, cleans the transcript
  Voice/                   runs voiceos-speak.exe, which reads replies aloud
  Text/                    clipboard + synthetic Ctrl+V, restores clipboard
  Data/                    settings, history, stats, logging
  Dashboard/               overview, history, file transcription, settings
  Tray/                    tray icon and menu
```

## Licences

See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
