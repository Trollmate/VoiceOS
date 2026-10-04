#!/bin/bash
# Builds VoiceOS for Windows and wraps it in one installer, from macOS or Linux.
#
# Needs:
#   rustup target add x86_64-pc-windows-gnu
#   brew install mingw-w64          (or your distribution's mingw-w64)
#
# On Windows itself none of this is needed — build.ps1 beside this file uses the
# native toolchain and Inno Setup instead.
#
# Output: packaging/win/Output/VoiceOS-Setup.exe
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/packaging/win"
TARGET="x86_64-pc-windows-gnu"

export PATH="/opt/homebrew/bin:$HOME/.cargo/bin:$PATH"

echo "==> Building VoiceOS for Windows"
cd "$ROOT/win"
# Speech is left out of the cross-built installer: its tokenizer compiles C++
# that the mingw toolchain rejects. Building on Windows, where the compiler is
# the MSVC one, includes it. Everything else is here.
cargo build --release --target "$TARGET" --no-default-features

echo "==> Staging"
mkdir -p "$HERE/stage" "$HERE/Output"
cp "$ROOT/win/target/$TARGET/release/voiceos-win.exe" "$HERE/stage/"
cp "$ROOT/win/README.md" "$HERE/stage/"

# The installer carries the program compressed. It is mostly a graphics stack,
# which deflates to about a third, and that decides whether the finished file
# can be sent to someone over a chat service.
python3 - "$HERE/stage/voiceos-win.exe" <<'PYEOF'
import sys, zlib, pathlib
source = pathlib.Path(sys.argv[1])
packed = zlib.compressobj(9, zlib.DEFLATED, -zlib.MAX_WBITS)
data = packed.compress(source.read_bytes()) + packed.flush()
source.with_suffix(".exe.z").write_bytes(data)
print(f"    {len(data) / 1048576:.1f} MB packed, from {source.stat().st_size / 1048576:.1f} MB")
PYEOF

echo "==> Building the installer"
cd "$HERE/installer"
cargo build --release --target "$TARGET"
cp "target/$TARGET/release/VoiceOS-Setup.exe" "$HERE/Output/"

echo
echo "==> Done: $HERE/Output/VoiceOS-Setup.exe"
ls -lh "$HERE/Output/VoiceOS-Setup.exe" | awk '{print "    " $5}'
echo
echo "Hand that one file to anyone. It installs for the current user only, so"
echo "Windows will not ask for an administrator password. It is unsigned, so"
echo "SmartScreen will warn: More info, then Run anyway."
