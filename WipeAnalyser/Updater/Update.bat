@echo off
title Wipe Analyser updater
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Update.ps1"
echo.
pause
