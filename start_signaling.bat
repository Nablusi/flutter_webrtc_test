@echo off
cd /d "%~dp0server"

REM ============================================================
REM 1) Change the port on the line below (default: 9000)
REM 2) Set the SAME number in lib\config\app_config.dart
REM    -> static const signalingPort = 9000;
REM 3) Hot restart both Flutter apps after changing the app
REM ============================================================
set SIGNALING_PORT=9000

if not "%~1"=="" set SIGNALING_PORT=%~1
if not "%PORT%"=="" set SIGNALING_PORT=%PORT%

echo Starting signaling server on ws://0.0.0.0:%SIGNALING_PORT%
dart pub get
dart run bin/signaling_server.dart %SIGNALING_PORT%
pause
