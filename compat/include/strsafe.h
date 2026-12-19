// strsafe subset
#pragma once
#include <windows.h>
#include <stdio.h>
#include <stdarg.h>
#define STRSAFE_E_INSUFFICIENT_BUFFER ((HRESULT)0x8007007AL)
static inline HRESULT StringCchCopyA(char *d, size_t n, const char *s) { if (!n) return STRSAFE_E_INSUFFICIENT_BUFFER; size_t l = strlen(s); if (l >= n) { memcpy(d, s, n - 1); d[n - 1] = 0; return STRSAFE_E_INSUFFICIENT_BUFFER; } memcpy(d, s, l + 1); return S_OK; }
static inline HRESULT StringCchCatA(char *d, size_t n, const char *s) { size_t l = strnlen(d, n); return l >= n ? STRSAFE_E_INSUFFICIENT_BUFFER : StringCchCopyA(d + l, n - l, s); }
static inline HRESULT StringCchPrintfA(char *d, size_t n, const char *fmt, ...) { va_list a; va_start(a, fmt); int r = vsnprintf(d, n, fmt, a); va_end(a); return (r < 0 || (size_t)r >= n) ? STRSAFE_E_INSUFFICIENT_BUFFER : S_OK; }
static inline HRESULT StringCchVPrintfA(char *d, size_t n, const char *fmt, va_list a) { int r = vsnprintf(d, n, fmt, a); return (r < 0 || (size_t)r >= n) ? STRSAFE_E_INSUFFICIENT_BUFFER : S_OK; }
#define StringCchCopy StringCchCopyA
#define StringCchCat StringCchCatA
#define StringCchPrintf StringCchPrintfA
#define StringCchVPrintf StringCchVPrintfA
#define StringCbCopy StringCchCopyA
#define StringCbPrintf StringCchPrintfA
