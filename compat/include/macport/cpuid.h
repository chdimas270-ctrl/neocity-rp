// MSVC __cpuid/__cpuidex on arm64 macOS: an x86-shaped answer for the PC code that inspects the CPU.
// Vendor "AppleARM64  " is neither Intel nor AMD, so vendor-specific min-spec paths are skipped.
// Feature bits advertise exactly what sse2neon translates (SSE..SSE4.2, POPCNT); never AVX/FMA.
// Brand string leaves return machdep.cpu.brand_string (e.g. "Apple M1").
#pragma once
#include <stddef.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif
int sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
#ifdef __cplusplus
}
#endif

static inline void __cpuidex(int info[4], int leaf, int subleaf)
{
	(void)subleaf;
	info[0] = info[1] = info[2] = info[3] = 0;
	switch ((unsigned)leaf)
	{
	case 0:
		info[0] = 7;
		memcpy(&info[1], "Appl", 4);	// EBX, EDX, ECX spell the vendor
		memcpy(&info[3], "eARM", 4);
		memcpy(&info[2], "64  ", 4);
		break;
	case 1:
		info[0] = 0x000006F0;			// family 6, no particular model
		info[1] = 0;
		info[2] = (1 << 0) | (1 << 9) | (1 << 19) | (1 << 20) | (1 << 23);	// SSE3 SSSE3 SSE4.1 SSE4.2 POPCNT
		info[3] = (1 << 0) | (1 << 4) | (1 << 15) | (1 << 23) | (1 << 25) | (1 << 26);	// FPU TSC CMOV MMX SSE SSE2
		break;
	case 0x80000000u:
		info[0] = (int)0x80000004u;
		break;
	case 0x80000002u:
	case 0x80000003u:
	case 0x80000004u:
	{
		char brand[64];
		size_t len = sizeof(brand);
		memset(brand, 0, sizeof(brand));
		if (sysctlbyname("machdep.cpu.brand_string", brand, &len, NULL, 0) != 0)
			strcpy(brand, "Apple Silicon");
		brand[47] = 0;
		memcpy(info, brand + 16 * (leaf - (int)0x80000002u), 16);
		break;
	}
	default:
		break;
	}
}

static inline void __cpuid(int info[4], int leaf)
{
	__cpuidex(info, leaf, 0);
}
