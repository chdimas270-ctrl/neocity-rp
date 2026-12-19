// imm32 subset (IME). macOS input methods aren't bridged: there is never an IME context.
#pragma once
#include <windows.h>
typedef void *HIMC;
typedef struct tagCANDIDATELIST { DWORD dwSize, dwStyle, dwCount, dwSelection, dwPageStart, dwPageSize, dwOffset[1]; } CANDIDATELIST, *PCANDIDATELIST, *LPCANDIDATELIST;
typedef struct tagCOMPOSITIONFORM { DWORD dwStyle; POINT ptCurrentPos; RECT rcArea; } COMPOSITIONFORM, *LPCOMPOSITIONFORM;
#define GCS_COMPREADSTR     0x0001
#define GCS_COMPSTR         0x0008
#define GCS_CURSORPOS       0x0080
#define GCS_RESULTSTR       0x0800
#define SCS_SETSTR          (GCS_COMPREADSTR | GCS_COMPSTR)
#define SCS_CHANGEATTR      (GCS_COMPREADATTR | GCS_COMPATTR)
#define SCS_CHANGECLAUSE    (GCS_COMPREADCLAUSE | GCS_COMPCLAUSE)
#define GCS_COMPREADATTR    0x0002
#define GCS_COMPREADCLAUSE  0x0004
#define GCS_COMPATTR        0x0010
#define GCS_COMPCLAUSE      0x0020
#define IMN_CLOSESTATUSWINDOW 0x0001
#define IMN_OPENSTATUSWINDOW 0x0002
#define IMN_CHANGECANDIDATE 0x0003
#define IMN_CLOSECANDIDATE  0x0004
#define IMN_OPENCANDIDATE   0x0005
#define IMN_SETCONVERSIONMODE 0x0006
#define IME_CMODE_ALPHANUMERIC 0x0000
#define IME_CMODE_NATIVE    0x0001
#define IME_CMODE_KATAKANA  0x0002
#define IME_CMODE_LANGUAGE  0x0003
#define IME_CMODE_FULLSHAPE 0x0008
#define IME_CMODE_ROMAN     0x0010
#define IME_CMODE_JAPANESE  IME_CMODE_NATIVE
#define ISC_SHOWUICANDIDATEWINDOW 0x00000001
#define ISC_SHOWUICOMPOSITIONWINDOW 0x80000000
#define ISC_SHOWUIALL       0xC000000F
#define NI_COMPOSITIONSTR   0x0015
#define CPS_CANCEL          0x0004
WINCOMPAT_BEGIN
HIMC WINAPI ImmGetContext(HWND hwnd);
BOOL WINAPI ImmReleaseContext(HWND hwnd, HIMC imc);
LONG WINAPI ImmGetCompositionStringW(HIMC imc, DWORD index, LPVOID buf, DWORD len);
BOOL WINAPI ImmSetCompositionStringW(HIMC imc, DWORD index, LPCVOID comp, DWORD compLen, LPCVOID read, DWORD readLen);
DWORD WINAPI ImmGetCandidateListW(HIMC imc, DWORD index, LPCANDIDATELIST list, DWORD len);
BOOL WINAPI ImmGetConversionStatus(HIMC imc, LPDWORD conversion, LPDWORD sentence);
BOOL WINAPI ImmSetConversionStatus(HIMC imc, DWORD conversion, DWORD sentence);
BOOL WINAPI ImmNotifyIME(HIMC imc, DWORD action, DWORD index, DWORD value);
HIMC WINAPI ImmAssociateContext(HWND hwnd, HIMC imc);
BOOL WINAPI ImmAssociateContextEx(HWND hwnd, HIMC imc, DWORD flags);
WINCOMPAT_END
