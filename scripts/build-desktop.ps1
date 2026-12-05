# Builds the DotPad desktop app for Windows with the .NET 11 SDK embedded.
#
#   pwsh scripts/build-desktop.ps1          # full SDK
#   pwsh scripts/build-desktop.ps1 -Slim    # only what DotPad needs (runtime + reference packs)
#
# Output: dist\DotPad-windows-<arch>.zip
# Requirements: Flutter (on PATH) with the Windows desktop toolchain (Visual Studio C++ workload).
param([switch]$Slim, [string]$Channel = "11.0")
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
Write-Host "==> Embedding .NET SDK and server into $Bundle"
foreach ($d in @("dotnet", "server")) { $p = Join-Path $Bundle $d; if (Test-Path $p) { Remove-Item -Recurse -Force $p } }
Copy-Item -Recurse $SdkDir (Join-Path $Bundle "dotnet")
Copy-Item -Recurse $ServerOut (Join-Path $Bundle "server")
if ($Slim) {
  foreach ($d in @("sdk", "templates", "sdk-manifests", "metadata")) {
    $p = Join-Path $Bundle "dotnet\$d"; if (Test-Path $p) { Remove-Item -Recurse -Force $p }
  }
  Get-ChildItem (Join-Path $Bundle "dotnet\packs") -Directory |
    Where-Object { $_.Name -ne "Microsoft.NETCore.App.Ref" } | Remove-Item -Recurse -Force
}

$Out = Join-Path $Dist "DotPad-windows-$Arch.zip"
if (Test-Path $Out) { Remove-Item -Force $Out }
Compress-Archive -Path (Join-Path $Bundle "*") -DestinationPath $Out
Write-Host "==> $Out"
