# Package the built MIOpen into a redistributable Windows payload.
#
#   .\windows\make-release.ps1                    # stage + tar.gz under dist\
#   .\windows\make-release.ps1 -Verify            # also run smoke.py L0/L1 on the staged tree
#   .\windows\make-release.ps1 -DbSet gfx906      # ship the 64-CU fdb files too
#   .\windows\make-release.ps1 -Format zip        # zip instead of tar.gz
#
# The layout is the one SMOKE.md documents; this script only enforces it. What
# it copies, in full:
#
#   bin\MIOpen.dll              lib\MIOpen.lib           lib\cmake\miopen\*
#   include\miopen\*.h          share\miopen\db\<db set>
#   LICENSE.txt                 SMOKE.md                 VERSION.txt
#
# and what it refuses to produce: a tree containing amdhip64.dll, the HIP SDK
# dlls, the VC++ runtime, the untrimmed 682 MB database, or the Linux leftover
# bin\install_precompiled_kernels.sh.

[CmdletBinding()]
param(
    [string]$InstallDir = '',
    [string]$OutDir = '',
    [string]$Name = 'miopen-windows-gfx906-rocm5.7.1',
    [ValidateSet('gfx906_60', 'gfx906', 'all')]
    [string]$DbSet = 'gfx906_60',
    [ValidateSet('tar.gz', 'zip')]
    [string]$Format = 'tar.gz',
    [string]$HipDll = '',
    [string]$Python,
    [switch]$Verify,
    [switch]$DropStaging
)

. "$PSScriptRoot\common.ps1"

$repo = Split-Path $PSScriptRoot -Parent
if (-not $InstallDir) { $InstallDir = Join-Path $repo 'build-out\install' }
if (-not $OutDir) { $OutDir = Join-Path $repo 'dist' }

# ------------------------------------------------------------------- inputs
if (-not (Test-Path (Join-Path $InstallDir 'bin\MIOpen.dll'))) {
    Stop-With "no MIOpen.dll under $InstallDir\bin. Build and install first: .\windows\build.ps1"
}
foreach ($needed in @('lib\MIOpen.lib', 'include\miopen\miopen.h', 'include\miopen\version.h',
                      'share\miopen\db')) {
    if (-not (Test-Path (Join-Path $InstallDir $needed))) {
        Stop-With "$InstallDir is missing $needed; the install tree is incomplete."
    }
}

$dbFilter = switch ($DbSet) {
    'gfx906_60' { 'gfx906_60*' }
    'gfx906'    { 'gfx906*' }
    'all'       { '*' }
}
$dbFiles = @(Get-ChildItem (Join-Path $InstallDir 'share\miopen\db') -Filter $dbFilter -File)
if ($dbFiles.Count -eq 0) {
    Stop-With "no kernel database matched '$dbFilter' under share\miopen\db."
}

$staging = Join-Path $OutDir $Name
Write-Host "    install: $InstallDir"
Write-Host "    staging: $staging"
Write-Host "    db set : $DbSet ($($dbFiles.Count) file(s))"

# -------------------------------------------------------------------- stage
Write-Step "staging the payload"
if (Test-Path $staging) { Remove-Item $staging -Recurse -Force }
New-Item -ItemType Directory -Force -Path $staging | Out-Null

function Copy-Rel([string]$Rel) {
    $src = Join-Path $InstallDir $Rel
    $dst = Join-Path $staging $Rel
    $dir = Split-Path -Parent $dst
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    # Copy the directory itself, not its contents: lib\cmake\miopen has to stay
    # lib\cmake\miopen, because that is where find_package(miopen) looks.
    if (Test-Path $src -PathType Container) {
        if (Test-Path $dst) { Remove-Item $dst -Recurse -Force }
        Copy-Item $src $dst -Recurse -Force
    } else {
        Copy-Item $src $dst -Force
    }
}

Copy-Rel 'bin\MIOpen.dll'
Copy-Rel 'lib\MIOpen.lib'
Copy-Rel 'lib\cmake\miopen'
New-Item -ItemType Directory -Force -Path (Join-Path $staging 'include\miopen') | Out-Null
Copy-Item (Join-Path $InstallDir 'include\miopen\*.h') (Join-Path $staging 'include\miopen') -Force

$dbDir = Join-Path $staging 'share\miopen\db'
New-Item -ItemType Directory -Force -Path $dbDir | Out-Null
$dbFiles | Copy-Item -Destination $dbDir -Force

Copy-Item (Join-Path $repo 'LICENSE.txt') (Join-Path $staging 'LICENSE.txt') -Force
Copy-Item (Join-Path $PSScriptRoot 'SMOKE.md') (Join-Path $staging 'SMOKE.md') -Force

# ------------------------------------------------------------------- verify
# The exclusion list is the part that matters: everything here has burned a
# release before, so a stray copy is a hard error rather than a warning.
Write-Step "checking what must not be in the payload"
$forbidden = @(
    'amdhip64.dll', 'hiprtc*.dll', 'amd_comgr.dll', 'rocblas.dll', 'hipblas.dll',
    'msvcp140*.dll', 'vcruntime140*.dll', 'concrt140.dll',
    'install_precompiled_kernels.sh', 'MIOpenDriver.exe', '*.ufdb.txt'
)
$violations = @()
foreach ($pattern in $forbidden) {
    $violations += @(Get-ChildItem $staging -Recurse -File -Filter $pattern -ErrorAction SilentlyContinue |
                     ForEach-Object { $_.FullName.Substring($staging.Length + 1) })
}
if ($violations.Count -gt 0) {
    Remove-Item $staging -Recurse -Force
    Stop-With ("payload contains files that must not ship: " + ($violations -join ', '))
}

$dll = Get-Item (Join-Path $staging 'bin\MIOpen.dll')
$dllHash = (Get-FileHash $dll.FullName -Algorithm SHA256).Hash.ToLower()

# Export count is the cheapest way to catch "the DLL on disk is not the one we
# think we built": the find2.0 patch moved it from 189 to 199.
$exports = 'n/a'
$dumpbin = Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\*\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" -ErrorAction SilentlyContinue |
           Sort-Object FullName | Select-Object -Last 1
if ($dumpbin) {
    $out = & $dumpbin.FullName /exports $dll.FullName 2>&1
    $exports = @($out | Where-Object { $_ -match '^\s+\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+\S' }).Count
}

# ------------------------------------------------------------------ VERSION
$versionH = Get-Content (Join-Path $InstallDir 'include\miopen\version.h') -Raw
$ver = [ordered]@{}
foreach ($k in 'MAJOR', 'MINOR', 'PATCH') {
    $m = [regex]::Match($versionH, "#define\s+MIOPEN_VERSION_$k\s+(\S+)")
    $ver[$k] = if ($m.Success) { $m.Groups[1].Value } else { '?' }
}
$tweak = [regex]::Match($versionH, '#define\s+MIOPEN_VERSION_TWEAK\s+(\S+)').Groups[1].Value
$miopenVersion = "$($ver.MAJOR).$($ver.MINOR).$($ver.PATCH)"

$git = 'C:\Program Files\Git\cmd\git.exe'
if (-not (Test-Path $git)) { $git = (Get-Command git.exe -ErrorAction SilentlyContinue).Source }
$branch = 'unknown'; $commit = $tweak; $dirty = ''
if ($git) {
    $branch = (& $git -C $repo rev-parse --abbrev-ref HEAD 2>$null)
    $commit = (& $git -C $repo rev-parse --short HEAD 2>$null)
    if ((& $git -C $repo status --porcelain 2>$null)) { $dirty = '-dirty' }
}

$dbSummary = switch ($DbSet) {
    'gfx906_60' { 'gfx906_60 (this GPU, 3 files)' }
    'gfx906'    { 'gfx906 (60 and 64 CU variants, 5 files)' }
    'all'       { 'all architectures (23 files, untrimmed)' }
}

$versionTxt = @"
MIOpen $miopenVersion  (ROCm 5.7.1 source tag)

port branch    $branch
port commit    $commit$dirty
base tarball   5f7f367  (upstream MIOpen 2.20.0 rocm-5.7.1 tarball, verbatim)
build date     $(Get-Date -Format 'yyyy-MM-dd')
target         gfx906 / Radeon Pro VII, 60 CU, Windows 10 19045
toolchain      MSVC 14.44, HIP SDK 5.7

kernel db      $dbSummary
MIOpen.dll     $($dll.Length) bytes
sha256         $dllHash
exports        $exports

Runtime prerequisites (deliberately not bundled, see SMOKE.md):
  amdhip64.dll            comes with the AMD driver / ROCm HIP runtime
  hiprtc0507.dll          HIP SDK 5.7\bin
  amd_comgr.dll           HIP SDK 5.7\bin
  rocblas.dll             HIP SDK 5.7\bin
  MSVCP140/VCRUNTIME140   Microsoft VC++ redistributable
"@
Write-Utf8NoBom (Join-Path $staging 'VERSION.txt') $versionTxt

# ------------------------------------------------------------------ archive
Write-Step "archiving"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$archive = Join-Path $OutDir ("{0}.{1}" -f $Name, $Format)

if ($Format -eq 'zip') {
    if (Test-Path $archive) { Remove-Item $archive -Force }
    Compress-Archive -Path $staging -DestinationPath $archive -CompressionLevel Optimal
} else {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path $tar)) { Stop-With 'tar.exe not found (Windows 10 1803+ has it in System32).' }
    if (Test-Path $archive) { Remove-Item $archive -Force }
    & $tar -czf $archive -C $OutDir $Name
    if ($LASTEXITCODE -ne 0) { Stop-With "tar failed with exit code $LASTEXITCODE" }
}

# Read the archive back rather than trusting the write: this is the file that
# gets uploaded, and a truncated 150 MB tar.gz looks fine until someone unpacks it.
$entries = if ($Format -eq 'zip') {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    $list = $zip.Entries | ForEach-Object { $_.FullName }
    $zip.Dispose()
    $list
} else {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    & $tar -tzf $archive
}
$badEntries = @($entries | Where-Object { $_ -match 'amdhip64\.dll$|hiprtc.*\.dll$|amd_comgr\.dll$|rocblas\.dll$|vcruntime140.*\.dll$|msvcp140.*\.dll$|install_precompiled_kernels\.sh$|\.ufdb\.txt$' })
if ($badEntries.Count -gt 0) { Stop-With ("archive contains excluded files: " + ($badEntries -join ', ')) }

# -------------------------------------------------------------------- smoke
$smokeResult = ''
if ($Verify) {
    Write-Step "smoke test against the staged tree"
    $py = Find-Python $Python
    $smokeArgs = @((Join-Path $PSScriptRoot 'smoke.py'), '--prefix', $staging)
    if ($HipDll) { $smokeArgs += @('--hip-dll', $HipDll) }
    & $py @smokeArgs
    if ($LASTEXITCODE -ne 0) { Stop-With "smoke test failed (exit $LASTEXITCODE); the payload is at $staging" }
    $smokeResult = 'L0/L1 pass'
}

if ($DropStaging) { Remove-Item $staging -Recurse -Force }

# ------------------------------------------------------------------ summary
$all = @(Get-ChildItem $staging -Recurse -File -ErrorAction SilentlyContinue)
$totalMB = if ($all.Count) { [math]::Round((($all | Measure-Object Length -Sum).Sum) / 1MB, 1) } else { 0 }
$archiveMB = [math]::Round((Get-Item $archive).Length / 1MB, 1)

Write-Step 'release payload'
"{0,-42} {1,10} {2,10}" -f 'file', 'size', 'entries' | Write-Host
foreach ($f in $all | Sort-Object FullName) {
    $rel = $f.FullName.Substring($staging.Length + 1)
    if ($rel -like 'share\miopen\db\*' -and $rel -ne 'share\miopen\db\gfx906_60.db') { continue }
    "{0,-42} {1,10} {2,10}" -f $rel, ("{0:N1} MB" -f ($f.Length / 1MB)), '' | Write-Host
}
$dbLabel = 'share\miopen\db\ ({0} files)' -f $dbFiles.Count
$dbMB = ($dbFiles | Measure-Object Length -Sum).Sum / 1MB
"{0,-42} {1,10}" -f $dbLabel, ("{0:N1} MB" -f $dbMB) | Write-Host
Write-Host ''
"MIOpen $miopenVersion  $commit$dirty"
"MIOpen.dll  $($dll.Length) bytes  exports $exports"
"sha256      $dllHash"
"staged      {0:N1} MB" -f $totalMB
"archive     {0}  ({1:N1} MB)" -f $archive, $archiveMB
if ($smokeResult) { "smoke       $smokeResult" }
