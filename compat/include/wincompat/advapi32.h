// advapi32 subset: registry (no registry on macOS: opens fail), tokens, crypt context
#pragma once
WINCOMPAT_BEGIN
typedef LONG LSTATUS;
typedef ACCESS_MASK REGSAM;
#define HKEY_CLASSES_ROOT       ((HKEY)(ULONG_PTR)((LONG)0x80000000))
#define HKEY_CURRENT_USER       ((HKEY)(ULONG_PTR)((LONG)0x80000001))
#define HKEY_LOCAL_MACHINE      ((HKEY)(ULONG_PTR)((LONG)0x80000002))
#define HKEY_USERS              ((HKEY)(ULONG_PTR)((LONG)0x80000003))
#define KEY_QUERY_VALUE         0x0001
#define KEY_SET_VALUE           0x0002
#define KEY_CREATE_SUB_KEY      0x0004
#define KEY_ENUMERATE_SUB_KEYS  0x0008
#define KEY_WOW64_32KEY         0x0200
#define KEY_WOW64_64KEY         0x0100
#define KEY_READ                0x20019
#define KEY_WRITE               0x20006
#define KEY_ALL_ACCESS          0xF003F
#define REG_NONE                0
#define REG_SZ                  1
#define REG_EXPAND_SZ           2
#define REG_BINARY              3
#define REG_DWORD               4
#define REG_MULTI_SZ            7
#define REG_QWORD               11
#define REG_OPTION_NON_VOLATILE 0x00000000L
#define REG_CREATED_NEW_KEY     0x00000001L
#define RRF_RT_REG_SZ           0x00000002
#define RRF_RT_REG_DWORD        0x00000010
LSTATUS WINAPI RegOpenKeyA(HKEY key, LPCSTR sub, HKEY *out);
LSTATUS WINAPI RegOpenKeyExA(HKEY key, LPCSTR sub, DWORD opts, REGSAM sam, HKEY *out);
LSTATUS WINAPI RegOpenKeyExW(HKEY key, LPCWSTR sub, DWORD opts, REGSAM sam, HKEY *out);
LSTATUS WINAPI RegCreateKeyExA(HKEY key, LPCSTR sub, DWORD reserved, LPSTR cls, DWORD opts, REGSAM sam, LPSECURITY_ATTRIBUTES sa, HKEY *out, LPDWORD disposition);
LSTATUS WINAPI RegQueryValueExA(HKEY key, LPCSTR name, LPDWORD reserved, LPDWORD type, LPBYTE data, LPDWORD size);
LSTATUS WINAPI RegQueryValueExW(HKEY key, LPCWSTR name, LPDWORD reserved, LPDWORD type, LPBYTE data, LPDWORD size);
LSTATUS WINAPI RegSetValueExA(HKEY key, LPCSTR name, DWORD reserved, DWORD type, const BYTE *data, DWORD size);
LSTATUS WINAPI RegEnumKeyA(HKEY key, DWORD idx, LPSTR name, DWORD size);
LSTATUS WINAPI RegGetValueA(HKEY key, LPCSTR sub, LPCSTR value, DWORD flags, LPDWORD type, PVOID data, LPDWORD size);
LSTATUS WINAPI RegDeleteValueA(HKEY key, LPCSTR name);
LSTATUS WINAPI RegCloseKey(HKEY key);
#define RegOpenKey RegOpenKeyA
#define RegOpenKeyEx RegOpenKeyExA
#define RegCreateKeyEx RegCreateKeyExA
#define RegQueryValueEx RegQueryValueExA
#define RegSetValueEx RegSetValueExA
#define RegEnumKey RegEnumKeyA
#define RegGetValue RegGetValueA
#define RegDeleteValue RegDeleteValueA

#define TOKEN_ADJUST_PRIVILEGES 0x0020
#define TOKEN_QUERY             0x0008
#define SE_PRIVILEGE_ENABLED    0x00000002L
#define SE_LOCK_MEMORY_NAME     "SeLockMemoryPrivilege"
typedef struct _LUID_AND_ATTRIBUTES { LUID Luid; DWORD Attributes; } LUID_AND_ATTRIBUTES, *PLUID_AND_ATTRIBUTES;
typedef struct _TOKEN_PRIVILEGES { DWORD PrivilegeCount; LUID_AND_ATTRIBUTES Privileges[1]; } TOKEN_PRIVILEGES, *PTOKEN_PRIVILEGES;
typedef LUID *PLUID;
BOOL WINAPI OpenProcessToken(HANDLE process, DWORD access, PHANDLE token);
BOOL WINAPI LookupPrivilegeValueA(LPCSTR system, LPCSTR name, PLUID luid);
#define LookupPrivilegeValue LookupPrivilegeValueA
BOOL WINAPI AdjustTokenPrivileges(HANDLE token, BOOL disableAll, PTOKEN_PRIVILEGES state, DWORD len, PTOKEN_PRIVILEGES prev, PDWORD retLen);
BOOL WINAPI GetUserNameA(LPSTR buf, LPDWORD size);
#define GetUserName GetUserNameA

typedef ULONG_PTR HCRYPTPROV;
#define PROV_RSA_FULL           1
#define CRYPT_VERIFYCONTEXT     0xF0000000
BOOL WINAPI CryptAcquireContextA(HCRYPTPROV *prov, LPCSTR container, LPCSTR provider, DWORD type, DWORD flags);
BOOL WINAPI CryptReleaseContext(HCRYPTPROV prov, DWORD flags);
BOOL WINAPI CryptGenRandom(HCRYPTPROV prov, DWORD len, BYTE *buf);
#define CryptAcquireContext CryptAcquireContextA
WINCOMPAT_END
