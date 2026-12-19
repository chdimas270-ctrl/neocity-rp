// Shell link (.lnk) interfaces, declaration only: CoCreateInstance(CLSID_ShellLink) fails on macOS,
// so Self Radio's shortcut resolver returns "no target".
#pragma once
#include <windows.h>

#define STGM_READ           0x00000000L
#define SLGP_SHORTPATH      0x0001
#define SLGP_UNCPRIORITY    0x0002
#define SLGP_RAWPATH        0x0004
#define SLR_NO_UI           0x0001
#define SLR_UPDATE          0x0004

#ifdef __cplusplus
struct IPersistFile : public IUnknown
{
	virtual HRESULT STDMETHODCALLTYPE GetClassID(CLSID *clsid) = 0;
	virtual HRESULT STDMETHODCALLTYPE IsDirty() = 0;
	virtual HRESULT STDMETHODCALLTYPE Load(LPCOLESTR name, DWORD mode) = 0;
	virtual HRESULT STDMETHODCALLTYPE Save(LPCOLESTR name, BOOL remember) = 0;
	virtual HRESULT STDMETHODCALLTYPE SaveCompleted(LPCOLESTR name) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetCurFile(LPOLESTR *name) = 0;
};

struct IShellLinkW : public IUnknown
{
	virtual HRESULT STDMETHODCALLTYPE GetPath(LPWSTR file, int cch, WIN32_FIND_DATAW *fd, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetIDList(void **pidl) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetIDList(const void *pidl) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDescription(LPWSTR name, int cch) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetDescription(LPCWSTR name) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetWorkingDirectory(LPWSTR dir, int cch) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetWorkingDirectory(LPCWSTR dir) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetArguments(LPWSTR args, int cch) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetArguments(LPCWSTR args) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetHotkey(WORD *hotkey) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetHotkey(WORD hotkey) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetShowCmd(int *cmd) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetShowCmd(int cmd) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetIconLocation(LPWSTR path, int cch, int *icon) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetIconLocation(LPCWSTR path, int icon) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetRelativePath(LPCWSTR path, DWORD reserved) = 0;
	virtual HRESULT STDMETHODCALLTYPE Resolve(HWND hwnd, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetPath(LPCWSTR file) = 0;
};

DEFINE_GUID(IID_IPersistFile, 0x0000010b, 0x0000, 0x0000, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46)
DEFINE_GUID(IID_IShellLinkW, 0x000214F9, 0x0000, 0x0000, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46)
#endif
