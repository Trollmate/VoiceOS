VoiceOS for Windows
===================

Hold a key, speak, let go, and the words appear in whatever program you were
typing in. Nothing is sent anywhere: the speech model runs on your own machine.

PLEASE READ THIS PART FIRST
---------------------------

This build is made by an automated Windows build machine, and the shared logic
has a passing test suite, but the program has not yet been tried by a person on
Windows. The parts that can only be exercised on the platform itself — the
keyboard hook, the microphone, pasting into other programs, the model downloads
— may well have real problems. Please report them.

Windows will also warn you about it. The program is not code-signed, so
SmartScreen shows a blue box; click "More info", then "Run anyway". Some
antivirus products may object too, because a program that listens for a key
press anywhere on the system looks like a keylogger from the outside.

WHAT YOU NEED
-------------

1. This program, VoiceOS.exe. No installation; put it anywhere you like.

2. whisper-cli.exe, from a whisper.cpp release, placed in the same folder as
   VoiceOS.exe or in a "whisper" folder beside it. It does the transcription.

       https://github.com/ggml-org/whisper.cpp/releases

3. A speech model. The program opens on its Models page the first time it runs
   and downloads one for you.

USING IT
--------

Push to talk: hold the dictation key (right Alt by default), speak, release.

Hands free: tap the dictation key twice. The microphone stays open with nothing
held. End it by saying "stop dictation" or "send" — or, faster at the keyboard,
press Return or tap the dictation key once. The words are typed where your
cursor is but not sent; the next Return sends them. Return only does this once
you have actually said something, so a Return meant for another program is
never taken away. Tap three times for the loop, which keeps going until you say
"stop conversation".

Dictation is in English or German. Auto-detect decides between those two only.

The Vocabulary page has a dictionary for words that are misheard, and snippets
that expand a short spoken cue into longer text. Both start empty.

LICENCE AND CREDIT
------------------

Speech recognition is whisper.cpp by Georgi Gerganov, used as a separate
program. The interface is built with egui.
