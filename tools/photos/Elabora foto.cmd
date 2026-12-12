@echo off
rem nowfrog Photos launcher: double-click to process "Da elaborare", or drop files/folders on it.
setlocal
chcp 65001 >nul
set "PYTHONUTF8=1"
set "PY=%LOCALAPPDATA%\nowfrog-photos\venv\Scripts\python.exe"
if not exist "%PY%" (
  echo Ambiente non trovato: esegui prima tools\photos\setup.ps1
  pause
  exit /b 1
)
"%PY%" -m nfphotos process %*
pause
