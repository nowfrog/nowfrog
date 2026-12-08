@echo off
rem Runs SwiftPM on Windows inside the MSVC environment (link.exe, Windows SDK).
rem Usage (from Packages\NowfrogCore): ..\..\scripts\swift-win.cmd test
set "VSDIR="
for /d %%v in ("%ProgramFiles(x86)%\Microsoft Visual Studio\*") do for /d %%e in ("%%v\*") do if exist "%%e\VC\Auxiliary\Build\vcvars64.bat" set "VSDIR=%%e"
for /d %%v in ("%ProgramFiles%\Microsoft Visual Studio\*") do for /d %%e in ("%%v\*") do if exist "%%e\VC\Auxiliary\Build\vcvars64.bat" set "VSDIR=%%e"
if not defined VSDIR (echo MSVC not found & exit /b 1)
call "%VSDIR%\VC\Auxiliary\Build\vcvars64.bat" >nul
set "SDKROOT=%LOCALAPPDATA%\Programs\Swift\Platforms\6.4.3\Windows.platform\Developer\SDKs\Windows.sdk\"
set "PATH=%LOCALAPPDATA%\Programs\Swift\Toolchains\6.4.3+Asserts\usr\bin;%LOCALAPPDATA%\Programs\Swift\Runtimes\6.4.3\usr\bin;%PATH%"
swift %*
