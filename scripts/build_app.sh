#!/usr/bin/env bash
set -euo pipefail

# Build SkinCraft Pro as a native Apple Silicon (arm64) macOS .app bundle
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="SkinCraftPro"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: SkinCraft Pro must be compiled on macOS (Apple Silicon M1/M2/M3/M4)."
  exit 1
fi

echo "==> Building ${APP_NAME} (Release, Apple Silicon arm64)..."
cd "$ROOT_DIR"
swift build -c release --arch arm64

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_PATH/$APP_NAME"

if [[ ! -f "$EXECUTABLE" ]]; then
  echo "Error: Compiled executable not found at $EXECUTABLE"
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

# Copy SwiftPM resource bundle if generated
shopt -s nullglob
for bundle in "$BIN_PATH"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    cp -R "$bundle" "$RESOURCES_DIR/"
  fi
done
shopt -u nullglob

# Always include .metal source as runtime fallback, and precompile default.metallib when Xcode metal tool is available
METAL_SRC="$ROOT_DIR/Sources/SkinCraftPro/Shaders/SkinRetouchShaders.metal"
cp "$METAL_SRC" "$RESOURCES_DIR/SkinRetouchShaders.metal"
if xcrun -sdk macosx --find metal >/dev/null 2>&1; then
  echo "==> Precompiling Metal shaders for Apple Silicon GPU..."
  TMP_AIR="$(mktemp -t skincraft_shader).air"
  if xcrun -sdk macosx metal -O2 -c "$METAL_SRC" -o "$TMP_AIR" && \
     xcrun -sdk macosx metallib "$TMP_AIR" -o "$RESOURCES_DIR/default.metallib"; then
    echo "==> Metal shaders precompiled into default.metallib"
  else
    echo "==> Note: Precompilation skipped; app will compile bundled .metal at runtime."
  fi
  rm -f "$TMP_AIR"
else
  echo "==> Note: 'metal' compiler not found (CLT-only install); app will compile bundled .metal at runtime."
fi

# Ad-hoc sign for local execution on Apple Silicon macOS
echo "==> Applying ad-hoc code signature for Apple Silicon..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo ""
echo "✅ Build succeeded!"
echo "App bundle: $APP_BUNDLE"
echo "Run with:   open \"$APP_BUNDLE\""
