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

Both ask once for your password. VoiceOS reads the keyboard to see the
dictation key, and types the paste through a virtual keyboard; Linux allows
neither without permission. Granting it means programs you run while logged in
at this computer can read the keyboard — the same power a keyboard hook has on
Windows. remove-access.sh takes it back.

FIRST START
-----------

VoiceOS opens on its Models page. Download a speech model there — "Whisper
Base" suits most laptops. Then hold Right Ctrl, speak, and let go.

USING IT
--------

Push to talk: hold the dictation key (Right Ctrl by default), speak, release.
Hold Shift as well for plain lower-case text. Escape throws a dictation away.

Hands free: tap the key twice; the microphone stays open. Say "send" to put
the words in and press Return, or tap the key once. Tap three times for the
loop, which keeps going until you say "stop conversation". On Linux, Return
cannot end a hands-free dictation — say "send" or tap the key.

THE VOICE
---------

The Voice page installs Kokoro (about 330 MB, downloaded once). Press
"Connect Claude Code" and every reply Claude Code gives is read aloud; code,
tables and links are skipped. Kokoro speaks English: a German reply is
announced rather than read. Pressing the dictation key stops the voice at once.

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
