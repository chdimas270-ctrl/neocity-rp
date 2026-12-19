// MSVC <process.h>
#pragma once
#include <unistd.h>
#include <stdlib.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
uintptr_t _beginthreadex(void *security, unsigned stack, unsigned (*fn)(void *), void *arg, unsigned flags, unsigned *tid);
void _endthreadex(unsigned code);
uintptr_t _beginthread(void (*fn)(void *), unsigned stack, void *arg);
#ifdef __cplusplus
}
#endif
#define _getpid getpid
#define _exit_compat _exit
#define _P_NOWAIT 1
#define _P_WAIT 0
