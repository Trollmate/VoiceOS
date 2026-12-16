#!/bin/sh
# Installs VoiceOS from the portable archive, for this user only.
#
#   sh install.sh
#
# Copies the program to ~/.local/share/voiceos, adds it to the app menu, and
# asks once for your password to let it read the dictation key.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
target="$HOME/.local/share/voiceos"

mkdir -p "$target" "$HOME/.local/share/applications" "$HOME/.local/share/icons/hicolor/256x256/apps"
cp -R "$here/voiceos" "$here/voiceos-speak" "$here/whisper" "$here/grant-access.sh" "$here/remove-access.sh" "$target/"
cp "$here/voiceos.png" "$HOME/.local/share/icons/hicolor/256x256/apps/voiceos.png"
sed "s|/opt/voiceos/voiceos|$target/voiceos|" "$here/voiceos.desktop" > "$HOME/.local/share/applications/voiceos.desktop"
chmod +x "$target/voiceos" "$target/voiceos-speak" "$target/whisper/whisper-cli"

echo "Granting keyboard access (asks for your password)..."
if command -v pkexec >/dev/null 2>&1; then
    pkexec sh "$target/grant-access.sh" "$USER" || echo "Skipped. VoiceOS will offer it again."
else
    sudo sh "$target/grant-access.sh" "$USER" || echo "Skipped. VoiceOS will offer it again."
fi

echo "VoiceOS is installed. Start it from the app menu."
"$target/voiceos" >/dev/null 2>&1 &
