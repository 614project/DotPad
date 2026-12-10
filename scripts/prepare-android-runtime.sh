#!/usr/bin/env bash
# Prepares what the Android app needs to compile and run C#, F# and VB.NET programs on the device, without a server.
# The .NET runtime itself is not in the APK: the app downloads Microsoft's packages from nuget.org on first start
# and keeps them across app updates (app/lib/platform/runtime_installer.dart).
#
#   scripts/prepare-android-runtime.sh                 # arm64-v8a and x86_64
#   DOTPAD_ANDROID_ABIS=arm64-v8a scripts/prepare-android-runtime.sh
#
# What goes into the APK (app/android/dotnet/out, picked up by app/android/app/build.gradle.kts):
#   jniLibs/<abi>/libdotpadhost.so          native host (`dotnet exec`), built with the NDK from dotnet/dotpadhost.c
#   jniLibs/<abi>/libssl.so, libcrypto.so   OpenSSL built here with the NDK (hashing, TLS): Android has none for apps
#   assets/<abi>/dotnet/<abi>.server.zip    DotPad.Server, unpacked to the app's files directory once per app version
#   assets/<abi>/dotnet/<abi>.runtime.json  what the app downloads, with SHA-256 hashes (scripts/runtime-manifest.py):
#     host/fxr/<v>/                         hostfxr                       Microsoft.NETCore.App.Runtime.linux-bionic-<arch>
#     shared/Microsoft.NETCore.App/<v>/     CoreCLR + base class library  (official .NET build for Android's bionic libc)
#     shared/Microsoft.AspNetCore.App/<v>/  ASP.NET Core (managed)        Microsoft.AspNetCore.App.Runtime.linux-<arch>
#     packs/Microsoft.NETCore.App.Ref/<v>/  reference assemblies          Microsoft.NETCore.App.Ref
#
# Requirements: the .NET 11 SDK (dotnet on PATH), the Android NDK (ANDROID_NDK_HOME, or ANDROID_HOME/ndk/<version>),
# curl, perl and make (OpenSSL build), python3, zip.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ABIS="${DOTPAD_ANDROID_ABIS:-arm64-v8a x86_64}"
OPENSSL_VERSION="${OPENSSL_VERSION:-3.5.4}"
API=24
CACHE="$ROOT/.android-runtime"
OUT="$ROOT/app/android/dotnet/out"

DOTNET="${DOTNET:-dotnet}"
# The runtime the app downloads matches the SDK's runtime (e.g. 11.0.0).
RUNTIME_VERSION="${DOTNET_RUNTIME_VERSION:-$("$DOTNET" --list-runtimes | awk '$1 == "Microsoft.NETCore.App" && $2 ~ /^11\./ { v = $2 } END { print v }')}"
[ -n "$RUNTIME_VERSION" ] || { echo "No .NET 11 runtime found; install the .NET 11 SDK." >&2; exit 1; }

NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [ -z "$NDK" ]; then
  SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
  NDK="$(ls -d "$SDK_ROOT"/ndk/* 2>/dev/null | sort -V | tail -1 || true)"
fi
[ -d "$NDK" ] || { echo "Android NDK not found: set ANDROID_NDK_HOME or install it with sdkmanager \"ndk;<version>\"." >&2; exit 1; }
case "$(uname -s)" in Darwin) HOST_TAG=darwin-x86_64 ;; *) HOST_TAG=linux-x86_64 ;; esac
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"

echo "==> .NET $RUNTIME_VERSION for Android ($ABIS), NDK $(basename "$NDK"), OpenSSL $OPENSSL_VERSION"
mkdir -p "$CACHE" "$OUT"

build_openssl() {
  local abi="$1" target="$2" out="$CACHE/openssl-$OPENSSL_VERSION-$1"
  if [ ! -f "$out/libssl.so" ]; then
    local src="$CACHE/openssl-$OPENSSL_VERSION.tar.gz"
    [ -f "$src" ] || curl -fsSL "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz" -o "$src"
    local work="$CACHE/build-openssl-$abi"
    rm -rf "$work" && mkdir -p "$work" && tar -xzf "$src" -C "$work" --strip-components=1
    (
      cd "$work"
      export ANDROID_NDK_ROOT="$NDK" PATH="$TOOLCHAIN/bin:$PATH"
      ./Configure "$target" -D__ANDROID_API__=$API shared no-tests no-docs no-apps no-module no-engine no-legacy >/dev/null
      make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" build_libs >build.log 2>&1 || { tail -40 build.log; exit 1; }
    )
    mkdir -p "$out"
    # Android builds are unversioned (libssl.so); .NET looks for that name too.
    cp "$work/libssl.so" "$work/libcrypto.so" "$out/"
    "$TOOLCHAIN/bin/llvm-strip" --strip-unneeded "$out"/*.so
    rm -rf "$work"
  fi
  echo "$out"
}

for ABI in $ABIS; do
  case "$ABI" in
    arm64-v8a) ARCH=arm64; CLANG=aarch64-linux-android$API-clang; OSSL=android-arm64 ;;
    x86_64) ARCH=x64; CLANG=x86_64-linux-android$API-clang; OSSL=android-x86_64 ;;
    *) echo "Unsupported ABI $ABI (.NET for Android runs on arm64-v8a and x86_64)." >&2; exit 1 ;;
  esac
  echo "==> $ABI"
  OPENSSL="$(build_openssl "$ABI" "$OSSL")"

  # Native host and OpenSSL: Android runs and loads native code only from the app's native library folder.
  rm -rf "$OUT/jniLibs/$ABI" && mkdir -p "$OUT/jniLibs/$ABI"
  "$TOOLCHAIN/bin/$CLANG" -O2 -fPIE -pie -Wall -s -o "$OUT/jniLibs/$ABI/libdotpadhost.so" \
    "$ROOT/app/android/dotnet/dotpadhost.c" -ldl
  cp "$OPENSSL/libssl.so" "$OPENSSL/libcrypto.so" "$OUT/jniLibs/$ABI/"

  # DotPad.Server: framework-dependent; ReadyToRun code for linux-<arch> runs on the bionic runtime too.
  SERVER="$CACHE/server-linux-$ARCH"
  rm -rf "$SERVER"
  "$DOTNET" publish "$ROOT/server/DotPad.Server/DotPad.Server.csproj" -c Release -r "linux-$ARCH" \
    --self-contained false -p:PublishReadyToRun=true -o "$SERVER" -v quiet -nologo
  rm -f "$SERVER"/*.pdb
  # The bionic runtime has no ICU and no event tracing (CoreLib would call a missing EventSource entry point).
  python3 - "$SERVER/DotPad.Server.runtimeconfig.json" <<'PY'
import json, sys
path = sys.argv[1]
config = json.load(open(path))
props = config["runtimeOptions"].setdefault("configProperties", {})
props["System.Globalization.Invariant"] = True
props["System.Diagnostics.Tracing.EventSource.IsSupported"] = False
json.dump(config, open(path, "w"), indent=2)
PY

  ASSETS="$OUT/assets/$ABI/dotnet"
  rm -rf "$ASSETS" && mkdir -p "$ASSETS"
  (cd "$SERVER" && zip -q -r -9 -X "$ASSETS/$ABI.server.zip" .)
  python3 "$ROOT/scripts/runtime-manifest.py" android "$ASSETS/$ABI.runtime.json" --arch "$ARCH" \
    --runtime "$RUNTIME_VERSION" --cache "$CACHE/downloads"
  echo "    $(du -h "$ASSETS/$ABI.server.zip" | cut -f1) server in the APK"
done
echo "==> $OUT"
