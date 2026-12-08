# MIOpen 2.20.0 (ROCm 5.7.1) — Windows / MSVC host port

Minimal patch set that makes upstream **MIOpen 2.20.0** (the code shipped in the
`rocm-5.7.1` tag, tarball `miopen-5.7.1.tar.gz`) build and run on Windows with
MSVC as the host compiler, serving a HIP build of **PyTorch 2.15.0** on
**gfx906 / Radeon Pro VII** (HIP runtime pinned to the 5.7 SDK).

Nothing here is AMD-endorsed; it is a local port kept as a rebasable series so it
can track upstream instead of drifting as a forked tree.

## Quick start

```powershell
git clone <this-fork> miopen && cd miopen
.\windows\build.ps1 -Fresh          # prepare + configure + build + install
```

Install prefix defaults to `build-out\install`; deps are expected under `deps\`
(`.\windows\prepare-deps.ps1 -Fetch` builds most of them). See
[windows/README.md](windows/README.md) for the dependency table, the three
authored build inputs, and what the build deliberately skips.

## Base

| item | value |
| --- | --- |
| branch | `windows/msvc-gfx906-rocm5.7.1` |
| base | the `rocm-5.7.1` tag — deliberately **not** upstream `develop`/latest |
| upstream | `rocm-5.7.1` tag, MIOpen 2.20.0 |
| baseline commit | `5f7f367` — verbatim tarball content, 6001 files |
| port commits | 9 (`5f7f367..24eef43`) — the commits are the series, nothing is shipped as a separate patch file |
| line endings | clone with `--no-checkout` and set `core.autocrlf false` before the first checkout, otherwise the patch files themselves come out CRLF and stop applying |
| scaffolding commits | on top of `24eef43`: `windows\` scripts + `SMOKE.md` + this file + `.gitignore` |
| touched | 11 modified files + 1 new header + 1 new `.gitignore` |
| toolchain validated | clang 17 (ROCm 5.7) for device code, MSVC 19.44 host, CMake/Ninja |
| runtime validated | Windows 10 19045, driver 31.0.21924.61, torch 2.15.0 |

## The series

| # | patch | why it is needed |
| --- | --- | --- |
| 0001 | `cmake: allow a MSVC host build on Windows` | `hip::device` carries clang-only options (`-x hip`, `--hip-link`, `--offload-arch=`) that `cl.exe`/`link.exe` reject. Strip them (twice — `find_package(rocblas)` re-includes `hip-config.cmake` and re-adds them), force-include the headers MSVC does not get transitively, map `__PRETTY_FUNCTION__` to `__FUNCSIG__`, empty `HIP_COMPILER_FLAGS`, allow `MIOPEN_USE_HIPRTC` without COMGR headers, `MIOPEN_BUILD_TESTS` option. |
| 0002 | `msvc: C++ portability fixes` | new `msvc_compat.hpp` (`uint`, `__attribute__`); `typeid().name()` is a raw `char*` on MSVC; `unsigned long` is 32-bit under LLP64 (`SerializationMetadata`); empty `MIOPEN_VERSION_TWEAK` breaks `MIOPEN_STRINGIZE`; `std::min(unsigned long, size_t)` mismatches. |
| 0003 | `write code objects in binary mode` | `fopen(..., "w")` in text mode doubles every `0x0A`, corrupting the hsaco (observed `e_shentsize` becoming `0x4000`). No-op on Linux. |
| 0004 | `hipoc: load code objects from memory instead of a temp file` | With `MIOPEN_WORKAROUND_ISSUE_1359=1` the Windows driver keeps the temp file mapped, `remove_all` throws inside a `noexcept` destructor, process dies with `0xC0000409`. Use `hipModuleLoadData` with the in-memory blob. |
| 0005 | `enable the gcn asm solver on Windows` | Solver was gated on `__linux__` only; the Windows SDK ships clang, so it works. `CleanupPath()` must not rewrite `\` to `_` on Windows. |
| 0006 | `link the hiprtc import library explicitly` | On Windows `hiprtc0507.dll` is a separate module; nothing on the link line pulls it in, so `MIOPEN_USE_HIPRTC` fails at link time. |
| 0007 | `ignore kernel databases generated into the source tree` | The db step writes `src/kernels/*.db` and `*.fdb.txt` into the source tree; these are build outputs, 682 MB in the install tree. |
| 0008 | `src: export the find2.0 API and make nlohmann_json visible to consumers` | 18 find2.0/problem/solution declarations in `miopen.h` lack `MIOPEN_EXPORT` (Linux exports them by default visibility, MSVC does not, so `miopenFindSolutions` is a link error for every consumer). `src/CMakeLists.txt` links nlohmann_json `PRIVATE` although `miopen/convolution.hpp` is a public header that includes `<nlohmann/json_fwd.hpp>` — invisible on Linux where nlohmann lives in `/usr/include`, fatal with a prefix install. |
| 0009 | `tests: build and run the upstream suite with MSVC` | `include(GoogleTest)` resolves case-insensitively to `cmake/googletest.cmake`, so `gtest_discover_tests` is undefined; 109 test files use the `and`/`or`/`not` alternative tokens that MSVC only defines via `iso646.h`; the conv tests need `/bigobj`; ctest's wine `.cmd` wrapper breaks native runs. Plus a `size_t`/`unsigned long` narrowing, and `test_drive` now prints `what()` because MSVC's terminate handler prints nothing. |

## Applying the series to your own tree

The nine port commits are the only ones that touch upstream sources, so they can
be exported on their own and replayed onto a stock MIOpen tree. They are not
checked in — the branch is the series, and a copy of the diffs in the repository
would silently go stale on the next rebase. Export them when you need them:

```powershell
git format-patch -o ..\patches 5f7f367..24eef43     # produces 0001..0009
git clone https://github.com/ROCm/MIOpen.git stock
cd stock && git checkout rocm-5.7.1
git am --keep-cr ..\patches\*.patch
```

`--keep-cr` is optional (the series is LF-only); git prints "trailing whitespace"
warnings for four `set_property(TARGET hip::device APPEND PROPERTY ` lines in
`cmake/hip-config.cmake` that were merely re-indented — the trailing space is
upstream's, the warnings are cosmetic.

One trap, measured: Git for Windows sets `core.autocrlf=true` in
`C:\Program Files\Git\etc\gitconfig`, so a plain clone rewrites line endings on
checkout — including any `.patch` file it produces — and `git am` then fails with
`patch does not apply`. `git clone -c core.autocrlf=false` does not help; that
setting lands after the first checkout. Instead:

```powershell
git clone --no-checkout https://github.com/LaoBro/MIOpen.git miopen
cd miopen
git config core.autocrlf false
git checkout
```

## Verification performed

* Baseline `5f7f367` == the 5.7.1 tarball, byte for byte (6001 files).
* Fresh clone → `git reset --hard 5f7f367` → `git am` all 9 patches → exit 0, and
  the resulting tree hash is **identical** to the port tip
  (`f28f0853165efdc2d0749d770530d546ba920d51`). So the series is lossless: no
  change exists only in the working tree.
* The binary produced from this tree (`D:\TheRock-probe\miopen-install-3`) is the one
  exercised by `verify-miopen.py` (15 conv variants), `resnet18_bench.py`,
  `mobilenet_bench.py` and the upstream CTest subset — see §13 and §14.9 of
  `C:\TheRock\gfx906-windows.md`.
* History was rewritten once, before publishing, to attribute the commits to the
  maintainer account. Trees are untouched: the port tree is still
  `f28f0853165efdc2d0749d770530d546ba920d51`, and the series was re-exported from
  the rewritten commits and replayed again to that hash. Only commit hashes (and
  the `From:` lines in the exported patches) changed.

## State of the binary vs. this source

The DLL shipped by the 2026-12-07 spike build still contains the
`MIOPEN_SPIKE_TRACE` debug prints and was configured with
`-DMIOPEN_VERSION_TWEAK=spike`. Both are inert (the prints need
`MIOPEN_SPIKE_TRACE` to be set; the tweak only changes the user-cache directory
name), but a release build must be regenerated from this tree. That has since
been done — see below.

## Building it

`windows\` holds the two scripts that turn this tree into a DLL; see
[windows/README.md](windows/README.md) for the dependency table and the
deliberate omissions.

```powershell
.\windows\prepare-deps.ps1              # authored inputs + dependency check
.\windows\build.ps1 -Fresh -Jobs 8      # configure + build + install
python .\windows\smoke.py --prefix .\build-out\install   # see windows\SMOKE.md
```

A clean run from a clone of this branch produced `D:\TheRock-probe\miopen-install-3`:
`bin\MIOpen.dll` 369,245,696 B, 199 exported symbols (189 before patch 0008, +10
with the find2.0 entry points), import table unchanged (`hiprtc0507` /
`amd_comgr` / `rocblas` / `amdhip64` + MSVC CRT), `share\miopen\db` 23 files /
682 MB. 402 ninja targets, 0 errors, configure 41 s + compile ~10 min. The
user-cache file written on first run is named
`gfx906_60.HIP.2_20_0_<sha>.ufdb.txt`, where `<sha>` is the short hash of the
source tree's HEAD — the binary can be tied back to the commit it was built
from. The DLL contains zero occurrences of `MIOPEN_SPIKE_TRACE` / `[spike]`, and
`windows\smoke.py` passes all three levels against it (fwd 1.34e-05, dx 5.25e-06,
dW 1.64e-04); torch's ResNet18 lands at 42.8 ms/iter train and 10.3 ms/iter
infer on the same DLL.

`windows\prepare-deps.ps1 -Fetch` was exercised from an empty directory: the
`amd_comgr` package, `bzip2.lib`, `rocm-cmake`, `nlohmann/json` and `half` were
all downloaded and built. The boost tarball (145 MB) could not be pulled here —
`archives.boost.io` delivered 1.7 MB in 60 s, so ~85 min for the file — and boost
is the one dependency that has to be supplied by hand on a slow link.

## Making the release payload

`windows\make-release.ps1` turns an install tree into the tar documented in
`windows\SMOKE.md`, and enforces the exclusion list instead of only listing it:

```powershell
.\windows\make-release.ps1 -InstallDir D:\TheRock-probe\miopen-install-3 -Verify -HipDll <amdhip64.dll>
```

It copies `bin\MIOpen.dll`, `lib\MIOpen.lib`, `lib\cmake\miopen\*`,
`include\miopen\*.h` and the trimmed `gfx906_60.*` database, generates
`VERSION.txt` (version, branch, commit, build date, DLL size / sha256 / export
count) and `LICENSE.txt`, then archives and reads the archive back entry by
entry. Any of `amdhip64.dll`, the HIP SDK dlls, the VC++ runtime, `.ufdb.txt`
files, `install_precompiled_kernels.sh` or `MIOpenDriver.exe` in the payload is
a hard error.

Measured here: 410.5 MB staged → `miopen-windows-gfx906-rocm5.7.1.tar.gz`,
50.2 MB, 16 entries. `-Verify` ran `smoke.py` L0/L1 against the staged tree, and
a second run against the unpacked archive produced the same result; the DLL
inside it is byte-identical (sha256 `f7c5ae71…`) to the one torch loaded for the
ResNet18 numbers above. `-DbSet gfx906|all` widens the database, `-Format zip`
swaps the container.

## Running the upstream tests

The suite cannot link against `MIOpen.dll`: the tests use internal C++ symbols
(`miopen::ExpandUser`, `miopen::debug::*`, the `gpu_ref_convolution_*` helpers)
that a DLL does not export, because upstream relies on ELF default visibility.
Build a static library for testing instead:

```powershell
.\windows\build.ps1 -Static -WithTests -GoogleTestDir <gtest tree> -BuildDir build-tests
cd build-tests
ctest -R "^test_(conv2d|conv3d|bn_spatial_test|pooling2d|soft_max)$" --output-on-failure
```

`-Static` is `-DBUILD_SHARED_LIBS=OFF`; `-WithTests` adds `MIOPEN_BUILD_TESTS=ON`
and `-GoogleTestDir` becomes `-DGOOGLETEST_DIR`, without which CMake clones
GoogleTest from GitHub. Verified by configuring into a throwaway tree:
`BUILD_SHARED_LIBS:BOOL=OFF`, `MIOPEN_BUILD_TESTS:BOOL=ON`, static target
`lib/MIOpen.lib`, and `test_conv2d` / `test_conv3d` present.

Environment for a run: `PATH` with the HIP SDK `bin` and the directory holding
`amdhip64.dll`, `MIOPEN_SYSTEM_DB_PATH` pointing at `share\miopen\db`, and a
**fresh** `MIOPEN_USER_DB_PATH`. Without the two db variables every conv aborts
at `db_path.cpp:62` with `miopenStatusNotImplemented`.

Result on this machine: 9 of 10 selected tests pass; `test_bn_3d_spatial_test` is
disabled by upstream's own `SKIP_TESTS` list. `test_conv2d` picks
`ConvBinWinogradRxS` for its default config and reports `Max diff: 0`. A default
run is ~2 s per test, because each argument source yields a single value.

`-Static` is not the shipped artifact — it exists so the tests can reach the
internals, and it produces 350 MB executables because the kernel database is
linked in.

### The `--all` sweep

`--all` sets `full_set`, so every argument source returns its whole list and
`run_data` walks the cartesian product. On this machine that splits the suite
into two very different halves:

| test | configs | checks (fwd/dx/dW) | time | max abs diff | max rel err | result |
| --- | --- | --- | --- | --- | --- | --- |
| `test_conv2d --all --limit 2` | 768 | 2304 | 57 s | 0.0232 | 3.9e-7 | pass, 18 kernels |
| `test_conv3d --all --limit 2` | 704 | 2112 | 70 s | 0 | 0 | pass, 8 kernels |
| `test_pooling2d --dataset 1 --all --limit 0` | 216 pairs | 432 | 78 s | 0 | 0 | pass, 4 index types × 3 modes |
| `test_activation --all --limit 2` | 395 done | — | 10 min | — | 1.2e-6 | stopped, no failure |
| `test_soft_max --all --limit 2` | 191 done | — | 13 min | — | 5.6e-4 | stopped, no failure |
| `test_bn_peract_test --all --limit 2` | 217 done | — | 2.5 min | — | — | stopped, no failure |

The conv tests are bounded: their dimension tables are curated and small, so
`--limit 2` caps every axis and the product stays in the hundreds. The largest
deviations are all in **backward weights** through `ConvWinograd3x3MultipassWrW`
and `fft` (abs 0.023 on values ~816…2870, rel 3.9e-7) — Winograd's normal
numerics, not a Windows artefact.

Everything else is not bounded by `--limit`: `activation`, `soft_max`,
`bn_*` and `pooling2d`'s default dataset draw their inputs from
`network_data.hpp::get_inputs()`, i.e. every layer shape of AlexNet/VGG/ResNet/
Inception, up to `16×3072×3072` (1.5e8 elements), crossed with the parameter
matrix. The cost is dominated by the CPU reference, not the GPU. `pooling2d`'s
default dataset never finished: `{1,19,1024,2048}` and `{1,16,4096,4096}` cost
minutes of CPU reduction apiece, and 13 minutes in (2000 s CPU) not one shape
had cleared. Upstream runs these in nightly CI, not on every PR.

So: use `test_conv2d --all --limit 2`, `test_conv3d --all --limit 2` and
`test_pooling2d --dataset 1 --all --limit 0` as the pre-release gate — three
minutes, 4848 checks — and leave the network-shape sweeps for an overnight run.

## Still missing before this can be published as a fork

1. ~~**Reproducible build**~~ — done: `windows\prepare-deps.ps1` + `windows\build.ps1`
   rebuild this DLL from the port alone (see above). What is still
   outside the tree is the boost tarball on a slow link and the ROCm 5.7 SDK
   itself.
2. ~~**Debug leftovers**~~ — done: the rebuilt DLL contains 0 occurrences of
   `MIOPEN_SPIKE_TRACE` / `[spike]`, so binary and source now agree.
3. **`MIOpenDriver.exe`** — the driver component does not build on MSVC
   (`test/serialize.hpp` needs C++20 concepts for its clang-tidy path), so the
   build passes `-DMIOPEN_BUILD_DRIVER=OFF`; upstream's install rule fails
   without that flag.
4. ~~**No tests run**~~ — done: the upstream suite builds and runs against a
   static library (see "Running the upstream tests"); 9 of 10 selected tests pass
   on gfx906, the tenth is disabled upstream. What is not covered is the
   `--all` sweep and the tests that need `MIOpenDriver.exe`.
5. **Redistribution** — `amdhip64.dll` cannot be bundled; the db directory must be
   trimmed to gfx906 (58 MB for `gfx906_60.{db,HIP.fdb.txt,OpenCL.fdb.txt}`,
   measured: a trimmed db still passes the smoke test) instead of 682 MB.
6. **COMGR headers are hand-written** — interface 2.5 against the 5.7
   `amd_comgr.lib`; ABI match is unverified.

## Publishing

This repository is a GitHub fork of `ROCm/MIOpen`, but with **no shared
ancestry**: the baseline commit is the 5.7.1 tarball, so nothing here can be
merged back or fast-forwarded. Upstream is not configured as a remote; the fork
exists to hold one branch, `windows/msvc-gfx906-rocm5.7.1`, that is maintained by
its author only.

### Releases

| tag | asset | contents |
| --- | --- | --- |
| `rocm5.7.1-gfx906-v1` | `miopen-windows-gfx906-rocm5.7.1.tar.gz` | `bin\MIOpen.dll` (369,245,696 B, 199 exports, sha256 `f7c5ae71…`), `lib\MIOpen.lib`, `include\miopen\*`, `lib\cmake\miopen\*`, `share\miopen\db\` with **gfx906 (5 files: the 60-CU `.db` plus 60/64-CU `HIP`/`OpenCL` fdb)**, `LICENSE.txt`, `SMOKE.md`, `VERSION.txt` |

The payload deliberately excludes `amdhip64.dll`, `hiprtc0507.dll`,
`amd_comgr.dll`, `rocblas.dll`, the VC++ runtime and the untrimmed 682 MB
database — the list, and the reasoning, is in `windows\SMOKE.md`. Unpack and run
`python windows\smoke.py --prefix <unpacked> --hip-dll <path>\amdhip64.dll` to
check it against your GPU before wiring it into anything.


```powershell
git gc --aggressive --prune=now      # 6200 loose objects -> one pack
git remote add origin https://github.com/<you>/MIOpen.git
git push -u origin windows/msvc-gfx906-rocm5.7.1
```

Before the first push the objects are loose (`.git` ≈ 220 MB); after `git gc` the
pack is what actually goes over the wire. `.gitattributes` still carries
upstream's `*.kdb.bz2 filter=lfs` rules, but no LFS objects exist here — the
`.kdb.bz2` blobs are plain files of ~130 bytes each, so clones work with or
without git-lfs installed.

## Maintaining it against a newer tag

The branch is a fixed baseline plus nine commits that touch upstream sources plus
a handful of scaffolding commits (`windows\`, this file, the root README pointer);
`git log --oneline` is the count, this file will not keep it. Because the
scaffolding sits above the port, a rebase only has to replay the nine:

1. Fetch the new tag, branch from it, and replay only the nine port commits:
   `git format-patch -o ..\patches 5f7f367..24eef43` then `git am --3way`.
2. Expect the same four hot spots to fight back: `hip::device` flag stripping in
   `CMakeLists.txt` (upstream keeps adding clang-only options), `typeid().name()`
   in `type_name.hpp`, `unsigned long` fields in `solution.hpp`, and
   `MIOPEN_WORKAROUND_ISSUE_1359` in `hipoc_program.cpp`.
3. Drop any patch upstream has adopted — check `git log <newtag> --oneline -- <path>`
   per touched file before replaying.
4. Re-export (`git format-patch -o patches <newbase>..HEAD`), rebuild with
   `windows\build.ps1 -Fresh`, then re-run the smoke matrix before tagging:
   ResNet18 (`resnet18_bench.py`) plus the 15-variant conv matrix
   (`verify-miopen.py`) against a **fresh** `MIOPEN_USER_DB_PATH`, otherwise the
   timings are not comparable.
5. If the port is rebased, the `<sha>` anchor in `windows\README.md` and the
   user-cache suffix (`gfx906_60.HIP.<ver>_<sha>.ufdb.txt`) both change; regenerate
   the numbers rather than editing them by hand.
