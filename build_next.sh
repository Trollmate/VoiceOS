#!/bin/bash
# Builds "VoiceOS Next.app": the same app driven by the shared Rust core.
#
# It installs alongside the original under its own name, bundle identifier and
# settings directory, so both can be run and compared. Nothing here touches
# App/ or VoiceOS.app.
#
# Pass --install to also replace /Applications/VoiceOS Next.app and launch it.
set -euo pipefail

INSTALL=0
[ "${1:-}" = "--install" ] && INSTALL=1

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT/VoiceOS Next.app"
CORE_LIB="$ROOT/core/target/release/libvoiceos_core.a"
WHISPER_CLI="$ROOT/whisper.cpp/build/bin/whisper-cli"
MODEL="$ROOT/models/ggml-base.bin"

export PATH="$HOME/.cargo/bin:$PATH"

echo "==> Building the shared core (release)"
cd "$ROOT/core"
cargo build --release

echo "==> Building the Swift app (release)"
cd "$ROOT/mac-next"
# The static library is handed to the linker here rather than in Package.swift,
# so the package still resolves on a machine where the core is not built yet.
swift build -c release \
    -Xlinker "$CORE_LIB" \
    -Xswiftc -I -Xswiftc "$ROOT/core/include"

echo "==> Assembling VoiceOS Next.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT/mac-next/.build/release/VoiceOSNext" "$APP_DIR/Contents/MacOS/VoiceOSNext"
cp "$ROOT/mac-next/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$WHISPER_CLI" "$APP_DIR/Contents/Resources/whisper-cli"
cp "$MODEL" "$APP_DIR/Contents/Resources/ggml-base.bin"
[ -f "$ROOT/AppIcon.icns" ] && cp "$ROOT/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

echo "==> Signing"
# A separate identity from the original, so the two apps hold their own
# Accessibility and Microphone grants and neither can disturb the other's.
if security find-certificate -c "VoiceOS Self-Signed" >/dev/null 2>&1; then
    codesign --force --deep -s "VoiceOS Self-Signed" "$APP_DIR"
else
    echo "   (VoiceOS Self-Signed cert not found — using ad-hoc)"
    codesign --force --deep -s - "$APP_DIR"
fi

echo "==> Done: $APP_DIR"

if [ "$INSTALL" = "1" ]; then
    echo "==> Installing to /Applications"
    osascript -e 'quit app "VoiceOS Next"' 2>/dev/null || true
    sleep 2
    pkill -f "/Applications/VoiceOS Next.app/Contents/MacOS/VoiceOSNext" 2>/dev/null || true
    rm -rf "/Applications/VoiceOS Next.app"
    cp -R "$APP_DIR" /Applications/
    open -a "/Applications/VoiceOS Next.app" --args --dashboard
    echo "==> Installed and launched."
else
    echo "Not installed. Re-run with --install to put it in /Applications."
fi

echo
echo "This is a SEPARATE app. Your original VoiceOS is untouched and can run at"
echo "the same time. Grant Microphone and Accessibility to VoiceOS Next as well;"
echo "macOS treats it as a different application."
