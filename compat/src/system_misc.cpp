// shell32 (known folders, ShellExecute), advapi32 (registry), ole32/oleaut32, rpcrt4 (UUIDs),
// version.dll, psapi, ws2_32 start-up, gdi32 device contexts and imm32: the parts the game uses.
#include "kobject.h"
#include "paths.h"
#include "utf.h"
#include "macwin.h"

#include <errno.h>
#include <mach/mach.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <uuid/uuid.h>

#include <imm.h>
#include <psapi.h>
#include <rpc.h>
#include <winsock2.h>
#include <winver.h>

#include <map>
#include <mutex>
#include <string>

namespace compat {

static std::string Home()
{
	const char *h = getenv("HOME");
	if (h && *h) return h;
	struct passwd *pw = getpwuid(getuid());
	return pw && pw->pw_dir ? pw->pw_dir : "/tmp";
}

static void MakeDirs(const std::string &path)
{
	std::string cur;
	for (size_t i = 0; i <= path.size(); i++)
	{
		if (i == path.size() || path[i] == '/')
		{
			if (!cur.empty()) mkdir(cur.c_str(), 0755);
		}
		if (i < path.size()) cur.push_back(path[i]);
	}
}

// CSIDL -> macOS folder
static bool FolderFor(int csidl, std::string &out)
{
	std::string home = Home();
	switch (csidl & 0xFF)
	{
	case CSIDL_PERSONAL: out = home + "/Documents"; return true;					// also CSIDL_MYDOCUMENTS
	case CSIDL_APPDATA: case CSIDL_LOCAL_APPDATA: out = home + "/Library/Application Support"; return true;
	case CSIDL_COMMON_APPDATA: out = home + "/Library/Application Support"; return true;
	case CSIDL_MYMUSIC: out = home + "/Music"; return true;
	case CSIDL_MYPICTURES: out = home + "/Pictures"; return true;
	case CSIDL_MYVIDEO: out = home + "/Movies"; return true;
	case CSIDL_DESKTOP: case CSIDL_DESKTOPDIRECTORY: out = home + "/Desktop"; return true;
	case CSIDL_PROFILE: out = home; return true;
	case CSIDL_PROGRAM_FILES: case CSIDL_PROGRAM_FILESX86: out = "/Applications"; return true;
	case CSIDL_WINDOWS: case CSIDL_SYSTEM: out = "/System"; return true;
	case CSIDL_FONTS: out = "/System/Library/Fonts"; return true;
	default: return false;
	}
}

// ---------------------------------------------------------------- registry
// An in-memory registry: nothing persists, and only keys the game itself wrote (RegCreateKeyEx +
// RegSetValueEx) can be read back. Reads of Windows/launcher keys find nothing, as on a fresh PC.
struct RegValue { DWORD type; std::string data; };
struct RegKey { std::string path; };
struct KRegKey : KObject { RegKey key; KRegKey() : KObject(KType::Generic) {} };
static std::mutex s_regLock;
static std::map<std::string, std::map<std::string, RegValue>> s_reg;	// lower-case key path -> values

static std::string Lower(std::string s) { for (auto &c : s) c = (char)tolower((unsigned char)c); return s; }
static std::string RootName(HKEY k)
{
	if (k == HKEY_LOCAL_MACHINE) return "hklm";
	if (k == HKEY_CURRENT_USER) return "hkcu";
	if (k == HKEY_CLASSES_ROOT) return "hkcr";
	if (k == HKEY_USERS) return "hku";
	return "";
}
static std::string KeyPath(HKEY k, const char *sub)
{
	std::string base = RootName(k);
	if (base.empty())
	{
		KObject *o = GetObject((HANDLE)k);
		if (!o || o->type != KType::Generic) return "";
		base = static_cast<KRegKey *>(o)->key.path;
	}
	std::string p = base;
	if (sub && *sub) { p += "\\"; p += Lower(sub); }
	return p;
}

} // namespace compat

using namespace compat;

extern "C" {

// ---------------------------------------------------------------- shell32
HRESULT WINAPI SHGetFolderPathA(HWND, int csidl, HANDLE, DWORD, LPSTR path)
{
	std::string p;
	if (!FolderFor(csidl, p)) { path[0] = 0; return E_INVALIDARG; }
	if (csidl & CSIDL_FLAG_CREATE) MakeDirs(p);
	strlcpy(path, p.c_str(), MAX_PATH);
	return S_OK;
}
HRESULT WINAPI SHGetFolderPathW(HWND hwnd, int csidl, HANDLE token, DWORD flags, LPWSTR path)
{
	char tmp[MAX_PATH];
	HRESULT hr = SHGetFolderPathA(hwnd, csidl, token, flags, tmp);
	if (FAILED(hr)) { path[0] = 0; return hr; }
	std::u16string w = to_utf16(tmp);
	size_t n = w.size() < MAX_PATH - 1 ? w.size() : MAX_PATH - 1;
	memcpy(path, w.data(), n * sizeof(wchar_t));
	path[n] = 0;
	return S_OK;
}
BOOL WINAPI SHGetSpecialFolderPathA(HWND hwnd, LPSTR path, int csidl, BOOL create)
{
	return SUCCEEDED(SHGetFolderPathA(hwnd, csidl | (create ? CSIDL_FLAG_CREATE : 0), NULL, 0, path));
}
HRESULT WINAPI SHGetKnownFolderPath(REFKNOWNFOLDERID, DWORD, HANDLE, PWSTR *path)
{
	std::u16string w = to_utf16((Home() + "/Documents").c_str());
	*path = (PWSTR)CoTaskMemAlloc((w.size() + 1) * sizeof(wchar_t));
	memcpy(*path, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
	return S_OK;
}
int WINAPI SHCreateDirectoryExA(HWND, LPCSTR path, const SECURITY_ATTRIBUTES *)
{
	std::string p = MapPath(path);
	struct stat st;
	if (stat(p.c_str(), &st) == 0) return ERROR_ALREADY_EXISTS;
	MakeDirs(p);
	return stat(p.c_str(), &st) == 0 ? ERROR_SUCCESS : ERROR_PATH_NOT_FOUND;
}
int WINAPI SHCreateDirectoryExW(HWND hwnd, LPCWSTR path, const SECURITY_ATTRIBUTES *sa) { return SHCreateDirectoryExA(hwnd, to_utf8(path).c_str(), sa); }
HINSTANCE WINAPI ShellExecuteA(HWND, LPCSTR, LPCSTR file, LPCSTR, LPCSTR, INT)
{
	if (!file) return (HINSTANCE)(uintptr_t)ERROR_FILE_NOT_FOUND;
	std::string f = file;
	if (f.find("://") == std::string::npos) f = MapPath(file);
	macwin_open_url(f.c_str());
	return (HINSTANCE)(uintptr_t)33;	// > 32 is success
}
HINSTANCE WINAPI ShellExecuteW(HWND hwnd, LPCWSTR op, LPCWSTR file, LPCWSTR params, LPCWSTR dir, INT show)
{
	return ShellExecuteA(hwnd, NULL, file ? to_utf8(file).c_str() : NULL, NULL, NULL, show);
}
BOOL WINAPI ShellExecuteExA(SHELLEXECUTEINFOA *info)
{
	HINSTANCE r = ShellExecuteA(info->hwnd, info->lpVerb, info->lpFile, info->lpParameters, info->lpDirectory, info->nShow);
	info->hInstApp = r;
	return (uintptr_t)r > 32;
}

// ---------------------------------------------------------------- advapi32
LSTATUS WINAPI RegOpenKeyExA(HKEY key, LPCSTR sub, DWORD, REGSAM, HKEY *out)
{
	std::string p = KeyPath(key, sub);
	std::lock_guard<std::mutex> g(s_regLock);
	if (p.empty() || !s_reg.count(p)) { *out = NULL; return ERROR_FILE_NOT_FOUND; }
	KRegKey *k = new KRegKey();
	k->key.path = p;
	*out = (HKEY)MakeHandle(k);
	return ERROR_SUCCESS;
}
LSTATUS WINAPI RegOpenKeyExW(HKEY key, LPCWSTR sub, DWORD opts, REGSAM sam, HKEY *out) { return RegOpenKeyExA(key, sub ? to_utf8(sub).c_str() : NULL, opts, sam, out); }
LSTATUS WINAPI RegOpenKeyA(HKEY key, LPCSTR sub, HKEY *out) { return RegOpenKeyExA(key, sub, 0, 0, out); }
LSTATUS WINAPI RegCreateKeyExA(HKEY key, LPCSTR sub, DWORD, LPSTR, DWORD, REGSAM, LPSECURITY_ATTRIBUTES, HKEY *out, LPDWORD disposition)
{
	std::string p = KeyPath(key, sub);
	if (p.empty()) return ERROR_INVALID_HANDLE;
	{
		std::lock_guard<std::mutex> g(s_regLock);
		bool existed = s_reg.count(p) != 0;
		s_reg[p];
		if (disposition) *disposition = existed ? REG_OPENED_EXISTING_KEY : REG_CREATED_NEW_KEY;
	}
	KRegKey *k = new KRegKey();
	k->key.path = p;
	*out = (HKEY)MakeHandle(k);
	return ERROR_SUCCESS;
}
static LSTATUS QueryValue(HKEY key, const std::string &name, LPDWORD type, LPBYTE data, LPDWORD size, bool wide)
{
	std::string p = KeyPath(key, NULL);
	std::lock_guard<std::mutex> g(s_regLock);
	auto k = s_reg.find(p);
	if (k == s_reg.end()) return ERROR_FILE_NOT_FOUND;
	auto v = k->second.find(Lower(name));
	if (v == k->second.end()) return ERROR_FILE_NOT_FOUND;
	std::string d = v->second.data;
	if (wide && (v->second.type == REG_SZ || v->second.type == REG_EXPAND_SZ))
	{
		std::u16string w = to_utf16(d.c_str());
		d.assign((const char *)w.c_str(), (w.size() + 1) * sizeof(char16_t));
	}
	if (type) *type = v->second.type;
	if (size)
	{
		DWORD need = (DWORD)d.size();
		if (data && *size < need) { *size = need; return ERROR_MORE_DATA; }
		if (data) memcpy(data, d.data(), d.size());
		*size = need;
	}
	return ERROR_SUCCESS;
}
LSTATUS WINAPI RegQueryValueExA(HKEY key, LPCSTR name, LPDWORD, LPDWORD type, LPBYTE data, LPDWORD size) { return QueryValue(key, name ? name : "", type, data, size, false); }
LSTATUS WINAPI RegQueryValueExW(HKEY key, LPCWSTR name, LPDWORD, LPDWORD type, LPBYTE data, LPDWORD size) { return QueryValue(key, name ? to_utf8(name) : "", type, data, size, true); }
LSTATUS WINAPI RegSetValueExA(HKEY key, LPCSTR name, DWORD, DWORD type, const BYTE *data, DWORD size)
{
	std::string p = KeyPath(key, NULL);
	if (p.empty()) return ERROR_INVALID_HANDLE;
	std::lock_guard<std::mutex> g(s_regLock);
	RegValue v;
	v.type = type;
	v.data.assign((const char *)data, size);
	if ((type == REG_SZ || type == REG_EXPAND_SZ) && !v.data.empty() && v.data.back() == 0) v.data.push_back(0), v.data.pop_back();
	s_reg[p][Lower(name ? name : "")] = v;
	return ERROR_SUCCESS;
}
LSTATUS WINAPI RegGetValueA(HKEY key, LPCSTR sub, LPCSTR value, DWORD, LPDWORD type, PVOID data, LPDWORD size)
{
	HKEY k;
	LSTATUS r = RegOpenKeyExA(key, sub, 0, 0, &k);
	if (r != ERROR_SUCCESS) return r;
	r = RegQueryValueExA(k, value, NULL, type, (LPBYTE)data, size);
	RegCloseKey(k);
	return r;
}
LSTATUS WINAPI RegDeleteValueA(HKEY key, LPCSTR name)
{
	std::string p = KeyPath(key, NULL);
	std::lock_guard<std::mutex> g(s_regLock);
	auto k = s_reg.find(p);
	if (k == s_reg.end() || !k->second.erase(Lower(name ? name : ""))) return ERROR_FILE_NOT_FOUND;
	return ERROR_SUCCESS;
}
LSTATUS WINAPI RegEnumKeyA(HKEY, DWORD, LPSTR, DWORD) { return ERROR_NO_MORE_ITEMS; }
LSTATUS WINAPI RegCloseKey(HKEY key)
{
	if (!RootName(key).empty()) return ERROR_SUCCESS;
	return CloseHandle((HANDLE)key) ? ERROR_SUCCESS : ERROR_INVALID_HANDLE;
}
BOOL WINAPI OpenProcessToken(HANDLE, DWORD, PHANDLE token) { *token = NULL; SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
BOOL WINAPI LookupPrivilegeValueA(LPCSTR, LPCSTR, PLUID) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
BOOL WINAPI AdjustTokenPrivileges(HANDLE, BOOL, PTOKEN_PRIVILEGES, DWORD, PTOKEN_PRIVILEGES, PDWORD) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
BOOL WINAPI GetUserNameA(LPSTR buf, LPDWORD size)
{
	struct passwd *pw = getpwuid(getuid());
	const char *name = pw && pw->pw_name ? pw->pw_name : "player";
	DWORD n = (DWORD)strlen(name) + 1;
	if (*size < n) { *size = n; SetLastError(ERROR_INSUFFICIENT_BUFFER); return FALSE; }
	memcpy(buf, name, n);
	*size = n;
	return TRUE;
}
BOOL WINAPI CryptAcquireContextA(HCRYPTPROV *prov, LPCSTR, LPCSTR, DWORD, DWORD) { *prov = (HCRYPTPROV)1; return TRUE; }
BOOL WINAPI CryptReleaseContext(HCRYPTPROV, DWORD) { return TRUE; }
BOOL WINAPI CryptGenRandom(HCRYPTPROV, DWORD len, BYTE *buf) { arc4random_buf(buf, len); return TRUE; }

// ---------------------------------------------------------------- ole32 / oleaut32
HRESULT WINAPI CoInitialize(LPVOID) { return S_OK; }
HRESULT WINAPI CoInitializeEx(LPVOID, DWORD) { return S_OK; }
void WINAPI CoUninitialize(void) {}
HRESULT WINAPI CoCreateInstance(REFCLSID, IUnknown *, DWORD, REFIID, LPVOID *out) { if (out) *out = NULL; return REGDB_E_CLASSNOTREG; }
HRESULT WINAPI CoInitializeSecurity(void *, LONG, void *, void *, DWORD, DWORD, void *, DWORD, void *) { return S_OK; }
HRESULT WINAPI CoSetProxyBlanket(IUnknown *, DWORD, DWORD, OLECHAR *, DWORD, DWORD, void *, DWORD) { return S_OK; }
HRESULT WINAPI CoLockObjectExternal(IUnknown *, BOOL, BOOL) { return S_OK; }
LPVOID WINAPI CoTaskMemAlloc(SIZE_T size) { return malloc(size ? size : 1); }
void WINAPI CoTaskMemFree(LPVOID p) { free(p); }
HRESULT WINAPI CoCreateGuid(GUID *g) { arc4random_buf(g, sizeof(*g)); g->Data3 = (WORD)((g->Data3 & 0x0FFF) | 0x4000); g->Data4[0] = (BYTE)((g->Data4[0] & 0x3F) | 0x80); return S_OK; }
HRESULT WINAPI CLSIDFromString(LPCOLESTR s, LPCLSID clsid)
{
	std::string n = to_utf8(s);
	unsigned a, b, c, d[8];
	if (sscanf(n.c_str(), "{%8x-%4x-%4x-%2x%2x-%2x%2x%2x%2x%2x%2x}", &a, &b, &c, &d[0], &d[1], &d[2], &d[3], &d[4], &d[5], &d[6], &d[7]) != 11) return CO_E_CLASSSTRING;
	clsid->Data1 = a; clsid->Data2 = (WORD)b; clsid->Data3 = (WORD)c;
	for (int i = 0; i < 8; i++) clsid->Data4[i] = (BYTE)d[i];
	return S_OK;
}
int WINAPI StringFromGUID2(REFGUID g, LPOLESTR buf, int n)
{
	char tmp[40];
	snprintf(tmp, sizeof(tmp), "{%08X-%04X-%04X-%02X%02X-%02X%02X%02X%02X%02X%02X}", (unsigned)g.Data1, g.Data2, g.Data3,
	         g.Data4[0], g.Data4[1], g.Data4[2], g.Data4[3], g.Data4[4], g.Data4[5], g.Data4[6], g.Data4[7]);
	if (n < 39) return 0;
	for (int i = 0; i < 39; i++) buf[i] = (OLECHAR)tmp[i];
	return 39;
}
// BSTR: length-prefixed (4 bytes, in bytes) UTF-16
BSTR WINAPI SysAllocString(const OLECHAR *s)
{
	if (!s) return NULL;
	size_t n = wcslen((const wchar_t *)s);
	char *p = (char *)malloc(4 + (n + 1) * sizeof(OLECHAR));
	*(UINT *)p = (UINT)(n * sizeof(OLECHAR));
	memcpy(p + 4, s, (n + 1) * sizeof(OLECHAR));
	return (BSTR)(p + 4);
}
void WINAPI SysFreeString(BSTR s) { if (s) free((char *)s - 4); }
UINT WINAPI SysStringLen(BSTR s) { return s ? *(UINT *)((char *)s - 4) / sizeof(OLECHAR) : 0; }
void WINAPI VariantInit(VARIANT *v) { memset(v, 0, sizeof(*v)); }
HRESULT WINAPI VariantClear(VARIANT *v)
{
	if (v->vt == VT_BSTR) SysFreeString(v->bstrVal);
	memset(v, 0, sizeof(*v));
	return S_OK;
}

// ---------------------------------------------------------------- rpcrt4
RPC_STATUS WINAPI UuidCreate(UUID *u) { uuid_generate_random((unsigned char *)u); return RPC_S_OK; }
RPC_STATUS WINAPI UuidCreateSequential(UUID *u) { uuid_generate_time((unsigned char *)u); return RPC_S_OK; }
RPC_STATUS WINAPI UuidToStringA(const UUID *u, RPC_CSTR *str)
{
	char *s = (char *)malloc(37);
	uuid_unparse_lower((const unsigned char *)u, s);
	*str = (RPC_CSTR)s;
	return RPC_S_OK;
}
RPC_STATUS WINAPI RpcStringFreeA(RPC_CSTR *str) { free(*str); *str = NULL; return RPC_S_OK; }

// ---------------------------------------------------------------- version.dll
// Every file reports the version of the PC executable this build comes from (1.0.2699.16).
struct VersionBlock { VS_FIXEDFILEINFO info; };
static void FillVersion(VS_FIXEDFILEINFO *v)
{
	memset(v, 0, sizeof(*v));
	v->dwSignature = 0xFEEF04BD;
	v->dwStrucVersion = 0x00010000;
	v->dwFileVersionMS = (1u << 16) | 0;
	v->dwFileVersionLS = (2699u << 16) | 16;
	v->dwProductVersionMS = v->dwFileVersionMS;
	v->dwProductVersionLS = v->dwFileVersionLS;
	v->dwFileOS = 0x00040004;	// VOS_NT_WINDOWS32
	v->dwFileType = 1;			// VFT_APP
}
DWORD WINAPI GetFileVersionInfoSizeA(LPCSTR, LPDWORD handle) { if (handle) *handle = 0; return sizeof(VersionBlock); }
DWORD WINAPI GetFileVersionInfoSizeW(LPCWSTR, LPDWORD handle) { if (handle) *handle = 0; return sizeof(VersionBlock); }
BOOL WINAPI GetFileVersionInfoA(LPCSTR, DWORD, DWORD len, LPVOID data)
{
	if (len < sizeof(VersionBlock)) { SetLastError(ERROR_INSUFFICIENT_BUFFER); return FALSE; }
	FillVersion(&((VersionBlock *)data)->info);
	return TRUE;
}
BOOL WINAPI GetFileVersionInfoW(LPCWSTR, DWORD h, DWORD len, LPVOID data) { return GetFileVersionInfoA(NULL, h, len, data); }
BOOL WINAPI VerQueryValueA(LPCVOID block, LPCSTR sub, LPVOID *buf, PUINT len)
{
	if (sub && !strcmp(sub, "\\")) { *buf = (LPVOID)&((const VersionBlock *)block)->info; *len = sizeof(VS_FIXEDFILEINFO); return TRUE; }
	*buf = NULL; *len = 0;
	return FALSE;
}
BOOL WINAPI VerQueryValueW(LPCVOID block, LPCWSTR sub, LPVOID *buf, PUINT len) { return VerQueryValueA(block, sub ? to_utf8(sub).c_str() : NULL, buf, len); }

// ---------------------------------------------------------------- psapi
BOOL WINAPI EnumProcesses(DWORD *pids, DWORD cb, LPDWORD needed)
{
	if (cb >= sizeof(DWORD)) pids[0] = (DWORD)getpid();
	*needed = sizeof(DWORD);
	return TRUE;
}
BOOL WINAPI EnumProcessModules(HANDLE, HMODULE *mods, DWORD cb, LPDWORD needed)
{
	if (cb >= sizeof(HMODULE)) mods[0] = GetModuleHandleA(NULL);
	*needed = sizeof(HMODULE);
	return TRUE;
}
BOOL WINAPI EnumProcessModulesEx(HANDLE p, HMODULE *mods, DWORD cb, LPDWORD needed, DWORD) { return EnumProcessModules(p, mods, cb, needed); }
DWORD WINAPI GetModuleBaseNameA(HANDLE, HMODULE, LPSTR name, DWORD size) { if (!size) return 0; strlcpy(name, "GTA5.exe", size); return (DWORD)strlen(name); }
DWORD WINAPI GetModuleFileNameExA(HANDLE, HMODULE mod, LPSTR name, DWORD size) { return GetModuleFileNameA(mod, name, size); }
BOOL WINAPI GetModuleInformation(HANDLE, HMODULE mod, LPMODULEINFO info, DWORD)
{
	memset(info, 0, sizeof(*info));
	info->lpBaseOfDll = mod;
	info->SizeOfImage = 0x10000000;
	return TRUE;
}
BOOL WINAPI GetProcessMemoryInfo(HANDLE, PPROCESS_MEMORY_COUNTERS pmc, DWORD cb)
{
	memset(pmc, 0, cb);
	pmc->cb = cb;
	task_vm_info_data_t vm;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS)
	{
		pmc->WorkingSetSize = (SIZE_T)vm.phys_footprint;
		pmc->PeakWorkingSetSize = (SIZE_T)vm.ledger_phys_footprint_peak;
		pmc->PagefileUsage = (SIZE_T)vm.phys_footprint;
		pmc->PeakPagefileUsage = (SIZE_T)vm.ledger_phys_footprint_peak;
	}
	return TRUE;
}
BOOL WINAPI GetPerformanceInfo(PPERFORMANCE_INFORMATION info, DWORD cb)
{
	memset(info, 0, cb);
	info->cb = cb;
	MEMORYSTATUSEX m;
	m.dwLength = sizeof(m);
	GlobalMemoryStatusEx(&m);
	info->PageSize = 16384;
	info->PhysicalTotal = (SIZE_T)(m.ullTotalPhys / info->PageSize);
	info->PhysicalAvailable = (SIZE_T)(m.ullAvailPhys / info->PageSize);
	info->CommitLimit = info->PhysicalTotal * 2;
	info->CommitTotal = info->PhysicalTotal - info->PhysicalAvailable;
	info->ProcessCount = 1;
	info->ThreadCount = 1;
	return TRUE;
}

// ---------------------------------------------------------------- ws2_32 start-up (sockets themselves are BSD sockets)
int WINAPI WSAStartup(WORD version, LPWSADATA data)
{
	if (data)
	{
		memset(data, 0, sizeof(*data));
		data->wVersion = version;
		data->wHighVersion = MAKEWORD(2, 2);
		data->iMaxSockets = 1024;
		data->iMaxUdpDg = 65467;
		strlcpy(data->szDescription, "BSD sockets", sizeof(data->szDescription));
		strlcpy(data->szSystemStatus, "Running", sizeof(data->szSystemStatus));
	}
	return 0;
}
int WINAPI WSACleanup(void) { return 0; }
int WINAPI WSAGetLastError(void) { return errno; }	// compat winsock2.h defines the WSAE* codes as errno values
void WINAPI WSASetLastError(int err) { errno = err; }

// ---------------------------------------------------------------- gdi32 (device contexts exist only to answer GetDeviceCaps)
HDC WINAPI CreateDCA(LPCSTR, LPCSTR, LPCSTR, const void *) { return (HDC)(uintptr_t)4; }
HDC WINAPI CreateCompatibleDC(HDC) { return (HDC)(uintptr_t)4; }
BOOL WINAPI DeleteDC(HDC) { return TRUE; }
HFONT WINAPI CreateFontIndirectA(const LOGFONTA *) { return (HFONT)(uintptr_t)5; }
HGDIOBJ WINAPI GetStockObject(int) { return (HGDIOBJ)(uintptr_t)6; }
HGDIOBJ WINAPI SelectObject(HDC, HGDIOBJ obj) { return obj; }
BOOL WINAPI DeleteObject(HGDIOBJ) { return TRUE; }
int WINAPI GetDeviceCaps(HDC, int idx)
{
	switch (idx)
	{
	case LOGPIXELSX: case LOGPIXELSY: return 96;
	case BITSPIXEL: return 32;
	case PLANES: return 1;
	case HORZRES: return GetSystemMetrics(SM_CXSCREEN);
	case VERTRES: return GetSystemMetrics(SM_CYSCREEN);
	case DESKTOPHORZRES: return GetSystemMetrics(SM_CXSCREEN);
	case DESKTOPVERTRES: return GetSystemMetrics(SM_CYSCREEN);
	case VREFRESH:
	{
		int x, y, w, h, wx, wy, ww, wh, hz = 60;
		macwin_screen_info(0, &x, &y, &w, &h, &wx, &wy, &ww, &wh, &hz, NULL, 0);
		return hz;
	}
	case HORZSIZE: return GetSystemMetrics(SM_CXSCREEN) * 254 / 960;
	case VERTSIZE: return GetSystemMetrics(SM_CYSCREEN) * 254 / 960;
	default: return 0;
	}
}
COLORREF WINAPI SetTextColor(HDC, COLORREF c) { return c; }
COLORREF WINAPI SetBkColor(HDC, COLORREF c) { return c; }
int WINAPI SetBkMode(HDC, int mode) { return mode; }
HBRUSH WINAPI CreateSolidBrush(COLORREF) { return (HBRUSH)(uintptr_t)7; }
BOOL WINAPI GetTextExtentPoint32A(HDC, LPCSTR, int n, LPSIZE size) { size->cx = n * 8; size->cy = 16; return TRUE; }
BOOL WINAPI TextOutA(HDC, int, int, LPCSTR, int) { return TRUE; }
int WINAPI ExtEscape(HDC, int, int, LPCSTR, int, LPSTR) { return 0; }
HBITMAP WINAPI CreateCompatibleBitmap(HDC, int, int) { return NULL; }
HBITMAP WINAPI CreateDIBSection(HDC, const BITMAPINFO *, UINT, void **bits, HANDLE, DWORD) { if (bits) *bits = NULL; return NULL; }
BOOL WINAPI BitBlt(HDC, int, int, int, int, HDC, int, int, DWORD) { return FALSE; }
int WINAPI GetDIBits(HDC, HBITMAP, UINT, UINT, LPVOID, LPBITMAPINFO, UINT) { return 0; }

// ---------------------------------------------------------------- imm32 (macOS input methods aren't bridged)
HIMC WINAPI ImmGetContext(HWND) { return NULL; }
BOOL WINAPI ImmReleaseContext(HWND, HIMC) { return TRUE; }
LONG WINAPI ImmGetCompositionStringW(HIMC, DWORD, LPVOID, DWORD) { return IMM_ERROR_NODATA; }
BOOL WINAPI ImmSetCompositionStringW(HIMC, DWORD, LPCVOID, DWORD, LPCVOID, DWORD) { return FALSE; }
DWORD WINAPI ImmGetCandidateListW(HIMC, DWORD, LPCANDIDATELIST, DWORD) { return 0; }
BOOL WINAPI ImmGetConversionStatus(HIMC, LPDWORD conversion, LPDWORD sentence) { if (conversion) *conversion = 0; if (sentence) *sentence = 0; return FALSE; }
BOOL WINAPI ImmSetConversionStatus(HIMC, DWORD, DWORD) { return FALSE; }
BOOL WINAPI ImmNotifyIME(HIMC, DWORD, DWORD, DWORD) { return FALSE; }
HIMC WINAPI ImmAssociateContext(HWND, HIMC) { return NULL; }
BOOL WINAPI ImmAssociateContextEx(HWND, HIMC, DWORD) { return TRUE; }

// ---------------------------------------------------------------- locale names
int WINAPI GetSystemDefaultLocaleName(LPWSTR name, int n)
{
	const char *lang = getenv("LANG");
	std::string l = lang && *lang ? lang : "en_US";
	size_t dot = l.find('.');
	if (dot != std::string::npos) l.resize(dot);
	for (auto &c : l) if (c == '_') c = '-';
	std::u16string w = to_utf16(l.c_str());
	if (n <= (int)w.size()) return 0;
	memcpy(name, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
	return (int)w.size() + 1;
}
int WINAPI GetUserDefaultLocaleName(LPWSTR name, int n) { return GetSystemDefaultLocaleName(name, n); }

} // extern "C"
