#!/usr/bin/env bash
# Builds installable Android APKs. Android cannot host the .NET SDK, so the app talks to a DotPad server
# (see README: "웹/서버 배포"). Optionally bake in a default server address:
#
#   scripts/build-android.sh https://dotpad.example.com
#
# Output: dist/DotPad-android-*.apk
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFINE=()
if [ -n "${1:-}" ]; then DEFINE=(--dart-define=DOTPAD_SERVER="$1"); fi
cd "$ROOT/app"
flutter pub get
flutter build apk --release --split-per-abi "${DEFINE[@]}"
flutter build apk --release "${DEFINE[@]}"
mkdir -p "$ROOT/dist"
for f in build/app/outputs/flutter-apk/app-*release.apk; do
  name="$(basename "$f" .apk)"; name="${name#app-}"; name="${name%-release}"
  cp "$f" "$ROOT/dist/DotPad-android-${name}.apk"
done
ls -1 "$ROOT"/dist/DotPad-android-*.apk
