// Win32 subset for the native macOS build of the PC game.
// Types and COM basics come from DXMT's native windows_base.h/unknwn.h, so the game and the
// DXMT dylibs agree on HRESULT, GUID, IUnknown and the D3D11/DXGI headers.
// Functions are implemented in macport/compat/src (libwincompat). The game is built MultiByte,
// so the undecorated names map to the A variants. wchar_t is 16-bit (-fshort-wchar).
#pragma once
#ifndef MACPORT_WINDOWS_H
#define MACPORT_WINDOWS_H

#ifndef STRICT
#define STRICT
#endif

#include "../../external/dxmt/include/native/windows/windows_base.h"
#include "../../external/dxmt/include/native/windows/unknwn.h"
#include <limits.h>
#include <stdarg.h>

#ifdef __cplusplus
#define WINCOMPAT_EXTERN_C extern "C"
#define WINCOMPAT_BEGIN extern "C" {
#define WINCOMPAT_END }
#else
#define WINCOMPAT_EXTERN_C
#define WINCOMPAT_BEGIN
#define WINCOMPAT_END
#endif

#define WINBASEAPI
#define WINGDIAPI
#define WINADVAPI
#define SHSTDAPI_(t) t
#define SHSTDAPI HRESULT
#define WINAPIV
#define APIENTRY
#define CALLBACK
#define NTAPI
#define FAR
#define NEAR
#define far
#define near
#define pascal
#define IN
#define OUT
#define OPTIONAL
#define _In_
#define _In_opt_
#define _Out_
#define _Out_opt_
#define _Inout_
#define _Inout_opt_
#define DECLSPEC_NOINLINE __attribute__((noinline))
#define DECLSPEC_ALIGN(x) __attribute__((aligned(x)))
#define DECLSPEC_NORETURN __attribute__((noreturn))
#define DECLSPEC_IMPORT
#define UNREFERENCED_PARAMETER(P) (void)(P)
#define C_ASSERT(e) typedef char __C_ASSERT__[(e)?1:-1]
#ifndef FORCEINLINE
#define FORCEINLINE __forceinline
#endif
#ifndef D3DAPI
#define D3DAPI WINAPI
#endif

// ---------------------------------------------------------------- types
typedef unsigned char BOOLEAN, *PBOOLEAN;
typedef double DOUBLE;
typedef unsigned char byte;	// rpcndr.h
typedef BYTE *PBYTE, *LPBYTE;
typedef const BYTE *LPCBYTE;
typedef WORD *PWORD, *LPWORD;
typedef DWORD *PDWORD;
typedef BOOL *PBOOL, *LPBOOL;
typedef int *PINT, *LPINT;
typedef UINT *PUINT;
typedef ULONG *PULONG;
typedef LONG *PLONG;
typedef SHORT *PSHORT;
typedef USHORT *PUSHORT;
typedef CHAR *PCHAR, *LPCH, *PCH;
typedef WCHAR *PWCHAR, *LPWCH, *PWCH;
typedef const WCHAR *PCWSTR, *LPCWCH, *PCWCH;
typedef const CHAR *LPCCH, *PCCH;
typedef int64_t LONG64, *PLONG64;
typedef int32_t LONG32, INT32;
typedef uint32_t ULONG32, DWORD32;
typedef uint64_t DWORD64, *PDWORD64, DWORDLONG, *PDWORDLONG;
typedef ULONG_PTR DWORD_PTR, *PDWORD_PTR, SIZE_T_COMPAT, *PULONG_PTR;
typedef SIZE_T *PSIZE_T;
typedef intptr_t SSIZE_T;
typedef LONG_PTR LRESULT;
typedef UINT_PTR WPARAM;
typedef LONG_PTR LPARAM;
typedef WORD ATOM;
typedef DWORD LCID;
typedef WORD LANGID;
typedef LONG NTSTATUS_COMPAT;
typedef void *HGLOBAL, *HLOCAL, *HRSRC, *HICON, *HCURSOR, *HBRUSH, *HMENU, *HFONT, *HBITMAP, *HPEN, *HGDIOBJ,
             *HRGN, *HPALETTE, *HHOOK, *HKL, *HACCEL, *HDESK, *HWINSTA, *HGLRC, *HRAWINPUT, *HDROP, *HTASK,
             *HMETAFILE, *HENHMETAFILE, *HCOLORSPACE, *HDEVNOTIFY, *HPOWERNOTIFY, *HTHEME;
typedef HANDLE *PHANDLE;
typedef HANDLE HFILE_HANDLE;
typedef int HFILE;
typedef HINSTANCE HMODULE_COMPAT;
typedef LONG HRESULT_COMPAT;
typedef DWORD ACCESS_MASK, *PACCESS_MASK;
typedef GUID CLSID, *LPCLSID, *LPGUID, *LPIID;
typedef const GUID *LPCGUID;
typedef const IID *REFIID_PTR;
typedef ULONG_PTR KAFFINITY;
typedef WCHAR OLECHAR, *LPOLESTR, *BSTR;
typedef const WCHAR *LPCOLESTR;
typedef SECURITY_ATTRIBUTES *PSECURITY_ATTRIBUTES, *LPSECURITY_ATTRIBUTES;
typedef DWORD (WINAPI *PTHREAD_START_ROUTINE)(LPVOID);
typedef PTHREAD_START_ROUTINE LPTHREAD_START_ROUTINE;
typedef LRESULT (CALLBACK *WNDPROC)(HWND, UINT, WPARAM, LPARAM);
typedef INT_PTR (CALLBACK *DLGPROC)(HWND, UINT, WPARAM, LPARAM);
typedef LRESULT (CALLBACK *HOOKPROC)(int, WPARAM, LPARAM);
typedef void (CALLBACK *TIMERPROC)(HWND, UINT, UINT_PTR, DWORD);
typedef INT_PTR (WINAPI *FARPROC)();
typedef INT_PTR (WINAPI *PROC)();
typedef BOOL (CALLBACK *MONITORENUMPROC)(HMONITOR, HDC, LPRECT, LPARAM);
typedef BOOL (CALLBACK *WNDENUMPROC)(HWND, LPARAM);
typedef const RECT *LPCRECT;
typedef POINT *PPOINT;
typedef struct POINTS { SHORT x, y; } POINTS, *PPOINTS, *LPPOINTS;
#ifndef _TCHAR_DEFINED
#define _TCHAR_DEFINED
typedef char TCHAR, _TCHAR, *LPTSTR, *PTSTR;    // MultiByte build
typedef const char *LPCTSTR, *PCTSTR;
#endif

typedef union _ULARGE_INTEGER {
	struct { DWORD LowPart; DWORD HighPart; };
	struct { DWORD LowPart; DWORD HighPart; } u;
	ULONGLONG QuadPart;
} ULARGE_INTEGER, *PULARGE_INTEGER;
typedef LARGE_INTEGER *PLARGE_INTEGER;

typedef struct _FILETIME { DWORD dwLowDateTime, dwHighDateTime; } FILETIME, *PFILETIME, *LPFILETIME;
typedef struct _SYSTEMTIME {
	WORD wYear, wMonth, wDayOfWeek, wDay, wHour, wMinute, wSecond, wMilliseconds;
} SYSTEMTIME, *PSYSTEMTIME, *LPSYSTEMTIME;

#define LOBYTE(w)           ((BYTE)(((DWORD_PTR)(w)) & 0xff))
#define HIBYTE(w)           ((BYTE)((((DWORD_PTR)(w)) >> 8) & 0xff))
#define LOWORD(l)           ((WORD)(((DWORD_PTR)(l)) & 0xffff))
#define HIWORD(l)           ((WORD)((((DWORD_PTR)(l)) >> 16) & 0xffff))
#define MAKEWORD(a, b)      ((WORD)(((BYTE)(((DWORD_PTR)(a)) & 0xff)) | ((WORD)((BYTE)(((DWORD_PTR)(b)) & 0xff))) << 8))
#define MAKELONG(a, b)      ((LONG)(((WORD)(((DWORD_PTR)(a)) & 0xffff)) | ((DWORD)((WORD)(((DWORD_PTR)(b)) & 0xffff))) << 16))
#define MAKEWPARAM(l, h)    ((WPARAM)(DWORD)MAKELONG(l, h))
#define MAKELPARAM(l, h)    ((LPARAM)(DWORD)MAKELONG(l, h))
#define MAKELRESULT(l, h)   ((LRESULT)(DWORD)MAKELONG(l, h))
#define GET_X_LPARAM(lp)    ((int)(short)LOWORD(lp))
#define GET_Y_LPARAM(lp)    ((int)(short)HIWORD(lp))
#define MAKEINTRESOURCEA(i) ((LPSTR)((ULONG_PTR)((WORD)(i))))
#define MAKEINTRESOURCEW(i) ((LPWSTR)((ULONG_PTR)((WORD)(i))))
#define MAKEINTRESOURCE     MAKEINTRESOURCEA
#define IS_INTRESOURCE(r)   ((((ULONG_PTR)(r)) >> 16) == 0)
#define MAKELANGID(p, s)    ((((WORD)(s)) << 10) | (WORD)(p))
#define PRIMARYLANGID(l)    ((WORD)(l) & 0x3ff)
#define SUBLANGID(l)        ((WORD)(l) >> 10)
#define TEXT(x)             x
#define __TEXT(x)           x

// min/max macros as in <windef.h> (unless NOMINMAX). libc++ push/pops them around its own headers.
#ifndef NOMINMAX
#ifndef max
#define max(a, b) (((a) > (b)) ? (a) : (b))
#endif
#ifndef min
#define min(a, b) (((a) < (b)) ? (a) : (b))
#endif
#endif

#define CopyMemory(d, s, n)   memcpy((d), (s), (n))
#define MoveMemory(d, s, n)   memmove((d), (s), (n))
#define FillMemory(d, n, f)   memset((d), (f), (n))
#define SecureZeroMemory(d, n) memset((d), 0, (n))

#ifdef __cplusplus
// d3d11.h's D3D11_RECT helpers (D3D11_RECT is RECT)
inline bool operator==(const RECT &l, const RECT &r) { return l.left == r.left && l.top == r.top && l.right == r.right && l.bottom == r.bottom; }
inline bool operator!=(const RECT &l, const RECT &r) { return !(l == r); }
#endif
#ifdef __cplusplus
inline bool IsEqualGUID(const GUID &a, const GUID &b) { return memcmp(&a, &b, sizeof(GUID)) == 0; }
#else
#define IsEqualGUID(a, b) (memcmp(&(a), &(b), sizeof(GUID)) == 0)
#endif
#define IsEqualIID(a, b)   IsEqualGUID(a, b)
#define IsEqualCLSID(a, b) IsEqualGUID(a, b)
#include "wincompat/winerror.h"
#include "wincompat/kernel32.h"
#include "wincompat/user32.h"
#include "wincompat/gdi32.h"
#include "wincompat/advapi32.h"
#include "wincompat/shell32.h"
#include "wincompat/ole32.h"
#include "mmsystem.h"
#include "rpc.h"
#include "winver.h"
#include "imm.h"

#endif // MACPORT_WINDOWS_H
