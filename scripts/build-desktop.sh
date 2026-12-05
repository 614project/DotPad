#!/usr/bin/env bash
# Builds the DotPad desktop app for Linux or macOS with the .NET 11 SDK embedded.
#
#   scripts/build-desktop.sh            # current OS / architecture
#   scripts/build-desktop.sh --slim     # embed only what DotPad needs (runtime + reference packs)
#
# Output: dist/DotPad-<os>-<arch>.tar.gz (Linux) or dist/DotPad-macos-<arch>.zip (macOS)
# Requirements: Flutter (on PATH) and curl. The .NET SDK is downloaded automatically.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOTNET_CHANNEL="${DOTNET_CHANNEL:-11.0}"
SLIM=0
for arg in "$@"; do
  case "$arg" in
    --slim) SLIM=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

case "$(uname -s)" in
  Linux) OS=linux ;;
  Darwin) OS=macos ;;
  *) echo "Use scripts/build-desktop.ps1 on Windows." >&2; exit 1 ;;
esac
case "$(uname -m)" in
  x86_64|amd64) ARCH=x64 ;;
  arm64|aarch64) ARCH=arm64 ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
RID="$([ "$OS" = macos ] && echo osx || echo linux)-$ARCH"

SDK_DIR="$ROOT/.dotnet/$RID"
DIST="$ROOT/dist"
mkdir -p "$DIST"

echo "==> .NET SDK $DOTNET_CHANNEL ($RID)"
if [ ! -x "$SDK_DIR/dotnet" ]; then
  curl -fsSL https://dot.net/v1/dotnet-install.sh -o "$ROOT/.dotnet/dotnet-install.sh" --create-dirs
  bash "$ROOT/.dotnet/dotnet-install.sh" --channel "$DOTNET_CHANNEL" --architecture "$ARCH" --install-dir "$SDK_DIR" --no-path
fi
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_ROOT="$SDK_DIR"

echo "==> DotPad.Server"
rm -rf "$DIST/server-$RID"
"$SDK_DIR/dotnet" publish "$ROOT/server/DotPad.Server/DotPad.Server.csproj" -c Release -r "$RID" \
  --self-contained false -p:PublishReadyToRun=true -o "$DIST/server-$RID"

echo "==> Flutter ($OS)"
pushd "$ROOT/app" >/dev/null
flutter pub get
flutter build "$OS" --release
popd >/dev/null

if [ "$OS" = linux ]; then
  BUNDLE="$ROOT/app/build/linux/$ARCH/release/bundle"
  TARGET="$BUNDLE"
else
  BUNDLE="$ROOT/app/build/macos/Build/Products/Release/DotPad.app"
  TARGET="$BUNDLE/Contents/Resources"
fi

echo "==> Embedding .NET SDK and server into $TARGET"
rm -rf "$TARGET/dotnet" "$TARGET/server"
cp -R "$SDK_DIR" "$TARGET/dotnet"
rm -f "$TARGET/dotnet/dotnet-install.sh"
cp -R "$DIST/server-$RID" "$TARGET/server"
if [ "$SLIM" = 1 ]; then
  # DotPad compiles in-process with Roslyn / FCS, so MSBuild, templates and other packs are optional.
  rm -rf "$TARGET/dotnet/sdk" "$TARGET/dotnet/templates" "$TARGET/dotnet/sdk-manifests" "$TARGET/dotnet/metadata"
  find "$TARGET/dotnet/packs" -mindepth 1 -maxdepth 1 ! -name 'Microsoft.NETCore.App.Ref' -exec rm -rf {} +
fi

if [ "$OS" = linux ]; then
  OUT="$DIST/DotPad-linux-$ARCH.tar.gz"
  tar -C "$(dirname "$BUNDLE")" -czf "$OUT" --transform "s,^bundle,DotPad," bundle
else
  # Ad-hoc sign the embedded runtime so Gatekeeper lets the app start child processes.
  codesign --force --deep --sign - "$BUNDLE" || true
  OUT="$DIST/DotPad-macos-$ARCH.zip"
  rm -f "$OUT"
  ditto -c -k --keepParent "$BUNDLE" "$OUT"
fi
echo "==> $OUT"
