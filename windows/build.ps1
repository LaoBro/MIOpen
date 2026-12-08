# Build MIOpen 2.20 (ROCm 5.7.1) on Windows with the MSVC host toolchain.
#
#   .\windows\build.ps1                     # prepare + configure + build + install
#   .\windows\build.ps1 -Step configure     # just configure
#   .\windows\build.ps1 -Step build -Jobs 6
#   .\windows\build.ps1 -Fresh              # wipe the build tree first
#
# Builds this repository in place (out-of-tree build directory), so running it
# from a fresh clone is enough:  git clone <fork> && .\windows\build.ps1 -Fresh

[CmdletBinding()]
param(
    [string]$Source = '',
    [string]$BuildDir = '',
    [string]$InstallDir = '',
    [string]$DepsDir = '',
    [string]$RocmRoot = 'C:\Program Files\AMD\ROCm\5.7',
    [string]$Python,
    [int]$Jobs = 8,
    [string]$Tweak = '',
    [ValidateSet('prepare', 'configure', 'build', 'install', 'all')]
    [string]$Step = 'all',
    # Static library instead of the DLL. The upstream test suite needs this: it
    # calls internal C++ symbols that a DLL does not export.
    [switch]$Static,
    # Configure the upstream suite. Without -GoogleTestDir CMake clones GoogleTest
    # from GitHub, which fails on a blocked link.
    [switch]$WithTests,
    [string]$GoogleTestDir = '',
    [switch]$Fresh
)

. "$PSScriptRoot\common.ps1"

$repo = Split-Path $PSScriptRoot -Parent
if (-not $Source) { $Source = $repo }
if (-not $BuildDir) { $BuildDir = Join-Path $repo 'build-out' }
if (-not $InstallDir) { $InstallDir = Join-Path $repo 'build-out\install' }
if (-not $DepsDir) { $DepsDir = Join-Path $repo 'deps' }
$logDir = Join-Path $repo 'build-out\logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

if (-not (Test-Path (Join-Path $Source 'CMakeLists.txt'))) {
    Stop-With "no MIOpen source at $Source (pass -Source <dir>)."
}

$vs = Import-MsvcEnv
$cmake = Find-Tool 'cmake' $vs
$ninja = Find-Tool 'ninja' $vs

# hip-config.cmake shells out to `perl` while probing HIP_PLATFORM, and the
# bunzip2 shim lives in deps\bin. Both have to be on PATH for configure/build.
$perlDir = Join-Path $DepsDir 'perl\bin'
if (-not (Test-Path (Join-Path $perlDir 'perl.exe'))) {
    Stop-With "perl.exe not found under $perlDir. hip-config.cmake needs it; install Strawberry Perl (portable) into $DepsDir\perl, or pass -DepsDir of a tree that has it."
}
$env:PATH = "$perlDir;" + (Join-Path $DepsDir 'bin') + ';' + $env:PATH

Write-Host "    cmake : $cmake"
Write-Host "    ninja : $ninja"
Write-Host "    source: $Source"

# ---------------------------------------------------------------- configure
function Invoke-Configure {
    Write-Step "configure -> $BuildDir"
    if ($Fresh -and (Test-Path $BuildDir)) { Remove-Item $BuildDir -Recurse -Force }

    # Paths are passed with forward slashes so nothing has to survive CMake's
    # command-line quoting twice.
    $prefix = @(
        (Join-Path $DepsDir 'comgr'),
        $RocmRoot,
        (Join-Path $DepsDir 'rocm-cmake-install'),
        (Join-Path $DepsDir 'nlohmann'),   # provides lib/cmake/nlohmann_json
        (Join-Path $DepsDir 'boost_1_84_0'),
        (Join-Path $DepsDir 'half')
    ) -replace '\\', '/'

    $mapFlags = '/MAP:' + ((Join-Path $BuildDir 'MIOpen.map') -replace '\\', '/')

    $cmakeArgs = @(
        '-S', $Source,
        '-B', $BuildDir,
        '-G', 'Ninja',
        '-DCMAKE_BUILD_TYPE=Release',
        '-DCMAKE_CXX_FLAGS=/DWIN32 /D_WINDOWS /W3 /GR /EHsc',
        '-DMIOPEN_BACKEND=HIP',
        "-DUNZIPPER=$((Join-Path $DepsDir 'bin\bunzip2.bat') -replace '\\', '/')",
        "-DCMAKE_PREFIX_PATH=$($prefix -join ';')",
        "-DHALF_INCLUDE_DIR=$((Join-Path $DepsDir 'half') -replace '\\', '/')",
        "-DBOOST_ROOT=$((Join-Path $DepsDir 'boost_1_84_0') -replace '\\', '/')",
        '-DBoost_NO_BOOST_CMAKE=ON',
        '-DBoost_USE_STATIC_LIBS=ON',
        "-DBZIP2_INCLUDE_DIR=$((Join-Path $DepsDir 'bzip2-1.0.8') -replace '\\', '/')",
        "-DBZIP2_LIBRARY=$((Join-Path $DepsDir 'bzip2.lib') -replace '\\', '/')",
        "-DBZIP2_LIBRARY_RELEASE=$((Join-Path $DepsDir 'bzip2.lib') -replace '\\', '/')",
        "-DBZIP2_LIBRARY_DEBUG=$((Join-Path $DepsDir 'bzip2.lib') -replace '\\', '/')",
        '-DMIOPEN_ENABLE_SQLITE=OFF',
        '-DMIOPEN_ENABLE_SQLITE_KERN_CACHE=OFF',
        '-DMIOPEN_USE_COMPOSABLEKERNEL=OFF',
        '-DMIOPEN_USE_MLIR=OFF',
        '-DMIOPEN_USE_MIOPENTENSILE=OFF',
        '-DMIOPEN_USE_MIOPENGEMM=OFF',
        '-DMIOPEN_USE_HIPRTC=ON',
        '-DMIOPEN_USE_COMGR=ON',
        '-DMIOPEN_ENABLE_AI_KERNEL_TUNING=OFF',
        '-DMIOPEN_ENABLE_AI_IMMED_MODE_FALLBACK=OFF',
        '-DMIOPEN_BUILD_TESTS=OFF',
        # The driver is ON by default and its install rule then fails on a
        # missing MIOpenDriver.exe (the driver component does not build with
        # cl.exe). Turning it off keeps `cmake --install` clean.
        '-DMIOPEN_BUILD_DRIVER=OFF',
        "-DCLANG_TIDY_EXE=$((Join-Path $DepsDir 'bin\clang-tidy.exe') -replace '\\', '/')",
        "-DCMAKE_SHARED_LINKER_FLAGS=$mapFlags"
    )
    # A release build must not inherit the local -DMIOPEN_VERSION_TWEAK=spike,
    # which leaks into the user-cache directory name.
    if ($Tweak) { $cmakeArgs += "-DMIOPEN_VERSION_TWEAK=$Tweak" }

    if ($Static) {
        # Internal C++ symbols have to be linkable for the tests; MSVC only
        # exports what carries __declspec(dllexport), so a DLL cannot serve them.
        $cmakeArgs += '-DBUILD_SHARED_LIBS=OFF'
    }
    if ($WithTests) {
        $cmakeArgs += @('-DMIOPEN_BUILD_TESTS=ON', '-DMIOPEN_TEST_WITH_MIOPENDRIVER=OFF',
                        '-DMIOPEN_TEST_GFX906=ON')
        if ($GoogleTestDir) {
            $cmakeArgs += "-DGOOGLETEST_DIR=$($GoogleTestDir -replace '\\', '/')"
        }
    }

    $log = Join-Path $logDir 'configure.log'
    & $cmake @cmakeArgs 2>&1 | Tee-Object -FilePath $log
    if ($LASTEXITCODE -ne 0) { Stop-With "configure failed, see $log" }

    $version = (& $cmake --version | Select-Object -First 1)
    @(
        "source      : $Source",
        "build       : $BuildDir",
        "install     : $InstallDir",
        "cmake       : $version",
        "ninja       : $(& $ninja --version)",
        "MSVC        : $vs",
        "tweak       : $(if ($Tweak) { $Tweak } else { '<empty>' })",
        "configure   : $log",
        "args        : $($cmakeArgs -join ' ')"
    ) | Set-Content (Join-Path $BuildDir 'build-info.txt') -Encoding UTF8
}

# -------------------------------------------------------------------- build
function Invoke-Build {
    Write-Step "build MIOpen (-j $Jobs)"
    if (-not (Test-Path (Join-Path $BuildDir 'build.ninja'))) { Stop-With "no build tree at $BuildDir; run -Step configure first" }
    $log = Join-Path $logDir 'build.log'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $ninja -C $BuildDir -j $Jobs -k 20 MIOpen 2>&1 | Tee-Object -FilePath $log
    $code = $LASTEXITCODE
    $sw.Stop()
    "elapsed: $([int]$sw.Elapsed.TotalMinutes) min, exit code: $code" | Add-Content -Path $log
    if ($code -ne 0) { Stop-With "build failed (exit $code), see $log" }
    Write-Host ("    {0:N1} min" -f $sw.Elapsed.TotalMinutes)
}

# ------------------------------------------------------------------ install
function Invoke-Install {
    Write-Step "install -> $InstallDir"
    $log = Join-Path $logDir 'install.log'
    & $cmake --install $BuildDir --prefix $InstallDir 2>&1 | Tee-Object -FilePath $log
    if ($LASTEXITCODE -ne 0) { Stop-With "install failed, see $log" }

    $dll = Join-Path $InstallDir 'bin\MIOpen.dll'
    if (Test-Path $dll) {
        Write-Host ("    bin\MIOpen.dll  {0:N0} bytes" -f (Get-Item $dll).Length)
    } else {
        Stop-With "install finished but $dll is missing"
    }
    $dbs = Get-ChildItem (Join-Path $InstallDir 'share\miopen\db') -Filter '*.db' -ErrorAction SilentlyContinue
    Write-Host ("    share\miopen\db  {0} .db files, {1:N1} MB" -f $dbs.Count, (($dbs | Measure-Object Length -Sum).Sum / 1MB))
    if ($dbs.Count -eq 0) {
        Write-Host '    (no .db files: the bunzip2 shim did not expand the kernel databases)' -ForegroundColor Yellow
    }
}

# --------------------------------------------------------------------- main
switch ($Step) {
    'prepare' { & (Join-Path $PSScriptRoot 'prepare-deps.ps1') -DepsDir $DepsDir -RocmRoot $RocmRoot -Python $Python; if ($LASTEXITCODE -ne 0) { Stop-With 'dependency preparation failed' } }
    'configure' { Invoke-Configure }
    'build' { Invoke-Build }
    'install' { Invoke-Install }
    'all' {
        & (Join-Path $PSScriptRoot 'prepare-deps.ps1') -DepsDir $DepsDir -RocmRoot $RocmRoot -Python $Python
        if ($LASTEXITCODE -ne 0) { Stop-With 'dependency preparation failed' }
        Invoke-Configure
        Invoke-Build
        Invoke-Install
    }
}
Write-Host 'done.' -ForegroundColor Green
