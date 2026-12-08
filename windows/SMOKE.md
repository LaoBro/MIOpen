# Smoke test and release checklist

Everything below was run on the machine this port was built on (Radeon Pro VII /
gfx906, Windows 10 19045, driver 31.0.21924.61, ROCm HIP SDK 5.7). Commands are
PowerShell unless marked otherwise.

## What the payload needs at run time

| file | comes from | ship it? |
| --- | --- | --- |
| `MIOpen.dll` | this build (`build-out\install\bin`) | **yes** |
| `lib\MIOpen.lib`, `include\miopen\*.h`, `lib\cmake\miopen\` | this build | yes, for SDK users |
| `share\miopen\db\gfx906_60.*` | this build, trimmed (see below) | yes, 58 MB |
| `hiprtc0507.dll` | `%ROCM%5.7\bin` (HIP SDK) | no — SDK prerequisite |
| `amd_comgr.dll` | `%ROCM%5.7\bin` | no |
| `rocblas.dll` | `%ROCM%5.7\bin` | no |
| `amdhip64.dll` | driver / ROCm HIP runtime package | **no, and it cannot be bundled** |
| `MSVCP140.dll`, `VCRUNTIME140.dll`, `VCRUNTIME140_1.dll` | VC++ redistributable | no |

The one that bites: **the HIP SDK 5.7 `bin` directory does not contain
`amdhip64.dll`** (it ships `hiprtc`, `amd_comgr`, `rocblas`, clang, but the HIP
runtime comes with the driver). MIOpen.dll imports it, so without a working
`amdhip64.dll` on PATH even `miopenGetVersion()` fails to load.

## Environment

```powershell
$prefix = 'D:\miopen'
$env:PATH = "$prefix\bin;C:\Program Files\AMD\ROCm\5.7\bin;<dir of amdhip64.dll>;$env:PATH"
$env:MIOPEN_SYSTEM_DB_PATH = "$prefix\share\miopen\db"
$env:MIOPEN_USER_DB_PATH   = "$env:TEMP\miopen-user-db"   # must be writable
```

Leave `MIOPEN_SYSTEM_DB_PATH` / `MIOPEN_USER_DB_PATH` unset and every conv fails
with `miopenStatusNotImplemented ... "if you passed in a non-contiguous input"`,
which is MIOpen's generic message for "I have no solution", not a layout problem.

## Levels

`windows\smoke.py` is the checked-in harness; each level is independent and the
exit code is non-zero if any requested level fails.

**L0 + L1 — no torch needed** (DLL loads, version answers, device opens):

```powershell
python windows\smoke.py --prefix D:\miopen --hip-dll C:\path\to\amdhip64.dll
```

```
L0  PASS MIOpen 2.20.0
L1  PASS 1 HIP device(s), handle create/destroy ok
SMOKE_PASS
```

**L2 — one conv2d forward + backward against CPU** (needs a torch build; this is
the consumer the port exists for):

```powershell
$env:PYTHONPATH = '<torch tree>'
python windows\smoke.py --prefix D:\miopen --hip-dll C:\path\to\amdhip64.dll --torch
```

```
L0  PASS MIOpen 2.20.0
L1  PASS 1 HIP device(s), handle create/destroy ok
L2  PASS torch 2.15.0+gitb4835f2 on AMD Radeon Pro VII | fwd 1.34e-05 dx 5.25e-06 dW 1.64e-04
SMOKE_PASS
```

Thresholds in the harness: fwd < 5e-5, dx < 1e-3, dW < 1e-2. Measured values sit
1-2 orders below them; anything at 1e-2 means the kernel or the routing is wrong,
not that the GPU is "a bit imprecise".

**L3 — the full matrix** (not shipped; kept in the development notes): 15 conv
variants × {route, forward/dx/dW/db vs CPU, timing vs im2col}, plus ResNet18 and
MobileNetV1 end-to-end. Reference numbers for this build: ResNet18 b32 224
43.2 ms/iter train (3.05× over im2col), 10.2 ms infer (4.9×); 14 of 15 variants on
`miopen_convolution`, `grouped+dilated` on `slow_conv_dilated2d` by torch's own
rule; depthwise and conv3d are the two shapes with no gain.

## Trimming the database

The install tree carries 23 db files / 682 MB because upstream ships tuning data
for every architecture. gfx906 needs three of them:

```powershell
$src = 'D:\miopen\share\miopen\db'
$dst = 'D:\miopen-trim\db'
New-Item -ItemType Directory -Force -Path $dst | Out-Null
Copy-Item "$src\gfx906_60.db","$src\gfx906_60.HIP.fdb.txt","$src\gfx906_60.OpenCL.fdb.txt" $dst
```

| selection | size | smoke |
| --- | --- | --- |
| all 23 files | 682.0 MB | L0-L2 pass |
| `gfx906*` (5 files, includes the 64-CU variants) | 83.5 MB | L0-L2 pass |
| `gfx906_60.*` (3 files, this GPU) | **58.0 MB** | L0-L2 pass |

Verified by point `MIOPEN_SYSTEM_DB_PATH` at each trimmed directory with a fresh
`MIOPEN_USER_DB_PATH`: all three pass with identical numbers, so the 64-CU fdb
files are dead weight on a 60-CU part.

## Release tar layout

```
miopen-windows-gfx906-rocm5.7.1/
  bin/MIOpen.dll
  lib/MIOpen.lib
  lib/cmake/miopen/*
  include/miopen/*.h
  share/miopen/db/gfx906_60.{db,HIP.fdb.txt,OpenCL.fdb.txt}
  LICENSE.txt          (MIT, from upstream)
  SMOKE.md             (this file)
  VERSION.txt          (commit sha of the port + build date)
```

Do not include: `amdhip64.dll`, the SDK dlls, the VC++ runtime, the full db
directory, `bin\install_precompiled_kernels.sh` (Linux leftover), and do not
expect `MIOpenDriver.exe` — the driver component does not build with cl.exe.

## Making the release payload

`windows\make-release.ps1` produces exactly the tree above:

```powershell
.\windows\make-release.ps1 -Verify -HipDll C:\path\to\amdhip64.dll
```

```powershell
.\windows\make-release.ps1 -DbSet gfx906     # also ship the 64-CU db files (83.5 MB)
.\windows\make-release.ps1 -Format zip       # zip instead of tar.gz
```

The do-not-ship list is **enforced, not documented**: if the staged tree or the
finished archive contains any of those files, the script deletes the staging
directory and exits 2. `VERSION.txt` is generated from `include\miopen\version.h`
plus `git rev-parse` (branch, short commit, `-dirty` when the tree is modified),
and the archive is read back entry by entry before the run reports success.

Measured on this build (`-InstallDir D:\TheRock-probe\miopen-install-3`):

```
bin\MIOpen.dll   352.1 MB      lib\cmake\miopen\*.cmake   4 files
include\miopen    4 headers    share\miopen\db\gfx906_60.*  58.0 MB (3 files)
staged 410.5 MB -> miopen-windows-gfx906-rocm5.7.1.tar.gz  50.2 MB, 16 entries
MIOpen.dll 369,245,696 bytes, 199 exports, sha256 f7c5ae71…
```

`-Verify` runs `smoke.py` L0/L1 against the staged tree (a second run of
`smoke.py` on the *unpacked* archive also passes). L2 needs torch and is run
separately — the DLL inside the archive is byte-identical to the one torch
loaded, sha256 `f7c5ae711951c980f0a30cb41dbb7da485a6b262dbe5288065a4dc3dd07f2c83`.

## Triage

| symptom | cause |
| --- | --- |
| `L0 FAIL cannot load MIOpen.dll` | one of the four imports missing from PATH; `amdhip64.dll` is the usual one |
| `L1 FAIL hipGetDeviceCount -> 100` | the `amdhip64.dll` picked up does not match the installed driver; point `--hip-dll` at the one torch uses |
| `L2 FAIL ... miopenStatusNotImplemented` | `MIOPEN_SYSTEM_DB_PATH` / `MIOPEN_USER_DB_PATH` unset or the db directory is empty |
| conv runs but is slow on first call | MIOpen `FindModeNormal`; set `torch.backends.cudnn.benchmark=True` to search and cache, or pre-warm |
| depthwise conv slower than before | expected, gfx906 has no winograd path here; `torch.backends.cudnn.depthwise_kernel = "native"` is 1.7× faster end-to-end on MobileNetV1 |
