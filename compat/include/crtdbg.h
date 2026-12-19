// MSVC <crtdbg.h>: debug CRT hooks are no-ops
#pragma once
#define _CRTDBG_ALLOC_MEM_DF        0x01
#define _CRTDBG_LEAK_CHECK_DF       0x20
#define _CRTDBG_REPORT_FLAG         (-1)
#define _CRT_WARN   0
#define _CRT_ERROR  1
#define _CRT_ASSERT 2
#define _CRTDBG_MODE_FILE   0x1
#define _CRTDBG_MODE_DEBUG  0x2
#define _CRTDBG_MODE_WNDW   0x4
#define _CrtSetDbgFlag(f)           0
#define _CrtSetReportMode(t, m)     0
#define _CrtSetReportFile(t, f)     ((void *)0)
#define _CrtDumpMemoryLeaks()       0
#define _CrtCheckMemory()           1
#define _ASSERTE(x)                 ((void)0)
#define _ASSERT(x)                  ((void)0)
typedef int (*_CRT_REPORT_HOOK)(int, char *, int *);
#define _CrtSetReportHook(f)        ((_CRT_REPORT_HOOK)0)
#define _CrtSetReportHook2(m, f)    0
