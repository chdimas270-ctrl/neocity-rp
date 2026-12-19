// winmm subset (timers; waveOut isn't used by the game)
#pragma once
#include <windows.h>
WINCOMPAT_BEGIN
typedef UINT MMRESULT;
#define TIMERR_NOERROR  0
#define TIMERR_NOCANDO  97
DWORD WINAPI timeGetTime(void);
MMRESULT WINAPI timeBeginPeriod(UINT ms);
MMRESULT WINAPI timeEndPeriod(UINT ms);
typedef struct timecaps_tag { UINT wPeriodMin, wPeriodMax; } TIMECAPS, *LPTIMECAPS;
MMRESULT WINAPI timeGetDevCaps(LPTIMECAPS caps, UINT size);
WINCOMPAT_END
