VoiceOS for Linux
=================

Hold a key, speak, let go, and the words appear in whatever program you were
typing in. Speech recognition and the voice run on your own computer; nothing
is sent anywhere.

INSTALL
-------

Debian, Ubuntu, Linux Mint and relatives: double-click voiceos_*.deb and
choose Install.

Anything else: unpack VoiceOS-linux-x86_64.tar.gz and run

    sh install.sh

Neither asks for a password or any permission.

FIRST START
-----------

VoiceOS opens on its Models page. Download a speech model there — "Whisper
Base" suits most laptops. Then press Ctrl+Alt+Space, speak, and press it again.

USING IT
--------

One shortcut does it all, Ctrl+Alt+Space unless you change it in Settings:

- Tap it, speak, tap it again: the words appear where you were typing.
- Or hold it while you speak: the words appear when you let go.
- Escape cancels. While the microphone is open, saying "send" puts the
  words in and presses Return; "scratch that" throws them away.

The shortcut is registered with your desktop like any app shortcut. VoiceOS
does not watch the keyboard: it only hears about that one combination.

Wayland (the default on newer GNOME and KDE): programs may not register
shortcuts themselves, and may not type into other programs. VoiceOS shows a
button that adds the shortcut to GNOME for you; elsewhere, add a custom
shortcut that runs  voiceos --toggle . The words then land on the clipboard:
press Ctrl+V.

THE VOICE
---------

The Voice page installs Kokoro (about 330 MB, downloaded once). Press
"Connect Claude Code" and every reply Claude Code gives is read aloud; code,
tables and links are skipped. Kokoro speaks English: a German reply is
announced rather than read. Starting a dictation stops the voice at once.

To have any other AI's answer read out, select the text and press "Speak the
selection" on the Voice page.

WHERE THINGS ARE
----------------

    ~/.config/VoiceOS/settings.json     settings
    ~/.config/VoiceOS/models/           downloaded models

CREDITS
-------

Speech recognition: whisper.cpp (MIT). Voice: Kokoro-82M (Apache-2.0), run
with candle through any-tts (MIT/Apache-2.0). Interface: egui (MIT/Apache-2.0).
