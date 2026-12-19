// MSVC "secure" CRT (*_s) on macOS, including MSVC's C++ array-template overloads.
// Semantics follow MSVC: on overflow the destination becomes "" and EINVAL/ERANGE is returned,
// except with _TRUNCATE, which truncates and returns STRUNCATE.
#pragma once
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <errno.h>
#include <time.h>
#include <wchar.h>

typedef int errno_t;
typedef size_t rsize_t;
#ifndef _TRUNCATE
#define _TRUNCATE ((size_t)-1)
#endif
#define STRUNCATE 80

#ifdef __cplusplus
extern "C" {
#endif

static inline errno_t strncpy_s(char *dst, size_t dstSize, const char *src, size_t count)
{
	if (!dst || !dstSize) return EINVAL;
	if (!src) { dst[0] = 0; return EINVAL; }
	size_t n = strnlen(src, count == _TRUNCATE ? dstSize : count);
	if (count == _TRUNCATE && n >= dstSize) { memcpy(dst, src, dstSize - 1); dst[dstSize - 1] = 0; return STRUNCATE; }
	if (n >= dstSize) { dst[0] = 0; return ERANGE; }
	memcpy(dst, src, n); dst[n] = 0; return 0;
}
static inline errno_t strcpy_s(char *dst, size_t dstSize, const char *src) { return strncpy_s(dst, dstSize, src, src ? strlen(src) : 0); }
static inline errno_t strcat_s(char *dst, size_t dstSize, const char *src)
{
	if (!dst || !dstSize) return EINVAL;
	size_t l = strnlen(dst, dstSize);
	if (l >= dstSize) { dst[0] = 0; return EINVAL; }
	return strcpy_s(dst + l, dstSize - l, src);
}
static inline errno_t strncat_s(char *dst, size_t dstSize, const char *src, size_t count)
{
	if (!dst || !dstSize) return EINVAL;
	size_t l = strnlen(dst, dstSize);
	if (l >= dstSize) { dst[0] = 0; return EINVAL; }
	return strncpy_s(dst + l, dstSize - l, src, count);
}
static inline int vsprintf_s(char *dst, size_t dstSize, const char *fmt, va_list args)
{
	int r = vsnprintf(dst, dstSize, fmt, args);
	if (r < 0 || (size_t)r >= dstSize) { if (dstSize) dst[0] = 0; return -1; }
	return r;
}
static inline int sprintf_s(char *dst, size_t dstSize, const char *fmt, ...) { va_list a; va_start(a, fmt); int r = vsprintf_s(dst, dstSize, fmt, a); va_end(a); return r; }
static inline int _vsnprintf_s(char *dst, size_t dstSize, size_t count, const char *fmt, va_list args)
{
	size_t lim = (count == _TRUNCATE || count + 1 > dstSize) ? dstSize : count + 1;
	int r = vsnprintf(dst, lim, fmt, args);
	if (r < 0 || (size_t)r >= lim) return count == _TRUNCATE ? -1 : (dst[0] = 0, -1);
	return r;
}
static inline int _snprintf_s(char *dst, size_t dstSize, size_t count, const char *fmt, ...) { va_list a; va_start(a, fmt); int r = _vsnprintf_s(dst, dstSize, count, fmt, a); va_end(a); return r; }
#define vsnprintf_s _vsnprintf_s
static inline errno_t memcpy_s(void *dst, size_t dstSize, const void *src, size_t count) { if (count > dstSize) { if (dst) memset(dst, 0, dstSize); return ERANGE; } memcpy(dst, src, count); return 0; }
static inline errno_t memmove_s(void *dst, size_t dstSize, const void *src, size_t count) { if (count > dstSize) return ERANGE; memmove(dst, src, count); return 0; }
static inline char *strtok_s(char *s, const char *delim, char **ctx) { return strtok_r(s, delim, ctx); }
static inline errno_t fopen_s(FILE **f, const char *name, const char *mode) { *f = fopen(name, mode); return *f ? 0 : errno; }
static inline errno_t localtime_s(struct tm *out, const time_t *t) { return localtime_r(t, out) ? 0 : EINVAL; }
static inline errno_t gmtime_s(struct tm *out, const time_t *t) { return gmtime_r(t, out) ? 0 : EINVAL; }
static inline errno_t _itoa_s(int v, char *dst, size_t dstSize, int radix) { if (radix != 10 && radix != 16) return EINVAL; return snprintf(dst, dstSize, radix == 16 ? "%x" : "%d", v) < (int)dstSize ? 0 : ERANGE; }
static inline errno_t _ui64toa_s(unsigned long long v, char *dst, size_t dstSize, int radix) { return snprintf(dst, dstSize, radix == 16 ? "%llx" : "%llu", v) < (int)dstSize ? 0 : ERANGE; }
static inline errno_t _i64toa_s(long long v, char *dst, size_t dstSize, int radix) { return snprintf(dst, dstSize, radix == 16 ? "%llx" : "%lld", v) < (int)dstSize ? 0 : ERANGE; }
static inline errno_t _strlwr_s(char *s, size_t n) { for (size_t i = 0; i < n && s[i]; i++) s[i] = (char)(s[i] >= 'A' && s[i] <= 'Z' ? s[i] + 32 : s[i]); return 0; }
static inline errno_t _strupr_s(char *s, size_t n) { for (size_t i = 0; i < n && s[i]; i++) s[i] = (char)(s[i] >= 'a' && s[i] <= 'z' ? s[i] - 32 : s[i]); return 0; }
#define _mkgmtime timegm
#define _time64 time
#define _localtime64 localtime
#define _gmtime64 gmtime
#define _mktime64 mktime

// 16-bit wide strings (wchar_t is 2 bytes in this build); wcslen etc. are the compat implementations.
static inline errno_t wcsncpy_s(wchar_t *dst, size_t dstSize, const wchar_t *src, size_t count)
{
	if (!dst || !dstSize) return EINVAL;
	size_t n = 0, lim = count == _TRUNCATE ? dstSize : count;
	while (n < lim && src[n]) n++;
	if (count == _TRUNCATE && n >= dstSize) { memcpy(dst, src, (dstSize - 1) * sizeof(wchar_t)); dst[dstSize - 1] = 0; return STRUNCATE; }
	if (n >= dstSize) { dst[0] = 0; return ERANGE; }
	memcpy(dst, src, n * sizeof(wchar_t)); dst[n] = 0; return 0;
}
static inline errno_t wcscpy_s(wchar_t *dst, size_t dstSize, const wchar_t *src) { return wcsncpy_s(dst, dstSize, src, _TRUNCATE - 1); }
static inline errno_t wcscat_s(wchar_t *dst, size_t dstSize, const wchar_t *src)
{
	size_t l = 0; while (l < dstSize && dst[l]) l++;
	if (l >= dstSize) return EINVAL;
	return wcscpy_s(dst + l, dstSize - l, src);
}

static inline errno_t wcsncat_s(wchar_t *dst, size_t dstSize, const wchar_t *src, size_t count)
{
	size_t l = 0; while (l < dstSize && dst[l]) l++;
	if (l >= dstSize) return EINVAL;
	return wcsncpy_s(dst + l, dstSize - l, src, count);
}
static inline errno_t _itow_s(int v, wchar_t *dst, size_t dstSize, int radix)
{
	char tmp[40];
	if (_itoa_s(v, tmp, sizeof(tmp), radix)) return EINVAL;
	size_t n = strlen(tmp);
	if (n >= dstSize) return ERANGE;
	for (size_t i = 0; i <= n; i++) dst[i] = (wchar_t)(unsigned char)tmp[i];
	return 0;
}
static inline wchar_t *_wcsupr(wchar_t *s) { for (wchar_t *p = s; *p; ++p) if (*p >= L'a' && *p <= L'z') *p = (wchar_t)(*p - 32); return s; }
static inline wchar_t *_wcslwr(wchar_t *s) { for (wchar_t *p = s; *p; ++p) if (*p >= L'A' && *p <= L'Z') *p = (wchar_t)(*p + 32); return s; }
static inline errno_t _wcsupr_s(wchar_t *s, size_t n) { (void)n; _wcsupr(s); return 0; }
static inline errno_t _wcslwr_s(wchar_t *s, size_t n) { (void)n; _wcslwr(s); return 0; }
// UTF-16 path -> UTF-8 fopen (compat/src)
FILE *_wfopen(const wchar_t *name, const wchar_t *mode);
static inline errno_t _wfopen_s(FILE **f, const wchar_t *name, const wchar_t *mode) { *f = _wfopen(name, mode); return *f ? 0 : errno; }


// more MSVC CRT
typedef long long __time64_t;
typedef long __time32_t_unused;
#define sscanf_s sscanf      // every use in the tree converts numbers only (no %s/%c sizes)
static inline int _snscanf(const char *buf, size_t n, const char *fmt, ...)
{
	char *tmp = (char *)__builtin_alloca(n + 1);
	size_t len = strnlen(buf, n);
	memcpy(tmp, buf, len); tmp[len] = 0;
	va_list a; va_start(a, fmt); int r = vsscanf(tmp, fmt, a); va_end(a);
	return r;
}
#define _fseeki64 fseeko
#define _ftelli64 ftello
#define _tzset tzset
#define _set_errno(e) (errno = (e), 0)
static inline errno_t _get_errno(int *e) { *e = errno; return 0; }
static inline errno_t _splitpath_s(const char *path, char *drive, size_t driveSize, char *dir, size_t dirSize,
                                   char *fname, size_t fnameSize, char *ext, size_t extSize)
{
	// No drive letters on macOS; dir keeps its trailing separator like MSVC.
	if (drive && driveSize) drive[0] = 0;
	const char *slash = strrchr(path, '/'), *bslash = strrchr(path, 92 /* backslash */);
	const char *last = slash > bslash ? slash : bslash;
	const char *base = last ? last + 1 : path;
	const char *dot = strrchr(base, '.');
	if (dir && dirSize) { size_t n = (size_t)(base - path); if (n >= dirSize) n = dirSize - 1; memcpy(dir, path, n); dir[n] = 0; }
	size_t fn = dot ? (size_t)(dot - base) : strlen(base);
	if (fname && fnameSize) { if (fn >= fnameSize) fn = fnameSize - 1; memcpy(fname, base, fn); fname[fn] = 0; }
	if (ext && extSize) { strncpy_s(ext, extSize, dot ? dot : "", _TRUNCATE); }
	return 0;
}
static inline void _splitpath(const char *path, char *drive, char *dir, char *fname, char *ext)
{ _splitpath_s(path, drive, drive ? 3 : 0, dir, dir ? 256 : 0, fname, fname ? 256 : 0, ext, ext ? 256 : 0); }
#ifdef __cplusplus	// the SDK poisons the libc wide functions in C when wchar_t is 16-bit
// 16-bit wchar_t (compat/src implements mbstowcs/wcstombs as UTF-8 <-> UTF-16)
static inline errno_t mbstowcs_s(size_t *converted, wchar_t *dst, size_t dstSize, const char *src, size_t count)
{
	size_t lim = count == _TRUNCATE ? dstSize - 1 : (count < dstSize ? count : dstSize - 1);
	size_t n = mbstowcs(dst, src, lim);
	if (n == (size_t)-1) { if (dst && dstSize) dst[0] = 0; if (converted) *converted = 0; return EILSEQ; }
	if (dst) dst[n < dstSize ? n : dstSize - 1] = 0;
	if (converted) *converted = n + 1;
	return 0;
}
static inline errno_t wcstombs_s(size_t *converted, char *dst, size_t dstSize, const wchar_t *src, size_t count)
{
	size_t lim = count == _TRUNCATE ? dstSize - 1 : (count < dstSize ? count : dstSize - 1);
	size_t n = wcstombs(dst, src, lim);
	if (n == (size_t)-1) { if (dst && dstSize) dst[0] = 0; if (converted) *converted = 0; return EILSEQ; }
	if (dst) dst[n < dstSize ? n : dstSize - 1] = 0;
	if (converted) *converted = n + 1;
	return 0;
}
#endif

#ifdef __cplusplus
}

// MSVC's two-argument wcstok (state kept per thread, as in MSVC's CRT)
inline wchar_t *wcstok(wchar_t *s, const wchar_t *delim) { static thread_local wchar_t *ctx; return ::wcstok(s, delim, &ctx); }

// MSVC's template overloads that take the destination size from the array type.
template <size_t N> inline errno_t strcpy_s(char (&dst)[N], const char *src) { return strcpy_s(dst, N, src); }
template <size_t N> inline errno_t strncpy_s(char (&dst)[N], const char *src, size_t count) { return strncpy_s(dst, N, src, count); }
template <size_t N> inline errno_t strcat_s(char (&dst)[N], const char *src) { return strcat_s(dst, N, src); }
template <size_t N> inline errno_t strncat_s(char (&dst)[N], const char *src, size_t count) { return strncat_s(dst, N, src, count); }
template <size_t N> inline int sprintf_s(char (&dst)[N], const char *fmt, ...) { va_list a; va_start(a, fmt); int r = vsprintf_s(dst, N, fmt, a); va_end(a); return r; }
template <size_t N> inline int vsprintf_s(char (&dst)[N], const char *fmt, va_list a) { return vsprintf_s(dst, N, fmt, a); }
template <size_t N> inline int _snprintf_s(char (&dst)[N], size_t count, const char *fmt, ...) { va_list a; va_start(a, fmt); int r = _vsnprintf_s(dst, N, count, fmt, a); va_end(a); return r; }
template <size_t N> inline int _vsnprintf_s(char (&dst)[N], size_t count, const char *fmt, va_list a) { return _vsnprintf_s(dst, N, count, fmt, a); }
template <size_t N> inline errno_t wcscpy_s(wchar_t (&dst)[N], const wchar_t *src) { return wcscpy_s(dst, N, src); }
template <size_t N> inline errno_t wcsncpy_s(wchar_t (&dst)[N], const wchar_t *src, size_t count) { return wcsncpy_s(dst, N, src, count); }
template <size_t N> inline errno_t wcscat_s(wchar_t (&dst)[N], const wchar_t *src) { return wcscat_s(dst, N, src); }
template <size_t N> inline errno_t _itoa_s(int v, char (&dst)[N], int radix) { return _itoa_s(v, dst, N, radix); }
template <size_t N> inline errno_t _itow_s(int v, wchar_t (&dst)[N], int radix) { return _itow_s(v, dst, N, radix); }
template <size_t N> inline errno_t wcsncat_s(wchar_t (&dst)[N], const wchar_t *src, size_t count) { return wcsncat_s(dst, N, src, count); }
#endif
