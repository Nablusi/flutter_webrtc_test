# Starts the signaling server using Flutter's Dart SDK (no Flutter app hooks).
$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
$serverDir = Join-Path $projectRoot "server"

$dart = Join-Path (Split-Path (Split-Path (Get-Command flutter -ErrorAction Stop).Source)) "dart\bin\dart.exe"
if (-not (Test-Path $dart)) {
    $dart = "dart"
}

Set-Location $serverDir
& $dart pub get
& $dart run bin/signaling_server.dart
