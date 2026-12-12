@echo off
rem nowfrog Photos launcher: double-click to process the new files in the library root,
rem or drop files/folders on it. It may live inside the library root: it leaves that folder
rem (cd to the state folder) so the root can be renamed at the end of the run, and runs
rem python and pause on one line because cmd re-reads this file by path after each line.
chcp 65001 >nul
set "PYTHONUTF8=1"
set "PY=%LOCALAPPDATA%\nowfrog-photos\venv\Scripts\python.exe"
if not exist "%PY%" (
  echo Ambiente non trovato: esegui prima tools\photos\setup.ps1
  pause
  exit /b 1
)
cd /d "%LOCALAPPDATA%\nowfrog-photos" & "%PY%" -m nfphotos process %* & pause & exit
