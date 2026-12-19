// MSVC <tchar.h> for macOS. The game builds MultiByte, so TCHAR is char.
#pragma once
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#ifndef _TCHAR_DEFINED
#define _TCHAR_DEFINED
typedef char TCHAR, _TCHAR, *LPTSTR, *PTSTR;
typedef const char *LPCTSTR, *PCTSTR;
#endif
#define _T(x)       x
#define _TEXT(x)    x
#define _tcslen     strlen
#define _tcscpy     strcpy
#define _tcsncpy    strncpy
#define _tcscat     strcat
#define _tcscmp     strcmp
#define _tcsicmp    strcasecmp
#define _tcsnicmp   strncasecmp
#define _tcsncmp    strncmp
#define _tcschr     strchr
#define _tcsrchr    strrchr
#define _tcsstr     strstr
#define _tcsdup     strdup
#define _tprintf    printf
#define _stprintf   sprintf
#define _sntprintf  snprintf
#define _vsntprintf vsnprintf
#define _ttoi       atoi
#define _tstoi      atoi
#define _tcstol     strtol
#define _tcstoul    strtoul
#define _tfopen     fopen
#define _tmain      main
#define _tsplitpath_s _splitpath_s
#define _tsplitpath _splitpath
#define _tcsncpy_s strncpy_s
#define _tcscpy_s  strcpy_s
#define _tcscat_s  strcat_s
#define _stprintf_s sprintf_s
