#!/usr/bin/env bash
# Builds the Android app with .NET on board: C#, F# and VB.NET programs compile and run on the device.
#
#   scripts/build-android.sh                               # on-device .NET only
#   scripts/build-android.sh https://dotpad.example.com    # also bake in a default remote server
#
# Output (one APK per ABI, each with its own runtime):
#   dist/DotPad-android-arm64-v8a.apk     phones and tablets (on-device .NET)
#   dist/DotPad-android-x86_64.apk        emulators, x86 Chromebooks (on-device .NET)
#   dist/DotPad-android-armeabi-v7a.apk   old 32-bit ARM devices: .NET has no runtime for them, remote server only
#
# Requirements: Flutter, the .NET 11 SDK and the Android SDK with the NDK (see prepare-android-runtime.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFINE=()
if [ -n "${1:-}" ]; then DEFINE=(--dart-define=DOTPAD_SERVER="$1"); fi

"$ROOT/scripts/prepare-android-runtime.sh"

cd "$ROOT/app"
flutter pub get
mkdir -p "$ROOT/dist"
for target in android-arm64:arm64-v8a android-x64:x86_64 android-arm:armeabi-v7a; do
  platform="${target%%:*}"
  abi="${target#*:}"
  echo "==> $abi"
  flutter build apk --release --target-platform "$platform" ${DEFINE[@]+"${DEFINE[@]}"}
  cp build/app/outputs/flutter-apk/app-release.apk "$ROOT/dist/DotPad-android-$abi.apk"
done
ls -lh "$ROOT"/dist/DotPad-android-*.apk
