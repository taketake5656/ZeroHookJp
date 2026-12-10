@echo off
rem Builds the Japanese ZeroHook.exe into out\ja\ (see tools\i18n\Build-Japanese.ps1). Close ZeroHook before building.
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\i18n\Build-Japanese.ps1" %*
echo.
pause
