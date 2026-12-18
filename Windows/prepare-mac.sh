#!/bin/bash
# Run from a fresh checkout on an Apple Silicon macOS builder.
set -euo pipefail
cd "$(dirname "$0")/.."
b="$PWD/build/windows"
mkdir -p "$b/sdkcpp" "$b/sdk" Windows/Models
fetch() {
  local dest="$1" sha="$2" url="$3"
  if [ ! -f "$dest" ]; then
    curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$dest"
  fi
  printf '%s  %s\n' "$sha" "$dest" | shasum -a 256 -c -
}
fetch "$b/sdk.tar.gz" e9a9245d260d7d1b988906d5758749454d2b1448fd3cabee219cf753eedcec32 https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.405/dotnet-sdk-10.0.405-osx-arm64.tar.gz
tar -xzf "$b/sdk.tar.gz" -C "$b/sdk"
sdk_package() {
  local id="microsoft.windows.sdk.cpp$1" ver=10.0.26100.8249
  fetch "$b/sdkcpp/$id.zip" "$2" "https://api.nuget.org/v3-flatcontainer/$id/$ver/$id.$ver.nupkg"
  unzip -qo "$b/sdkcpp/$id.zip" "$3" -d "$b/sdkcpp"
}
sdk_package '' f8787b2f6678164ae789bdca6247e696c2a0f529a39ceb969d6ef3d69a987131 'c/Include/10.0.26100.0/um/*'
sdk_package .arm64 bae2af84725fb943385712a8a3e160d25be4ef0fdf7e5cccbd56c1daed7e36bf 'c/um/arm64/*'
sdk_package .x64 dba411916afdd47c99fecdf7d5558df7679d291dc338746590ae9adf5fd0511b 'c/um/x64/*'
fetch "$b/model.zip" e37ba47ad6b44f7aaa98c408303aedb3833ad635c6f779a1720aff1c1ba576fa https://qaihub-public-assets.s3.us-west-2.amazonaws.com/qai-hub-models/models/mediapipe_selfie/releases/v0.69.0/mediapipe_selfie-onnx-float.zip
unzip -jo "$b/model.zip" '*/mediapipe_selfie_onnx/mediapipe_selfie.*' -d Windows/Models
python3 -m pip install --no-deps --only-binary=:all: --target "$b/cross" ziglang==0.14.1
python3 -m pip install --no-deps --only-binary=:all: --target "$b/analysis-tools" pefile==2024.8.26
