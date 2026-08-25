#!/bin/bash
# Builds VoiceOS.app: Swift release build + whisper-cli + model bundled in.
# Pass --install to also replace /Applications/VoiceOS.app and relaunch it.
set -euo pipefail

INSTALL=0
[ "${1:-}" = "--install" ] && INSTALL=1

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT/VoiceOS.app"
WHISPER_CLI="$ROOT/whisper.cpp/build/bin/whisper-cli"
MODEL="$ROOT/models/ggml-base.bin"

echo "==> Building Swift app (release)"
cd "$ROOT/App"
swift build -c release

echo "==> Assembling VoiceOS.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT/App/.build/release/VoiceOS" "$APP_DIR/Contents/MacOS/VoiceOS"
cp "$ROOT/App/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$WHISPER_CLI" "$APP_DIR/Contents/Resources/whisper-cli"
cp "$MODEL" "$APP_DIR/Contents/Resources/ggml-base.bin"
[ -f "$ROOT/AppIcon.icns" ] && cp "$ROOT/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

echo "==> Signing"
# Stable self-signed identity so macOS keeps Accessibility/Mic/Automation grants
# across rebuilds. Falls back to ad-hoc if the cert isn't installed.
if security find-certificate -c "VoiceOS Self-Signed" >/dev/null 2>&1; then
    codesign --force --deep -s "VoiceOS Self-Signed" "$APP_DIR"
else
    echo "   (VoiceOS Self-Signed cert not found — using ad-hoc)"
    codesign --force --deep -s - "$APP_DIR"
fi

echo "==> Done: $APP_DIR"

if [ "$INSTALL" = "1" ]; then
    # Running from /Applications is what keeps TCC grants stable, so the installed
    # copy has to be replaced — a stale one silently runs the previous build.
    echo "==> Installing to /Applications"
    osascript -e 'quit app "VoiceOS"' 2>/dev/null || true
    sleep 2
    pkill -f "/Applications/VoiceOS.app/Contents/MacOS/VoiceOS" 2>/dev/null || true
    rm -rf /Applications/VoiceOS.app
    cp -R "$APP_DIR" /Applications/
    # --dashboard so the window comes back up: a reinstall kills the running
    # app, and reopening it by hand after every build gets old.
    open -a /Applications/VoiceOS.app --args --dashboard
    echo "==> Installed and relaunched with the dashboard open."
else
    echo "Not installed. Re-run with --install to replace /Applications/VoiceOS.app."
fi

echo "First launch: grant Microphone + Accessibility permissions when prompted."
echo "Call recording also needs Screen Recording (Settings -> Permissions)."
