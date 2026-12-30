#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
APP_NAME="Oatnote"
BUNDLE_DIR="$ROOT_DIR/dist/$APP_NAME.app"

echo "Building $APP_NAME ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: expected binary at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Frameworks" "$BUNDLE_DIR/Contents/Resources"
cp "$BIN_PATH" "$BUNDLE_DIR/Contents/MacOS/$APP_NAME"

DYLIB_PATH="$ROOT_DIR/Vendor/sherpa-onnx.xcframework/macos-arm64_x86_64/libsherpa-onnx-c-api.dylib"
if [[ -f "$DYLIB_PATH" ]]; then
  cp "$DYLIB_PATH" "$BUNDLE_DIR/Contents/Frameworks/libsherpa-onnx-c-api.dylib"
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE_DIR/Contents/MacOS/$APP_NAME" 2>/dev/null || true
fi

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"
fi

# Bundle local neural diarization ONNX models so Oatnote.app is 100% self-contained
MODEL_SRC="$HOME/Library/Application Support/Oatnote/Models"
SEG_SRC="$MODEL_SRC/sherpa-onnx-reverb-diarization-v1/model.onnx"
EMB_SRC="$MODEL_SRC/wespeaker_en_voxceleb_resnet152_LM.onnx"
if [[ -f "$SEG_SRC" && -f "$EMB_SRC" ]]; then
  mkdir -p "$BUNDLE_DIR/Contents/Resources/Models/sherpa-onnx-reverb-diarization-v1"
  cp "$SEG_SRC" "$BUNDLE_DIR/Contents/Resources/Models/sherpa-onnx-reverb-diarization-v1/model.onnx"
  cp "$EMB_SRC" "$BUNDLE_DIR/Contents/Resources/Models/wespeaker_en_voxceleb_resnet152_LM.onnx"
  if [[ -f "$MODEL_SRC/sherpa-onnx-reverb-diarization-v1/LICENSE" ]]; then
    cp "$MODEL_SRC/sherpa-onnx-reverb-diarization-v1/LICENSE" "$BUNDLE_DIR/Contents/Resources/Models/sherpa-onnx-reverb-diarization-v1/LICENSE"
  fi
fi

cat > "$BUNDLE_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Oatnote</string>
    <key>CFBundleIdentifier</key>
    <string>com.oatnote.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Oatnote</string>
    <key>CFBundleDisplayName</key>
    <string>Oatnote</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.12</string>
    <key>CFBundleVersion</key>
    <string>13</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Oatnote uses your microphone to transcribe what you say locally on your Mac.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Oatnote captures system audio directly via macOS audio taps to transcribe other meeting participants locally on your Mac.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Oatnote reads your calendar to detect upcoming meetings and pre-fill meeting titles and attendees.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Oatnote reads your calendar to detect upcoming meetings and pre-fill meeting titles and attendees.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Oatnote transcribes your meetings entirely on-device using Apple Speech.</string>
</dict>
</plist>
EOF

echo "Ad-hoc signing $BUNDLE_DIR..."
codesign --force --deep --sign - "$BUNDLE_DIR"

echo "Built bundle: $BUNDLE_DIR"
echo "Run with: open \"$BUNDLE_DIR\""
