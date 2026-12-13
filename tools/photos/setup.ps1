# nowfrog Photos: guided installer for a new PC (Italian, step by step, safe to run again).
# Step 1 (Python >= 3.12: find it, or install it with winget) is done here; steps 2-7 (Node.js, Google Drive
# and the library, Cloudflare login, venv + packages + models, restore from the library, dry run) are done by
# nfphotos.setup_wizard, run by the Python found here. What is already in place is checked and skipped.
# Usage: double-click "Installa nowfrog foto.cmd", or
#   powershell -ExecutionPolicy Bypass -File tools\photos\setup.ps1
# This file is UTF-8 with BOM: Windows PowerShell 5.1 needs the BOM to read the accented Italian text.
$ErrorActionPreference = "Continue"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$OutputEncoding = [System.Text.Encoding]::UTF8
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ok = [char]0x2713
$ko = [char]0x2717

function Get-PyInfo($exe, [string[]]$pre) {
    # Major/minor/executable of one candidate, or $null (missing, Microsoft Store stub, broken install).
    try {
        $out = & $exe @pre -c "import sys; print('%d.%d|%s' % (sys.version_info[0], sys.version_info[1], sys.executable))" 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
        $line = (@($out)[-1]).Trim()
        if ($line -match '^(\d+)\.(\d+)\|(.+)$') {
            return @{ Major = [int]$Matches[1]; Minor = [int]$Matches[2]; Exe = $Matches[3] }
        }
    } catch { }
    return $null
}

function Find-Python {
    $cands = New-Object System.Collections.ArrayList
    if (Get-Command py -ErrorAction SilentlyContinue) {
        foreach ($v in '-3.14', '-3.13', '-3.12', '-3') { [void]$cands.Add(@('py', $v)) }
    }
    foreach ($n in 'python', 'python3') {
        if (Get-Command $n -ErrorAction SilentlyContinue) { [void]$cands.Add(@($n)) }
    }
    foreach ($dir in @((Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles)) {
        if (-not $dir -or -not (Test-Path $dir)) { continue }
        Get-ChildItem -Path $dir -Filter 'Python3*' -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | ForEach-Object {
                $p = Join-Path $_.FullName 'python.exe'
                if (Test-Path $p) { [void]$cands.Add(@($p)) }
            }
    }
    foreach ($c in $cands) {
        $exe = $c[0]
        $pre = @($c | Select-Object -Skip 1)
        $v = Get-PyInfo $exe $pre
        if ($v -and ($v.Major -gt 3 -or ($v.Major -eq 3 -and $v.Minor -ge 12))) { return $v }
    }
    return $null
}

function Update-PathFromRegistry {
    # winget installs update PATH in the registry only: re-read it so this window sees the new program.
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$m;$u;$env:Path"
}

function Test-Yes($answer) {
    return ($answer -eq '' -or $answer -match '^\s*(s|si|sì|y|yes|ok)\s*$')
}

Write-Host "nowfrog foto: installazione guidata."
Write-Host "Cerco Python 3.12 o più recente..."
while ($true) {
    $py = Find-Python
    if ($py) { break }
    Write-Host ""
    Write-Host "-- Passo 1 di 7: Python ------------------------------------------"
    Write-Host "  $ko Python 3.12 o più recente non trovato."
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        $a = Read-Host "  Lo installo ora con winget (Python.Python.3.12)? [S/n]"
        if (Test-Yes $a) {
            & winget install -e --id Python.Python.3.12 --accept-package-agreements --accept-source-agreements
            Update-PathFromRegistry
            continue
        }
    }
    Write-Host "  Scarica Python 3.12 (o più recente) da https://www.python.org/downloads/windows/"
    Write-Host "  e installalo spuntando 'Add python.exe to PATH'. Poi torna qui."
    $a = Read-Host "  Premi Invio per riprovare, oppure scrivi 'esci' per uscire"
    if ($a -match '^\s*(esci|exit|q)\s*$') { exit 1 }
    Update-PathFromRegistry
}

# Steps 2-7: the Python wizard (standard library only, runs before the venv exists).
$env:PYTHONUTF8 = "1"
$env:PYTHONIOENCODING = "utf-8"
Push-Location $here
try {
    & $py.Exe -m nfphotos.setup_wizard
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
exit $code
