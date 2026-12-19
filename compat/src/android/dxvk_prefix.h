// Force-included into every DXVK source for Android (tools/android/build_dxvk.py).
#pragma once

#include "wchar_redirect.h"

#include <stdint.h>
#include <time.h>

#define DLLEXPORT __attribute__((visibility("default")))

// dxmt_etc.cpp (the iOS port's BC -> ETC2/EAC encoders) times itself with Darwin's clock call
#ifndef CLOCK_UPTIME_RAW
#define CLOCK_UPTIME_RAW CLOCK_MONOTONIC
static inline uint64_t clock_gettime_nsec_np(clockid_t id)
{
	struct timespec ts;
	clock_gettime(id, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}
#endif

// compat declares only the A forms of these; the window long values are the same
#define GetWindowLongW GetWindowLongA
#define SetWindowLongW SetWindowLongA
#define DM_INTERLACED 2

#ifdef __cplusplus
// libgtacompat: the ANativeWindow behind the game's HWND (NULL while the app has no surface)
extern "C" struct ANativeWindow *compat_GetANativeWindow(void *hwnd);
#endif
