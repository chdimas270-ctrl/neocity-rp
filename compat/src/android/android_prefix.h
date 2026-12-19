// Force-included into every game and compat source for Android (tools/build.py).
#pragma once

#include "wchar_redirect.h"

// Headers whose macros collide with rage's names are read first, then the names are given back (B0 from <asm-generic/termbits-common.h>,
// MAX_INPUT from <linux/limits.h>: both are identifiers in the game's code).
#include <limits.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <termios.h>
#include <time.h>
#undef B0
#undef MAX_INPUT

// Darwin's names for the struct stat fields
#define st_atimespec st_atim
#define st_mtimespec st_mtim
#define st_ctimespec st_ctim
#define st_birthtimespec st_ctim
#define st_birthtime st_ctime

#ifndef CLOCK_UPTIME_RAW
#define CLOCK_UPTIME_RAW CLOCK_MONOTONIC
#ifdef __cplusplus
extern "C++" {
#endif
static inline uint64_t clock_gettime_nsec_np(clockid_t id)
{
	struct timespec ts;
	clock_gettime(id, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}
#ifdef __cplusplus
}
#endif
#endif

// BSD and Darwin names that bionic doesn't have
#include <pthread.h>
#include <stddef.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#define MADV_FREE_REUSABLE MADV_DONTNEED		// buddyallocator.cpp: a freed block's pages go back to the system...
#define MADV_FREE_REUSE MADV_NORMAL				// ...and need no call when the block is used again
#define SO_NOSIGPIPE 0x1022						// p2p.cpp ignores the result; SIGPIPE is ignored process-wide
#ifdef __cplusplus
extern "C++" {
#endif
static inline void *pthread_get_stackaddr_np(pthread_t t)	// the top: stacks grow down from here
{
	pthread_attr_t a;
	void *addr = NULL;
	size_t size = 0;
	if (pthread_getattr_np(t, &a) == 0) { pthread_attr_getstack(&a, &addr, &size); pthread_attr_destroy(&a); }
	return (char *)addr + size;
}
static inline size_t pthread_get_stacksize_np(pthread_t t)
{
	pthread_attr_t a;
	void *addr = NULL;
	size_t size = 0;
	if (pthread_getattr_np(t, &a) == 0) { pthread_attr_getstack(&a, &addr, &size); pthread_attr_destroy(&a); }
	return size;
}
static inline int timingsafe_bcmp(const void *a, const void *b, size_t n)
{
	const unsigned char *x = (const unsigned char *)a, *y = (const unsigned char *)b;
	unsigned char d = 0;
	while (n--) d |= *x++ ^ *y++;
	return d != 0;
}
#ifdef __cplusplus
}
#endif
