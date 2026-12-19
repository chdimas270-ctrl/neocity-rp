// version.dll subset (file version resources; the macOS binary has none, so these fail)
#pragma once
#include <windows.h>
typedef struct tagVS_FIXEDFILEINFO {
	DWORD dwSignature, dwStrucVersion, dwFileVersionMS, dwFileVersionLS, dwProductVersionMS, dwProductVersionLS,
	      dwFileFlagsMask, dwFileFlags, dwFileOS, dwFileType, dwFileSubtype, dwFileDateMS, dwFileDateLS;
} VS_FIXEDFILEINFO;
WINCOMPAT_BEGIN
DWORD WINAPI GetFileVersionInfoSizeA(LPCSTR file, LPDWORD handle);
DWORD WINAPI GetFileVersionInfoSizeW(LPCWSTR file, LPDWORD handle);
BOOL WINAPI GetFileVersionInfoA(LPCSTR file, DWORD handle, DWORD len, LPVOID data);
BOOL WINAPI GetFileVersionInfoW(LPCWSTR file, DWORD handle, DWORD len, LPVOID data);
BOOL WINAPI VerQueryValueA(LPCVOID block, LPCSTR sub, LPVOID *buf, PUINT len);
BOOL WINAPI VerQueryValueW(LPCVOID block, LPCWSTR sub, LPVOID *buf, PUINT len);
WINCOMPAT_END
#define GetFileVersionInfoSize GetFileVersionInfoSizeA
#define GetFileVersionInfo GetFileVersionInfoA
#define VerQueryValue VerQueryValueA
