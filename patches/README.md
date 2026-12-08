# The Windows port as a patch series

Nine patches against the verbatim `rocm-5.7.1` tarball (commit `5f7f367` in this
repository). They are re-exported with

```powershell
git format-patch -o ..\patches 5f7f367..24eef43
```

Before anything else: Git for Windows ships `core.autocrlf=true` in its system
config, and that rewrites line endings on checkout — including these patch files,
whose diff context is LF. They then fail with `patch does not apply`. Clone
without a checkout and switch it off first:

```powershell
git clone --no-checkout https://github.com/LaoBro/MIOpen.git miopen
cd miopen
git config core.autocrlf false
git checkout          # tree now matches the blobs byte for byte
```

`git clone -c core.autocrlf=false` does **not** work: the setting is written after
the first checkout has already converted the files.

With that in place, applying the series to a clean checkout of the tarball
reproduces the port exactly:

```powershell
git checkout 5f7f367
git am --keep-cr patches\*.patch      # 9 files, exit 0
git rev-parse HEAD^{tree}             # f28f0853165efdc2d0749d770530d546ba920d51
```

That tree hash equals the port tip's tree, so the series is lossless — nothing
exists only in the working tree of this branch. Verified end to end from a fresh
clone of this repository (15 commits, LF tree, `git am` exit 0, tree
`f28f0853`).

| patch | what it fixes |
| --- | --- |
| 0001 | CMake: `msvc` host branch, clang-only flags filtered out |
| 0002 | MSVC C++ portability (`typeid().name()` prefixing, `unsigned long` fields) |
| 0003 | kernel code objects must be written with `fopen(..., "wb")` |
| 0004 | HIP-OCC: load code objects from memory instead of a temp file |
| 0005 | enable the gcn assembly solver on Windows |
| 0006 | link `hiprtc` import library explicitly |
| 0007 | ignore kernel databases generated into the source tree |
| 0008 | export the find2.0 API (`MIOPEN_EXPORT`) and make `nlohmann_json` visible |
| 0009 | build and run the upstream CTest suite with MSVC |

Publishing the branch itself (`windows/msvc-gfx906-rocm5.7.1`) is the primary
route; this directory exists so the port can also be applied to a tree someone
already has, without taking the scaffolding commits. See `WINDOWS-PORT.md` for
the full story and `windows/README.md` for the build.
