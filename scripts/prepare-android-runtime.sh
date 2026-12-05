#!/usr/bin/env bash
# Prepares the .NET runtime that the Android app runs on the device, so DotPad compiles and runs
# C#, F# and VB.NET programs offline, without a server.
#
#   scripts/prepare-android-runtime.sh                 # arm64-v8a and x86_64
#   DOTPAD_ANDROID_ABIS=arm64-v8a scripts/prepare-android-runtime.sh
#
# What goes into the APK (app/android/dotnet/out, picked up by app/android/app/build.gradle.kts):
#   jniLibs/<abi>/libdotpadhost.so      native host (`dotnet exec`), built with the NDK from dotnet/dotpadhost.c
#   assets/<abi>/dotnet/<abi>.zip       extracted to the app's files directory on first start:
#     host/fxr/<v>/                     hostfxr                        Microsoft.NETCore.App.Runtime.linux-bionic-<arch>
#     shared/Microsoft.NETCore.App/<v>/ CoreCLR + base class library   (official .NET build for Android's bionic libc)
#                                       + libssl.so / libcrypto.so     OpenSSL built here with the NDK (hashing, TLS)
#     shared/Microsoft.AspNetCore.App/<v>/  ASP.NET Core (managed)     Microsoft.AspNetCore.App.Runtime.linux-<arch>
#     packs/Microsoft.NETCore.App.Ref/<v>/  reference assemblies       Microsoft.NETCore.App.Ref
#     server/                           DotPad.Server
#
# Requirements: the .NET 11 SDK (dotnet on PATH), the Android NDK (ANDROID_NDK_HOME, or ANDROID_HOME/ndk/<version>),
# curl, perl and make (OpenSSL build), python3.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ABIS="${DOTPAD_ANDROID_ABIS:-arm64-v8a x86_64}"
OPENSSL_VERSION="${OPENSSL_VERSION:-3.5.4}"
API=24
CACHE="$ROOT/.android-runtime"
OUT="$ROOT/app/android/dotnet/out"

DOTNET="${DOTNET:-dotnet}"
# The runtime shipped to the device matches the SDK's runtime (e.g. 11.0.0).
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
mkdir -p "$CACHE/nuget" "$OUT"

# Downloads and unpacks a NuGet package into $CACHE/nuget/<id>.<version> and prints that path.
nuget() {
  local id version dir
  id="$(echo "$1" | tr '[:upper:]' '[:lower:]')"; version="$2"; dir="$CACHE/nuget/$id.$version"
  if [ ! -d "$dir" ]; then
    curl -fsSL "https://api.nuget.org/v3-flatcontainer/$id/$version/$id.$version.nupkg" -o "$dir.nupkg"
    mkdir -p "$dir" && (cd "$dir" && unzip -q "$dir.nupkg") && rm "$dir.nupkg"
  fi
  echo "$dir"
}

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

REF="$(nuget Microsoft.NETCore.App.Ref "$RUNTIME_VERSION")"

for ABI in $ABIS; do
  case "$ABI" in
    arm64-v8a) ARCH=arm64; CLANG=aarch64-linux-android$API-clang; OSSL=android-arm64 ;;
    x86_64) ARCH=x64; CLANG=x86_64-linux-android$API-clang; OSSL=android-x86_64 ;;
    *) echo "Unsupported ABI $ABI (.NET for Android runs on arm64-v8a and x86_64)." >&2; exit 1 ;;
  esac
  echo "==> $ABI"
  RUNTIME="$(nuget "Microsoft.NETCore.App.Runtime.linux-bionic-$ARCH" "$RUNTIME_VERSION")/runtimes/linux-bionic-$ARCH"
  ASPNET="$(nuget "Microsoft.AspNetCore.App.Runtime.linux-$ARCH" "$RUNTIME_VERSION")/runtimes/linux-$ARCH"
  OPENSSL="$(build_openssl "$ABI" "$OSSL")"

  # Native host.
  mkdir -p "$OUT/jniLibs/$ABI"
  "$TOOLCHAIN/bin/$CLANG" -O2 -fPIE -pie -Wall -s -o "$OUT/jniLibs/$ABI/libdotpadhost.so" \
    "$ROOT/app/android/dotnet/dotpadhost.c" -ldl

  # DotPad.Server: framework-dependent; ReadyToRun code for linux-<arch> runs on the bionic runtime too.
  SERVER="$CACHE/server-linux-$ARCH"
  rm -rf "$SERVER"
  "$DOTNET" publish "$ROOT/server/DotPad.Server/DotPad.Server.csproj" -c Release -r "linux-$ARCH" \
    --self-contained false -p:PublishReadyToRun=true -o "$SERVER" -v quiet -nologo

  STAGE="$CACHE/stage-$ABI"
  rm -rf "$STAGE" && mkdir -p "$STAGE"
  FX="$STAGE/shared/Microsoft.NETCore.App/$RUNTIME_VERSION"
  mkdir -p "$STAGE/host/fxr/$RUNTIME_VERSION" "$FX" "$STAGE/shared/Microsoft.AspNetCore.App/$RUNTIME_VERSION" \
    "$STAGE/packs/Microsoft.NETCore.App.Ref/$RUNTIME_VERSION/ref"
  cp "$RUNTIME/native/libhostfxr.so" "$STAGE/host/fxr/$RUNTIME_VERSION/"
  cp "$RUNTIME"/lib/net*/* "$FX/"
  # Runtime libraries, minus static archives and the debugger components.
  for f in "$RUNTIME"/native/*.so; do
    case "$(basename "$f")" in libhostfxr.so | libmscordaccore.so | libmscordbi.so) ;; *) cp "$f" "$FX/" ;; esac
  done
  cp "$OPENSSL"/*.so "$FX/"
  cp "$ASPNET"/lib/net*/* "$STAGE/shared/Microsoft.AspNetCore.App/$RUNTIME_VERSION/"
  cp -R "$REF/ref/." "$STAGE/packs/Microsoft.NETCore.App.Ref/$RUNTIME_VERSION/ref/"
  cp -R "$SERVER" "$STAGE/server"
  rm -f "$STAGE"/server/*.pdb
  # The bionic runtime has no ICU and no event tracing (CoreLib would call a missing EventSource entry point).
  python3 - "$STAGE/server/DotPad.Server.runtimeconfig.json" <<'PY'
import json, sys
path = sys.argv[1]
config = json.load(open(path))
props = config["runtimeOptions"].setdefault("configProperties", {})
props["System.Globalization.Invariant"] = True
props["System.Diagnostics.Tracing.EventSource.IsSupported"] = False
json.dump(config, open(path, "w"), indent=2)
PY

  # One archive per ABI; the app extracts it once per installed version.
  mkdir -p "$OUT/assets/$ABI/dotnet"
  rm -f "$OUT/assets/$ABI/dotnet/$ABI.zip"
  (cd "$STAGE" && zip -q -r -9 -X "$OUT/assets/$ABI/dotnet/$ABI.zip" .)
  echo "    $(du -h "$OUT/assets/$ABI/dotnet/$ABI.zip" | cut -f1) runtime archive, $(du -sh "$STAGE" | cut -f1) on the device"
done
echo "==> $OUT"
