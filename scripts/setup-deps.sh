#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODEL_DIR="$HOME/Library/Application Support/Oatnote/Models"
mkdir -p "$ROOT_DIR/Vendor" "$MODEL_DIR"

echo "Downloading sherpa-onnx macOS xcframework from GitHub Releases..."
gh release download xcframework --repo k2-fsa/sherpa-onnx \
  -p "sherpa-onnx-v2.0.4-macos-shared-onnxruntime-static.xcframework.zip" \
  -D "$ROOT_DIR/Vendor" --clobber
rm -rf "$ROOT_DIR/Vendor/sherpa-onnx.xcframework"
unzip -q -o "$ROOT_DIR/Vendor/sherpa-onnx-v2.0.4-macos-shared-onnxruntime-static.xcframework.zip" -d "$ROOT_DIR/Vendor"
rm -f "$ROOT_DIR/Vendor/sherpa-onnx-v2.0.4-macos-shared-onnxruntime-static.xcframework.zip"

echo "Downloading Reverb Diarization v1 segmentation model..."
gh release download speaker-segmentation-models --repo k2-fsa/sherpa-onnx \
  -p "sherpa-onnx-reverb-diarization-v1.tar.bz2" \
  -D "$MODEL_DIR" --clobber
tar -xjf "$MODEL_DIR/sherpa-onnx-reverb-diarization-v1.tar.bz2" -C "$MODEL_DIR"
rm -f "$MODEL_DIR/sherpa-onnx-reverb-diarization-v1.tar.bz2"

echo "Downloading WeSpeaker ResNet152-LM speaker embedding model..."
gh release download speaker-recongition-models --repo k2-fsa/sherpa-onnx \
  -p "wespeaker_en_voxceleb_resnet152_LM.onnx" \
  -D "$MODEL_DIR" --clobber

echo "Done. Build with: ./scripts/build-app.sh release"
