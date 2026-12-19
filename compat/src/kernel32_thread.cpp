// kernel32 threads, processes and TLS.
//
// Threads are pthreads. CREATE_SUSPENDED is a start gate the new thread waits on until ResumeThread
// (rage creates every thread suspended, sets its priority, then resumes it). Win32 priorities map to
// QoS classes, which on Apple Silicon also steer threads between performance and efficiency cores;
// a priority set before the thread starts is applied by the thread itself, as QoS can only be set
// for the calling thread.
#include "kobject.h"

#include <mach/mach.h>
#include <mach/thread_act.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <string.h>

#include <mutex>
#include <string>
#include <unordered_map>

#include "utf.h"

extern "C" int compat_CpuCount(void);	// kernel32_misc.cpp

namespace compat {

struct KThread : KWaitable
{
	pthread_t pt = {};
	mach_port_t port = MACH_PORT_NULL;
	DWORD tid = 0;
	DWORD exitCode = STILL_ACTIVE;
	bool finished = false;
	int priority = THREAD_PRIORITY_NORMAL;
	bool priorityPending = false;

	// start gate (CREATE_SUSPENDED)
	pthread_mutex_t gateLock = PTHREAD_MUTEX_INITIALIZER;
	pthread_cond_t gateCond = PTHREAD_COND_INITIALIZER;
	int startSuspend = 0;		// suspend count while still in the gate
	bool started = false;		// left the gate (OS-level suspend from here on)
	int osSuspend = 0;

	LPTHREAD_START_ROUTINE fn = nullptr;
	LPVOID param = nullptr;

	KThread() : KWaitable(KType::Thread) {}
	bool IsSignaled(DWORD) const override { return finished; }
	void Acquire(DWORD) override {}
};

static std::mutex s_threadsLock;
static std::unordered_map<DWORD, KThread *> s_threads;	// live threads by id (no reference held)

static thread_local KThread *t_self = nullptr;

// Apple chips have few performance cores (the A15: 2 of 6) and the QoS class decides who gets them. Only
// TIME_CRITICAL is user-interactive: the game's main and render threads ask for it (batch 40), as do DXMT's encoding
// threads. ABOVE_NORMAL/HIGHEST (audio update, particles, async shape tests) were user-interactive too and outranked
// the frame's critical path; they are user-initiated like NORMAL now.
static qos_class_t QosFor(int prio)
{
	if (prio >= THREAD_PRIORITY_TIME_CRITICAL) return QOS_CLASS_USER_INTERACTIVE;
	if (prio >= THREAD_PRIORITY_NORMAL) return QOS_CLASS_USER_INITIATED;
	if (prio > THREAD_PRIORITY_IDLE) return QOS_CLASS_UTILITY;
	return QOS_CLASS_BACKGROUND;
}

static void ApplyPrioritySelf(int prio)
{
	const qos_class_t qos = QosFor(prio);
	pthread_set_qos_class_self_np(qos, 0);
	if (qos == QOS_CLASS_USER_INTERACTIVE)	// rare: says which threads hold the performance cores
	{
		char name[64] = "";
		pthread_getname_np(pthread_self(), name, sizeof(name));
		fprintf(stderr, "[macport] thread %u \"%s\": user-interactive QoS\n", (unsigned)CurrentThreadId(), name);
	}
}

static void Register(KThread *t)
{
	std::lock_guard<std::mutex> g(s_threadsLock);
	s_threads[t->tid] = t;
}
static void Unregister(KThread *t)
{
	std::lock_guard<std::mutex> g(s_threadsLock);
	auto it = s_threads.find(t->tid);
	if (it != s_threads.end() && it->second == t) s_threads.erase(it);
}

// Object for the calling thread (threads not made by CreateThread get one on first use).
static KThread *Self()
{
	if (t_self) return t_self;
	KThread *t = new KThread();
	t->pt = pthread_self();
	t->port = pthread_mach_thread_np(t->pt);
	t->tid = CurrentThreadId();
	t->started = true;
	t_self = t;		// this reference lives as long as the process
	Register(t);
	return t;
}

static KThread *ThreadFromHandle(HANDLE h)
{
	if (h == (HANDLE)(LONG_PTR)-2) return Self();	// GetCurrentThread() pseudo handle
	return Get<KThread>(h, KType::Thread);
}

static void Finish(KThread *t, DWORD code)
{
	Unregister(t);
	WaitLock();
	t->exitCode = code;
	t->finished = true;
	WakeWaiters(t);
	WaitUnlock();
}

static void *ThreadMain(void *arg)
{
	KThread *t = (KThread *)arg;
	t_self = t;
	__atomic_store_n(&t->tid, CurrentThreadId(), __ATOMIC_RELEASE);
	Register(t);

	pthread_mutex_lock(&t->gateLock);
	while (t->startSuspend > 0) pthread_cond_wait(&t->gateCond, &t->gateLock);
	t->started = true;
	int prio = t->priority;
	pthread_mutex_unlock(&t->gateLock);
	ApplyPrioritySelf(prio);

	DWORD code = t->fn(t->param);
	Finish(t, code);
	Release(t);		// the thread's own reference
	return nullptr;
}

} // namespace compat

using namespace compat;

extern "C" DECLSPEC_NORETURN void compat_RaiseFatal(DWORD code, DWORD flags);	// exceptions.cpp

extern "C" {

HANDLE WINAPI CreateThread(LPSECURITY_ATTRIBUTES, SIZE_T stack, LPTHREAD_START_ROUTINE fn, LPVOID param, DWORD flags, LPDWORD tidOut)
{
	KThread *t = new KThread();		// refs: 1 for the returned handle
	t->fn = fn;
	t->param = param;
	t->startSuspend = (flags & CREATE_SUSPENDED) ? 1 : 0;
	AddRef(t);						// +1 for the running thread

	pthread_attr_t attr;
	pthread_attr_init(&attr);
	// Windows: the size is the initial commit and the thread still reserves the exe's default (1 MB)
	// unless STACK_SIZE_PARAM_IS_A_RESERVATION says it is the reservation. rage asks for 64 KB and
	// relies on the rest; macOS stacks are lazily committed, so reserving more costs nothing.
	size_t size = stack;
	if (!(flags & STACK_SIZE_PARAM_IS_A_RESERVATION) || !size) size = size > 1024 * 1024 ? size : 1024 * 1024;
	if (size < 64 * 1024) size = 64 * 1024;
	size = (size + 16383) & ~(size_t)16383;
	pthread_attr_setstacksize(&attr, size);
	pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INITIATED, 0);

	// The thread id is assigned by the thread itself; hand out a provisional one now so tidOut and
	// GetThreadId work before it runs: reserve it here and adopt it in the thread.
	pthread_t pt;
	int r = pthread_create(&pt, &attr, ThreadMain, t);
	pthread_attr_destroy(&attr);
	if (r != 0)
	{
		Release(t); Release(t);
		SetLastError(ERROR_NOT_ENOUGH_MEMORY);
		return NULL;
	}
	t->pt = pt;
	t->port = pthread_mach_thread_np(pt);
	// Wait until the thread has published its id (it does so before the start gate).
	while (__atomic_load_n(&t->tid, __ATOMIC_ACQUIRE) == 0) sched_yield();
	if (tidOut) *tidOut = t->tid;
	return MakeHandle(t);
}

HANDLE WINAPI GetCurrentThread(void) { return (HANDLE)(LONG_PTR)-2; }
DWORD WINAPI GetCurrentThreadId(void) { return CurrentThreadId(); }

DWORD WINAPI GetThreadId(HANDLE h)
{
	KThread *t = ThreadFromHandle(h);
	return t ? t->tid : 0;
}

HANDLE WINAPI OpenThread(DWORD, BOOL, DWORD tid)
{
	std::lock_guard<std::mutex> g(s_threadsLock);
	auto it = s_threads.find(tid);
	if (it == s_threads.end()) { SetLastError(ERROR_INVALID_PARAMETER); return NULL; }
	AddRef(it->second);
	return MakeHandle(it->second);
}

BOOL WINAPI SetThreadPriority(HANDLE h, int prio)
{
	KThread *t = ThreadFromHandle(h);
	if (!t) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	pthread_mutex_lock(&t->gateLock);
	t->priority = prio;
	bool started = t->started;
	pthread_mutex_unlock(&t->gateLock);
	if (t == t_self) ApplyPrioritySelf(prio);
	else if (started && !t->finished)
	{
		// QoS can't be set from outside; nudge the scheduling priority instead.
		struct sched_param sp;
		int policy;
		if (pthread_getschedparam(t->pt, &policy, &sp) == 0)
		{
			sp.sched_priority = 31 + (prio >= 15 ? 15 : prio <= -15 ? -15 : prio * 2);
			pthread_setschedparam(t->pt, policy, &sp);
		}
	}
	return TRUE;
}
int WINAPI GetThreadPriority(HANDLE h)
{
	KThread *t = ThreadFromHandle(h);
	return t ? t->priority : THREAD_PRIORITY_ERROR_RETURN;
}
BOOL WINAPI SetThreadPriorityBoost(HANDLE, BOOL) { return TRUE; }
DWORD_PTR WINAPI SetThreadAffinityMask(HANDLE, DWORD_PTR mask) { return mask ? (DWORD_PTR)-1 >> 1 : 0; }	// no affinity on macOS
DWORD WINAPI SetThreadIdealProcessor(HANDLE, DWORD) { return 0; }
BOOL WINAPI GetThreadGroupAffinity(HANDLE, PGROUP_AFFINITY ga)
{
	int n = compat_CpuCount();
	memset(ga, 0, sizeof(*ga));
	ga->Mask = n >= 64 ? ~(KAFFINITY)0 : (((KAFFINITY)1 << n) - 1);
	return TRUE;
}
BOOL WINAPI SetThreadGroupAffinity(HANDLE h, const GROUP_AFFINITY *, PGROUP_AFFINITY prev)
{
	if (prev) GetThreadGroupAffinity(h, prev);
	return TRUE;
}

DWORD WINAPI ResumeThread(HANDLE h)
{
	KThread *t = ThreadFromHandle(h);
	if (!t) { SetLastError(ERROR_INVALID_HANDLE); return (DWORD)-1; }
	pthread_mutex_lock(&t->gateLock);
	DWORD prev;
	if (!t->started)
	{
		prev = (DWORD)t->startSuspend;
		if (t->startSuspend > 0 && --t->startSuspend == 0) pthread_cond_signal(&t->gateCond);
	}
	else
	{
		prev = (DWORD)t->osSuspend;
		if (t->osSuspend > 0) { t->osSuspend--; thread_resume(t->port); }
	}
	pthread_mutex_unlock(&t->gateLock);
	return prev;
}
DWORD WINAPI SuspendThread(HANDLE h)
{
	KThread *t = ThreadFromHandle(h);
	if (!t) { SetLastError(ERROR_INVALID_HANDLE); return (DWORD)-1; }
	pthread_mutex_lock(&t->gateLock);
	DWORD prev;
	if (!t->started) prev = (DWORD)t->startSuspend++;
	else
	{
		prev = (DWORD)t->osSuspend;
		if (thread_suspend(t->port) == KERN_SUCCESS) t->osSuspend++;
	}
	pthread_mutex_unlock(&t->gateLock);
	return prev;
}

BOOL WINAPI GetExitCodeThread(HANDLE h, LPDWORD code)
{
	KThread *t = ThreadFromHandle(h);
	if (!t) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	*code = t->exitCode;
	WaitUnlock();
	return TRUE;
}
BOOL WINAPI TerminateThread(HANDLE, DWORD) { SetLastError(ERROR_NOT_SUPPORTED); return FALSE; }
DECLSPEC_NORETURN void WINAPI ExitThread(DWORD code)
{
	KThread *t = Self();
	Finish(t, code);
	if (t->fn) Release(t);	// CreateThread's thread reference
	pthread_exit(nullptr);
}

HRESULT WINAPI SetThreadDescription(HANDLE h, PCWSTR name)
{
	KThread *t = ThreadFromHandle(h);
	if (t && t == t_self && name) pthread_setname_np(compat::to_utf8(name).c_str());
	return S_OK;
}

// ---------------------------------------------------------------- processes
HANDLE WINAPI GetCurrentProcess(void) { return (HANDLE)(LONG_PTR)-1; }
DWORD WINAPI GetCurrentProcessId(void) { return (DWORD)getpid(); }
DWORD WINAPI GetProcessId(HANDLE h) { return h == (HANDLE)(LONG_PTR)-1 ? (DWORD)getpid() : 0; }
HANDLE WINAPI OpenProcess(DWORD, BOOL, DWORD pid)
{
	if (pid == (DWORD)getpid()) return (HANDLE)(LONG_PTR)-1;
	SetLastError(ERROR_ACCESS_DENIED);
	return NULL;
}
BOOL WINAPI GetExitCodeProcess(HANDLE, LPDWORD code) { *code = STILL_ACTIVE; return TRUE; }
BOOL WINAPI GetProcessAffinityMask(HANDLE, PDWORD_PTR proc, PDWORD_PTR sys)
{
	int n = compat_CpuCount();
	DWORD_PTR m = n >= 64 ? ~(DWORD_PTR)0 : (((DWORD_PTR)1 << n) - 1);
	if (proc) *proc = m;
	if (sys) *sys = m;
	return TRUE;
}
BOOL WINAPI SetProcessAffinityMask(HANDLE, DWORD_PTR) { return TRUE; }
BOOL WINAPI SetPriorityClass(HANDLE, DWORD) { return TRUE; }
DWORD WINAPI GetPriorityClass(HANDLE) { return NORMAL_PRIORITY_CLASS; }
BOOL WINAPI SetProcessPriorityBoost(HANDLE, BOOL) { return TRUE; }

static void ToFileTime(const struct timeval &tv, LPFILETIME ft)
{
	uint64_t t = (uint64_t)tv.tv_sec * 10000000ull + (uint64_t)tv.tv_usec * 10ull;
	ft->dwLowDateTime = (DWORD)t;
	ft->dwHighDateTime = (DWORD)(t >> 32);
}
BOOL WINAPI GetProcessTimes(HANDLE, LPFILETIME create, LPFILETIME exitT, LPFILETIME kernel, LPFILETIME user)
{
	struct rusage ru;
	getrusage(RUSAGE_SELF, &ru);
	if (create) memset(create, 0, sizeof(*create));
	if (exitT) memset(exitT, 0, sizeof(*exitT));
	if (kernel) ToFileTime(ru.ru_stime, kernel);
	if (user) ToFileTime(ru.ru_utime, user);
	return TRUE;
}
BOOL WINAPI GetThreadTimes(HANDLE h, LPFILETIME create, LPFILETIME exitT, LPFILETIME kernel, LPFILETIME user)
{
	KThread *t = ThreadFromHandle(h);
	if (!t) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	thread_basic_info_data_t info;
	mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
	if (thread_info(t->port, THREAD_BASIC_INFO, (thread_info_t)&info, &count) != KERN_SUCCESS) return FALSE;
	if (create) memset(create, 0, sizeof(*create));
	if (exitT) memset(exitT, 0, sizeof(*exitT));
	struct timeval tv;
	tv.tv_sec = info.system_time.seconds; tv.tv_usec = info.system_time.microseconds;
	if (kernel) ToFileTime(tv, kernel);
	tv.tv_sec = info.user_time.seconds; tv.tv_usec = info.user_time.microseconds;
	if (user) ToFileTime(tv, user);
	return TRUE;
}

BOOL WINAPI CreateProcessA(LPCSTR, LPSTR, LPSECURITY_ATTRIBUTES, LPSECURITY_ATTRIBUTES, BOOL, DWORD, LPVOID, LPCSTR, LPSTARTUPINFOA, LPPROCESS_INFORMATION)
{
	SetLastError(ERROR_NOT_SUPPORTED);
	return FALSE;
}
BOOL WINAPI CreateProcessW(LPCWSTR, LPWSTR, LPSECURITY_ATTRIBUTES, LPSECURITY_ATTRIBUTES, BOOL, DWORD, LPVOID, LPCWSTR, LPSTARTUPINFOW, LPPROCESS_INFORMATION)
{
	SetLastError(ERROR_NOT_SUPPORTED);
	return FALSE;
}

// ---------------------------------------------------------------- TLS / FLS
DWORD WINAPI TlsAlloc(void)
{
	pthread_key_t k;
	if (pthread_key_create(&k, NULL) != 0) return TLS_OUT_OF_INDEXES;
	return (DWORD)k;
}
BOOL WINAPI TlsFree(DWORD i) { return pthread_key_delete((pthread_key_t)i) == 0; }
LPVOID WINAPI TlsGetValue(DWORD i) { return pthread_getspecific((pthread_key_t)i); }
BOOL WINAPI TlsSetValue(DWORD i, LPVOID v) { return pthread_setspecific((pthread_key_t)i, v) == 0; }
DWORD WINAPI FlsAlloc(PFLS_CALLBACK_FUNCTION cb)
{
	pthread_key_t k;
	if (pthread_key_create(&k, (void (*)(void *))cb) != 0) return FLS_OUT_OF_INDEXES;
	return (DWORD)k;
}
BOOL WINAPI FlsFree(DWORD i) { return pthread_key_delete((pthread_key_t)i) == 0; }
PVOID WINAPI FlsGetValue(DWORD i) { return pthread_getspecific((pthread_key_t)i); }
BOOL WINAPI FlsSetValue(DWORD i, PVOID v) { return pthread_setspecific((pthread_key_t)i, v) == 0; }

// MSVC's way of naming a thread: a first-chance exception the debugger catches. Name the caller.
void WINAPI RaiseException(DWORD code, DWORD flags, DWORD nargs, const ULONG_PTR *args)
{
	if (code == 0x406D1388 && nargs >= 2 && args)
	{
		struct NameInfo { DWORD type; LPCSTR name; DWORD tid; DWORD flags; };
		const NameInfo *info = (const NameInfo *)args;
		if (info->type == 0x1000 && info->name && (info->tid == (DWORD)-1 || info->tid == CurrentThreadId()))
			pthread_setname_np(info->name);
		return;
	}
	compat_RaiseFatal(code, flags);
}

} // extern "C"
