#!/bin/sh
# Undoes grant-access.sh. Run as root:  sh remove-access.sh USERNAME
set -eu
user="${1:-${SUDO_USER:-}}"
rm -f /etc/udev/rules.d/70-voiceos.rules /etc/modules-load.d/voiceos.conf
if [ -n "$user" ] && [ "$user" != "root" ]; then
    if command -v gpasswd >/dev/null 2>&1; then
        gpasswd -d "$user" input 2>/dev/null || true
    elif command -v delgroup >/dev/null 2>&1; then
        delgroup "$user" input 2>/dev/null || true
    fi
fi
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=input --subsystem-match=misc 2>/dev/null || true
echo "VoiceOS keyboard access removed."
