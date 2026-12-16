#!/bin/sh
# VoiceOS: lets the person at this computer use the dictation key.
#
# VoiceOS reads the keyboard to notice the dictation key, and types the paste
# through a virtual keyboard. Linux allows neither to a normal user. This
# installs a udev rule that opens both to whoever is logged in at the machine
# (the "uaccess" tag, handled by systemd-logind or elogind), and, for systems
# without either, adds the user to the "input" group.
#
# The trade-off, said plainly: afterwards, programs you run while logged in at
# this desk can read the keyboard. That is the same power a keyboard hook has
# on Windows. remove-access.sh undoes all of it.
#
# Usage, as root:  sh grant-access.sh USERNAME
set -eu

user="${1:-${SUDO_USER:-}}"

cat > /etc/udev/rules.d/70-voiceos.rules <<'RULES'
# Installed by VoiceOS (grant-access.sh). Remove with remove-access.sh.
SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_KEYBOARD}=="1", TAG+="uaccess"
KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", GROUP="input", MODE="0660", OPTIONS+="static_node=uinput"
RULES

# The virtual keyboard needs the uinput module, now and after every reboot.
mkdir -p /etc/modules-load.d
echo uinput > /etc/modules-load.d/voiceos.conf
modprobe uinput 2>/dev/null || true

if [ -n "$user" ] && [ "$user" != "root" ] && getent group input >/dev/null 2>&1; then
    if command -v usermod >/dev/null 2>&1; then
        usermod -aG input "$user" || true
    elif command -v addgroup >/dev/null 2>&1; then
        addgroup "$user" input || true
    fi
fi

udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=input --subsystem-match=misc 2>/dev/null || true
echo "VoiceOS can now read the dictation key. If it still cannot, log out and back in once."
