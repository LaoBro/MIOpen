// [local patch] Forced-include shim for MSVC host builds of MIOpen.
// Upstream MIOpen only builds with clang, where <sys/types.h> and libstdc++
// leak a number of non-standard names into the global namespace. MSVC's STL
// does not, so provide the few that MIOpen sources actually use.
#pragma once

#if defined(_MSC_VER)

using uint = unsigned int;

// HIP's hip_ext.h uses __attribute__((deprecated(...))), which MSVC has no
// equivalent spelling for. Erase it; deprecation warnings are not worth a
// source-wide patch of the SDK headers.
#ifndef __attribute__
#define __attribute__(x)
#endif

#endif
