#!/bin/bash
# Build the two macOS release assets without publishing them.
set -euo pipefail
cd "$(dirname "$0")/.."
asset=geminirider-macos-arm64
out="$PWD/.build/dist"
mkdir -p "$out"
# Keep both license texts in the standalone executable.
swift build -c release --product geminirider \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __license -Xlinker "$PWD/LICENSE" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __notice -Xlinker "$PWD/NOTICE"
bin=$(swift build -c release --show-bin-path)
install -m 755 "$bin/geminirider" "$out/$asset"
cd "$out"
strip -S -x "$asset"
codesign --force --sign - --identifier com.drswith.geminirider "$asset"
codesign --verify --strict "$asset"
lipo -verify_arch arm64 "$asset"
echo "GeminiRider $(./"$asset" --version)"
shasum -a 256 "$asset" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
