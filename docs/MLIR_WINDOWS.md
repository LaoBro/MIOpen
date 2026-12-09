# MLIR solvers on Windows (`MIOPEN_USE_MLIR=ON`)

Upstream enables the MLIR convolution solvers through an out-of-tree dependency,
[rocMLIR](https://github.com/ROCm/rocMLIR). ROCm's Windows installers do not ship it,
so a Windows build needs a locally built rocMLIR first. This branch
(`windows/msvc-gfx906-rocm5.7.1`) documents the working combination.

## Prerequisites

| item | value |
| --- | --- |
| rocMLIR fork | `LaoBro/rocMLIR`, branch `win/5.7.1`, tag `win-5.7.1-r1` |
| base | rocMLIR tag `rocm-5.7.1` (commit `711c1dfe4`), LLVM 16.0 |
| MIOpen | 2.20 (`MIOpen_VERSION=2.20.0`) |
| toolchain | MSVC 14.44 (VS 2022 BuildTools, no ATL), CMake with `CMAKE_POLICY_VERSION_MINIMUM=3.5` |
| ROCm | 5.7 |

The rocMLIR revision matters: rocMLIR 2.0 links but fails at runtime with
`MIIR_INVALID_PARAM`, because 2.0 renamed the generator options (`--fil_type` became
`--fil_dtype`) and switched stride/padding to 3-D semantics. Only the 5.7-series
parameter names match what MIOpen 2.20 emits.

## Build order

```bat
rem 1. rocMLIR (once)
call <rocmlir>\win-build\configure.bat <rocmlir>\build
call <rocmlir>\win-build\build.bat     <rocmlir>\build
powershell -File <rocmlir>\win-build\gen-config.ps1 -Build <rocmlir>\build -Pkg <rocmlir>\rocmlir-pkg

rem 2. MIOpen
call <rocmlir>\win-build\miopen-configure.bat <this-repo> <build-dir> <rocmlir>\rocmlir-pkg
call <rocmlir>\win-build\miopen-build.bat <build-dir>
```

Successful configure prints `-- Build with rocMLIR::rockCompiler 1.1.0`. The resulting
`MIOpen.dll` is about 401 MB, against 352 MB with `MIOPEN_USE_MLIR=OFF`.

## Pitfalls

- `-DrocMLIR_DIR` must point at the **generated** package from `gen-config.ps1`, not at a
  `cmake --install` tree. rocMLIR's install path requires `ROCmCMakeBuildTools 0.8`,
  which does not exist on Windows.
- Configure without `-DUNZIPPER=...` fails while unpacking `src/kernels/*.db`.
- Build with `--target MIOpen`. `speedtests` is added unconditionally upstream and does
  not compile under MSVC (`and` / `or` in `test/args.hpp`, C2760).
- Blocks whose device name is not `gfx908`/`gfx90a`/`gfx94*` cannot use the xdlops MLIR
  solvers: `IsXdlopsSupport()` returns false, so on gfx906 only the non-xdlops
  `ConvMlirIgemmFwd/Bwd/WrW` family is live. That matches the Linux perf-db, where every
  gfx906 MLIR entry is from that family.

## Verification

```bat
set MIOPEN_ENABLE_LOGGING=1
set MIOPEN_LOG_LEVEL=3
```

A working build logs `[MIOPEN-MLIR] miirLowerTuningParams status=0 (0=SUCCESS)` when a
MLIR solver is evaluated and the convolution returns correct results. `status=1` means
rocMLIR rejected the build options — check the rocMLIR revision first.

Compile with `-DMIOPEN_MLIR_DEBUG_TRACE` to also dump the full option string handed to
rocMLIR. It is off by default so release builds stay quiet.

Note that `MIOPEN_DEBUG_FIND_ONLY_SOLVER` only reliably forces the forward solver; for
`ConvMlirIgemmBwd/WrW` it can fall through to
`convolutionocl.cpp: No suitable algorithm was found`, even though normal find does route
those shapes to MLIR.
