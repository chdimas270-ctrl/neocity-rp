// ole32/oleaut32 subset. COM classes the game asks CoCreateInstance for (XAudio2, WIC, ...) don't
// exist on macOS; CoCreateInstance fails with REGDB_E_CLASSNOTREG and callers take their fallback.
#pragma once
WINCOMPAT_BEGIN
typedef enum tagCOINIT { COINIT_APARTMENTTHREADED = 0x2, COINIT_MULTITHREADED = 0x0, COINIT_DISABLE_OLE1DDE = 0x4, COINIT_SPEED_OVER_MEMORY = 0x8 } COINIT;
#define CLSCTX_INPROC_SERVER    0x1
#define CLSCTX_INPROC_HANDLER   0x2
#define CLSCTX_LOCAL_SERVER     0x4
#define CLSCTX_ALL              0x17
#define CLSCTX_INPROC           (CLSCTX_INPROC_SERVER | CLSCTX_INPROC_HANDLER)
HRESULT WINAPI CoInitialize(LPVOID reserved);
HRESULT WINAPI CoInitializeEx(LPVOID reserved, DWORD flags);
void WINAPI CoUninitialize(void);
HRESULT WINAPI CoCreateInstance(REFCLSID clsid, IUnknown *outer, DWORD ctx, REFIID iid, LPVOID *out);
HRESULT WINAPI CoInitializeSecurity(void *sd, LONG n, void *svc, void *reserved, DWORD authn, DWORD imp, void *auth, DWORD caps, void *reserved3);
HRESULT WINAPI CoSetProxyBlanket(IUnknown *proxy, DWORD authn, DWORD authz, OLECHAR *name, DWORD level, DWORD imp, void *auth, DWORD caps);
HRESULT WINAPI CoLockObjectExternal(IUnknown *obj, BOOL lock, BOOL lastUnlockReleases);
LPVOID WINAPI CoTaskMemAlloc(SIZE_T size);
void WINAPI CoTaskMemFree(LPVOID p);
HRESULT WINAPI CLSIDFromString(LPCOLESTR s, LPCLSID clsid);
HRESULT WINAPI CoCreateGuid(GUID *guid);
int WINAPI StringFromGUID2(REFGUID guid, LPOLESTR buf, int n);
BSTR WINAPI SysAllocString(const OLECHAR *s);
void WINAPI SysFreeString(BSTR s);
// OLE Automation VARIANT (only DxDiag's interface mentions it on macOS)
typedef unsigned short VARTYPE;
typedef short VARIANT_BOOL;
#define VARIANT_TRUE  ((VARIANT_BOOL)-1)
#define VARIANT_FALSE ((VARIANT_BOOL)0)
enum VARENUM { VT_EMPTY = 0, VT_NULL = 1, VT_I2 = 2, VT_I4 = 3, VT_R4 = 4, VT_R8 = 5, VT_BSTR = 8, VT_BOOL = 11,
               VT_I1 = 16, VT_UI1 = 17, VT_UI2 = 18, VT_UI4 = 19, VT_I8 = 20, VT_UI8 = 21, VT_INT = 22, VT_UINT = 23 };
typedef struct tagVARIANT {
	VARTYPE vt; WORD wReserved1, wReserved2, wReserved3;
	union { LONGLONG llVal; LONG lVal; BYTE bVal; SHORT iVal; FLOAT fltVal; DOUBLE dblVal; VARIANT_BOOL boolVal;
	        BSTR bstrVal; IUnknown *punkVal; PVOID byref; CHAR cVal; USHORT uiVal; ULONG ulVal; ULONGLONG ullVal; INT intVal; UINT uintVal; };
} VARIANT, *LPVARIANT, VARIANTARG, *LPVARIANTARG;
void WINAPI VariantInit(VARIANT *v);
HRESULT WINAPI VariantClear(VARIANT *v);
UINT WINAPI SysStringLen(BSTR s);
WINCOMPAT_END
