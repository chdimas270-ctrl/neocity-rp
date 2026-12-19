// psapi subset (memory stats via mach task_info in compat)
#pragma once
#include <windows.h>
WINCOMPAT_BEGIN
typedef struct _MODULEINFO { LPVOID lpBaseOfDll; DWORD SizeOfImage; LPVOID EntryPoint; } MODULEINFO, *LPMODULEINFO;
typedef struct _PROCESS_MEMORY_COUNTERS {
	DWORD cb, PageFaultCount; SIZE_T PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage,
	QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage, PeakPagefileUsage;
} PROCESS_MEMORY_COUNTERS, *PPROCESS_MEMORY_COUNTERS;
typedef struct _PROCESS_MEMORY_COUNTERS_EX {
	DWORD cb, PageFaultCount; SIZE_T PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage,
	QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage, PeakPagefileUsage, PrivateUsage;
} PROCESS_MEMORY_COUNTERS_EX, *PPROCESS_MEMORY_COUNTERS_EX;
typedef struct _PERFORMANCE_INFORMATION {
	DWORD cb; SIZE_T CommitTotal, CommitLimit, CommitPeak, PhysicalTotal, PhysicalAvailable, SystemCache, KernelTotal,
	KernelPaged, KernelNonpaged, PageSize; DWORD HandleCount, ProcessCount, ThreadCount;
} PERFORMANCE_INFORMATION, *PPERFORMANCE_INFORMATION;
#define LIST_MODULES_DEFAULT 0x0
#define LIST_MODULES_ALL 0x03
BOOL WINAPI EnumProcesses(DWORD *pids, DWORD cb, LPDWORD needed);
BOOL WINAPI EnumProcessModules(HANDLE process, HMODULE *mods, DWORD cb, LPDWORD needed);
BOOL WINAPI EnumProcessModulesEx(HANDLE process, HMODULE *mods, DWORD cb, LPDWORD needed, DWORD filter);
DWORD WINAPI GetModuleBaseNameA(HANDLE process, HMODULE mod, LPSTR name, DWORD size);
DWORD WINAPI GetModuleFileNameExA(HANDLE process, HMODULE mod, LPSTR name, DWORD size);
BOOL WINAPI GetModuleInformation(HANDLE process, HMODULE mod, LPMODULEINFO info, DWORD cb);
BOOL WINAPI GetProcessMemoryInfo(HANDLE process, PPROCESS_MEMORY_COUNTERS pmc, DWORD cb);
BOOL WINAPI GetPerformanceInfo(PPERFORMANCE_INFORMATION info, DWORD cb);
#define GetModuleBaseName GetModuleBaseNameA
#define GetModuleFileNameEx GetModuleFileNameExA
WINCOMPAT_END
