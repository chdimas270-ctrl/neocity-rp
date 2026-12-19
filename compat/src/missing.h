// Win32 constants the compat runtime needs that compat/include doesn't define (yet).
#pragma once
#ifndef ERROR_NOT_OWNER
#define ERROR_NOT_OWNER 288
#endif
#ifndef ERROR_TOO_MANY_POSTS
#define ERROR_TOO_MANY_POSTS 298
#endif
#ifndef CONDITION_VARIABLE_LOCKMODE_SHARED
#define CONDITION_VARIABLE_LOCKMODE_SHARED 0x1
#endif
#ifndef FLS_OUT_OF_INDEXES
#define FLS_OUT_OF_INDEXES ((DWORD)0xFFFFFFFF)
#endif
#ifndef STILL_ACTIVE
#define STILL_ACTIVE 259
#endif
#ifndef ERROR_FILENAME_EXCED_RANGE
#define ERROR_FILENAME_EXCED_RANGE 206
#endif
#ifndef ERROR_BUSY
#define ERROR_BUSY 170
#endif
#ifndef ERROR_GEN_FAILURE
#define ERROR_GEN_FAILURE 31
#endif
#ifndef PF_COMPARE_EXCHANGE_DOUBLE
#define PF_COMPARE_EXCHANGE_DOUBLE 2
#endif
#ifndef PF_RDTSC_INSTRUCTION_AVAILABLE
#define PF_RDTSC_INSTRUCTION_AVAILABLE 8
#endif
#ifndef PF_NX_ENABLED
#define PF_NX_ENABLED 12
#endif
#ifndef ERROR_INVALID_ADDRESS
#define ERROR_INVALID_ADDRESS 487
#endif
#ifndef ERROR_BUFFER_OVERFLOW
#define ERROR_BUFFER_OVERFLOW 111
#endif
#ifndef ERROR_CANNOT_FIND_WND_CLASS
#define ERROR_CANNOT_FIND_WND_CLASS 1407
#endif
#ifndef SW_FORCEMINIMIZE
#define SW_FORCEMINIMIZE 11
#endif
#ifndef GWLP_ID
#define GWLP_ID (-12)
#endif
#ifndef GWLP_HWNDPARENT
#define GWLP_HWNDPARENT (-8)
#endif
#ifndef ERROR_INVALID_INDEX
#define ERROR_INVALID_INDEX 1413
#endif
#ifndef HWND_BROADCAST
#define HWND_BROADCAST ((HWND)(uintptr_t)0xffff)
#endif
#ifndef MAPVK_VK_TO_VSC_EX
#define MAPVK_VK_TO_VSC_EX 4
#endif
#ifndef ERROR_INVALID_MONITOR_HANDLE
#define ERROR_INVALID_MONITOR_HANDLE 1461
#endif

#ifndef ERROR_BAD_ARGUMENTS
#define ERROR_BAD_ARGUMENTS 160
#endif
#ifndef ERROR_EMPTY
#define ERROR_EMPTY 4306
#endif
#ifndef CSIDL_MYMUSIC
#define CSIDL_MYMUSIC 0x000d
#endif
#ifndef CSIDL_MYVIDEO
#define CSIDL_MYVIDEO 0x000e
#endif
#ifndef CSIDL_DESKTOPDIRECTORY
#define CSIDL_DESKTOPDIRECTORY 0x0010
#endif
#ifndef CSIDL_PROGRAM_FILESX86
#define CSIDL_PROGRAM_FILESX86 0x002a
#endif
#ifndef CSIDL_FONTS
#define CSIDL_FONTS 0x0014
#endif
#ifndef REG_OPENED_EXISTING_KEY
#define REG_OPENED_EXISTING_KEY 0x00000002L
#endif
#ifndef REG_CREATED_NEW_KEY
#define REG_CREATED_NEW_KEY 0x00000001L
#endif
#ifndef CO_E_CLASSSTRING
#define CO_E_CLASSSTRING ((HRESULT)0x800401F3L)
#endif
#ifndef PLANES
#define PLANES 14
#endif
#ifndef HORZSIZE
#define HORZSIZE 4
#endif
#ifndef VERTSIZE
#define VERTSIZE 6
#endif
#ifndef IMM_ERROR_NODATA
#define IMM_ERROR_NODATA (-1)
#endif
#ifdef __cplusplus
// user32 structures compat/include doesn't have
#ifndef MACPORT_HAVE_CREATESTRUCTW
typedef struct tagCREATESTRUCTW {
	LPVOID lpCreateParams; HINSTANCE hInstance; HMENU hMenu; HWND hwndParent;
	int cy, cx, y, x; LONG style; LPCWSTR lpszName; LPCWSTR lpszClass; DWORD dwExStyle;
} CREATESTRUCTW, *LPCREATESTRUCTW;
#endif
#ifndef MACPORT_HAVE_RID_DEVICE_INFO
typedef struct tagRID_DEVICE_INFO_MOUSE { DWORD dwId, dwNumberOfButtons, dwSampleRate; BOOL fHasHorizontalWheel; } RID_DEVICE_INFO_MOUSE;
typedef struct tagRID_DEVICE_INFO_KEYBOARD { DWORD dwType, dwSubType, dwKeyboardMode, dwNumberOfFunctionKeys, dwNumberOfIndicators, dwNumberOfKeysTotal; } RID_DEVICE_INFO_KEYBOARD;
typedef struct tagRID_DEVICE_INFO_HID { DWORD dwVendorId, dwProductId, dwVersionNumber; USHORT usUsagePage, usUsage; } RID_DEVICE_INFO_HID;
typedef struct tagRID_DEVICE_INFO {
	DWORD cbSize, dwType;
	union { RID_DEVICE_INFO_MOUSE mouse; RID_DEVICE_INFO_KEYBOARD keyboard; RID_DEVICE_INFO_HID hid; };
} RID_DEVICE_INFO, *PRID_DEVICE_INFO;
#endif
#endif
