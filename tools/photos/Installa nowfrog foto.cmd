@echo off
rem nowfrog Photos: guided installer for a new PC (Italian, step by step, safe to run again:
rem what is already in place is skipped). Double-click it from tools\photos in the nowfrog project.
chcp 65001 >nul
set "PYTHONUTF8=1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1"
echo.
pause
