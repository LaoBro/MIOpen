# Shared helpers for the MIOpen-on-Windows build scripts.
# Dot-source this file:  . "$PSScriptRoot\common.ps1"

$ErrorActionPreference = 'Stop'

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }

function Stop-With([string]$Message) {
    Write-Host "ERROR: $Message" -ForegroundColor Red
    exit 2
}

# Import the MSVC x64 environment into this process. Every cl.exe / lib.exe /
# cmake / ninja invocation in this build needs it (the scripts are driven from
# pwsh, so the vcvars64 environment has to be pulled in explicitly).
function Import-MsvcEnv {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) {
        Stop-With 'vswhere.exe not found. Visual Studio 2022 (or Build Tools) with the C++ x64 workload is required.'
    }
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { Stop-With 'No Visual Studio installation with the C++ x64 toolset was found.' }
    $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
    if (-not (Test-Path $vcvars)) { Stop-With "vcvars64.bat not found under $vs" }

    $lines = & cmd.exe /c "`"$vcvars`" >nul 2>&1 && set"
    if ($LASTEXITCODE -ne 0) { Stop-With "vcvars64.bat failed with exit code $LASTEXITCODE" }
    foreach ($line in $lines) {
        if ($line -match '^([^=]+)=(.*)$') {
            Set-Item -Path "env:$($matches[1])" -Value $matches[2] -ErrorAction SilentlyContinue
        }
    }
    return $vs
}

# Prefer the cmake / ninja that ship with Visual Studio so the build does not
# depend on whatever happens to be first on PATH.
function Find-Tool([string]$Name, [string]$VsRoot) {
    $candidates = @(
        (Join-Path $VsRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\$Name.exe"),
        (Join-Path $VsRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\$Name.exe")
    )
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    $onPath = (Get-Command "$Name.exe" -ErrorAction SilentlyContinue).Source
    if ($onPath) { return $onPath }
    Stop-With "$Name.exe not found (looked next to Visual Studio and on PATH)."
}

# Resolve the Python interpreter used by the bunzip2 shim.
function Find-Python([string]$Explicit) {
    if ($Explicit) {
        if (-not (Test-Path $Explicit)) { Stop-With "Python not found at $Explicit" }
        return $Explicit
    }
    # Prefer a normal per-user install over whatever is first on PATH: the
    # interpreter path is baked into deps\bin\bunzip2.bat, and a transient
    # (sandbox / venv) interpreter would leave a dangling hard-coded path.
    foreach ($c in @("$env:LOCALAPPDATA\Programs\Python\Python311\python.exe",
                     "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe",
                     "$env:LOCALAPPDATA\Programs\Python\Python310\python.exe")) {
        if (Test-Path $c) { return $c }
    }
    $onPath = (Get-Command python.exe -ErrorAction SilentlyContinue).Source
    if ($onPath) { return $onPath }
    Stop-With 'python.exe not found. Pass -Python <path>. MIOpen only needs it to decompress the .bz2 kernel databases at configure time.'
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding $false))
}
