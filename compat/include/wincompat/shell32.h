// shell32 subset: special folders (mapped to ~/Documents, ~/Library/Application Support, ...), ShellExecute
#pragma once
WINCOMPAT_BEGIN
#define CSIDL_DESKTOP               0x0000
#define CSIDL_PERSONAL              0x0005
#define CSIDL_MYDOCUMENTS           CSIDL_PERSONAL
#define CSIDL_APPDATA               0x001a
#define CSIDL_LOCAL_APPDATA         0x001c
#define CSIDL_COMMON_APPDATA        0x0023
#define CSIDL_WINDOWS               0x0024
#define CSIDL_SYSTEM                0x0025
#define CSIDL_PROGRAM_FILES         0x0026
#define CSIDL_MYPICTURES            0x0027
#define CSIDL_PROFILE               0x0028
#define CSIDL_COMMON_DOCUMENTS      0x002e
#define CSIDL_FLAG_CREATE           0x8000
#define SHGFP_TYPE_CURRENT          0
#define SHGFP_TYPE_DEFAULT          1
HRESULT WINAPI SHGetFolderPathA(HWND hwnd, int csidl, HANDLE token, DWORD flags, LPSTR path);
HRESULT WINAPI SHGetFolderPathW(HWND hwnd, int csidl, HANDLE token, DWORD flags, LPWSTR path);
BOOL WINAPI SHGetSpecialFolderPathA(HWND hwnd, LPSTR path, int csidl, BOOL create);
#define SHGetFolderPath SHGetFolderPathA
#define SHGetSpecialFolderPath SHGetSpecialFolderPathA
typedef GUID KNOWNFOLDERID;
#ifdef __cplusplus
#define REFKNOWNFOLDERID const KNOWNFOLDERID&
#else
#define REFKNOWNFOLDERID const KNOWNFOLDERID*
#endif
HRESULT WINAPI SHGetKnownFolderPath(REFKNOWNFOLDERID id, DWORD flags, HANDLE token, PWSTR *path);
int WINAPI SHCreateDirectoryExA(HWND hwnd, LPCSTR path, const SECURITY_ATTRIBUTES *sa);
int WINAPI SHCreateDirectoryExW(HWND hwnd, LPCWSTR path, const SECURITY_ATTRIBUTES *sa);
#define SHCreateDirectoryEx SHCreateDirectoryExA
HINSTANCE WINAPI ShellExecuteA(HWND hwnd, LPCSTR op, LPCSTR file, LPCSTR params, LPCSTR dir, INT show);
HINSTANCE WINAPI ShellExecuteW(HWND hwnd, LPCWSTR op, LPCWSTR file, LPCWSTR params, LPCWSTR dir, INT show);
#define ShellExecute ShellExecuteA
typedef struct _SHELLEXECUTEINFOA {
	DWORD cbSize; ULONG fMask; HWND hwnd; LPCSTR lpVerb, lpFile, lpParameters, lpDirectory; int nShow; HINSTANCE hInstApp;
	void *lpIDList; LPCSTR lpClass; HKEY hkeyClass; DWORD dwHotKey; union { HANDLE hIcon; HANDLE hMonitor; }; HANDLE hProcess;
} SHELLEXECUTEINFOA, *LPSHELLEXECUTEINFOA;
typedef SHELLEXECUTEINFOA SHELLEXECUTEINFO, *LPSHELLEXECUTEINFO;
#define SEE_MASK_NOCLOSEPROCESS 0x00000040
BOOL WINAPI ShellExecuteExA(SHELLEXECUTEINFOA *info);
#define ShellExecuteEx ShellExecuteExA
WINCOMPAT_END
