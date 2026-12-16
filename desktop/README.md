# VoiceOS for Windows

Hold a key, speak, let go, and the words appear in whatever you were typing in.
Everything happens on your own machine — the audio never leaves it, and the
program works with the network unplugged once a model is installed.

## Running it

```
cargo run --release
```

That is the whole build, and the result is one executable with no runtime to
ship alongside it.

The voice model pulls in a small C library, so the build needs a C compiler. On
Windows you already have one: the standard Rust toolchain there is the MSVC one.
If you would rather not have it at all:

```
cargo run --release --no-default-features
```

That gives you dictation and everything around it, with no speaking, and needs
nothing but Rust.

On first run the window opens on its Models page, because the program cannot
transcribe anything until a speech model is installed. Pick **Whisper Base** —
about 140 MB, and enough for most people — and wait for it to arrive. Then go to
Dictation, hold **Right Alt**, and say something.

While you hold the key a small pill appears near the bottom of the screen, so
you can see it is listening without looking away from what you are typing into.
It ignores clicks and never takes focus.

- **Hold Shift as well** for plain text: lower case, no punctuation. Handy for a
  search box, a file name or code.
- **Escape while holding** throws the dictation away.
- **Closing the window** leaves VoiceOS running and the key working; it
  minimises instead of quitting. There is a Quit button in Settings, and a
  setting to make the close button mean close.

The **Vocabulary** tab holds two lists of rules that run on everything you
dictate: a dictionary for words whisper keeps getting wrong, and snippets where
a short thing you say expands into a long thing you did not want to dictate.
The **Dictation** tab keeps the last few things you said, in case one lands
somewhere it should not have — click one to copy it.

## What you will need

| | |
|---|---|
| Rust | https://rustup.rs |
| whisper-cli.exe | from a [whisper.cpp release](https://github.com/ggml-org/whisper.cpp/releases), placed beside the program |
| Inno Setup 6 | only to build the installer |

The installer normally puts `whisper-cli.exe` next to the program for you. If it
is missing, the Models page says so and offers to locate it.

## Two things about Windows worth knowing

**The hotkey uses a low-level keyboard hook.** That is the same mechanism a
keylogger uses, so antivirus software may treat an unsigned build with
suspicion. Signing the executable is the only real cure. Nothing in this program
records anything except while you are holding the key.

**Dictation into a program running as administrator does nothing.** Windows will
not let an ordinary program see keys pressed over an elevated window. Running
VoiceOS as administrator too would fix it, and is not worth it.

## How it is put together

```
  hotkey.rs      a key went down or came up
       |
  dictation.rs   decides what that means, and runs the cycle:
       |         record, transcribe, tidy up, insert
       +-- audio.rs      microphone in, 16 kHz mono out
       +-- asr.rs        runs whisper over the recording
       +-- insert.rs     clipboard and a synthetic paste
       |
  app.rs         the window: status, models, settings
```

The rules are not in this program at all. What counts as a tap, how a transcript
is tidied up, which spoken phrases are commands — all of that lives in
`voiceos-core`, a small Rust library in the folder next door. The macOS version
uses the same library, so the two behave identically and neither can quietly
drift away from the other. Change a rule there and both change together.

## Making it yours

Every file says at the top what it is for and what to replace if you want it to
behave differently. The likely starting points:

**`models.rs` — what appears on the Models page.** One struct literal per
entry. Add a bigger whisper model, a different voice, your own fine-tune, and it
appears with its own download button. Nothing else needs touching.

**`app.rs` — the window.** Plain immediate-mode code with `egui`: no layout
files, no bindings, no separate view model. Each tab is one function. A fourth
tab is a function and one line in `TABS`.

**`hotkey.rs` — which keys can start a dictation.** `HotkeyChoice` lists them
with their Windows virtual key codes. F13 and above are the safest choice on a
keyboard that has them, because nothing else uses them.

**`asr.rs` — how transcription happens.** It currently runs `whisper-cli` as a
separate process, which keeps the build simple at the cost of loading the model
on every dictation. If you are comfortable with a C++ toolchain, the `whisper-rs`
crate keeps the model resident and removes the file round-trip. `Transcriber` is
a two-line trait so the swap touches only that file.

**`audio.rs` — capturing sound.** Uses `cpal`, which is the same code on every
platform. If you need something it cannot express — exclusive mode, a particular
buffer size, capturing what the speakers are playing — replace this file and
nothing else has to change.

## Where your things are kept

```
%APPDATA%\VoiceOS\settings.json     your settings
%APPDATA%\VoiceOS\models\           the models you installed
```

The Settings page has a button that opens that folder. Uninstalling leaves both
alone, so reinstalling does not mean downloading a model again.

## Building the installer

```powershell
cd packaging\win
.\build.ps1
```

The result is one `.exe` in `packaging\win\Output` that installs for the current
user, with no administrator prompt. It contains the program and the whisper
engine, and nothing else: models are downloaded by the program itself, so the
file you send someone stays small.

## Hands free

Tap the dictation key **twice** and the microphone stays open with nothing held.
End the dictation by saying so:

| Say | And |
| --- | --- |
| "send", "send it", "stop dictation" | it goes in, and Return is pressed |
| "scratch that", "forget that" | it is thrown away and the microphone stays open |
| "stop" on its own | the words go on screen to be read, and wait |
| "send" while reading | they go |
| "continue", "keep going" | the microphone reopens and adds to them |
| "stop conversation" | it all ends |

Tap the key **three times** for the loop: it keeps going, dictation after
dictation, until you say "stop conversation".

To hear you say "send" while you are still talking, the last few seconds of
audio are transcribed every half second during the recording. That would be
expensive to do constantly, so it only happens once you have actually stopped
talking — a cheap loudness check decides. And "send" is an ordinary word, so it
only counts as a command when it is the last thing you said and the room has
gone quiet after it; "send me the file tomorrow" does not submit halfway
through.

## Speaking

The **Voice** tab installs Kokoro — a small, fast voice model, about 330 MB,
downloaded once and kept. Everything runs on your machine; nothing is sent
anywhere.

Once it is installed you can switch speaking on and choose a voice and a pace.
Two places it is used:

- **When a hands-free dictation waits to be sent**, the words are read out. This
  is the setting that makes the loop usable without looking at the screen at
  all: you say "stop", you hear what was heard, and you say "send" or
  "continue".
- **After every dictation**, if you want it. Useful when you are not looking at
  the screen, tiresome when you are, so it is off by default.

There is also a button to read the clipboard aloud, and a Stop button. Opening
the microphone always stops the speaking first, so the program never records
itself.

**No espeak-ng, and that is deliberate.** The usual way to turn text into
phonemes for Kokoro is espeak-ng, which is GPL — linking it into a program you
hand to other people would oblige you to release your program's source too. The
library used here carries its own phonemizer under a permissive licence, so
nothing about distributing this build is encumbered.

**German works**, through the same model. It is not a German-trained voice, so
judge it with your own ears before relying on it.

## What is different from the macOS version

The loop there hands the turn to an assistant that speaks its reply, and the
microphone reopens when the reply finishes. There is no assistant on this side
and nothing that speaks, so the loop simply pauses for a moment after sending
and opens the microphone again. Everything else — the phrases, the timings, the
states — is the same code.

Speaking itself is built and works the same way. What is missing is only the
other half of a conversation — something to reply to you. When there is one, the
pause becomes a real handover and nothing else has to change.

## Honest status

This has never been run on Windows. It compiles, and the dictation half
type-checks against the Windows target, which covers the keyboard hook and the
text insertion — but that proves the code is well formed, not that it works.
You will be the first person to run it, and you should expect to find real
problems.

The least-tested part is the voice: the download fetches specific files from a
model repository, and neither the download nor a single spoken word has been
tried. If it fails, the Voice tab will say why. Everything else keeps working
without it.
