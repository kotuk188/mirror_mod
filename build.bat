@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

if "%~1"=="" goto :usage
set "TAG=%~1"
set "MODE="
if /I "%~2"=="--validate-only" set "MODE=-ValidateOnly"

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build.ps1" -TournamentTag "%TAG%" %MODE%
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
  echo.
  echo [ERROR] Build failed with code %RC%.
  echo See the error above and _work\msbuild.log, if created.
  pause
  exit /b %RC%
)
exit /b 0

:usage
echo Usage:
echo   build.bat 12.3a
echo   build.bat 12.3a --validate-only
echo.
echo The normal command builds the enhanced DLL and creates one player-facing ZIP in Output\.
echo --validate-only builds the unmodified Tournament DLL to check the local VC9 toolchain.
pause
exit /b 2
