@echo off
rem nowfrog: import the YouTube watch history from the Google Takeout exports on Drive (see youtube_takeout.md).
rem Double-click it, or schedule it (it is safe to run often: only new exports are read). Extra arguments go to the
rem script, e.g. --dry-run. Without a console (scheduled task) put --no-pause first.
chcp 65001 >nul
set "PYTHONUTF8=1"
set "HERE=%~dp0"
set "PAUSE=pause"
if /i "%~1"=="--no-pause" (set "PAUSE=rem" & shift)
where py >nul 2>nul && (set "PY=py -3") || (set "PY=python")
cd /d "%LOCALAPPDATA%" & %PY% -I -X utf8 "%HERE%youtube_takeout.py" %1 %2 %3 & %PAUSE% & exit /b
