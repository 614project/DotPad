#!/usr/bin/env bash
# Runs DotPad.Server with the web client for local development / self-hosting without Docker.
#   scripts/run-server.sh [port]          → http://localhost:<port> (default 8080)
# Requires the .NET 11 SDK (dotnet on PATH) and Flutter.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PORT="${1:-8080}"
(cd "$ROOT/app" && flutter build web --release)
dotnet build "$ROOT/server/DotPad.Server/DotPad.Server.csproj" -c Release
exec dotnet "$ROOT/server/DotPad.Server/bin/Release/net11.0/DotPad.Server.dll" \
  --urls "http://0.0.0.0:$PORT" --web-root "$ROOT/app/build/web"
