# VoiceOS

Local voice dictation for macOS. Hold a key, speak, release — your words appear in whatever app you're typing in. Powered by [whisper.cpp](https://github.com/ggml-org/whisper.cpp) running fully on-device (Metal accelerated). Nothing leaves your Mac.

## Usage

1. Launch `VoiceOS.app` — a waveform icon appears in the menu bar.
2. **Hold Right ⌥ (Option)** and speak. A pill with a live waveform appears at the bottom of the screen.
3. Release the key. The pill shows processing dots, then the transcribed text is inserted into the frontmost app.
4. Press **Esc** while listening to cancel.

Menu bar options: switch the hotkey to **fn**, pick a language (default auto-detect).

## First launch — permissions

macOS will ask for two permissions (both required):

- **Microphone** — prompted automatically on first launch.
- **Accessibility** — needed for the global hotkey and to insert text (System Settings → Privacy & Security → Accessibility → enable VoiceOS). Use "Open Accessibility Settings…" in the menu bar menu.

After granting Accessibility, quit and relaunch the app once.

## Build from source

Requires: macOS 13+, Xcode Command Line Tools, cmake (`brew install cmake`).

```bash
# 1. Build whisper.cpp (static, Metal)
cd whisper.cpp
cmake -B build -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build build -j 8 --target whisper-cli

# 2. Download a model (if models/ggml-base.bin is missing)
curl -L -o models/ggml-base.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin

# 3. Build the app bundle
./build_app.sh
open VoiceOS.app
```

## Swapping the model

Better accuracy (especially non-English) at the cost of speed: download `ggml-small.bin` (≈488 MB) from the same HuggingFace repo, replace `models/ggml-base.bin`, rename the file to `ggml-base.bin` (or update `build_app.sh` and `WhisperTranscriber.swift`), and rerun `./build_app.sh`.

| Model | Size | Speed on Apple Silicon | Quality |
|-------|------|------------------------|---------|
| base  | 142 MB | ~instant | good |
| small | 488 MB | fast | better |
| medium | 1.5 GB | noticeable delay | best |

## Architecture

```
App/Sources/VoiceOS/
  main.swift               app entry
  AppDelegate.swift        menu bar item, permissions, settings
  HotkeyManager.swift      global Right-Option / fn hold detection
  AudioRecorder.swift      AVAudioEngine capture, 16 kHz mono resample, WAV writer
  Overlay.swift            floating bottom pill: waveform / processing / done states
  WhisperTranscriber.swift runs bundled whisper-cli, cleans output
  TextInserter.swift       pasteboard + synthetic Cmd+V, restores clipboard
  DictationController.swift  orchestrates the record → transcribe → insert cycle
```
