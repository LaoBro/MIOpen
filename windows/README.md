# Building the MIOpen fork on Windows

Three scripts reproduce the build that `..\patches\` was cut from, plus the
redistributable payload:

| script | what it does |
| --- | --- |
| `prepare-deps.ps1` | generates the three authored build inputs (an `amd_comgr` CMake package, a `clang-tidy` stub, a `bunzip2` shim), then verifies every third-party dependency |
| `build.ps1` | `configure` → `build` → `install`, with MSVC x64 loaded from `vcvars64.bat` |
| `make-release.ps1` | stages and archives the payload documented in `SMOKE.md`, refusing to package any file on the do-not-ship list |

```powershell
# prerequisites: VS 2022 C++ x64 toolset, ROCm 5.7 HIP SDK, CMake+Ninja
# (the ones inside Visual Studio are used automatically), python.exe on PATH.

.\prepare-deps.ps1                 # verify; add -Fetch to download missing deps
.\build.ps1                        # all four steps, -Jobs 8 by default
.\build.ps1 -Step build -Jobs 6    # single step
.\build.ps1 -Fresh                 # wipe build-out\ first

.\build.ps1 -Static -WithTests -GoogleTestDir <gtest tree> -BuildDir build-tests
.\make-release.ps1 -Verify -HipDll <amdhip64.dll>   # -> dist\*.tar.gz
```

Defaults: source is this repository, build `..\build-out`, install
`..\build-out\install`, deps `..\deps`, ROCm `C:\Program Files\AMD\ROCm\5.7`.
Build logs go to the console; `build-out\build-info.txt` records the exact cmake
command line plus tool versions for the produced binary.

`-Static` builds `BUILD_SHARED_LIBS=OFF`, which the upstream test suite needs:
the tests call internal C++ symbols that a DLL does not export. `-WithTests`
adds `MIOPEN_BUILD_TESTS=ON` and passes `-GoogleTestDir` through as
`GOOGLETEST_DIR`, so configure does not try to clone GoogleTest.

`-Tweak` is empty by default. The earlier spike build passed
`-DMIOPEN_VERSION_TWEAK=spike`, which ends up in the user-cache directory name;
a release build must not.

## The three authored inputs

**`amd_comgr` package** — the HIP SDK ships `amd_comgr.lib`/`.dll` but no header
and no CMake package, and MIOpen's `find_package(amd_comgr)` fails without them.
`prepare-deps.ps1` configures `amd_comgr.h.in` from ROCm-CompilerSupport as
interface **2.5** and writes a 20-line imported-target wrapper pointing at the
SDK's `.lib`. This is the weakest link in the whole setup: the header is compiled
against a library built from different source, so ABI agreement is assumed, not
proven.

**`clang-tidy` stub** — upstream's cmake looks for a clang-tidy binary;
`int main(void){return 0;}` is enough to satisfy it.

**`bunzip2` shim** — `CMakeLists.txt` does `find_program(UNZIPPER lbunzip2 bunzip2)`
and calls it as `bunzip2 -k -f <file>.bz2` during install to expand the kernel
databases. The shim takes the same flags and uses Python's `bz2` module with an
absolute interpreter path, so PATH order cannot silently skip the expansion. It
does not handle paths containing spaces.

## Third-party dependencies

`prepare-deps.ps1 -Fetch` downloads and builds the ones marked *fetch*; nothing
else is fetched.

| dep | used for | how it is obtained |
| --- | --- | --- |
| boost 1.84 (headers + static `filesystem`, `vc143-mt-x64`) | MIOpen links `Boost::filesystem` | fetch: `archives.boost.io` tarball, `bootstrap.bat vc143` + `b2 --with-filesystem link=static` |
| bzip2 1.0.8 | reads the `.bz2` kernel databases | fetch: `sourceware.org` tarball, 7 `.c` files compiled into `bzip2.lib` |
| rocm-cmake 5.7.1 | `ROCMInstallTargets`, `ROCMHeaderWrapper` | fetch: GitHub tag tarball, cmake configure + install |
| nlohmann/json 3.11.3 | `nlohmann_json` for the db reader | fetch: two headers from `raw.githubusercontent.com`, plus a stub `nlohmann_jsonConfig.cmake` |
| half 5.7.1 | `HALF_INCLUDE_DIR` | fetch: single header from `ROCm/half` |
| Strawberry Perl (portable) | **required at configure time**: `hip-config.cmake` shells out to `perl` to detect `HIP_PLATFORM` | manual: unzip a portable Strawberry Perl into `deps\perl` |
| python.exe | `bunzip2.bat` | system |

Perl is easy to miss: without it configure dies with `Unexpected HIP_PLATFORM`,
not with "perl not found", because the probe's output is consumed by CMake.
`build.ps1` puts `deps\perl\bin` and `deps\bin` at the front of PATH for exactly
that reason.

## What the build deliberately does not do

- **No tests and no driver by default.** `MIOPEN_BUILD_TESTS=OFF` and
  `MIOPEN_BUILD_DRIVER=OFF`; upstream's CTest suite is opt-in via
  `-Static -WithTests`. `MIOpenDriver.exe` does not exist either way — its
  `test/serialize.hpp` needs a clang-tidy path that cl.exe cannot drive. Runtime
  correctness evidence comes from `smoke.py` (in this directory) and from the
  external Python matrix in `C:\TheRock-probe\spike215\verify-miopen.py`.
- **`MIOPEN_HIP_COMPILER` is not set.** For the HIP backend `CMakeLists.txt` only
  uses it in the OpenCL branch and for the `clang-offload-bundler` lookup, and
  setting it changes nothing here; the old spike cache held a truncated
  `C:/Program` from an unquoted argument, which happened to have the same effect
  (no offload bundler).
- **SQLite, composable_kernel, MLIR, Tensile, MIOpenGemm, AI tuning are off**, as
  in the spike build. `hiprtc` + `comgr` are on, which is what makes the JIT
  path work on gfx906.
- **The db install is not trimmed.** All 28 `.bz2` databases expand to 682 MB in
  the install tree even though gfx906 needs one of them; `make-release.ps1`
  trims it to the three `gfx906_60.*` files (58 MB) when packaging.
