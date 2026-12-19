// kernel32 subset (declarations; implemented in compat/src).
#pragma once

WINCOMPAT_BEGIN

// ---------------------------------------------------------------- errors / misc
DWORD WINAPI GetLastError(void);
void WINAPI SetLastError(DWORD err);
void WINAPI Sleep(DWORD ms);
DWORD WINAPI SleepEx(DWORD ms, BOOL alertable);
BOOL WINAPI SwitchToThread(void);
BOOL WINAPI IsDebuggerPresent(void);
void WINAPI OutputDebugStringA(LPCSTR s);
void WINAPI OutputDebugStringW(LPCWSTR s);
#define OutputDebugString OutputDebugStringA
DECLSPEC_NORETURN void WINAPI ExitProcess(UINT code);
BOOL WINAPI TerminateProcess(HANDLE process, UINT code);
int WINAPI MulDiv(int a, int b, int c);
PVOID WINAPI EncodePointer(PVOID p);
PVOID WINAPI DecodePointer(PVOID p);
BOOL WINAPI IsProcessorFeaturePresent(DWORD feature);
#define PF_XMMI_INSTRUCTIONS_AVAILABLE      6
#define PF_XMMI64_INSTRUCTIONS_AVAILABLE    10
#define PF_SSE3_INSTRUCTIONS_AVAILABLE      13
#define PF_SSE4_1_INSTRUCTIONS_AVAILABLE    37
#define PF_SSE4_2_INSTRUCTIONS_AVAILABLE    38
#define PF_AVX_INSTRUCTIONS_AVAILABLE       39
#define PF_AVX2_INSTRUCTIONS_AVAILABLE      40

#define FORMAT_MESSAGE_ALLOCATE_BUFFER  0x00000100
#define FORMAT_MESSAGE_IGNORE_INSERTS   0x00000200
#define FORMAT_MESSAGE_FROM_STRING      0x00000400
#define FORMAT_MESSAGE_FROM_HMODULE     0x00000800
#define FORMAT_MESSAGE_FROM_SYSTEM      0x00001000
#define FORMAT_MESSAGE_ARGUMENT_ARRAY   0x00002000
#define FORMAT_MESSAGE_MAX_WIDTH_MASK   0x000000FF
DWORD WINAPI FormatMessageA(DWORD flags, LPCVOID source, DWORD msgId, DWORD langId, LPSTR buf, DWORD size, va_list *args);
DWORD WINAPI FormatMessageW(DWORD flags, LPCVOID source, DWORD msgId, DWORD langId, LPWSTR buf, DWORD size, va_list *args);
#define FormatMessage FormatMessageA
#define LANG_NEUTRAL        0x00
#define LANG_ENGLISH        0x09
#define SUBLANG_DEFAULT     0x01
#define SUBLANG_NEUTRAL     0x00
#define SUBLANG_ENGLISH_US  0x01

// NT native types (RageSec's papi uses them in typedefs only)
typedef LONG NTSTATUS;
#define NT_SUCCESS(s) (((NTSTATUS)(s)) >= 0)
#define STATUS_SUCCESS ((NTSTATUS)0)
typedef struct _OSVERSIONINFOW {
	DWORD dwOSVersionInfoSize, dwMajorVersion, dwMinorVersion, dwBuildNumber, dwPlatformId; WCHAR szCSDVersion[128];
} OSVERSIONINFOW, *LPOSVERSIONINFOW, RTL_OSVERSIONINFOW, *PRTL_OSVERSIONINFOW;

// ---------------------------------------------------------------- handles / waiting
#define INFINITE            0xFFFFFFFF
#define STATUS_WAIT_0       ((DWORD)0x00000000)
#define WAIT_ABANDONED_0    WAIT_ABANDONED
#define WAIT_IO_COMPLETION  0x000000C0
#define MAXIMUM_WAIT_OBJECTS 64
#define STILL_ACTIVE        259
#define SYNCHRONIZE                 0x00100000
#define STANDARD_RIGHTS_REQUIRED    0x000F0000
#define EVENT_ALL_ACCESS            0x1F0003
#define EVENT_MODIFY_STATE          0x0002
#define MUTEX_ALL_ACCESS            0x1F0001
#define SEMAPHORE_ALL_ACCESS        0x1F0003
#define HANDLE_FLAG_INHERIT             0x00000001
#define HANDLE_FLAG_PROTECT_FROM_CLOSE  0x00000002

BOOL WINAPI CloseHandle(HANDLE h);
BOOL WINAPI DuplicateHandle(HANDLE srcProcess, HANDLE src, HANDLE dstProcess, LPHANDLE dst, DWORD access, BOOL inherit, DWORD options);
BOOL WINAPI SetHandleInformation(HANDLE h, DWORD mask, DWORD flags);
DWORD WINAPI WaitForSingleObject(HANDLE h, DWORD ms);
DWORD WINAPI WaitForSingleObjectEx(HANDLE h, DWORD ms, BOOL alertable);
DWORD WINAPI WaitForMultipleObjects(DWORD count, const HANDLE *handles, BOOL waitAll, DWORD ms);
DWORD WINAPI WaitForMultipleObjectsEx(DWORD count, const HANDLE *handles, BOOL waitAll, DWORD ms, BOOL alertable);
DWORD WINAPI SignalObjectAndWait(HANDLE toSignal, HANDLE toWait, DWORD ms, BOOL alertable);

HANDLE WINAPI CreateEventA(LPSECURITY_ATTRIBUTES sa, BOOL manualReset, BOOL initialState, LPCSTR name);
HANDLE WINAPI CreateEventW(LPSECURITY_ATTRIBUTES sa, BOOL manualReset, BOOL initialState, LPCWSTR name);
#define CREATE_EVENT_MANUAL_RESET   0x00000001
#define CREATE_EVENT_INITIAL_SET    0x00000002
HANDLE WINAPI CreateEventExA(LPSECURITY_ATTRIBUTES sa, LPCSTR name, DWORD flags, DWORD access);
HANDLE WINAPI CreateEventExW(LPSECURITY_ATTRIBUTES sa, LPCWSTR name, DWORD flags, DWORD access);
HANDLE WINAPI OpenEventA(DWORD access, BOOL inherit, LPCSTR name);
BOOL WINAPI SetEvent(HANDLE h);
BOOL WINAPI ResetEvent(HANDLE h);
BOOL WINAPI PulseEvent(HANDLE h);
HANDLE WINAPI CreateMutexA(LPSECURITY_ATTRIBUTES sa, BOOL initialOwner, LPCSTR name);
HANDLE WINAPI CreateMutexW(LPSECURITY_ATTRIBUTES sa, BOOL initialOwner, LPCWSTR name);
HANDLE WINAPI OpenMutexA(DWORD access, BOOL inherit, LPCSTR name);
BOOL WINAPI ReleaseMutex(HANDLE h);
HANDLE WINAPI CreateSemaphoreA(LPSECURITY_ATTRIBUTES sa, LONG initial, LONG maximum, LPCSTR name);
HANDLE WINAPI CreateSemaphoreW(LPSECURITY_ATTRIBUTES sa, LONG initial, LONG maximum, LPCWSTR name);
HANDLE WINAPI CreateSemaphoreExA(LPSECURITY_ATTRIBUTES sa, LONG initial, LONG maximum, LPCSTR name, DWORD flags, DWORD access);
HANDLE WINAPI CreateSemaphoreExW(LPSECURITY_ATTRIBUTES sa, LONG initial, LONG maximum, LPCWSTR name, DWORD flags, DWORD access);
BOOL WINAPI ReleaseSemaphore(HANDLE h, LONG count, LPLONG previous);
#define CreateEvent CreateEventA
#define CreateEventEx CreateEventExA
#define OpenEvent OpenEventA
#define CreateMutex CreateMutexA
#define OpenMutex OpenMutexA
#define CreateSemaphore CreateSemaphoreA
#define CreateSemaphoreEx CreateSemaphoreExA

// ---------------------------------------------------------------- critical sections, SRW, condition variables
typedef struct _RTL_CRITICAL_SECTION {
	void *DebugInfo;      // (void*)-1 once initialized, as on Windows; rage treats 0 as "not initialized" and skips locking
	LONG LockCount;
	LONG RecursionCount;
	HANDLE OwningThread;
	HANDLE LockSemaphore;
	ULONG_PTR SpinCount;
} CRITICAL_SECTION, *LPCRITICAL_SECTION, *PCRITICAL_SECTION, RTL_CRITICAL_SECTION;
void WINAPI InitializeCriticalSection(LPCRITICAL_SECTION cs);
BOOL WINAPI InitializeCriticalSectionAndSpinCount(LPCRITICAL_SECTION cs, DWORD spin);
BOOL WINAPI InitializeCriticalSectionEx(LPCRITICAL_SECTION cs, DWORD spin, DWORD flags);
DWORD WINAPI SetCriticalSectionSpinCount(LPCRITICAL_SECTION cs, DWORD spin);
void WINAPI DeleteCriticalSection(LPCRITICAL_SECTION cs);
void WINAPI EnterCriticalSection(LPCRITICAL_SECTION cs);
void WINAPI LeaveCriticalSection(LPCRITICAL_SECTION cs);
BOOL WINAPI TryEnterCriticalSection(LPCRITICAL_SECTION cs);

typedef struct _RTL_SRWLOCK { PVOID Ptr; } SRWLOCK, *PSRWLOCK;
#define SRWLOCK_INIT {0}
void WINAPI InitializeSRWLock(PSRWLOCK l);
void WINAPI AcquireSRWLockExclusive(PSRWLOCK l);
void WINAPI ReleaseSRWLockExclusive(PSRWLOCK l);
void WINAPI AcquireSRWLockShared(PSRWLOCK l);
void WINAPI ReleaseSRWLockShared(PSRWLOCK l);
BOOLEAN WINAPI TryAcquireSRWLockExclusive(PSRWLOCK l);
BOOLEAN WINAPI TryAcquireSRWLockShared(PSRWLOCK l);
typedef struct _RTL_CONDITION_VARIABLE { PVOID Ptr; } CONDITION_VARIABLE, *PCONDITION_VARIABLE;
#define CONDITION_VARIABLE_INIT {0}
void WINAPI InitializeConditionVariable(PCONDITION_VARIABLE cv);
BOOL WINAPI SleepConditionVariableCS(PCONDITION_VARIABLE cv, PCRITICAL_SECTION cs, DWORD ms);
BOOL WINAPI SleepConditionVariableSRW(PCONDITION_VARIABLE cv, PSRWLOCK l, DWORD ms, ULONG flags);
void WINAPI WakeConditionVariable(PCONDITION_VARIABLE cv);
void WINAPI WakeAllConditionVariable(PCONDITION_VARIABLE cv);

// ---------------------------------------------------------------- threads / processes
#define THREAD_PRIORITY_IDLE            (-15)
#define THREAD_PRIORITY_LOWEST          (-2)
#define THREAD_PRIORITY_BELOW_NORMAL    (-1)
#define THREAD_PRIORITY_NORMAL          0
#define THREAD_PRIORITY_ABOVE_NORMAL    1
#define THREAD_PRIORITY_HIGHEST         2
#define THREAD_PRIORITY_TIME_CRITICAL   15
#define THREAD_PRIORITY_ERROR_RETURN    (0x7fffffff)
#define CREATE_SUSPENDED                0x00000004
#define STACK_SIZE_PARAM_IS_A_RESERVATION 0x00010000
#define THREAD_ALL_ACCESS               0x1FFFFF
#define THREAD_QUERY_INFORMATION        0x0040
#define THREAD_SUSPEND_RESUME           0x0002
#define THREAD_GET_CONTEXT              0x0008
#define PROCESS_ALL_ACCESS              0x1FFFFF
#define PROCESS_QUERY_INFORMATION       0x0400
#define PROCESS_QUERY_LIMITED_INFORMATION 0x1000
#define PROCESS_VM_READ                 0x0010
#define PROCESS_TERMINATE               0x0001
#define NORMAL_PRIORITY_CLASS           0x00000020
#define HIGH_PRIORITY_CLASS             0x00000080
#define ABOVE_NORMAL_PRIORITY_CLASS     0x00008000
#define BELOW_NORMAL_PRIORITY_CLASS     0x00004000
#define IDLE_PRIORITY_CLASS             0x00000040
#define REALTIME_PRIORITY_CLASS         0x00000100
#define CREATE_NO_WINDOW                0x08000000
#define CREATE_NEW_CONSOLE              0x00000010
#define DETACHED_PROCESS                0x00000008

HANDLE WINAPI CreateThread(LPSECURITY_ATTRIBUTES sa, SIZE_T stack, LPTHREAD_START_ROUTINE fn, LPVOID param, DWORD flags, LPDWORD tid);
HANDLE WINAPI GetCurrentThread(void);
DWORD WINAPI GetCurrentThreadId(void);
DWORD WINAPI GetThreadId(HANDLE thread);
HANDLE WINAPI OpenThread(DWORD access, BOOL inherit, DWORD tid);
BOOL WINAPI SetThreadPriority(HANDLE thread, int prio);
int WINAPI GetThreadPriority(HANDLE thread);
BOOL WINAPI SetThreadPriorityBoost(HANDLE thread, BOOL disable);
DWORD_PTR WINAPI SetThreadAffinityMask(HANDLE thread, DWORD_PTR mask);
DWORD WINAPI SetThreadIdealProcessor(HANDLE thread, DWORD proc);
DWORD WINAPI SuspendThread(HANDLE thread);
DWORD WINAPI ResumeThread(HANDLE thread);
BOOL WINAPI GetExitCodeThread(HANDLE thread, LPDWORD code);
BOOL WINAPI TerminateThread(HANDLE thread, DWORD code);
DECLSPEC_NORETURN void WINAPI ExitThread(DWORD code);
HRESULT WINAPI SetThreadDescription(HANDLE thread, PCWSTR desc);
HANDLE WINAPI GetCurrentProcess(void);
DWORD WINAPI GetCurrentProcessId(void);
DWORD WINAPI GetProcessId(HANDLE process);
HANDLE WINAPI OpenProcess(DWORD access, BOOL inherit, DWORD pid);
BOOL WINAPI GetExitCodeProcess(HANDLE process, LPDWORD code);
BOOL WINAPI GetProcessAffinityMask(HANDLE process, PDWORD_PTR processMask, PDWORD_PTR systemMask);
BOOL WINAPI SetProcessAffinityMask(HANDLE process, DWORD_PTR mask);
BOOL WINAPI SetPriorityClass(HANDLE process, DWORD cls);
DWORD WINAPI GetPriorityClass(HANDLE process);
BOOL WINAPI SetProcessPriorityBoost(HANDLE process, BOOL disable);
BOOL WINAPI GetProcessTimes(HANDLE process, LPFILETIME creation, LPFILETIME exit, LPFILETIME kernel, LPFILETIME user);
BOOL WINAPI GetThreadTimes(HANDLE thread, LPFILETIME creation, LPFILETIME exit, LPFILETIME kernel, LPFILETIME user);

typedef struct _STARTUPINFOA {
	DWORD cb; LPSTR lpReserved, lpDesktop, lpTitle;
	DWORD dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
	WORD wShowWindow, cbReserved2; LPBYTE lpReserved2;
	HANDLE hStdInput, hStdOutput, hStdError;
} STARTUPINFOA, *LPSTARTUPINFOA;
typedef struct _STARTUPINFOW {
	DWORD cb; LPWSTR lpReserved, lpDesktop, lpTitle;
	DWORD dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
	WORD wShowWindow, cbReserved2; LPBYTE lpReserved2;
	HANDLE hStdInput, hStdOutput, hStdError;
} STARTUPINFOW, *LPSTARTUPINFOW;
typedef STARTUPINFOA STARTUPINFO, *LPSTARTUPINFO;
#define STARTF_USESHOWWINDOW    0x00000001
#define STARTF_USESTDHANDLES    0x00000100
typedef struct _PROCESS_INFORMATION { HANDLE hProcess, hThread; DWORD dwProcessId, dwThreadId; } PROCESS_INFORMATION, *LPPROCESS_INFORMATION;
BOOL WINAPI CreateProcessA(LPCSTR app, LPSTR cmd, LPSECURITY_ATTRIBUTES pa, LPSECURITY_ATTRIBUTES ta, BOOL inherit, DWORD flags, LPVOID env, LPCSTR dir, LPSTARTUPINFOA si, LPPROCESS_INFORMATION pi);
BOOL WINAPI CreateProcessW(LPCWSTR app, LPWSTR cmd, LPSECURITY_ATTRIBUTES pa, LPSECURITY_ATTRIBUTES ta, BOOL inherit, DWORD flags, LPVOID env, LPCWSTR dir, LPSTARTUPINFOW si, LPPROCESS_INFORMATION pi);
#define CreateProcess CreateProcessA
void WINAPI GetStartupInfoA(LPSTARTUPINFOA si);
void WINAPI GetStartupInfoW(LPSTARTUPINFOW si);
LPSTR WINAPI GetCommandLineA(void);
LPWSTR WINAPI GetCommandLineW(void);
#define GetCommandLine GetCommandLineA

// ---------------------------------------------------------------- TLS / fibers
#define TLS_OUT_OF_INDEXES ((DWORD)0xFFFFFFFF)
DWORD WINAPI TlsAlloc(void);
BOOL WINAPI TlsFree(DWORD idx);
LPVOID WINAPI TlsGetValue(DWORD idx);
BOOL WINAPI TlsSetValue(DWORD idx, LPVOID value);
typedef void (WINAPI *PFLS_CALLBACK_FUNCTION)(PVOID);
DWORD WINAPI FlsAlloc(PFLS_CALLBACK_FUNCTION cb);
BOOL WINAPI FlsFree(DWORD idx);
PVOID WINAPI FlsGetValue(DWORD idx);
BOOL WINAPI FlsSetValue(DWORD idx, PVOID value);

// ---------------------------------------------------------------- time
BOOL WINAPI QueryPerformanceCounter(LARGE_INTEGER *count);
BOOL WINAPI QueryPerformanceFrequency(LARGE_INTEGER *freq);
DWORD WINAPI GetTickCount(void);
ULONGLONG WINAPI GetTickCount64(void);
void WINAPI GetSystemTime(LPSYSTEMTIME t);
void WINAPI GetLocalTime(LPSYSTEMTIME t);
void WINAPI GetSystemTimeAsFileTime(LPFILETIME t);
BOOL WINAPI FileTimeToSystemTime(const FILETIME *ft, LPSYSTEMTIME st);
BOOL WINAPI SystemTimeToFileTime(const SYSTEMTIME *st, LPFILETIME ft);
BOOL WINAPI FileTimeToLocalFileTime(const FILETIME *ft, LPFILETIME local);
BOOL WINAPI LocalFileTimeToFileTime(const FILETIME *local, LPFILETIME ft);
LONG WINAPI CompareFileTime(const FILETIME *a, const FILETIME *b);
BOOL WINAPI SystemTimeToTzSpecificLocalTime(const void *tz, const SYSTEMTIME *utc, LPSYSTEMTIME local);
typedef struct _TIME_ZONE_INFORMATION {
	LONG Bias; WCHAR StandardName[32]; SYSTEMTIME StandardDate; LONG StandardBias;
	WCHAR DaylightName[32]; SYSTEMTIME DaylightDate; LONG DaylightBias;
} TIME_ZONE_INFORMATION, *PTIME_ZONE_INFORMATION, *LPTIME_ZONE_INFORMATION;
#define TIME_ZONE_ID_INVALID    ((DWORD)0xFFFFFFFF)
#define TIME_ZONE_ID_UNKNOWN    0
#define TIME_ZONE_ID_STANDARD   1
#define TIME_ZONE_ID_DAYLIGHT   2
DWORD WINAPI GetTimeZoneInformation(LPTIME_ZONE_INFORMATION tz);
int WINAPI GetDateFormatA(LCID locale, DWORD flags, const SYSTEMTIME *date, LPCSTR fmt, LPSTR out, int cch);
int WINAPI GetDateFormatW(LCID locale, DWORD flags, const SYSTEMTIME *date, LPCWSTR fmt, LPWSTR out, int cch);
int WINAPI GetTimeFormatA(LCID locale, DWORD flags, const SYSTEMTIME *time, LPCSTR fmt, LPSTR out, int cch);
int WINAPI GetTimeFormatW(LCID locale, DWORD flags, const SYSTEMTIME *time, LPCWSTR fmt, LPWSTR out, int cch);

// ---------------------------------------------------------------- memory
#define MEM_COMMIT          0x00001000
#define MEM_RESERVE         0x00002000
#define MEM_DECOMMIT        0x00004000
#define MEM_RELEASE         0x00008000
#define MEM_FREE            0x00010000
#define MEM_PRIVATE         0x00020000
#define MEM_MAPPED          0x00040000
#define MEM_RESET           0x00080000
#define MEM_TOP_DOWN        0x00100000
#define MEM_WRITE_WATCH     0x00200000
#define MEM_PHYSICAL        0x00400000
#define MEM_LARGE_PAGES     0x20000000
#define MEM_IMAGE           0x01000000
#define PAGE_NOACCESS           0x01
#define PAGE_READONLY           0x02
#define PAGE_READWRITE          0x04
#define PAGE_WRITECOPY          0x08
#define PAGE_EXECUTE            0x10
#define PAGE_EXECUTE_READ       0x20
#define PAGE_EXECUTE_READWRITE  0x40
#define PAGE_EXECUTE_WRITECOPY  0x80
#define PAGE_GUARD              0x100
#define PAGE_NOCACHE            0x200
#define PAGE_WRITECOMBINE       0x400
#define WRITE_WATCH_FLAG_RESET  0x01
typedef struct _MEMORY_BASIC_INFORMATION {
	PVOID BaseAddress; PVOID AllocationBase; DWORD AllocationProtect; WORD PartitionId;
	SIZE_T RegionSize; DWORD State; DWORD Protect; DWORD Type;
} MEMORY_BASIC_INFORMATION, *PMEMORY_BASIC_INFORMATION;
LPVOID WINAPI VirtualAlloc(LPVOID addr, SIZE_T size, DWORD type, DWORD protect);
LPVOID WINAPI VirtualAllocEx(HANDLE process, LPVOID addr, SIZE_T size, DWORD type, DWORD protect);
BOOL WINAPI VirtualFree(LPVOID addr, SIZE_T size, DWORD type);
BOOL WINAPI VirtualProtect(LPVOID addr, SIZE_T size, DWORD protect, PDWORD oldProtect);
SIZE_T WINAPI VirtualQuery(LPCVOID addr, PMEMORY_BASIC_INFORMATION info, SIZE_T len);
SIZE_T WINAPI VirtualQueryEx(HANDLE process, LPCVOID addr, PMEMORY_BASIC_INFORMATION info, SIZE_T len);
BOOL WINAPI VirtualLock(LPVOID addr, SIZE_T size);
BOOL WINAPI VirtualUnlock(LPVOID addr, SIZE_T size);
UINT WINAPI GetWriteWatch(DWORD flags, PVOID base, SIZE_T size, PVOID *addresses, ULONG_PTR *count, LPDWORD granularity);
UINT WINAPI ResetWriteWatch(LPVOID base, SIZE_T size);
BOOL WINAPI FlushInstructionCache(HANDLE process, LPCVOID addr, SIZE_T size);

#define HEAP_NO_SERIALIZE           0x00000001
#define HEAP_GENERATE_EXCEPTIONS    0x00000004
#define HEAP_ZERO_MEMORY            0x00000008
#define HEAP_REALLOC_IN_PLACE_ONLY  0x00000010
HANDLE WINAPI GetProcessHeap(void);
HANDLE WINAPI HeapCreate(DWORD options, SIZE_T initial, SIZE_T maximum);
BOOL WINAPI HeapDestroy(HANDLE heap);
LPVOID WINAPI HeapAlloc(HANDLE heap, DWORD flags, SIZE_T bytes);
LPVOID WINAPI HeapReAlloc(HANDLE heap, DWORD flags, LPVOID mem, SIZE_T bytes);
BOOL WINAPI HeapFree(HANDLE heap, DWORD flags, LPVOID mem);
SIZE_T WINAPI HeapSize(HANDLE heap, DWORD flags, LPCVOID mem);
#define GMEM_FIXED      0x0000
#define GMEM_MOVEABLE   0x0002
#define GMEM_ZEROINIT   0x0040
#define GHND            (GMEM_MOVEABLE | GMEM_ZEROINIT)
#define GPTR            (GMEM_FIXED | GMEM_ZEROINIT)
#define LMEM_FIXED      0x0000
#define LMEM_MOVEABLE   0x0002
#define LMEM_ZEROINIT   0x0040
#define LPTR            (LMEM_FIXED | LMEM_ZEROINIT)
HGLOBAL WINAPI GlobalAlloc(UINT flags, SIZE_T bytes);
LPVOID WINAPI GlobalLock(HGLOBAL mem);
BOOL WINAPI GlobalUnlock(HGLOBAL mem);
HGLOBAL WINAPI GlobalFree(HGLOBAL mem);
SIZE_T WINAPI GlobalSize(HGLOBAL mem);
HLOCAL WINAPI LocalAlloc(UINT flags, SIZE_T bytes);
LPVOID WINAPI LocalLock(HLOCAL mem);
BOOL WINAPI LocalUnlock(HLOCAL mem);
HLOCAL WINAPI LocalFree(HLOCAL mem);

typedef struct _MEMORYSTATUSEX {
	DWORD dwLength; DWORD dwMemoryLoad;
	DWORDLONG ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile, ullTotalVirtual, ullAvailVirtual, ullAvailExtendedVirtual;
} MEMORYSTATUSEX, *LPMEMORYSTATUSEX;
BOOL WINAPI GlobalMemoryStatusEx(LPMEMORYSTATUSEX status);
void WINAPI GlobalMemoryStatus(MEMORYSTATUS *status);

typedef struct _SYSTEM_INFO {
	union { DWORD dwOemId; struct { WORD wProcessorArchitecture; WORD wReserved; }; };
	DWORD dwPageSize; LPVOID lpMinimumApplicationAddress; LPVOID lpMaximumApplicationAddress;
	DWORD_PTR dwActiveProcessorMask; DWORD dwNumberOfProcessors; DWORD dwProcessorType;
	DWORD dwAllocationGranularity; WORD wProcessorLevel; WORD wProcessorRevision;
} SYSTEM_INFO, *LPSYSTEM_INFO;
#define PROCESSOR_ARCHITECTURE_AMD64    9
#define PROCESSOR_ARCHITECTURE_ARM64    12
#define PROCESSOR_ARCHITECTURE_INTEL    0
void WINAPI GetSystemInfo(LPSYSTEM_INFO info);
void WINAPI GetNativeSystemInfo(LPSYSTEM_INFO info);

typedef enum _LOGICAL_PROCESSOR_RELATIONSHIP {
	RelationProcessorCore, RelationNumaNode, RelationCache, RelationProcessorPackage, RelationGroup, RelationAll = 0xffff
} LOGICAL_PROCESSOR_RELATIONSHIP;
typedef enum _PROCESSOR_CACHE_TYPE { CacheUnified, CacheInstruction, CacheData, CacheTrace } PROCESSOR_CACHE_TYPE;
typedef struct _CACHE_DESCRIPTOR { BYTE Level; BYTE Associativity; WORD LineSize; DWORD Size; PROCESSOR_CACHE_TYPE Type; } CACHE_DESCRIPTOR;
typedef struct _SYSTEM_LOGICAL_PROCESSOR_INFORMATION {
	ULONG_PTR ProcessorMask; LOGICAL_PROCESSOR_RELATIONSHIP Relationship;
	union { struct { BYTE Flags; } ProcessorCore; struct { DWORD NodeNumber; } NumaNode; CACHE_DESCRIPTOR Cache; ULONGLONG Reserved[2]; };
} SYSTEM_LOGICAL_PROCESSOR_INFORMATION, *PSYSTEM_LOGICAL_PROCESSOR_INFORMATION;
BOOL WINAPI GetLogicalProcessorInformation(PSYSTEM_LOGICAL_PROCESSOR_INFORMATION buf, PDWORD len);

typedef struct _OSVERSIONINFOA {
	DWORD dwOSVersionInfoSize, dwMajorVersion, dwMinorVersion, dwBuildNumber, dwPlatformId; CHAR szCSDVersion[128];
} OSVERSIONINFOA, *LPOSVERSIONINFOA;
typedef struct _OSVERSIONINFOEXA {
	DWORD dwOSVersionInfoSize, dwMajorVersion, dwMinorVersion, dwBuildNumber, dwPlatformId; CHAR szCSDVersion[128];
	WORD wServicePackMajor, wServicePackMinor, wSuiteMask; BYTE wProductType, wReserved;
} OSVERSIONINFOEXA, *LPOSVERSIONINFOEXA;
typedef struct _OSVERSIONINFOEXW {
	DWORD dwOSVersionInfoSize, dwMajorVersion, dwMinorVersion, dwBuildNumber, dwPlatformId; WCHAR szCSDVersion[128];
	WORD wServicePackMajor, wServicePackMinor, wSuiteMask; BYTE wProductType, wReserved;
} OSVERSIONINFOEXW, *LPOSVERSIONINFOEXW;
typedef OSVERSIONINFOA OSVERSIONINFO, *LPOSVERSIONINFO;
typedef OSVERSIONINFOEXA OSVERSIONINFOEX, *LPOSVERSIONINFOEX;
BOOL WINAPI GetVersionExA(LPOSVERSIONINFOA info);
#define GetVersionEx GetVersionExA
#define VER_PLATFORM_WIN32_NT   2
#define VER_NT_WORKSTATION      1
#define VER_MINORVERSION        0x0000001
#define VER_MAJORVERSION        0x0000002
#define VER_BUILDNUMBER         0x0000004
#define VER_PLATFORMID          0x0000008
#define VER_SERVICEPACKMINOR    0x0000010
#define VER_SERVICEPACKMAJOR    0x0000020
#define VER_PRODUCT_TYPE        0x0000080
#define VER_SUITENAME           0x0000040
BOOL WINAPI VerifyVersionInfoA(LPOSVERSIONINFOEXA info, DWORD typeMask, DWORDLONG conditionMask);
#define VerifyVersionInfo VerifyVersionInfoA
ULONGLONG WINAPI VerSetConditionMask(ULONGLONG mask, DWORD typeMask, BYTE condition);
#define VER_SET_CONDITION(m, t, c) ((m) = VerSetConditionMask((m), (t), (c)))
#define VER_EQUAL               1
#define VER_GREATER             2
#define VER_GREATER_EQUAL       3
#define VER_LESS                4
#define VER_LESS_EQUAL          5
ULONGLONG WINAPI VerSetConditionMask(ULONGLONG mask, DWORD typeMask, BYTE cond);
BOOL WINAPI VerifyVersionInfoA(LPOSVERSIONINFOEXA info, DWORD typeMask, DWORDLONG condMask);
BOOL WINAPI VerifyVersionInfoW(LPOSVERSIONINFOEXW info, DWORD typeMask, DWORDLONG condMask);
#define VerifyVersionInfo VerifyVersionInfoA
#define _WIN32_WINNT_WIN7   0x0601
#define _WIN32_WINNT_WIN8   0x0602
#define _WIN32_WINNT_WIN10  0x0A00
UINT WINAPI GetSystemFirmwareTable(DWORD provider, DWORD id, PVOID buf, DWORD size);
BOOL WINAPI GetComputerNameA(LPSTR buf, LPDWORD size);
BOOL WINAPI GetComputerNameW(LPWSTR buf, LPDWORD size);
#define GetComputerName GetComputerNameA
#define MAX_COMPUTERNAME_LENGTH 15
typedef DWORD EXECUTION_STATE;
#define ES_SYSTEM_REQUIRED  ((DWORD)0x00000001)
#define ES_DISPLAY_REQUIRED ((DWORD)0x00000002)
#define ES_CONTINUOUS       ((DWORD)0x80000000)
EXECUTION_STATE WINAPI SetThreadExecutionState(EXECUTION_STATE flags);

// ---------------------------------------------------------------- modules
HMODULE WINAPI LoadLibraryA(LPCSTR name);
HMODULE WINAPI LoadLibraryW(LPCWSTR name);
HMODULE WINAPI LoadLibraryExA(LPCSTR name, HANDLE file, DWORD flags);
HMODULE WINAPI LoadLibraryExW(LPCWSTR name, HANDLE file, DWORD flags);
#define LoadLibrary LoadLibraryA
#define LoadLibraryEx LoadLibraryExA
#define LOAD_LIBRARY_SEARCH_SYSTEM32 0x00000800
#define LOAD_LIBRARY_AS_DATAFILE     0x00000002
#define DONT_RESOLVE_DLL_REFERENCES  0x00000001
#define LOAD_WITH_ALTERED_SEARCH_PATH 0x00000008
#define LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR 0x00000100
#define LOAD_LIBRARY_SEARCH_DEFAULT_DIRS 0x00001000
BOOL WINAPI FreeLibrary(HMODULE mod);
FARPROC WINAPI GetProcAddress(HMODULE mod, LPCSTR name);
HMODULE WINAPI GetModuleHandleA(LPCSTR name);
HMODULE WINAPI GetModuleHandleW(LPCWSTR name);
BOOL WINAPI GetModuleHandleExA(DWORD flags, LPCSTR name, HMODULE *mod);
BOOL WINAPI GetModuleHandleExW(DWORD flags, LPCWSTR name, HMODULE *mod);
#define GetModuleHandle GetModuleHandleA
#define GetModuleHandleEx GetModuleHandleExA
#define GET_MODULE_HANDLE_EX_FLAG_PIN                 0x00000001
#define GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT  0x00000002
#define GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS        0x00000004
DWORD WINAPI GetModuleFileNameA(HMODULE mod, LPSTR buf, DWORD size);
DWORD WINAPI GetModuleFileNameW(HMODULE mod, LPWSTR buf, DWORD size);
#define GetModuleFileName GetModuleFileNameA

// ---------------------------------------------------------------- environment
DWORD WINAPI GetEnvironmentVariableA(LPCSTR name, LPSTR buf, DWORD size);
DWORD WINAPI GetEnvironmentVariableW(LPCWSTR name, LPWSTR buf, DWORD size);
BOOL WINAPI SetEnvironmentVariableA(LPCSTR name, LPCSTR value);
#define GetEnvironmentVariable GetEnvironmentVariableA
#define SetEnvironmentVariable SetEnvironmentVariableA
LPWCH WINAPI GetEnvironmentStringsW(void);
BOOL WINAPI FreeEnvironmentStringsW(LPWCH env);
DWORD WINAPI ExpandEnvironmentStringsA(LPCSTR src, LPSTR dst, DWORD size);

// ---------------------------------------------------------------- files
#define GENERIC_READ        0x80000000
#define GENERIC_WRITE       0x40000000
#define GENERIC_EXECUTE     0x20000000
#define GENERIC_ALL         0x10000000
#define FILE_READ_DATA      0x0001
#define FILE_WRITE_DATA     0x0002
#define FILE_APPEND_DATA    0x0004
#define FILE_READ_ATTRIBUTES 0x0080
#define FILE_WRITE_ATTRIBUTES 0x0100
#define FILE_SHARE_READ     0x00000001
#define FILE_SHARE_WRITE    0x00000002
#define FILE_SHARE_DELETE   0x00000004
#define CREATE_NEW          1
#define CREATE_ALWAYS       2
#define OPEN_EXISTING       3
#define OPEN_ALWAYS         4
#define TRUNCATE_EXISTING   5
#define FILE_ATTRIBUTE_READONLY     0x00000001
#define FILE_ATTRIBUTE_HIDDEN       0x00000002
#define FILE_ATTRIBUTE_SYSTEM       0x00000004
#define FILE_ATTRIBUTE_DIRECTORY    0x00000010
#define FILE_ATTRIBUTE_ARCHIVE      0x00000020
#define FILE_ATTRIBUTE_DEVICE       0x00000040
#define FILE_ATTRIBUTE_NORMAL       0x00000080
#define FILE_ATTRIBUTE_TEMPORARY    0x00000100
#define FILE_ATTRIBUTE_REPARSE_POINT 0x00000400
#define FILE_ATTRIBUTE_COMPRESSED   0x00000800
#define FILE_ATTRIBUTE_OFFLINE      0x00001000
#define FILE_ATTRIBUTE_NOT_CONTENT_INDEXED 0x00002000
#define FILE_ATTRIBUTE_ENCRYPTED    0x00004000
#define INVALID_FILE_ATTRIBUTES     ((DWORD)-1)
#define INVALID_FILE_SIZE           ((DWORD)0xFFFFFFFF)
#define INVALID_SET_FILE_POINTER    ((DWORD)-1)
#define FILE_FLAG_WRITE_THROUGH     0x80000000
#define FILE_FLAG_OVERLAPPED        0x40000000
#define FILE_FLAG_NO_BUFFERING      0x20000000
#define FILE_FLAG_RANDOM_ACCESS     0x10000000
#define FILE_FLAG_SEQUENTIAL_SCAN   0x08000000
#define FILE_FLAG_DELETE_ON_CLOSE   0x04000000
#define FILE_FLAG_BACKUP_SEMANTICS  0x02000000
#define FILE_BEGIN      0
#define FILE_CURRENT    1
#define FILE_END        2
#define FILE_TYPE_UNKNOWN   0x0000
#define FILE_TYPE_DISK      0x0001
#define FILE_TYPE_CHAR      0x0002
#define FILE_TYPE_PIPE      0x0003
#define MOVEFILE_REPLACE_EXISTING   0x00000001
#define MOVEFILE_COPY_ALLOWED       0x00000002
#define MOVEFILE_WRITE_THROUGH      0x00000008
#define DRIVE_UNKNOWN       0
#define DRIVE_NO_ROOT_DIR   1
#define DRIVE_REMOVABLE     2
#define DRIVE_FIXED         3
#define DRIVE_REMOTE        4
#define DRIVE_CDROM         5
#define DRIVE_RAMDISK       6
#define STD_INPUT_HANDLE    ((DWORD)-10)
#define STD_OUTPUT_HANDLE   ((DWORD)-11)
#define STD_ERROR_HANDLE    ((DWORD)-12)

typedef struct _OVERLAPPED {
	ULONG_PTR Internal; ULONG_PTR InternalHigh;
	union { struct { DWORD Offset; DWORD OffsetHigh; }; PVOID Pointer; };
	HANDLE hEvent;
} OVERLAPPED, *LPOVERLAPPED;
typedef void (WINAPI *LPOVERLAPPED_COMPLETION_ROUTINE)(DWORD err, DWORD bytes, LPOVERLAPPED ov);

typedef struct _WIN32_FIND_DATAA {
	DWORD dwFileAttributes; FILETIME ftCreationTime, ftLastAccessTime, ftLastWriteTime;
	DWORD nFileSizeHigh, nFileSizeLow, dwReserved0, dwReserved1;
	CHAR cFileName[MAX_PATH]; CHAR cAlternateFileName[14];
} WIN32_FIND_DATAA, *PWIN32_FIND_DATAA, *LPWIN32_FIND_DATAA;
typedef struct _WIN32_FIND_DATAW {
	DWORD dwFileAttributes; FILETIME ftCreationTime, ftLastAccessTime, ftLastWriteTime;
	DWORD nFileSizeHigh, nFileSizeLow, dwReserved0, dwReserved1;
	WCHAR cFileName[MAX_PATH]; WCHAR cAlternateFileName[14];
} WIN32_FIND_DATAW, *PWIN32_FIND_DATAW, *LPWIN32_FIND_DATAW;
typedef WIN32_FIND_DATAA WIN32_FIND_DATA, *PWIN32_FIND_DATA, *LPWIN32_FIND_DATA;
typedef enum _FINDEX_INFO_LEVELS { FindExInfoStandard, FindExInfoBasic, FindExInfoMaxInfoLevel } FINDEX_INFO_LEVELS;
typedef enum _FINDEX_SEARCH_OPS { FindExSearchNameMatch, FindExSearchLimitToDirectories, FindExSearchLimitToDevices } FINDEX_SEARCH_OPS;
#define FIND_FIRST_EX_LARGE_FETCH 0x00000002
typedef struct _WIN32_FILE_ATTRIBUTE_DATA {
	DWORD dwFileAttributes; FILETIME ftCreationTime, ftLastAccessTime, ftLastWriteTime; DWORD nFileSizeHigh, nFileSizeLow;
} WIN32_FILE_ATTRIBUTE_DATA, *LPWIN32_FILE_ATTRIBUTE_DATA;
typedef enum _GET_FILEEX_INFO_LEVELS { GetFileExInfoStandard, GetFileExMaxInfoLevel } GET_FILEEX_INFO_LEVELS;
typedef struct _BY_HANDLE_FILE_INFORMATION {
	DWORD dwFileAttributes; FILETIME ftCreationTime, ftLastAccessTime, ftLastWriteTime;
	DWORD dwVolumeSerialNumber, nFileSizeHigh, nFileSizeLow, nNumberOfLinks, nFileIndexHigh, nFileIndexLow;
} BY_HANDLE_FILE_INFORMATION, *LPBY_HANDLE_FILE_INFORMATION;

HANDLE WINAPI CreateFileA(LPCSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa, DWORD disposition, DWORD flags, HANDLE templ);
HANDLE WINAPI CreateFileW(LPCWSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa, DWORD disposition, DWORD flags, HANDLE templ);
#define CreateFile CreateFileA
BOOL WINAPI ReadFile(HANDLE f, LPVOID buf, DWORD toRead, LPDWORD read, LPOVERLAPPED ov);
BOOL WINAPI WriteFile(HANDLE f, LPCVOID buf, DWORD toWrite, LPDWORD written, LPOVERLAPPED ov);
BOOL WINAPI ReadFileEx(HANDLE f, LPVOID buf, DWORD toRead, LPOVERLAPPED ov, LPOVERLAPPED_COMPLETION_ROUTINE cb);
BOOL WINAPI GetOverlappedResult(HANDLE f, LPOVERLAPPED ov, LPDWORD bytes, BOOL wait);
BOOL WINAPI CancelIo(HANDLE f);
BOOL WINAPI CancelIoEx(HANDLE f, LPOVERLAPPED ov);
BOOL WINAPI FlushFileBuffers(HANDLE f);
BOOL WINAPI SetEndOfFile(HANDLE f);
DWORD WINAPI SetFilePointer(HANDLE f, LONG dist, PLONG distHigh, DWORD method);
BOOL WINAPI SetFilePointerEx(HANDLE f, LARGE_INTEGER dist, PLARGE_INTEGER newPos, DWORD method);
DWORD WINAPI GetFileSize(HANDLE f, LPDWORD high);
BOOL WINAPI GetFileSizeEx(HANDLE f, PLARGE_INTEGER size);
DWORD WINAPI GetFileType(HANDLE f);
BOOL WINAPI GetFileTime(HANDLE f, LPFILETIME creation, LPFILETIME access, LPFILETIME write);
BOOL WINAPI SetFileTime(HANDLE f, const FILETIME *creation, const FILETIME *access, const FILETIME *write);
BOOL WINAPI GetFileInformationByHandle(HANDLE f, LPBY_HANDLE_FILE_INFORMATION info);
BOOL WINAPI DeleteFileA(LPCSTR name);
BOOL WINAPI DeleteFileW(LPCWSTR name);
#define DeleteFile DeleteFileA
BOOL WINAPI CopyFileA(LPCSTR from, LPCSTR to, BOOL failIfExists);
BOOL WINAPI CopyFileW(LPCWSTR from, LPCWSTR to, BOOL failIfExists);
#define CopyFile CopyFileA
BOOL WINAPI MoveFileA(LPCSTR from, LPCSTR to);
BOOL WINAPI MoveFileW(LPCWSTR from, LPCWSTR to);
BOOL WINAPI MoveFileExA(LPCSTR from, LPCSTR to, DWORD flags);
BOOL WINAPI MoveFileExW(LPCWSTR from, LPCWSTR to, DWORD flags);
#define MoveFile MoveFileA
#define MoveFileEx MoveFileExA
BOOL WINAPI ReplaceFileA(LPCSTR replaced, LPCSTR replacement, LPCSTR backup, DWORD flags, LPVOID, LPVOID);
BOOL WINAPI CreateDirectoryA(LPCSTR path, LPSECURITY_ATTRIBUTES sa);
BOOL WINAPI CreateDirectoryW(LPCWSTR path, LPSECURITY_ATTRIBUTES sa);
#define CreateDirectory CreateDirectoryA
BOOL WINAPI RemoveDirectoryA(LPCSTR path);
BOOL WINAPI RemoveDirectoryW(LPCWSTR path);
#define RemoveDirectory RemoveDirectoryA
DWORD WINAPI GetFileAttributesA(LPCSTR name);
DWORD WINAPI GetFileAttributesW(LPCWSTR name);
#define GetFileAttributes GetFileAttributesA
BOOL WINAPI GetFileAttributesExA(LPCSTR name, GET_FILEEX_INFO_LEVELS level, LPVOID info);
BOOL WINAPI GetFileAttributesExW(LPCWSTR name, GET_FILEEX_INFO_LEVELS level, LPVOID info);
#define GetFileAttributesEx GetFileAttributesExA
BOOL WINAPI SetFileAttributesA(LPCSTR name, DWORD attrs);
BOOL WINAPI SetFileAttributesW(LPCWSTR name, DWORD attrs);
#define SetFileAttributes SetFileAttributesA
HANDLE WINAPI FindFirstFileA(LPCSTR pattern, LPWIN32_FIND_DATAA data);
HANDLE WINAPI FindFirstFileW(LPCWSTR pattern, LPWIN32_FIND_DATAW data);
HANDLE WINAPI FindFirstFileExA(LPCSTR pattern, FINDEX_INFO_LEVELS level, LPVOID data, FINDEX_SEARCH_OPS op, LPVOID filter, DWORD flags);
HANDLE WINAPI FindFirstFileExW(LPCWSTR pattern, FINDEX_INFO_LEVELS level, LPVOID data, FINDEX_SEARCH_OPS op, LPVOID filter, DWORD flags);
BOOL WINAPI FindNextFileA(HANDLE find, LPWIN32_FIND_DATAA data);
BOOL WINAPI FindNextFileW(HANDLE find, LPWIN32_FIND_DATAW data);
BOOL WINAPI FindClose(HANDLE find);
#define FindFirstFile FindFirstFileA
#define FindFirstFileEx FindFirstFileExA
#define FindNextFile FindNextFileA
#define FILE_NOTIFY_CHANGE_FILE_NAME    0x00000001
#define FILE_NOTIFY_CHANGE_DIR_NAME     0x00000002
#define FILE_NOTIFY_CHANGE_LAST_WRITE   0x00000010
HANDLE WINAPI FindFirstChangeNotificationA(LPCSTR path, BOOL subtree, DWORD filter);
BOOL WINAPI FindNextChangeNotification(HANDLE h);
BOOL WINAPI FindCloseChangeNotification(HANDLE h);
#define FindFirstChangeNotification FindFirstChangeNotificationA
DWORD WINAPI GetCurrentDirectoryA(DWORD size, LPSTR buf);
DWORD WINAPI GetCurrentDirectoryW(DWORD size, LPWSTR buf);
BOOL WINAPI SetCurrentDirectoryA(LPCSTR path);
BOOL WINAPI SetCurrentDirectoryW(LPCWSTR path);
#define GetCurrentDirectory GetCurrentDirectoryA
#define SetCurrentDirectory SetCurrentDirectoryA
DWORD WINAPI GetFullPathNameA(LPCSTR name, DWORD size, LPSTR buf, LPSTR *filePart);
DWORD WINAPI GetFullPathNameW(LPCWSTR name, DWORD size, LPWSTR buf, LPWSTR *filePart);
#define GetFullPathName GetFullPathNameA
DWORD WINAPI GetTempPathA(DWORD size, LPSTR buf);
DWORD WINAPI GetTempPathW(DWORD size, LPWSTR buf);
#define GetTempPath GetTempPathA
UINT WINAPI GetTempFileNameA(LPCSTR path, LPCSTR prefix, UINT unique, LPSTR buf);
UINT WINAPI GetWindowsDirectoryA(LPSTR buf, UINT size);
UINT WINAPI GetSystemDirectoryA(LPSTR buf, UINT size);
UINT WINAPI GetSystemDirectoryW(LPWSTR buf, UINT size);
#define GetWindowsDirectory GetWindowsDirectoryA
#define GetSystemDirectory GetSystemDirectoryA
BOOL WINAPI GetDiskFreeSpaceExA(LPCSTR dir, PULARGE_INTEGER freeToCaller, PULARGE_INTEGER total, PULARGE_INTEGER totalFree);
BOOL WINAPI GetDiskFreeSpaceExW(LPCWSTR dir, PULARGE_INTEGER freeToCaller, PULARGE_INTEGER total, PULARGE_INTEGER totalFree);
#define GetDiskFreeSpaceEx GetDiskFreeSpaceExA
UINT WINAPI GetDriveTypeA(LPCSTR root);
UINT WINAPI GetDriveTypeW(LPCWSTR root);
#define GetDriveType GetDriveTypeA
DWORD WINAPI GetLogicalDrives(void);
BOOL WINAPI GetVolumeInformationA(LPCSTR root, LPSTR name, DWORD nameSize, LPDWORD serial, LPDWORD maxComponent, LPDWORD fsFlags, LPSTR fsName, DWORD fsNameSize);
#define GetVolumeInformation GetVolumeInformationA
BOOL WINAPI AreFileApisANSI(void);
typedef struct _OFSTRUCT { BYTE cBytes, fFixedDisk; WORD nErrCode, Reserved1, Reserved2; CHAR szPathName[128]; } OFSTRUCT, *LPOFSTRUCT;
#define OF_READ     0x00000000
#define OF_EXIST    0x00004000
HFILE WINAPI OpenFile(LPCSTR name, LPOFSTRUCT of, UINT style);
#define HFILE_ERROR ((HFILE)-1)

BOOL WINAPI CreatePipe(PHANDLE readPipe, PHANDLE writePipe, LPSECURITY_ATTRIBUTES sa, DWORD size);
BOOL WINAPI PeekNamedPipe(HANDLE pipe, LPVOID buf, DWORD size, LPDWORD read, LPDWORD avail, LPDWORD left);
HANDLE WINAPI GetStdHandle(DWORD which);
BOOL WINAPI SetStdHandle(DWORD which, HANDLE h);
BOOL WINAPI AllocConsole(void);
BOOL WINAPI FreeConsole(void);
BOOL WINAPI AttachConsole(DWORD pid);
#define ATTACH_PARENT_PROCESS ((DWORD)-1)
HWND WINAPI GetConsoleWindow(void);
UINT WINAPI GetConsoleCP(void);
BOOL WINAPI GetConsoleMode(HANDLE h, LPDWORD mode);
BOOL WINAPI SetConsoleMode(HANDLE h, DWORD mode);
BOOL WINAPI SetConsoleTextAttribute(HANDLE h, WORD attrs);
BOOL WINAPI SetConsoleTitleA(LPCSTR title);
BOOL WINAPI WriteConsoleA(HANDLE h, const void *buf, DWORD n, LPDWORD written, LPVOID reserved);
BOOL WINAPI WriteConsoleW(HANDLE h, const void *buf, DWORD n, LPDWORD written, LPVOID reserved);
BOOL WINAPI ReadConsoleW(HANDLE h, LPVOID buf, DWORD n, LPDWORD read, LPVOID control);
#define FOREGROUND_BLUE      0x0001
#define FOREGROUND_GREEN     0x0002
#define FOREGROUND_RED       0x0004
#define FOREGROUND_INTENSITY 0x0008
#define BACKGROUND_BLUE      0x0010
#define BACKGROUND_GREEN     0x0020
#define BACKGROUND_RED       0x0040
#define BACKGROUND_INTENSITY 0x0080

// ---------------------------------------------------------------- strings / code pages
#define CP_ACP          0
#define CP_OEMCP        1
#define CP_THREAD_ACP   3
#define CP_UTF7         65000
#define CP_UTF8         65001
#define MB_PRECOMPOSED      0x00000001
#define MB_ERR_INVALID_CHARS 0x00000008
#define WC_NO_BEST_FIT_CHARS 0x00000400
int WINAPI MultiByteToWideChar(UINT cp, DWORD flags, LPCSTR src, int srcLen, LPWSTR dst, int dstLen);
int WINAPI WideCharToMultiByte(UINT cp, DWORD flags, LPCWSTR src, int srcLen, LPSTR dst, int dstLen, LPCSTR defChar, LPBOOL usedDef);
UINT WINAPI GetACP(void);
UINT WINAPI GetOEMCP(void);
BOOL WINAPI IsValidCodePage(UINT cp);
#define MAX_LEADBYTES 12
#define MAX_DEFAULTCHAR 2
typedef struct _cpinfo { UINT MaxCharSize; BYTE DefaultChar[MAX_DEFAULTCHAR]; BYTE LeadByte[MAX_LEADBYTES]; } CPINFO, *LPCPINFO;
BOOL WINAPI GetCPInfo(UINT cp, LPCPINFO info);
int WINAPI lstrlenA(LPCSTR s);
int WINAPI lstrlenW(LPCWSTR s);
LPSTR WINAPI lstrcpyA(LPSTR d, LPCSTR s);
LPWSTR WINAPI lstrcpyW(LPWSTR d, LPCWSTR s);
LPSTR WINAPI lstrcpynA(LPSTR d, LPCSTR s, int n);
LPSTR WINAPI lstrcatA(LPSTR d, LPCSTR s);
LPWSTR WINAPI lstrcatW(LPWSTR d, LPCWSTR s);
int WINAPI lstrcmpA(LPCSTR a, LPCSTR b);
int WINAPI lstrcmpiA(LPCSTR a, LPCSTR b);
int WINAPI lstrcmpW(LPCWSTR a, LPCWSTR b);
int WINAPI lstrcmpiW(LPCWSTR a, LPCWSTR b);
#define lstrlen lstrlenA
#define lstrcpy lstrcpyA
#define lstrcpyn lstrcpynA
#define lstrcat lstrcatA
#define lstrcmp lstrcmpA
#define lstrcmpi lstrcmpiA
#define LOCALE_USER_DEFAULT     0x0400
#define LOCALE_SYSTEM_DEFAULT   0x0800
#define LOCALE_INVARIANT        0x007f
#define LOCALE_NAME_MAX_LENGTH  85
#define LOCALE_SISO639LANGNAME  0x00000059
#define LOCALE_SISO3166CTRYNAME 0x0000005A
#define LOCALE_SENGLANGUAGE     0x00001001
#define NORM_IGNORECASE         0x00000001
#define LCMAP_LOWERCASE         0x00000100
#define LCMAP_UPPERCASE         0x00000200
#define CSTR_LESS_THAN  1
#define CSTR_EQUAL      2
#define CSTR_GREATER_THAN 3
#define CT_CTYPE1       0x00000001
#define C1_UPPER        0x0001
#define C1_LOWER        0x0002
#define C1_DIGIT        0x0004
#define C1_SPACE        0x0008
#define C1_PUNCT        0x0010
#define C1_CNTRL        0x0020
#define C1_BLANK        0x0040
#define C1_XDIGIT       0x0080
#define C1_ALPHA        0x0100
int WINAPI CompareStringA(LCID locale, DWORD flags, LPCSTR a, int na, LPCSTR b, int nb);
int WINAPI CompareStringW(LCID locale, DWORD flags, LPCWSTR a, int na, LPCWSTR b, int nb);
int WINAPI LCMapStringW(LCID locale, DWORD flags, LPCWSTR src, int n, LPWSTR dst, int nd);
BOOL WINAPI GetStringTypeW(DWORD type, LPCWSTR src, int n, LPWORD out);
int WINAPI GetLocaleInfoA(LCID locale, DWORD type, LPSTR buf, int n);
int WINAPI GetLocaleInfoW(LCID locale, DWORD type, LPWSTR buf, int n);
#define GetLocaleInfo GetLocaleInfoA
int WINAPI GetSystemDefaultLocaleName(LPWSTR buf, int n);
int WINAPI GetUserDefaultLocaleName(LPWSTR buf, int n);
LCID WINAPI GetUserDefaultLCID(void);
LCID WINAPI GetSystemDefaultLCID(void);
LANGID WINAPI GetUserDefaultLangID(void);
LANGID WINAPI GetSystemDefaultLangID(void);
LANGID WINAPI GetUserDefaultUILanguage(void);
LANGID WINAPI GetSystemDefaultUILanguage(void);

// ---------------------------------------------------------------- exceptions / context (crash reporting; mostly stubs)
#define EXCEPTION_MAXIMUM_PARAMETERS 15
#define EXCEPTION_ACCESS_VIOLATION      ((DWORD)0xC0000005)
#define EXCEPTION_BREAKPOINT            ((DWORD)0x80000003)
#define EXCEPTION_STACK_OVERFLOW        ((DWORD)0xC00000FD)
#define EXCEPTION_ILLEGAL_INSTRUCTION   ((DWORD)0xC000001D)
#define EXCEPTION_INT_DIVIDE_BY_ZERO    ((DWORD)0xC0000094)
#define EXCEPTION_EXECUTE_HANDLER       1
#define EXCEPTION_CONTINUE_SEARCH       0
#define EXCEPTION_CONTINUE_EXECUTION    (-1)
#define EXCEPTION_NONCONTINUABLE        0x1
typedef struct _EXCEPTION_RECORD {
	DWORD ExceptionCode; DWORD ExceptionFlags; struct _EXCEPTION_RECORD *ExceptionRecord;
	PVOID ExceptionAddress; DWORD NumberParameters; ULONG_PTR ExceptionInformation[EXCEPTION_MAXIMUM_PARAMETERS];
} EXCEPTION_RECORD, *PEXCEPTION_RECORD;
typedef struct DECLSPEC_ALIGN(16) _CONTEXT {
	// compat: arm64 register file in place of the x64 one; x64 names kept for code that logs them
	DWORD ContextFlags;
	DWORD64 X[31], Sp, Pc, Fp, Lr;
	DWORD64 Rip, Rsp, Rbp, Rax, Rbx, Rcx, Rdx, Rsi, Rdi, R8, R9, R10, R11, R12, R13, R14, R15;
} CONTEXT, *PCONTEXT, *LPCONTEXT;
#define CONTEXT_FULL    0x10000B
#define CONTEXT_CONTROL 0x100001
#define CONTEXT_ALL     0x10003F
typedef struct _EXCEPTION_POINTERS { PEXCEPTION_RECORD ExceptionRecord; PCONTEXT ContextRecord; } EXCEPTION_POINTERS, *PEXCEPTION_POINTERS, *LPEXCEPTION_POINTERS;
typedef LONG (WINAPI *PTOP_LEVEL_EXCEPTION_FILTER)(PEXCEPTION_POINTERS);
typedef PTOP_LEVEL_EXCEPTION_FILTER LPTOP_LEVEL_EXCEPTION_FILTER;
LPTOP_LEVEL_EXCEPTION_FILTER WINAPI SetUnhandledExceptionFilter(LPTOP_LEVEL_EXCEPTION_FILTER filter);
LONG WINAPI UnhandledExceptionFilter(PEXCEPTION_POINTERS ep);
void WINAPI RaiseException(DWORD code, DWORD flags, DWORD nargs, const ULONG_PTR *args);
typedef LONG (WINAPI *PVECTORED_EXCEPTION_HANDLER)(PEXCEPTION_POINTERS);
PVOID WINAPI AddVectoredExceptionHandler(ULONG first, PVECTORED_EXCEPTION_HANDLER handler);
ULONG WINAPI RemoveVectoredExceptionHandler(PVOID handle);
BOOL WINAPI GetThreadContext(HANDLE thread, LPCONTEXT ctx);
void WINAPI RtlCaptureContext(PCONTEXT ctx);
WORD WINAPI RtlCaptureStackBackTrace(DWORD skip, DWORD count, PVOID *frames, PDWORD hash);
#define CaptureStackBackTrace RtlCaptureStackBackTrace
HRESULT WINAPI WerSetFlags(DWORD flags);
#define WER_FAULT_REPORTING_FLAG_NOHEAP 1
#define WER_FAULT_REPORTING_NO_UI       0x20

// SEH: clang only supports __try/__except on Windows targets. The guarded block runs
// unprotected; the handler never runs. Crashes go to the signal handler in compat instead.
#define __try           if (1)
#define __except(x)     else if (0)
#define __finally       if (1)
#define __leave         ((void)0)
#define GetExceptionCode()         ((DWORD)0)
#define GetExceptionInformation()  ((PEXCEPTION_POINTERS)0)

// ---------------------------------------------------------------- toolhelp (thread enumeration for crash/hang code)
#define TH32CS_SNAPTHREAD   0x00000004
#define TH32CS_SNAPPROCESS  0x00000002
#define TH32CS_SNAPMODULE   0x00000008
typedef struct tagTHREADENTRY32 {
	DWORD dwSize, cntUsage, th32ThreadID, th32OwnerProcessID; LONG tpBasePri, tpDeltaPri; DWORD dwFlags;
} THREADENTRY32, *PTHREADENTRY32, *LPTHREADENTRY32;
HANDLE WINAPI CreateToolhelp32Snapshot(DWORD flags, DWORD pid);
BOOL WINAPI Thread32First(HANDLE snap, LPTHREADENTRY32 te);
BOOL WINAPI Thread32Next(HANDLE snap, LPTHREADENTRY32 te);


// ---------------------------------------------------------------- misc macros
#define YieldProcessor()        __asm__ __volatile__("yield")
#define Int32x32To64(a, b)      ((LONGLONG)((LONG)(a)) * (LONGLONG)((LONG)(b)))
#define UInt32x32To64(a, b)     ((ULONGLONG)((DWORD)(a)) * (ULONGLONG)((DWORD)(b)))
#define _MAX_PATH   260
#define _MAX_DRIVE  3
#define _MAX_DIR    256
#define _MAX_FNAME  256
#define _MAX_EXT    256
typedef CACHE_DESCRIPTOR *PCACHE_DESCRIPTOR;
typedef struct _GROUP_AFFINITY { KAFFINITY Mask; WORD Group; WORD Reserved[3]; } GROUP_AFFINITY, *PGROUP_AFFINITY;
typedef struct _PROCESSOR_NUMBER { WORD Group; BYTE Number; BYTE Reserved; } PROCESSOR_NUMBER, *PPROCESSOR_NUMBER;

// languages (winnt.h)
#define LANG_ARABIC     0x01
#define LANG_CHINESE    0x04
#define LANG_CHINESE_SIMPLIFIED 0x04
#define LANG_CHINESE_TRADITIONAL 0x7c04
#define LANG_CZECH      0x05
#define LANG_DANISH     0x06
#define LANG_GERMAN     0x07
#define LANG_GREEK      0x08
#define LANG_SPANISH    0x0a
#define LANG_FINNISH    0x0b
#define LANG_FRENCH     0x0c
#define LANG_HUNGARIAN  0x0e
#define LANG_ITALIAN    0x10
#define LANG_JAPANESE   0x11
#define LANG_KOREAN     0x12
#define LANG_DUTCH      0x13
#define LANG_NORWEGIAN  0x14
#define LANG_POLISH     0x15
#define LANG_PORTUGUESE 0x16
#define LANG_RUSSIAN    0x19
#define LANG_SWEDISH    0x1d
#define LANG_TURKISH    0x1f
#define SUBLANG_CHINESE_TRADITIONAL 0x01
#define SUBLANG_CHINESE_SIMPLIFIED  0x02
#define SUBLANG_CHINESE_HONGKONG    0x03
#define SUBLANG_CHINESE_SINGAPORE   0x04
#define SUBLANG_CHINESE_MACAU       0x05
#define SUBLANG_ENGLISH_UK          0x02
#define SUBLANG_PORTUGUESE_BRAZILIAN 0x01
#define SUBLANG_PORTUGUESE          0x02
#define SUBLANG_SPANISH             0x01
#define SUBLANG_SPANISH_MEXICAN     0x02
#define SUBLANG_SPANISH_MODERN      0x03

WINCOMPAT_END
