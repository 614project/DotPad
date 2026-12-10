# Builds the DotPad desktop app for Windows.
#
#   pwsh scripts/build-desktop.ps1            # without .NET
#   pwsh scripts/build-desktop.ps1 -Offline   # with the whole .NET 11 SDK inside (works offline, Native AOT ready)
#
# Without .NET in the package, the app runs on a .NET 11 installed on the machine, or downloads Microsoft's
# ASP.NET Core runtime into its own data folder on first start (server\dotnet-runtime.json, written here).
#
# Output: dist\DotPad-windows-<arch>.zip
# Requirements: Flutter (on PATH) with the Windows desktop toolchain (Visual Studio C++ workload), and Python 3.
param([switch]$Offline, [string]$Channel = "11.0")
$ErrorActionPreference = "Stop"

$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
$Arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
$Rid = "win-$Arch"
$SdkDir = Join-Path $Root ".dotnet\$Rid"
$Dist = Join-Path $Root "dist"
New-Item -ItemType Directory -Force -Path $Dist | Out-Null

Write-Host "==> .NET SDK $Channel ($Rid)"
if (-not (Test-Path (Join-Path $SdkDir "dotnet.exe"))) {
  New-Item -ItemType Directory -Force -Path (Join-Path $Root ".dotnet") | Out-Null
  $Installer = Join-Path $Root ".dotnet\dotnet-install.ps1"
  Invoke-WebRequest -UseBasicParsing -Uri "https://dot.net/v1/dotnet-install.ps1" -OutFile $Installer
  & $Installer -Channel $Channel -Architecture $Arch -InstallDir $SdkDir -NoPath
}
$env:DOTNET_CLI_TELEMETRY_OPTOUT = "1"; $env:DOTNET_NOLOGO = "1"; $env:DOTNET_ROOT = $SdkDir
$Dotnet = Join-Path $SdkDir "dotnet.exe"

Write-Host "==> DotPad.Server"
$ServerOut = Join-Path $Dist "server-$Rid"
if (Test-Path $ServerOut) { Remove-Item -Recurse -Force $ServerOut }
& $Dotnet publish (Join-Path $Root "server\DotPad.Server\DotPad.Server.csproj") -c Release -r $Rid `
  --self-contained false -p:PublishReadyToRun=true -o $ServerOut
if ($LASTEXITCODE -ne 0) { throw "server publish failed" }

Write-Host "==> Flutter (windows)"
Push-Location (Join-Path $Root "app")
flutter pub get
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "flutter build failed" }
Pop-Location

$Bundle = Join-Path $Root "app\build\windows\$Arch\runner\Release"
Write-Host "==> Embedding the server into $Bundle"
foreach ($d in @("dotnet", "server")) { $p = Join-Path $Bundle $d; if (Test-Path $p) { Remove-Item -Recurse -Force $p } }
Copy-Item -Recurse $ServerOut (Join-Path $Bundle "server")
Get-ChildItem (Join-Path $Bundle "server") -Filter *.pdb | Remove-Item -Force
# The runtime the app downloads when the machine has no .NET 11: the one this SDK builds against.
function Get-RuntimeVersion([string]$Name) {
  $version = $null
  foreach ($line in (& $Dotnet --list-runtimes)) {
    if ($line -match "^$([regex]::Escape($Name)) (11\.\S+)") { $version = $Matches[1] }
  }
  if (-not $version) { throw "no $Name 11 runtime in $SdkDir" }
  $version
}
$Python = if (Get-Command python -ErrorAction SilentlyContinue) { "python" } else { "python3" }
& $Python (Join-Path $Root "scripts\runtime-manifest.py") desktop (Join-Path $Bundle "server\dotnet-runtime.json") `
  --rid $Rid --runtime (Get-RuntimeVersion "Microsoft.NETCore.App") --aspnetcore (Get-RuntimeVersion "Microsoft.AspNetCore.App") `
  --cache (Join-Path $Root ".dotnet\downloads")
if ($LASTEXITCODE -ne 0) { throw "runtime manifest failed" }
if ($Offline) {
  Write-Host "==> Embedding the .NET SDK"
  Copy-Item -Recurse $SdkDir (Join-Path $Bundle "dotnet")
  $Installer = Join-Path $Bundle "dotnet\dotnet-install.ps1"; if (Test-Path $Installer) { Remove-Item -Force $Installer }
}

$Out = Join-Path $Dist "DotPad-windows-$Arch.zip"
if (Test-Path $Out) { Remove-Item -Force $Out }
Compress-Archive -Path (Join-Path $Bundle "*") -DestinationPath $Out
Write-Host "==> $Out"
