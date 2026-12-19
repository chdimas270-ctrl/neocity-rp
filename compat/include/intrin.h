// MSVC <intrin.h> on arm64 macOS: SSE via sse2neon; MS builtins (_Interlocked*, _BitScan*) come from clang -fms-extensions.
#pragma once
#include "sse2neon.h"
#include "macport/cpuid.h"
#include <arm_acle.h>
