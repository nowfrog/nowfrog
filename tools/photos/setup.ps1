# nowfrog Photos: one-time setup on the PC.
# Creates the private venv in %LOCALAPPDATA%\nowfrog-photos\venv, installs nfphotos (+ ML extras),
# writes a default config.toml and downloads the face models (YuNet + SFace, opencv_zoo).
# Usage (PowerShell):  powershell -ExecutionPolicy Bypass -File tools\photos\setup.ps1
$ErrorActionPreference = "Stop"
$state = Join-Path $env:LOCALAPPDATA "nowfrog-photos"
$venv = Join-Path $state "venv"
$py = Join-Path $venv "Scripts\python.exe"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

New-Item -ItemType Directory -Force $state | Out-Null

if (-not (Test-Path $py)) {
    $launcher = Get-Command py -ErrorAction SilentlyContinue
    if ($launcher) { & py -3.14 -m venv $venv; if ($LASTEXITCODE -ne 0) { & py -3.12 -m venv $venv } }
    else { & python -m venv $venv }
    if (-not (Test-Path $py)) { throw "venv creation failed" }
}

& $py -m pip install --no-cache-dir --upgrade pip
# CPU-only torch (no NVIDIA GPU on this PC).
& $py -m pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu
if ($LASTEXITCODE -ne 0) { throw "torch install failed" }
& $py -m pip install --no-cache-dir -e "$here[ml,dev]"
if ($LASTEXITCODE -ne 0) { throw "nfphotos install failed" }

$cfg = Join-Path $state "config.toml"
if (-not (Test-Path $cfg)) {
    Set-Content -Encoding utf8 -Path $cfg -Value @('parent = "G:/Il mio Drive/5 - Backups"', 'name_prefix = "Photos Archive"')
    Write-Host "Scritto $cfg (modifica 'parent' se la libreria e' altrove)"
}

& $py -m nfphotos models
if ($LASTEXITCODE -ne 0) { throw "model download failed" }
Write-Host "Pronto. Trascina foto su 'Elabora foto.cmd' oppure fai doppio clic per elaborare i file nuovi nella cartella 'Photos Archive (...)'."
