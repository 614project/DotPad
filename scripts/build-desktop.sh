#!/usr/bin/env bash
# Builds the DotPad desktop app for Linux or macOS.
#
#   scripts/build-desktop.sh            # current OS / architecture, without .NET
#   scripts/build-desktop.sh --offline  # with the whole .NET 11 SDK inside (works offline, Native AOT ready)
#
# Without .NET in the package, the app runs on a .NET 11 installed on the machine, or downloads Microsoft's
# ASP.NET Core runtime into its own data folder on first start (server/dotnet-runtime.json, written here).
#
# Output: dist/DotPad-<os>-<arch>.tar.gz (Linux) or dist/DotPad-macos-<arch>.zip (macOS)
# Requirements: Flutter (on PATH), curl and python3. The .NET SDK that builds the server is downloaded automatically.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOTNET_CHANNEL="${DOTNET_CHANNEL:-11.0}"
OFFLINE=0
for arg in "$@"; do
  case "$arg" in
    --offline) OFFLINE=1 ;;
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

echo "==> Embedding the server into $TARGET"
rm -rf "$TARGET/dotnet" "$TARGET/server"
cp -R "$DIST/server-$RID" "$TARGET/server"
rm -f "$TARGET"/server/*.pdb
# The runtime the app downloads when the machine has no .NET 11: the one this SDK builds against.
runtime_version() { "$SDK_DIR/dotnet" --list-runtimes | awk -v n="$1" '$1 == n && $2 ~ /^11\./ { v = $2 } END { print v }'; }
python3 "$ROOT/scripts/runtime-manifest.py" desktop "$TARGET/server/dotnet-runtime.json" --rid "$RID" \
  --runtime "$(runtime_version Microsoft.NETCore.App)" --aspnetcore "$(runtime_version Microsoft.AspNetCore.App)" \
  --cache "$ROOT/.dotnet/downloads"
if [ "$OFFLINE" = 1 ]; then
  echo "==> Embedding the .NET SDK"
  cp -R "$SDK_DIR" "$TARGET/dotnet"
  rm -f "$TARGET/dotnet/dotnet-install.sh"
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
