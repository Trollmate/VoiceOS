#!/bin/sh
# Installs VoiceOS from the portable archive, for this user only.
#
#   sh install.sh
#
# Copies the program to ~/.local/share/voiceos and adds it to the app menu.
# No password: nothing here needs one.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
target="$HOME/.local/share/voiceos"

mkdir -p "$target" "$HOME/.local/share/applications" "$HOME/.local/share/icons/hicolor/256x256/apps"
cp -R "$here/voiceos" "$here/voiceos-speak" "$here/whisper" "$target/"
cp "$here/voiceos.png" "$HOME/.local/share/icons/hicolor/256x256/apps/voiceos.png"
sed "s|/opt/voiceos/voiceos|$target/voiceos|" "$here/voiceos.desktop" > "$HOME/.local/share/applications/voiceos.desktop"
chmod +x "$target/voiceos" "$target/voiceos-speak" "$target/whisper/whisper-cli"

echo "VoiceOS is installed. Start it from the app menu."
"$target/voiceos" >/dev/null 2>&1 &
