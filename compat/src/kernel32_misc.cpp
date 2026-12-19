// kernel32: errors, timing, virtual memory, heaps, modules, environment, code pages, system info.
#include "kobject.h"
#include "paths.h"
#include "utf.h"

#include <crt_externs.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/vm_map.h>
#include <libkern/OSCacheControl.h>	// vm_region_64: iOS has no mach_vm.h
#include <malloc/malloc.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mach/vm_statistics.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#include <map>
#include <mutex>
#include <string>

// Processor count; GTA5_CPUS overrides it (to give a Mac the iPhone's 6 cores when hunting device-dependent paths)
extern "C" int compat_CpuCount(void)
{
	static int n = [] {
		const char *e = getenv("GTA5_CPUS");
		int v = e ? atoi(e) : 0;
		return v > 0 ? v : (int)sysconf(_SC_NPROCESSORS_ONLN);
	}();
	return n;
}

namespace compat {

static thread_local DWORD t_lastError = 0;

// ---------------------------------------------------------------- virtual memory
// Windows reserves/commits in 4 KB pages with 64 KB allocation granularity; arm64 macOS pages are
// 16 KB. Reservations come from mmap (64 KB aligned); commit/decommit round outwards/inwards to
// whole 16 KB pages, so a 4 KB commit inside a reservation makes its whole 16 KB page accessible.
static const size_t kPage = 16384;
static const size_t kGranularity = 65536;
static std::mutex s_vmLock;
static std::map<uintptr_t, size_t> s_regions;	// reservation base -> size

static int ProtFrom(DWORD protect)
{
	switch (protect & 0xFF)
	{
	case PAGE_NOACCESS: return PROT_NONE;
	case PAGE_READONLY: return PROT_READ;
	case PAGE_READWRITE: case PAGE_WRITECOPY: return PROT_READ | PROT_WRITE;
	case PAGE_EXECUTE: return PROT_EXEC;
	case PAGE_EXECUTE_READ: return PROT_READ | PROT_EXEC;
	case PAGE_EXECUTE_READWRITE: case PAGE_EXECUTE_WRITECOPY: return PROT_READ | PROT_WRITE;	// no W+X without MAP_JIT
	default: return PROT_READ | PROT_WRITE;
	}
}

// VirtualAlloc's memory carries its own VM tag, so footprint breakdowns (user32_uikit.mm, vmmap) can tell it from malloc
static const int kVirtualAllocTag = VM_MAKE_TAG(VM_MEMORY_APPLICATION_SPECIFIC_1);

static void *Reserve(void *want, size_t size)
{
	size = (size + kGranularity - 1) & ~(kGranularity - 1);
	// over-allocate to get 64 KB alignment, then trim
	size_t span = size + (want ? 0 : kGranularity);
	void *p = mmap(want, span, PROT_NONE, MAP_PRIVATE | MAP_ANON | (want ? MAP_FIXED : 0), kVirtualAllocTag, 0);
	if (p == MAP_FAILED) return nullptr;
	if (want && p != want) { munmap(p, span); return nullptr; }
	uintptr_t base = (uintptr_t)p;
	if (!want)
	{
		uintptr_t aligned = (base + kGranularity - 1) & ~(uintptr_t)(kGranularity - 1);
		if (aligned > base) munmap((void *)base, aligned - base);
		uintptr_t end = aligned + size;
		if (base + span > end) munmap((void *)end, base + span - end);
		base = aligned;
	}
	{
		std::lock_guard<std::mutex> g(s_vmLock);
		s_regions[base] = size;
	}
	// the game's heaps, with who reserved them (image+offset: atos -o GTA5 -l 0x100000000 <0x100000000+offset>), so
	// the memory breakdown's reservations can be named
	if (size >= (8u << 20))
	{
		void *frames[8];
		const int n = backtrace(frames, 8);
		char line[512];
		int len = snprintf(line, sizeof(line), "[macport] VirtualAlloc reserved %zu MB at %#lx:", size >> 20, (unsigned long)base);
		for (int i = 2; i < n && len < (int)sizeof(line) - 48; i++)
		{
			Dl_info dl = {};
			dladdr(frames[i], &dl);
			const char *image = dl.dli_fname ? strrchr(dl.dli_fname, '/') : NULL;
			len += snprintf(line + len, sizeof(line) - len, " %s+%#lx", image ? image + 1 : "?",
			                (unsigned long)((uintptr_t)frames[i] - (uintptr_t)dl.dli_fbase));
		}
		fprintf(stderr, "%s\n", line);
	}
	return (void *)base;
}

static bool FindRegion(uintptr_t addr, uintptr_t *base, size_t *size)
{
	std::lock_guard<std::mutex> g(s_vmLock);
	auto it = s_regions.upper_bound(addr);
	if (it == s_regions.begin()) return false;
	--it;
	if (addr >= it->first + it->second) return false;
	*base = it->first; *size = it->second;
	return true;
}

// ---------------------------------------------------------------- modules
// HMODULEs: the executable is the Mach-O header; "system DLLs" the game probes (kernel32, user32,
// shcore, ...) are pseudo modules whose GetProcAddress looks up the compat runtime's exports.
// d3d11/dxgi are DXMT's dylibs (dlopen'ed on first LoadLibrary, looked up in the executable's
// directory, its ../Frameworks, or $GTA5_DXMT_DIR). Any other DLL fails to load, which every caller
// treats as "feature not available".
struct PseudoModule { const char *name; const char *dylib; void *dl; };
static PseudoModule s_systemModules[] = {
	{ "kernel32.dll" }, { "kernelbase.dll" }, { "user32.dll" }, { "gdi32.dll" }, { "advapi32.dll" }, { "shell32.dll" },
	{ "ole32.dll" }, { "oleaut32.dll" }, { "ntdll.dll" }, { "shcore.dll" }, { "ws2_32.dll" }, { "winmm.dll" },
#ifdef __ANDROID__
	{ "dxgi.dll", "libdxvk_dxgi.so" }, { "d3d11.dll", "libdxvk_d3d11.so" }, { "d3d10.dll" },
#else
	{ "dxgi.dll", "dxgi.dylib" }, { "d3d11.dll", "d3d11.dylib" }, { "d3d10.dll", "d3d10core.dylib" },
#endif
	{ "xinput1_4.dll" }, { "xinput1_3.dll" }, { "xinput9_1_0.dll" }, { "dinput8.dll" },
	{ "dwmapi.dll" }, { "version.dll" }, { "psapi.dll" }, { "imm32.dll" }, { "dbghelp.dll" }, { "powrprof.dll" },
};

static bool LoadDylib(PseudoModule *m)
{
	if (!m->dylib) return true;
	if (m->dl) return true;
#ifdef __ANDROID__
	m->dl = dlopen(m->dylib, RTLD_NOW | RTLD_LOCAL);	// by name: the linker looks in the app's own library folder
	if (!m->dl) fprintf(stderr, "[compat] %s: %s\n", m->dylib, dlerror());
	return m->dl != nullptr;
#endif
	char exe[PATH_MAX];
	uint32_t size = sizeof(exe);
	std::string exeDir = ".";
	if (_NSGetExecutablePath(exe, &size) == 0)
	{
		char real[PATH_MAX];
		exeDir = realpath(exe, real) ? real : exe;
		size_t slash = exeDir.rfind('/');
		exeDir = slash == std::string::npos ? "." : exeDir.substr(0, slash);
	}
	std::string dirs[5];
	int n = 0;
	if (const char *env = getenv("GTA5_DXMT_DIR")) dirs[n++] = env;
	dirs[n++] = exeDir + "/Frameworks";		// iOS app bundle
	dirs[n++] = exeDir;
	dirs[n++] = exeDir + "/../Frameworks";	// macOS app bundle
	dirs[n++] = exeDir + "/dxmt";
	for (int i = 0; i < n && !m->dl; i++)
	{
		std::string path = dirs[i] + "/" + m->dylib;
		m->dl = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
		if (!m->dl) fprintf(stderr, "[compat] %s: %s\n", path.c_str(), dlerror());
	}
	return m->dl != nullptr;
}

static PseudoModule *FindSystemModule(const std::string &name)
{
	std::string base = name;
	size_t slash = base.find_last_of("\\/");
	if (slash != std::string::npos) base = base.substr(slash + 1);
	for (auto &c : base) c = (char)tolower((unsigned char)c);
	if (base.find('.') == std::string::npos) base += ".dll";
	for (auto &m : s_systemModules) if (base == m.name) return &m;
	return nullptr;
}

// The executable's Mach-O header is its HMODULE (the compat runtime is a dylib of its own).
static HMODULE ExeModule() { return (HMODULE)_dyld_get_image_header(0); }

static bool IsPseudoModule(HMODULE h)
{
	return (PseudoModule *)h >= s_systemModules && (PseudoModule *)h < s_systemModules + sizeof(s_systemModules) / sizeof(s_systemModules[0]);
}

// ---------------------------------------------------------------- code pages
static int ToWide(const char *src, int srcLen, wchar_t *dst, int dstLen)
{
	if (!src) { SetLastError(ERROR_INVALID_PARAMETER); return 0; }
	size_t len = srcLen < 0 ? strlen(src) + 1 : (size_t)srcLen;	// -1 includes the terminator
	std::u16string w = to_utf16(src, len);
	if (dstLen == 0) return (int)w.size();
	if ((int)w.size() > dstLen) { SetLastError(ERROR_INSUFFICIENT_BUFFER); return 0; }
	memcpy(dst, w.data(), w.size() * sizeof(wchar_t));
	return (int)w.size();
}
static int ToNarrow(const wchar_t *src, int srcLen, char *dst, int dstLen)
{
	if (!src) { SetLastError(ERROR_INVALID_PARAMETER); return 0; }
	size_t len = srcLen < 0 ? wcslen(src) + 1 : (size_t)srcLen;
	std::string s = to_utf8(src, len);
	if (dstLen == 0) return (int)s.size();
	if ((int)s.size() > dstLen) { SetLastError(ERROR_INSUFFICIENT_BUFFER); return 0; }
	memcpy(dst, s.data(), s.size());
	return (int)s.size();
}

// ---------------------------------------------------------------- command line
static std::string BuildCommandLine()
{
	std::string cl = "\"" + ExecutablePath() + "\"";
	int argc = *_NSGetArgc();
	char **argv = *_NSGetArgv();
	for (int i = 1; i < argc; i++)
	{
		cl += " ";
		bool quote = strpbrk(argv[i], " \t") != nullptr;
		if (quote) cl += "\"";
		cl += argv[i];
		if (quote) cl += "\"";
	}
	return cl;
}

} // namespace compat

using namespace compat;

extern "C" {

// ---------------------------------------------------------------- errors / misc
DWORD WINAPI GetLastError(void) { return t_lastError; }
void WINAPI SetLastError(DWORD e) { t_lastError = e; }

void WINAPI Sleep(DWORD ms)
{
	if (ms == 0) { sched_yield(); return; }
	if (ms == INFINITE) { for (;;) pause(); }
	struct timespec ts = { (time_t)(ms / 1000), (long)(ms % 1000) * 1000000 };
	while (nanosleep(&ts, &ts) != 0 && errno == EINTR) {}
}
DWORD WINAPI SleepEx(DWORD ms, BOOL) { Sleep(ms); return 0; }
BOOL WINAPI SwitchToThread(void) { sched_yield(); return TRUE; }

BOOL WINAPI IsDebuggerPresent(void)
{
	struct kinfo_proc info;
	size_t size = sizeof(info);
	int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
	memset(&info, 0, sizeof(info));
	if (sysctl(mib, 4, &info, &size, NULL, 0) != 0) return FALSE;
	return (info.kp_proc.p_flag & P_TRACED) != 0;
}
void WINAPI OutputDebugStringA(LPCSTR s) { if (s) fputs(s, stderr); }
void WINAPI OutputDebugStringW(LPCWSTR s) { if (s) fputs(to_utf8(s).c_str(), stderr); }
// Windows' ExitProcess doesn't run the exe's C++ static destructors (only the CRT's exit() does, and GTA5.exe calls
// ExitProcess directly). Running them here crashed after the benchmark: fwAssetStore's destructor freed into rage
// heaps that were already gone.
DECLSPEC_NORETURN void WINAPI ExitProcess(UINT code) { fflush(NULL); _exit((int)code); }
BOOL WINAPI TerminateProcess(HANDLE h, UINT code)
{
	if (h == (HANDLE)(LONG_PTR)-1) _exit((int)code);
	SetLastError(ERROR_ACCESS_DENIED);
	return FALSE;
}
int WINAPI MulDiv(int a, int b, int c)
{
	if (c == 0) return -1;
	long long r = (long long)a * b;
	r = (r >= 0) == (c > 0) ? (r + (c > 0 ? c : -c) / 2) / c : (r - (c > 0 ? c : -c) / 2) / c;
	return (r > INT_MAX || r < INT_MIN) ? -1 : (int)r;
}
PVOID WINAPI EncodePointer(PVOID p) { return p; }
PVOID WINAPI DecodePointer(PVOID p) { return p; }
BOOL WINAPI IsProcessorFeaturePresent(DWORD f)
{
	switch (f)
	{
	case PF_XMMI_INSTRUCTIONS_AVAILABLE: case PF_XMMI64_INSTRUCTIONS_AVAILABLE:
	case PF_SSE3_INSTRUCTIONS_AVAILABLE: case PF_COMPARE_EXCHANGE_DOUBLE:
	case PF_RDTSC_INSTRUCTION_AVAILABLE: case PF_NX_ENABLED:
		return TRUE;	// what sse2neon / the compat layer provide
	default:
		return FALSE;
	}
}

DWORD WINAPI FormatMessageA(DWORD flags, LPCVOID, DWORD id, DWORD, LPSTR buf, DWORD size, va_list *)
{
	char msg[64];
	snprintf(msg, sizeof(msg), "Error %u", (unsigned)id);
	size_t n = strlen(msg);
	if (flags & FORMAT_MESSAGE_ALLOCATE_BUFFER)
	{
		char *p = (char *)LocalAlloc(LMEM_FIXED, n + 1);
		memcpy(p, msg, n + 1);
		*(LPSTR *)buf = p;
		return (DWORD)n;
	}
	if (!size) return 0;
	strlcpy(buf, msg, size);
	return (DWORD)(n < size ? n : size - 1);
}
DWORD WINAPI FormatMessageW(DWORD flags, LPCVOID, DWORD id, DWORD, LPWSTR buf, DWORD size, va_list *)
{
	char msg[64];
	snprintf(msg, sizeof(msg), "Error %u", (unsigned)id);
	std::u16string w = to_utf16(msg);
	if (flags & FORMAT_MESSAGE_ALLOCATE_BUFFER)
	{
		wchar_t *p = (wchar_t *)LocalAlloc(LMEM_FIXED, (w.size() + 1) * sizeof(wchar_t));
		memcpy(p, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
		*(LPWSTR *)buf = p;
		return (DWORD)w.size();
	}
	if (size <= w.size()) return 0;
	memcpy(buf, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
	return (DWORD)w.size();
}

// ---------------------------------------------------------------- time
BOOL WINAPI QueryPerformanceCounter(LARGE_INTEGER *c) { c->QuadPart = (LONGLONG)mach_absolute_time(); return TRUE; }
BOOL WINAPI QueryPerformanceFrequency(LARGE_INTEGER *f)
{
	static LONGLONG freq = 0;
	if (!freq)
	{
		mach_timebase_info_data_t tb;
		mach_timebase_info(&tb);
		freq = (LONGLONG)(1000000000.0 * tb.denom / tb.numer);	// 24 MHz on Apple Silicon
	}
	f->QuadPart = freq;
	return TRUE;
}
DWORD WINAPI GetTickCount(void) { return (DWORD)NowMs(); }
ULONGLONG WINAPI GetTickCount64(void) { return NowMs(); }
DWORD WINAPI timeGetTime(void) { return (DWORD)NowMs(); }
MMRESULT WINAPI timeBeginPeriod(UINT) { return TIMERR_NOERROR; }
MMRESULT WINAPI timeEndPeriod(UINT) { return TIMERR_NOERROR; }

static void ToSystemTime(const struct tm &tm, long ms, LPSYSTEMTIME st)
{
	st->wYear = (WORD)(tm.tm_year + 1900);
	st->wMonth = (WORD)(tm.tm_mon + 1);
	st->wDayOfWeek = (WORD)tm.tm_wday;
	st->wDay = (WORD)tm.tm_mday;
	st->wHour = (WORD)tm.tm_hour;
	st->wMinute = (WORD)tm.tm_min;
	st->wSecond = (WORD)tm.tm_sec;
	st->wMilliseconds = (WORD)ms;
}
void WINAPI GetSystemTime(LPSYSTEMTIME st)
{
	struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
	struct tm tm; gmtime_r(&ts.tv_sec, &tm);
	ToSystemTime(tm, ts.tv_nsec / 1000000, st);
}
void WINAPI GetLocalTime(LPSYSTEMTIME st)
{
	struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
	struct tm tm; localtime_r(&ts.tv_sec, &tm);
	ToSystemTime(tm, ts.tv_nsec / 1000000, st);
}
static const uint64_t kEpochDelta = 11644473600ull;
void WINAPI GetSystemTimeAsFileTime(LPFILETIME ft)
{
	struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
	uint64_t t = ((uint64_t)ts.tv_sec + kEpochDelta) * 10000000ull + (uint64_t)ts.tv_nsec / 100;
	ft->dwLowDateTime = (DWORD)t; ft->dwHighDateTime = (DWORD)(t >> 32);
}
BOOL WINAPI FileTimeToSystemTime(const FILETIME *ft, LPSYSTEMTIME st)
{
	uint64_t t = ((uint64_t)ft->dwHighDateTime << 32) | ft->dwLowDateTime;
	time_t secs = (time_t)(t / 10000000ull) - (time_t)kEpochDelta;
	struct tm tm; gmtime_r(&secs, &tm);
	ToSystemTime(tm, (long)((t % 10000000ull) / 10000), st);
	return TRUE;
}
BOOL WINAPI SystemTimeToFileTime(const SYSTEMTIME *st, LPFILETIME ft)
{
	struct tm tm = {};
	tm.tm_year = st->wYear - 1900; tm.tm_mon = st->wMonth - 1; tm.tm_mday = st->wDay;
	tm.tm_hour = st->wHour; tm.tm_min = st->wMinute; tm.tm_sec = st->wSecond;
	time_t secs = timegm(&tm);
	uint64_t t = ((uint64_t)secs + kEpochDelta) * 10000000ull + (uint64_t)st->wMilliseconds * 10000ull;
	ft->dwLowDateTime = (DWORD)t; ft->dwHighDateTime = (DWORD)(t >> 32);
	return TRUE;
}
static long UtcOffsetSeconds(time_t at)
{
	struct tm tm; localtime_r(&at, &tm);
	return tm.tm_gmtoff;
}
BOOL WINAPI FileTimeToLocalFileTime(const FILETIME *in, LPFILETIME out)
{
	uint64_t t = ((uint64_t)in->dwHighDateTime << 32) | in->dwLowDateTime;
	t += (int64_t)UtcOffsetSeconds(time(NULL)) * 10000000ll;
	out->dwLowDateTime = (DWORD)t; out->dwHighDateTime = (DWORD)(t >> 32);
	return TRUE;
}
BOOL WINAPI LocalFileTimeToFileTime(const FILETIME *in, LPFILETIME out)
{
	uint64_t t = ((uint64_t)in->dwHighDateTime << 32) | in->dwLowDateTime;
	t -= (int64_t)UtcOffsetSeconds(time(NULL)) * 10000000ll;
	out->dwLowDateTime = (DWORD)t; out->dwHighDateTime = (DWORD)(t >> 32);
	return TRUE;
}
LONG WINAPI CompareFileTime(const FILETIME *a, const FILETIME *b)
{
	uint64_t x = ((uint64_t)a->dwHighDateTime << 32) | a->dwLowDateTime;
	uint64_t y = ((uint64_t)b->dwHighDateTime << 32) | b->dwLowDateTime;
	return x < y ? -1 : x > y ? 1 : 0;
}
BOOL WINAPI SystemTimeToTzSpecificLocalTime(const void *, const SYSTEMTIME *utc, LPSYSTEMTIME local)
{
	FILETIME ft, lft;
	SystemTimeToFileTime(utc, &ft);
	FileTimeToLocalFileTime(&ft, &lft);
	return FileTimeToSystemTime(&lft, local);
}
DWORD WINAPI GetTimeZoneInformation(LPTIME_ZONE_INFORMATION tz)
{
	memset(tz, 0, sizeof(*tz));
	time_t now = time(NULL);
	struct tm tm; localtime_r(&now, &tm);
	tz->Bias = (LONG)(-(tm.tm_gmtoff / 60));
	std::u16string name = to_utf16(tm.tm_zone ? tm.tm_zone : "UTC");
	for (size_t i = 0; i < name.size() && i < 31; i++) tz->StandardName[i] = tz->DaylightName[i] = name[i];
	return tm.tm_isdst > 0 ? TIME_ZONE_ID_DAYLIGHT : TIME_ZONE_ID_STANDARD;
}

// ---------------------------------------------------------------- virtual memory
LPVOID WINAPI VirtualAlloc(LPVOID addr, SIZE_T size, DWORD type, DWORD protect)
{
	if (!size) { SetLastError(ERROR_INVALID_PARAMETER); return NULL; }
	uintptr_t base = 0; size_t rsize = 0;
	bool inRegion = addr && FindRegion((uintptr_t)addr, &base, &rsize);
	void *p = addr;
	if ((type & MEM_RESERVE) || !inRegion)
	{
		if (inRegion) { SetLastError(ERROR_INVALID_ADDRESS); return NULL; }
		void *want = addr ? (void *)((uintptr_t)addr & ~(uintptr_t)(kGranularity - 1)) : nullptr;
		p = Reserve(want, size + ((uintptr_t)addr - (uintptr_t)want));
		if (!p) { SetLastError(ERROR_NOT_ENOUGH_MEMORY); return NULL; }
		if (addr) p = addr;
	}
	if (type & MEM_COMMIT)
	{
		uintptr_t s = (uintptr_t)p & ~(uintptr_t)(kPage - 1);
		uintptr_t e = ((uintptr_t)p + size + kPage - 1) & ~(uintptr_t)(kPage - 1);
		if (mprotect((void *)s, e - s, ProtFrom(protect)) != 0) { SetLastError(ERROR_NOT_ENOUGH_MEMORY); return NULL; }
	}
	return p;
}
LPVOID WINAPI VirtualAllocEx(HANDLE, LPVOID addr, SIZE_T size, DWORD type, DWORD protect) { return VirtualAlloc(addr, size, type, protect); }
// the game's heaps by use and bucket, from the game (game/Core/main.cpp, batch 53); the iOS memory log printed it
// until 2026-10-26 and nothing reads it now, but GTA5 still registers it
int (*g_compatMemoryReport)(char *buf, int size);
extern "C" void compat_SetMemoryReport(int (*fn)(char *buf, int size)) { g_compatMemoryReport = fn; }

BOOL WINAPI VirtualFree(LPVOID addr, SIZE_T size, DWORD type)
{
	uintptr_t base; size_t rsize;
	if (!FindRegion((uintptr_t)addr, &base, &rsize)) { SetLastError(ERROR_INVALID_ADDRESS); return FALSE; }
	if (type & MEM_RELEASE)
	{
		if ((uintptr_t)addr != base || size != 0) { SetLastError(ERROR_INVALID_PARAMETER); return FALSE; }
		munmap((void *)base, rsize);
		std::lock_guard<std::mutex> g(s_vmLock);
		s_regions.erase(base);
		return TRUE;
	}
	if (type & MEM_DECOMMIT)
	{
		if (size == 0) size = rsize - ((uintptr_t)addr - base);
		uintptr_t s = ((uintptr_t)addr + kPage - 1) & ~(uintptr_t)(kPage - 1);	// whole pages only
		uintptr_t e = ((uintptr_t)addr + size) & ~(uintptr_t)(kPage - 1);
		if (e > s)
		{
			// replace with fresh inaccessible pages (returns the memory to the system)
			mmap((void *)s, e - s, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, kVirtualAllocTag, 0);
		}
		return TRUE;
	}
	SetLastError(ERROR_INVALID_PARAMETER);
	return FALSE;
}

BOOL WINAPI VirtualProtect(LPVOID addr, SIZE_T size, DWORD protect, PDWORD old)
{
	if (old) *old = PAGE_READWRITE;
	// 4 KB Windows pages inside 16 KB macOS pages: granting access covers every page the range
	// touches; taking access away (guard pages: rage's sysMemVirtualAllocate puts a 4 KB no-access
	// page right after each buffer) only affects pages wholly inside it, or the buffer would lose its end.
	const int prot = ProtFrom(protect);
	const bool restrict = !(prot & PROT_WRITE);
	uintptr_t s, e;
	if (restrict)
	{
		s = ((uintptr_t)addr + kPage - 1) & ~(uintptr_t)(kPage - 1);
		e = ((uintptr_t)addr + size) & ~(uintptr_t)(kPage - 1);
		if (e <= s) return TRUE;
	}
	else
	{
		s = (uintptr_t)addr & ~(uintptr_t)(kPage - 1);
		e = ((uintptr_t)addr + size + kPage - 1) & ~(uintptr_t)(kPage - 1);
	}
	if (mprotect((void *)s, e - s, prot) != 0) { SetLastError(ERROR_INVALID_ADDRESS); return FALSE; }
	return TRUE;
}

// The top of this process's address space (the kernel's own figure; MACH_VM_MAX_ADDRESS if it has none). VirtualQuery
// answers MEM_FREE from the last mapping up to it and fails above it, as Windows does past the highest application
// address. Before 2026-11-19 a gap was answered one 16 KB page at a time and nothing ever failed, so the game's
// free-memory walks (sysMemTotalFreeAppMemory, sysMemLargestFreeBlock: "for (p = 0; VirtualQueryEx(...) ==
// sizeof(info); p += info.RegionSize)") never ended: the iPhone 6s (2009 MB, the first device under GetStreamingMemory's
// 2.5 GB "lower end machine" line) hung in one at the first streaming allocation until the hang detector ended the game.
static uintptr_t AddressSpaceTop()
{
	static uintptr_t s_Top;	// a benign race: every thread computes the same value
	if (!s_Top)
	{
		task_vm_info_data_t v;
		mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
		uintptr_t top = 0;
		if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n) == KERN_SUCCESS && n >= TASK_VM_INFO_REV2_COUNT)
			top = (uintptr_t)v.max_address;
		s_Top = top ? top : (uintptr_t)MACH_VM_MAX_ADDRESS;
	}
	return s_Top;
}

SIZE_T WINAPI VirtualQuery(LPCVOID addr, PMEMORY_BASIC_INFORMATION info, SIZE_T len)
{
	if (len < sizeof(*info)) return 0;
	memset(info, 0, sizeof(*info));
	uintptr_t page = (uintptr_t)addr & ~(uintptr_t)(kPage - 1);
	uintptr_t base; size_t rsize;
	if (FindRegion((uintptr_t)addr, &base, &rsize))
	{
		info->AllocationBase = (PVOID)base;
		info->BaseAddress = (PVOID)page;
		info->RegionSize = base + rsize - page;
		info->State = MEM_COMMIT;
		info->Protect = info->AllocationProtect = PAGE_READWRITE;
		info->Type = MEM_PRIVATE;
		return sizeof(*info);
	}
	const uintptr_t top = AddressSpaceTop();
	if (page >= top)
	{
		SetLastError(ERROR_INVALID_PARAMETER);	// above the address space: ends a walk
		return 0;
	}
	// anything else: ask the kernel about the containing VM region
	vm_address_t a = page;
	vm_size_t s = 0;
	vm_region_basic_info_data_64_t vinfo;
	mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
	mach_port_t obj;
	const kern_return_t kr = vm_region_64(mach_task_self(), &a, &s, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&vinfo, &count, &obj);
	if (kr != KERN_SUCCESS || a > page)
	{	// a gap: free up to the next mapping, or up to the top past the last one (one answer per gap)
		const uintptr_t next = (kr == KERN_SUCCESS && (uintptr_t)a < top) ? (uintptr_t)a : top;
		info->BaseAddress = (PVOID)page;
		info->RegionSize = next - page;
		info->State = MEM_FREE;
		info->Protect = PAGE_NOACCESS;
		return sizeof(*info);
	}
	info->AllocationBase = (PVOID)a;
	info->BaseAddress = (PVOID)page;
	info->RegionSize = a + s - page;
	info->State = MEM_COMMIT;
	info->Protect = info->AllocationProtect = (vinfo.protection & VM_PROT_WRITE) ? PAGE_READWRITE : (vinfo.protection & VM_PROT_READ) ? PAGE_READONLY : PAGE_NOACCESS;
	info->Type = MEM_PRIVATE;
	return sizeof(*info);
}
SIZE_T WINAPI VirtualQueryEx(HANDLE, LPCVOID addr, PMEMORY_BASIC_INFORMATION info, SIZE_T len) { return VirtualQuery(addr, info, len); }
BOOL WINAPI VirtualLock(LPVOID addr, SIZE_T size) { return mlock(addr, size) == 0; }
BOOL WINAPI VirtualUnlock(LPVOID addr, SIZE_T size) { return munlock(addr, size) == 0; }
UINT WINAPI GetWriteWatch(DWORD, PVOID, SIZE_T, PVOID *, ULONG_PTR *count, LPDWORD) { if (count) *count = 0; return 1; }
UINT WINAPI ResetWriteWatch(LPVOID, SIZE_T) { return 1; }
// libSystem's call (the builtin needs compiler-rt's __clear_cache, which only Apple's toolchain links for iOS)
BOOL WINAPI FlushInstructionCache(HANDLE, LPCVOID addr, SIZE_T size) { if (addr && size) sys_icache_invalidate((void *)addr, size); return TRUE; }

// ---------------------------------------------------------------- heaps (malloc)
HANDLE WINAPI GetProcessHeap(void) { return (HANDLE)(uintptr_t)0x48454150; }	// any non-null token
HANDLE WINAPI HeapCreate(DWORD, SIZE_T, SIZE_T) { return GetProcessHeap(); }
BOOL WINAPI HeapDestroy(HANDLE) { return TRUE; }
LPVOID WINAPI HeapAlloc(HANDLE, DWORD flags, SIZE_T size)
{
	void *p = (flags & HEAP_ZERO_MEMORY) ? calloc(1, size ? size : 1) : malloc(size ? size : 1);
	if (!p) SetLastError(ERROR_NOT_ENOUGH_MEMORY);
	return p;
}
LPVOID WINAPI HeapReAlloc(HANDLE, DWORD flags, LPVOID p, SIZE_T size)
{
	size_t old = p ? malloc_size(p) : 0;
	void *n = realloc(p, size ? size : 1);
	if (n && (flags & HEAP_ZERO_MEMORY) && size > old) memset((char *)n + old, 0, size - old);
	return n;
}
BOOL WINAPI HeapFree(HANDLE, DWORD, LPVOID p) { free(p); return TRUE; }
SIZE_T WINAPI HeapSize(HANDLE, DWORD, LPCVOID p) { return malloc_size(p); }
HGLOBAL WINAPI GlobalAlloc(UINT flags, SIZE_T size) { return (flags & GMEM_ZEROINIT) ? calloc(1, size ? size : 1) : malloc(size ? size : 1); }
LPVOID WINAPI GlobalLock(HGLOBAL h) { return h; }
BOOL WINAPI GlobalUnlock(HGLOBAL) { return TRUE; }
HGLOBAL WINAPI GlobalFree(HGLOBAL h) { free(h); return NULL; }
SIZE_T WINAPI GlobalSize(HGLOBAL h) { return malloc_size(h); }
HLOCAL WINAPI LocalAlloc(UINT flags, SIZE_T size) { return (flags & LMEM_ZEROINIT) ? calloc(1, size ? size : 1) : malloc(size ? size : 1); }
LPVOID WINAPI LocalLock(HLOCAL h) { return h; }
BOOL WINAPI LocalUnlock(HLOCAL) { return TRUE; }
HLOCAL WINAPI LocalFree(HLOCAL h) { free(h); return NULL; }

// ---------------------------------------------------------------- system information
BOOL WINAPI GlobalMemoryStatusEx(LPMEMORYSTATUSEX m)
{
	uint64_t total = 0; size_t sz = sizeof(total);
	sysctlbyname("hw.memsize", &total, &sz, NULL, 0);
	vm_statistics64_data_t vm;
	mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
	uint64_t avail = total / 2;
	if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS)
		avail = ((uint64_t)vm.free_count + vm.inactive_count + vm.purgeable_count + vm.external_page_count) * (uint64_t)vm_page_size;
	if (avail > total) avail = total;
	m->dwMemoryLoad = total ? (DWORD)(100 - avail * 100 / total) : 0;
	m->ullTotalPhys = total;
	m->ullAvailPhys = avail;
	m->ullTotalPageFile = total * 2;
	m->ullAvailPageFile = avail + total;
	m->ullTotalVirtual = 0x7FFFFFFFFFFFull;
	m->ullAvailVirtual = 0x7FFFFFFFFFFFull - total;
	m->ullAvailExtendedVirtual = 0;
	return TRUE;
}

static void FillSystemInfo(LPSYSTEM_INFO si)
{
	memset(si, 0, sizeof(*si));
	si->wProcessorArchitecture = PROCESSOR_ARCHITECTURE_AMD64;	// the PC code paths are the x64 ones
	si->dwPageSize = 4096;										// what the PC code assumes; see VirtualAlloc
	si->lpMinimumApplicationAddress = (LPVOID)0x10000;
	si->lpMaximumApplicationAddress = (LPVOID)0x7FFFFFFEFFFFull;
	int n = compat_CpuCount();
	si->dwActiveProcessorMask = n >= 64 ? ~(DWORD_PTR)0 : (((DWORD_PTR)1 << n) - 1);
	si->dwNumberOfProcessors = (DWORD)n;
	si->dwProcessorType = 8664;
	si->dwAllocationGranularity = (DWORD)kGranularity;
	si->wProcessorLevel = 6;
}
void WINAPI GetSystemInfo(LPSYSTEM_INFO si) { FillSystemInfo(si); }
void WINAPI GetNativeSystemInfo(LPSYSTEM_INFO si) { FillSystemInfo(si); }

// One RelationProcessorCore entry per core (no SMT on Apple Silicon), one cache entry per level,
// one package, one NUMA node.
BOOL WINAPI GetLogicalProcessorInformation(PSYSTEM_LOGICAL_PROCESSOR_INFORMATION buf, PDWORD len)
{
	int cores = compat_CpuCount();
	DWORD n = (DWORD)cores + 2 + 3;
	DWORD need = n * (DWORD)sizeof(SYSTEM_LOGICAL_PROCESSOR_INFORMATION);
	if (!buf || *len < need) { *len = need; SetLastError(ERROR_INSUFFICIENT_BUFFER); return FALSE; }
	memset(buf, 0, need);
	ULONG_PTR all = cores >= 64 ? ~(ULONG_PTR)0 : (((ULONG_PTR)1 << cores) - 1);
	DWORD i = 0;
	for (int c = 0; c < cores; c++, i++) { buf[i].ProcessorMask = (ULONG_PTR)1 << c; buf[i].Relationship = RelationProcessorCore; }
	buf[i].ProcessorMask = all; buf[i].Relationship = RelationProcessorPackage; i++;
	buf[i].ProcessorMask = all; buf[i].Relationship = RelationNumaNode; i++;
	const struct { BYTE level; DWORD size; PROCESSOR_CACHE_TYPE type; } caches[3] = {
		{ 1, 128 * 1024, CacheData }, { 2, 4 * 1024 * 1024, CacheUnified }, { 3, 8 * 1024 * 1024, CacheUnified } };
	for (int c = 0; c < 3; c++, i++)
	{
		buf[i].ProcessorMask = all;
		buf[i].Relationship = RelationCache;
		buf[i].Cache.Level = caches[c].level;
		buf[i].Cache.Associativity = 8;
		buf[i].Cache.LineSize = 128;
		buf[i].Cache.Size = caches[c].size;
		buf[i].Cache.Type = caches[c].type;
	}
	*len = need;
	return TRUE;
}

// Report Windows 10 22H2; the PC code only checks for >= Vista/7/8 features.
static void FillVersion(DWORD *major, DWORD *minor, DWORD *build, DWORD *platform)
{
	*major = 10; *minor = 0; *build = 19045; *platform = VER_PLATFORM_WIN32_NT;
}
BOOL WINAPI GetVersionExA(LPOSVERSIONINFOA v)
{
	FillVersion(&v->dwMajorVersion, &v->dwMinorVersion, &v->dwBuildNumber, &v->dwPlatformId);
	memset(v->szCSDVersion, 0, sizeof(v->szCSDVersion));
	if (v->dwOSVersionInfoSize >= sizeof(OSVERSIONINFOEXA))
	{
		LPOSVERSIONINFOEXA x = (LPOSVERSIONINFOEXA)v;
		x->wServicePackMajor = x->wServicePackMinor = 0;
		x->wSuiteMask = 0;
		x->wProductType = VER_NT_WORKSTATION;
	}
	return TRUE;
}
BOOL WINAPI VerifyVersionInfoA(LPOSVERSIONINFOEXA info, DWORD, DWORDLONG)
{
	// the game asks "at least X"; Windows 10 is at least anything it asks for
	if (info && info->dwOSVersionInfoSize == sizeof(*info) && info->dwMajorVersion == 0) GetVersionExA((LPOSVERSIONINFOA)info);
	return TRUE;
}
BOOL WINAPI VerifyVersionInfoW(LPOSVERSIONINFOEXW, DWORD, DWORDLONG) { return TRUE; }
ULONGLONG WINAPI VerSetConditionMask(ULONGLONG mask, DWORD typeMask, BYTE cond)
{
	for (int bit = 0; bit < 8; bit++) if (typeMask & (1u << bit)) mask |= (ULONGLONG)(cond & 7) << (bit * 3);
	return mask;
}
UINT WINAPI GetSystemFirmwareTable(DWORD, DWORD, PVOID, DWORD) { return 0; }

BOOL WINAPI GetComputerNameA(LPSTR buf, LPDWORD size)
{
	char host[256] = "Mac";
	gethostname(host, sizeof(host));
	char *dot = strchr(host, '.'); if (dot) *dot = 0;
	DWORD n = (DWORD)strlen(host);
	if (*size <= n) { *size = n + 1; SetLastError(ERROR_BUFFER_OVERFLOW); return FALSE; }
	memcpy(buf, host, n + 1);
	*size = n;
	return TRUE;
}
BOOL WINAPI GetComputerNameW(LPWSTR buf, LPDWORD size)
{
	char host[256]; DWORD hn = sizeof(host);
	if (!GetComputerNameA(host, &hn)) return FALSE;
	std::u16string w = to_utf16(host);
	if (*size <= w.size()) { *size = (DWORD)w.size() + 1; SetLastError(ERROR_BUFFER_OVERFLOW); return FALSE; }
	memcpy(buf, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
	*size = (DWORD)w.size();
	return TRUE;
}

EXECUTION_STATE WINAPI SetThreadExecutionState(EXECUTION_STATE s)
{
	static EXECUTION_STATE prev = ES_CONTINUOUS;
	EXECUTION_STATE old = prev;
	prev = s;
	return old;
}

// ---------------------------------------------------------------- modules
HMODULE WINAPI GetModuleHandleA(LPCSTR name)
{
	if (!name) return ExeModule();
	if (PseudoModule *m = FindSystemModule(name)) return (HMODULE)m;
	SetLastError(ERROR_MOD_NOT_FOUND);
	return NULL;
}
HMODULE WINAPI GetModuleHandleW(LPCWSTR name) { return name ? GetModuleHandleA(to_utf8(name).c_str()) : GetModuleHandleA(NULL); }
BOOL WINAPI GetModuleHandleExA(DWORD flags, LPCSTR name, HMODULE *mod)
{
	if (flags & GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS) { *mod = ExeModule(); return TRUE; }
	*mod = GetModuleHandleA(name);
	return *mod != NULL;
}
BOOL WINAPI GetModuleHandleExW(DWORD flags, LPCWSTR name, HMODULE *mod)
{
	if (flags & GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS) { *mod = ExeModule(); return TRUE; }
	*mod = GetModuleHandleW(name);
	return *mod != NULL;
}
HMODULE WINAPI LoadLibraryA(LPCSTR name)
{
	if (!name) { SetLastError(ERROR_INVALID_PARAMETER); return NULL; }
	if (PseudoModule *m = FindSystemModule(name))
	{
		if (LoadDylib(m)) return (HMODULE)m;
	}
	SetLastError(ERROR_MOD_NOT_FOUND);
	return NULL;
}
HMODULE WINAPI LoadLibraryW(LPCWSTR name) { return name ? LoadLibraryA(to_utf8(name).c_str()) : NULL; }
HMODULE WINAPI LoadLibraryExA(LPCSTR name, HANDLE, DWORD) { return LoadLibraryA(name); }
HMODULE WINAPI LoadLibraryExW(LPCWSTR name, HANDLE, DWORD) { return LoadLibraryW(name); }
BOOL WINAPI FreeLibrary(HMODULE) { return TRUE; }
FARPROC WINAPI GetProcAddress(HMODULE mod, LPCSTR name)
{
	if ((uintptr_t)name < 0x10000) { SetLastError(ERROR_PROC_NOT_FOUND); return NULL; }	// by ordinal: no
	if (mod == ExeModule() || IsPseudoModule(mod))
	{
		PseudoModule *m = IsPseudoModule(mod) ? (PseudoModule *)mod : nullptr;
		void *p = (m && m->dl) ? dlsym(m->dl, name) : dlsym(RTLD_DEFAULT, name);
		if (p) return (FARPROC)p;
	}
	SetLastError(ERROR_PROC_NOT_FOUND);
	return NULL;
}
DWORD WINAPI GetModuleFileNameA(HMODULE mod, LPSTR buf, DWORD size)
{
	if (mod && mod != ExeModule()) { SetLastError(ERROR_MOD_NOT_FOUND); return 0; }
	const std::string &p = ExecutablePath();
	if (!size) return 0;
	strlcpy(buf, p.c_str(), size);
	if (p.size() >= size) { SetLastError(ERROR_INSUFFICIENT_BUFFER); return size; }
	return (DWORD)p.size();
}
DWORD WINAPI GetModuleFileNameW(HMODULE mod, LPWSTR buf, DWORD size)
{
	if (mod && mod != ExeModule()) { SetLastError(ERROR_MOD_NOT_FOUND); return 0; }
	std::u16string w = to_utf16(ExecutablePath().c_str());
	if (!size) return 0;
	size_t n = w.size() < size - 1 ? w.size() : size - 1;
	memcpy(buf, w.data(), n * sizeof(wchar_t));
	buf[n] = 0;
	if (w.size() >= size) { SetLastError(ERROR_INSUFFICIENT_BUFFER); return size; }
	return (DWORD)n;
}

// ---------------------------------------------------------------- environment / command line
DWORD WINAPI GetEnvironmentVariableA(LPCSTR name, LPSTR buf, DWORD size)
{
	const char *v = getenv(name);
	if (!v) { SetLastError(ERROR_ENVVAR_NOT_FOUND); return 0; }
	DWORD n = (DWORD)strlen(v);
	if (size <= n) return n + 1;
	memcpy(buf, v, n + 1);
	return n;
}
DWORD WINAPI GetEnvironmentVariableW(LPCWSTR name, LPWSTR buf, DWORD size)
{
	const char *v = getenv(to_utf8(name).c_str());
	if (!v) { SetLastError(ERROR_ENVVAR_NOT_FOUND); return 0; }
	std::u16string w = to_utf16(v);
	if (size <= w.size()) return (DWORD)w.size() + 1;
	memcpy(buf, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
	return (DWORD)w.size();
}
BOOL WINAPI SetEnvironmentVariableA(LPCSTR name, LPCSTR value)
{
	return (value ? setenv(name, value, 1) : unsetenv(name)) == 0;
}
LPWCH WINAPI GetEnvironmentStringsW(void)
{
	std::u16string all;
	for (char **e = *_NSGetEnviron(); *e; ++e) { all += to_utf16(*e); all.push_back(0); }
	all.push_back(0);
	wchar_t *p = (wchar_t *)malloc(all.size() * sizeof(wchar_t));
	memcpy(p, all.data(), all.size() * sizeof(wchar_t));
	return p;
}
BOOL WINAPI FreeEnvironmentStringsW(LPWCH p) { free(p); return TRUE; }
DWORD WINAPI ExpandEnvironmentStringsA(LPCSTR src, LPSTR dst, DWORD size)
{
	std::string out;
	for (const char *p = src; *p; ++p)
	{
		const char *end;
		if (*p == '%' && (end = strchr(p + 1, '%')) != nullptr)
		{
			std::string name(p + 1, end);
			const char *v = getenv(name.c_str());
			if (v) { out += v; p = end; continue; }
		}
		out.push_back(*p);
	}
	if (size > out.size()) memcpy(dst, out.c_str(), out.size() + 1);
	return (DWORD)out.size() + 1;
}
LPSTR WINAPI GetCommandLineA(void)
{
	static std::string cl = BuildCommandLine();
	return (LPSTR)cl.c_str();
}
LPWSTR WINAPI GetCommandLineW(void)
{
	static std::u16string cl = to_utf16(BuildCommandLine().c_str());
	return (LPWSTR)cl.c_str();
}

// ---------------------------------------------------------------- code pages / strings
UINT WINAPI GetACP(void) { return CP_UTF8; }
UINT WINAPI GetOEMCP(void) { return CP_UTF8; }
BOOL WINAPI IsValidCodePage(UINT cp) { return cp == CP_UTF8 || cp == CP_ACP || cp == 1252 || cp == 437; }
BOOL WINAPI GetCPInfo(UINT, LPCPINFO info) { memset(info, 0, sizeof(*info)); info->MaxCharSize = 4; info->DefaultChar[0] = '?'; return TRUE; }
int WINAPI MultiByteToWideChar(UINT, DWORD, LPCSTR src, int srcLen, LPWSTR dst, int dstLen) { return ToWide(src, srcLen, dst, dstLen); }
int WINAPI WideCharToMultiByte(UINT, DWORD, LPCWSTR src, int srcLen, LPSTR dst, int dstLen, LPCSTR, LPBOOL usedDefault)
{
	if (usedDefault) *usedDefault = FALSE;
	return ToNarrow(src, srcLen, dst, dstLen);
}
LPSTR WINAPI lstrcpyA(LPSTR d, LPCSTR s) { return strcpy(d, s); }
LPWSTR WINAPI lstrcpyW(LPWSTR d, LPCWSTR s) { return wcscpy(d, s); }
LPSTR WINAPI lstrcpynA(LPSTR d, LPCSTR s, int n) { if (n > 0) strlcpy(d, s, (size_t)n); return d; }
LPSTR WINAPI lstrcatA(LPSTR d, LPCSTR s) { return strcat(d, s); }
LPWSTR WINAPI lstrcatW(LPWSTR d, LPCWSTR s) { return wcscat(d, s); }
int WINAPI lstrlenA(LPCSTR s) { return s ? (int)strlen(s) : 0; }
int WINAPI lstrlenW(LPCWSTR s) { return s ? (int)wcslen(s) : 0; }
int WINAPI lstrcmpiA(LPCSTR a, LPCSTR b) { return strcasecmp(a, b); }
int WINAPI lstrcmpA(LPCSTR a, LPCSTR b) { return strcmp(a, b); }
BOOL WINAPI GetStringTypeW(DWORD type, LPCWSTR s, int n, LPWORD out)
{
	if (n < 0) n = (int)wcslen(s) + 1;
	for (int i = 0; i < n; i++)
	{
		wint_t c = (wint_t)(uint16_t)s[i];
		WORD t = 0;
		if (type == CT_CTYPE1)
		{
			if (iswupper(c)) t |= C1_UPPER;
			if (iswlower(c)) t |= C1_LOWER;
			if (iswdigit(c)) t |= C1_DIGIT;
			if (iswspace(c)) t |= C1_SPACE;
			if (iswpunct(c)) t |= C1_PUNCT;
			if (iswcntrl(c)) t |= C1_CNTRL;
			if (c == ' ' || c == '\t') t |= C1_BLANK;
			if (iswxdigit(c)) t |= C1_XDIGIT;
			if (iswalpha(c)) t |= C1_ALPHA;
		}
		out[i] = t;
	}
	return TRUE;
}

// Language: from the macOS preferred language (LANG set by the launcher, else English).
static LANGID LangFromLocale()
{
	const char *l = getenv("GTA5_LANGUAGE");
	if (!l) l = getenv("LANG");
	if (!l) return 0x0409;
	struct { const char *prefix; LANGID id; } map[] = {
		{ "en_GB", 0x0809 }, { "en", 0x0409 }, { "fr", 0x040C }, { "de", 0x0407 }, { "it", 0x0410 }, { "es_MX", 0x080A },
		{ "es", 0x0C0A }, { "pt", 0x0416 }, { "pl", 0x0415 }, { "ru", 0x0419 }, { "ko", 0x0412 }, { "zh_TW", 0x0404 },
		{ "zh-Hant", 0x0404 }, { "zh", 0x0804 }, { "ja", 0x0411 },
	};
	for (auto &m : map) if (!strncmp(l, m.prefix, strlen(m.prefix))) return m.id;
	return 0x0409;
}
LCID WINAPI GetUserDefaultLCID(void) { return LangFromLocale(); }
LCID WINAPI GetSystemDefaultLCID(void) { return LangFromLocale(); }
LANGID WINAPI GetUserDefaultLangID(void) { return LangFromLocale(); }
LANGID WINAPI GetSystemDefaultLangID(void) { return LangFromLocale(); }
LANGID WINAPI GetUserDefaultUILanguage(void) { return LangFromLocale(); }
LANGID WINAPI GetSystemDefaultUILanguage(void) { return LangFromLocale(); }

// ---------------------------------------------------------------- debugging helpers
USHORT WINAPI RtlCaptureStackBackTrace(ULONG skip, ULONG count, PVOID *frames, PULONG hash)
{
	void *buf[128];
	int n = backtrace(buf, 128);
	int first = (int)skip + 1;
	int got = 0;
	for (int i = first; i < n && got < (int)count; i++) frames[got++] = buf[i];
	if (hash) { ULONG h = 0; for (int i = 0; i < got; i++) h += (ULONG)(uintptr_t)frames[i]; *hash = h; }
	return (USHORT)got;
}
BOOL WINAPI GetThreadContext(HANDLE, LPCONTEXT) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
HRESULT WINAPI WerSetFlags(DWORD) { return S_OK; }
HANDLE WINAPI CreateToolhelp32Snapshot(DWORD, DWORD) { SetLastError(ERROR_NOT_SUPPORTED); return INVALID_HANDLE_VALUE; }
BOOL WINAPI Thread32First(HANDLE, LPTHREADENTRY32) { return FALSE; }
BOOL WINAPI Thread32Next(HANDLE, LPTHREADENTRY32) { return FALSE; }

// ---------------------------------------------------------------- console (none)
BOOL WINAPI AllocConsole(void) { return TRUE; }
BOOL WINAPI FreeConsole(void) { return TRUE; }
BOOL WINAPI AttachConsole(DWORD) { return FALSE; }
HWND WINAPI GetConsoleWindow(void) { return NULL; }
UINT WINAPI GetConsoleCP(void) { return CP_UTF8; }
BOOL WINAPI GetConsoleMode(HANDLE, LPDWORD mode) { if (mode) *mode = 0; return TRUE; }
BOOL WINAPI SetConsoleMode(HANDLE, DWORD) { return TRUE; }
BOOL WINAPI SetConsoleTextAttribute(HANDLE, WORD) { return TRUE; }
BOOL WINAPI SetConsoleTitleA(LPCSTR) { return TRUE; }
BOOL WINAPI WriteConsoleA(HANDLE h, const VOID *buf, DWORD n, LPDWORD written, LPVOID)
{
	fwrite(buf, 1, n, h == (HANDLE)(LONG_PTR)-12 ? stderr : stdout);
	if (written) *written = n;
	return TRUE;
}
BOOL WINAPI WriteConsoleW(HANDLE h, const VOID *buf, DWORD n, LPDWORD written, LPVOID)
{
	std::string s = to_utf8((const wchar_t *)buf, n);
	fwrite(s.data(), 1, s.size(), h == (HANDLE)(LONG_PTR)-12 ? stderr : stdout);
	if (written) *written = n;
	return TRUE;
}
BOOL WINAPI ReadConsoleW(HANDLE, LPVOID, DWORD, LPDWORD read, LPVOID) { if (read) *read = 0; return FALSE; }
BOOL WINAPI CreatePipe(PHANDLE, PHANDLE, LPSECURITY_ATTRIBUTES, DWORD) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
BOOL WINAPI PeekNamedPipe(HANDLE, LPVOID, DWORD, LPDWORD, LPDWORD, LPDWORD) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }

} // extern "C"
