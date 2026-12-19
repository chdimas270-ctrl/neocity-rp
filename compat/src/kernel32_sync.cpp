// kernel32 synchronization: handles, waits, events, mutexes, semaphores, critical sections,
// SRW locks and condition variables.
#include "kobject.h"

#include <mach/mach.h>
#include <mach/semaphore.h>
#include <os/lock.h>
#include <pthread.h>
#include <sched.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <mutex>
#include <string>
#include <unordered_map>


namespace compat {

// ---------------------------------------------------------------- handles
HANDLE MakeHandle(KObject *o) { return (HANDLE)o; }

KObject *GetObject(HANDLE h)
{
	if ((uintptr_t)h < 0x10000 || (uintptr_t)h > (uintptr_t)-0x10000) return nullptr;	// NULL, pseudo and std handles
	KObject *o = (KObject *)h;
	return o->magic == KObject::kMagic ? o : nullptr;
}

void AddRef(KObject *o) { o->refs.fetch_add(1, std::memory_order_relaxed); }
void Release(KObject *o)
{
	if (o->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) delete o;
}

// ---------------------------------------------------------------- thread ids / time
static std::atomic<DWORD> s_nextTid{0x104};
DWORD CurrentThreadId()
{
	static thread_local DWORD tid = 0;
	if (!tid) tid = s_nextTid.fetch_add(4, std::memory_order_relaxed);
	return tid;
}

uint64_t NowMs() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull; }

// ---------------------------------------------------------------- waiting
static os_unfair_lock s_waitLock = OS_UNFAIR_LOCK_INIT;
void WaitLock() { os_unfair_lock_lock(&s_waitLock); }
void WaitUnlock() { os_unfair_lock_unlock(&s_waitLock); }

struct Waiter
{
	semaphore_t sem = MACH_PORT_NULL;
	int result = -1;			// index of the object that satisfied the wait (or 0 for wait-all)
	bool waitAll = false;
	DWORD tid = 0;
	KWaitable **objs = nullptr;
	DWORD count = 0;
	Waiter() { semaphore_create(mach_task_self(), &sem, SYNC_POLICY_FIFO, 0); }
	~Waiter() { semaphore_destroy(mach_task_self(), sem); }
};
static thread_local Waiter t_waiter;

struct WaitBlock
{
	Waiter *waiter;
	KWaitable *obj;
	WaitBlock *prev, *next;
};

static void Enqueue(KWaitable *o, WaitBlock *b)
{
	b->obj = o; b->next = nullptr; b->prev = o->waitTail;
	if (o->waitTail) o->waitTail->next = b; else o->waitHead = b;
	o->waitTail = b;
}
static void Dequeue(WaitBlock *b)
{
	KWaitable *o = b->obj;
	if (b->prev) b->prev->next = b->next; else o->waitHead = b->next;
	if (b->next) b->next->prev = b->prev; else o->waitTail = b->prev;
	b->prev = b->next = nullptr;
}

// Lock held. Could `w` be satisfied now? On success acquires and returns the result index.
static int TrySatisfy(KWaitable *const *objs, DWORD n, bool all, DWORD tid)
{
	if (all)
	{
		for (DWORD i = 0; i < n; i++) if (!objs[i]->IsSignaled(tid)) return -1;
		for (DWORD i = 0; i < n; i++) objs[i]->Acquire(tid);
		return 0;
	}
	for (DWORD i = 0; i < n; i++)
		if (objs[i]->IsSignaled(tid)) { objs[i]->Acquire(tid); return (int)i; }
	return -1;
}

void WakeWaiters(KWaitable *o)
{
	for (WaitBlock *b = o->waitHead; b; )
	{
		WaitBlock *next = b->next;
		Waiter *w = b->waiter;
		if (w->result < 0)
		{
			int r = TrySatisfy(w->objs, w->count, w->waitAll, w->tid);
			if (r >= 0)
			{
				w->result = r;
				semaphore_signal(w->sem);
			}
		}
		b = next;
	}
}

// Returns WAIT_OBJECT_0 + i, WAIT_TIMEOUT or WAIT_FAILED.
static DWORD WaitObjects(DWORD n, const HANDLE *handles, BOOL waitAll, DWORD ms)
{
	if (n == 0 || n > MAXIMUM_WAIT_OBJECTS) { SetLastError(ERROR_INVALID_PARAMETER); return WAIT_FAILED; }
	KWaitable *objs[MAXIMUM_WAIT_OBJECTS];
	for (DWORD i = 0; i < n; i++)
	{
		KObject *o = GetObject(handles[i]);
		if (!o || !o->IsWaitable()) { SetLastError(ERROR_INVALID_HANDLE); return WAIT_FAILED; }
		objs[i] = static_cast<KWaitable *>(o);
		AddRef(o);
	}
	const DWORD tid = CurrentThreadId();
	Waiter &w = t_waiter;
	DWORD ret;

	WaitLock();
	int r = TrySatisfy(objs, n, waitAll != FALSE, tid);
	if (r >= 0 || ms == 0)
	{
		WaitUnlock();
		ret = r >= 0 ? WAIT_OBJECT_0 + (DWORD)r : WAIT_TIMEOUT;
	}
	else
	{
		WaitBlock blocks[MAXIMUM_WAIT_OBJECTS];
		w.result = -1; w.waitAll = waitAll != FALSE; w.tid = tid; w.objs = objs; w.count = n;
		for (DWORD i = 0; i < n; i++) { blocks[i].waiter = &w; Enqueue(objs[i], &blocks[i]); }
		WaitUnlock();

		const uint64_t deadline = ms == INFINITE ? 0 : NowMs() + ms;
		for (;;)
		{
			kern_return_t kr;
			if (ms == INFINITE) kr = semaphore_wait(w.sem);
			else
			{
				uint64_t now = NowMs();
				uint64_t left = deadline > now ? deadline - now : 0;
				mach_timespec_t ts = { (unsigned)(left / 1000), (clock_res_t)((left % 1000) * 1000000) };
				kr = semaphore_timedwait(w.sem, ts);
			}
			WaitLock();
			if (w.result >= 0 || kr == KERN_OPERATION_TIMED_OUT || (ms != INFINITE && NowMs() >= deadline))
			{
				int res = w.result;
				for (DWORD i = 0; i < n; i++) Dequeue(&blocks[i]);
				w.objs = nullptr; w.count = 0;
				WaitUnlock();
				ret = res >= 0 ? WAIT_OBJECT_0 + (DWORD)res : WAIT_TIMEOUT;
				break;
			}
			WaitUnlock();	// stale token from an earlier wait, or KERN_ABORTED: keep waiting
		}
	}
	for (DWORD i = 0; i < n; i++) Release(objs[i]);
	return ret;
}

// ---------------------------------------------------------------- object types
struct KEvent : KWaitable
{
	bool manual, signaled;
	KEvent(bool m, bool s) : KWaitable(KType::Event), manual(m), signaled(s) {}
	bool IsSignaled(DWORD) const override { return signaled; }
	void Acquire(DWORD) override { if (!manual) signaled = false; }
};

struct KMutex : KWaitable
{
	DWORD owner = 0;
	DWORD recursion = 0;
	KMutex() : KWaitable(KType::Mutex) {}
	bool IsSignaled(DWORD tid) const override { return owner == 0 || owner == tid; }
	void Acquire(DWORD tid) override { owner = tid; recursion++; }
};

struct KSemaphore : KWaitable
{
	LONG count, max;
	KSemaphore(LONG c, LONG m) : KWaitable(KType::Semaphore), count(c), max(m) {}
	bool IsSignaled(DWORD) const override { return count > 0; }
	void Acquire(DWORD) override { count--; }
};

// Named objects (rage names a few events/mutexes; only same-process sharing is needed).
static std::mutex s_namesLock;
static std::unordered_map<std::string, KObject *> s_names;

static KObject *FindNamed(const char *name, KType t, bool *existed)
{
	*existed = false;
	if (!name || !*name) return nullptr;
	std::lock_guard<std::mutex> g(s_namesLock);
	auto it = s_names.find(name);
	if (it == s_names.end() || it->second->magic != KObject::kMagic || it->second->type != t) return nullptr;
	*existed = true;
	AddRef(it->second);
	return it->second;
}
static void AddNamed(const char *name, KObject *o)
{
	if (!name || !*name) return;
	std::lock_guard<std::mutex> g(s_namesLock);
	s_names[name] = o;
}
static std::string Narrow(LPCWSTR s)
{
	std::string r;
	if (s) for (; *s; ++s) r.push_back(*s < 0x80 ? (char)*s : '?');
	return r;
}

// ---------------------------------------------------------------- SRW locks (pthread rwlock, created on first use)
static pthread_rwlock_t *SRW(PSRWLOCK l)
{
	pthread_rwlock_t *p = (pthread_rwlock_t *)__atomic_load_n(&l->Ptr, __ATOMIC_ACQUIRE);
	if (p) return p;
	pthread_rwlock_t *n = (pthread_rwlock_t *)malloc(sizeof(pthread_rwlock_t));
	pthread_rwlock_init(n, NULL);
	void *expected = nullptr;
	if (__atomic_compare_exchange_n(&l->Ptr, &expected, (void *)n, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return n;
	pthread_rwlock_destroy(n); free(n);
	return (pthread_rwlock_t *)expected;
}

// ---------------------------------------------------------------- condition variables
struct CondVar { pthread_mutex_t m; pthread_cond_t c; unsigned waiters, signals; };
static CondVar *CV(PCONDITION_VARIABLE cv)
{
	CondVar *p = (CondVar *)__atomic_load_n(&cv->Ptr, __ATOMIC_ACQUIRE);
	if (p) return p;
	CondVar *n = (CondVar *)calloc(1, sizeof(CondVar));
	pthread_mutex_init(&n->m, NULL);
	pthread_cond_init(&n->c, NULL);
	void *expected = nullptr;
	if (__atomic_compare_exchange_n(&cv->Ptr, &expected, (void *)n, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return n;
	pthread_cond_destroy(&n->c); pthread_mutex_destroy(&n->m); free(n);
	return (CondVar *)expected;
}
// Wait with the caller's lock released by `unlock` and retaken by `relock`.
template <class Unlock, class Relock>
static BOOL CVWait(PCONDITION_VARIABLE cvp, DWORD ms, Unlock unlock, Relock relock)
{
	CondVar *cv = CV(cvp);
	pthread_mutex_lock(&cv->m);
	cv->waiters++;
	unlock();
	BOOL ok = TRUE;
	struct timespec ts;
	if (ms != INFINITE)
	{
		clock_gettime(CLOCK_REALTIME, &ts);
		ts.tv_sec += ms / 1000;
		ts.tv_nsec += (long)(ms % 1000) * 1000000;
		if (ts.tv_nsec >= 1000000000) { ts.tv_sec++; ts.tv_nsec -= 1000000000; }
	}
	while (cv->signals == 0)
	{
		int r = ms == INFINITE ? pthread_cond_wait(&cv->c, &cv->m) : pthread_cond_timedwait(&cv->c, &cv->m, &ts);
		if (r == ETIMEDOUT && cv->signals == 0) { ok = FALSE; break; }
	}
	if (ok) cv->signals--;
	cv->waiters--;
	pthread_mutex_unlock(&cv->m);
	relock();
	if (!ok) SetLastError(ERROR_TIMEOUT);
	return ok;
}
} // namespace compat

using namespace compat;

extern "C" {

// ---------------------------------------------------------------- handles
BOOL WINAPI CloseHandle(HANDLE h)
{
	KObject *o = GetObject(h);
	if (!o) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	Release(o);
	return TRUE;
}

BOOL WINAPI DuplicateHandle(HANDLE, HANDLE src, HANDLE, LPHANDLE dst, DWORD, BOOL, DWORD options)
{
	KObject *o = GetObject(src);
	if (!o) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	AddRef(o);
	if (dst) *dst = src;
	if (options & DUPLICATE_CLOSE_SOURCE) Release(o);
	return TRUE;
}

BOOL WINAPI SetHandleInformation(HANDLE, DWORD, DWORD) { return TRUE; }

// ---------------------------------------------------------------- waits
DWORD WINAPI WaitForSingleObject(HANDLE h, DWORD ms) { return WaitObjects(1, &h, FALSE, ms); }
DWORD WINAPI WaitForSingleObjectEx(HANDLE h, DWORD ms, BOOL) { return WaitObjects(1, &h, FALSE, ms); }
DWORD WINAPI WaitForMultipleObjects(DWORD n, const HANDLE *h, BOOL all, DWORD ms) { return WaitObjects(n, h, all, ms); }
DWORD WINAPI WaitForMultipleObjectsEx(DWORD n, const HANDLE *h, BOOL all, DWORD ms, BOOL) { return WaitObjects(n, h, all, ms); }

// ---------------------------------------------------------------- events
static HANDLE NewEvent(const char *name, BOOL manual, BOOL initial)
{
	bool existed;
	if (KObject *o = FindNamed(name, KType::Event, &existed)) { SetLastError(ERROR_ALREADY_EXISTS); return MakeHandle(o); }
	KEvent *e = new KEvent(manual != FALSE, initial != FALSE);
	AddNamed(name, e);
	SetLastError(ERROR_SUCCESS);
	return MakeHandle(e);
}
HANDLE WINAPI CreateEventA(LPSECURITY_ATTRIBUTES, BOOL manual, BOOL initial, LPCSTR name) { return NewEvent(name, manual, initial); }
HANDLE WINAPI CreateEventW(LPSECURITY_ATTRIBUTES, BOOL manual, BOOL initial, LPCWSTR name) { return NewEvent(name ? Narrow(name).c_str() : nullptr, manual, initial); }
HANDLE WINAPI CreateEventExA(LPSECURITY_ATTRIBUTES, LPCSTR name, DWORD flags, DWORD)
{
	return NewEvent(name, (flags & CREATE_EVENT_MANUAL_RESET) != 0, (flags & CREATE_EVENT_INITIAL_SET) != 0);
}
HANDLE WINAPI CreateEventExW(LPSECURITY_ATTRIBUTES, LPCWSTR name, DWORD flags, DWORD)
{
	return NewEvent(name ? Narrow(name).c_str() : nullptr, (flags & CREATE_EVENT_MANUAL_RESET) != 0, (flags & CREATE_EVENT_INITIAL_SET) != 0);
}
HANDLE WINAPI OpenEventA(DWORD, BOOL, LPCSTR name)
{
	bool existed;
	KObject *o = FindNamed(name, KType::Event, &existed);
	if (!o) { SetLastError(ERROR_FILE_NOT_FOUND); return NULL; }
	return MakeHandle(o);
}

BOOL WINAPI SetEvent(HANDLE h)
{
	KEvent *e = Get<KEvent>(h, KType::Event);
	if (!e) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	e->signaled = true;
	WakeWaiters(e);
	WaitUnlock();
	return TRUE;
}
BOOL WINAPI ResetEvent(HANDLE h)
{
	KEvent *e = Get<KEvent>(h, KType::Event);
	if (!e) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	e->signaled = false;
	WaitUnlock();
	return TRUE;
}
BOOL WINAPI PulseEvent(HANDLE h)
{
	KEvent *e = Get<KEvent>(h, KType::Event);
	if (!e) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	e->signaled = true;
	WakeWaiters(e);
	e->signaled = false;
	WaitUnlock();
	return TRUE;
}

// ---------------------------------------------------------------- mutexes
static HANDLE NewMutex(const char *name, BOOL owned)
{
	bool existed;
	if (KObject *o = FindNamed(name, KType::Mutex, &existed)) { SetLastError(ERROR_ALREADY_EXISTS); return MakeHandle(o); }
	KMutex *m = new KMutex();
	if (owned) m->Acquire(CurrentThreadId());
	AddNamed(name, m);
	SetLastError(ERROR_SUCCESS);
	return MakeHandle(m);
}
HANDLE WINAPI CreateMutexA(LPSECURITY_ATTRIBUTES, BOOL owned, LPCSTR name) { return NewMutex(name, owned); }
HANDLE WINAPI CreateMutexW(LPSECURITY_ATTRIBUTES, BOOL owned, LPCWSTR name) { return NewMutex(name ? Narrow(name).c_str() : nullptr, owned); }
HANDLE WINAPI OpenMutexA(DWORD, BOOL, LPCSTR name)
{
	bool existed;
	KObject *o = FindNamed(name, KType::Mutex, &existed);
	if (!o) { SetLastError(ERROR_FILE_NOT_FOUND); return NULL; }
	return MakeHandle(o);
}
BOOL WINAPI ReleaseMutex(HANDLE h)
{
	KMutex *m = Get<KMutex>(h, KType::Mutex);
	if (!m) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	if (m->owner != CurrentThreadId()) { WaitUnlock(); SetLastError(ERROR_NOT_OWNER); return FALSE; }
	if (--m->recursion == 0) { m->owner = 0; WakeWaiters(m); }
	WaitUnlock();
	return TRUE;
}

// ---------------------------------------------------------------- semaphores
static HANDLE NewSemaphore(const char *name, LONG initial, LONG max)
{
	if (max <= 0 || initial < 0 || initial > max) { SetLastError(ERROR_INVALID_PARAMETER); return NULL; }
	bool existed;
	if (KObject *o = FindNamed(name, KType::Semaphore, &existed)) { SetLastError(ERROR_ALREADY_EXISTS); return MakeHandle(o); }
	KSemaphore *s = new KSemaphore(initial, max);
	AddNamed(name, s);
	SetLastError(ERROR_SUCCESS);
	return MakeHandle(s);
}
HANDLE WINAPI CreateSemaphoreA(LPSECURITY_ATTRIBUTES, LONG initial, LONG max, LPCSTR name) { return NewSemaphore(name, initial, max); }
HANDLE WINAPI CreateSemaphoreW(LPSECURITY_ATTRIBUTES, LONG initial, LONG max, LPCWSTR name) { return NewSemaphore(name ? Narrow(name).c_str() : nullptr, initial, max); }
HANDLE WINAPI CreateSemaphoreExA(LPSECURITY_ATTRIBUTES, LONG initial, LONG max, LPCSTR name, DWORD, DWORD) { return NewSemaphore(name, initial, max); }
HANDLE WINAPI CreateSemaphoreExW(LPSECURITY_ATTRIBUTES, LONG initial, LONG max, LPCWSTR name, DWORD, DWORD) { return NewSemaphore(name ? Narrow(name).c_str() : nullptr, initial, max); }
BOOL WINAPI ReleaseSemaphore(HANDLE h, LONG n, LPLONG prev)
{
	KSemaphore *s = Get<KSemaphore>(h, KType::Semaphore);
	if (!s) { SetLastError(ERROR_INVALID_HANDLE); return FALSE; }
	WaitLock();
	if (n <= 0 || s->count + n > s->max) { WaitUnlock(); SetLastError(ERROR_TOO_MANY_POSTS); return FALSE; }
	if (prev) *prev = s->count;
	s->count += n;
	WakeWaiters(s);
	WaitUnlock();
	return TRUE;
}

DWORD WINAPI SignalObjectAndWait(HANDLE toSignal, HANDLE toWait, DWORD ms, BOOL)
{
	KObject *o = GetObject(toSignal);
	if (!o) { SetLastError(ERROR_INVALID_HANDLE); return WAIT_FAILED; }
	BOOL ok = o->type == KType::Event ? SetEvent(toSignal) : o->type == KType::Mutex ? ReleaseMutex(toSignal)
	        : o->type == KType::Semaphore ? ReleaseSemaphore(toSignal, 1, NULL) : FALSE;
	if (!ok) return WAIT_FAILED;
	return WaitForSingleObject(toWait, ms);
}

// ---------------------------------------------------------------- critical sections
// The lock lives in the structure (zero-filled memory is an unlocked section): LockCount holds an
// os_unfair_lock, OwningThread the owner's thread id, RecursionCount the depth.
static inline os_unfair_lock_t CSLock(LPCRITICAL_SECTION cs) { return (os_unfair_lock_t)&cs->LockCount; }
static_assert(sizeof(LONG) == sizeof(os_unfair_lock), "LockCount holds an os_unfair_lock");

// Windows leaves DebugInfo non-null after initialization ((PRTL_CRITICAL_SECTION_DEBUG)-1 when it allocates no debug
// block). rage's sysCriticalSectionToken checks that first word to catch global-scope use before construction and
// silently skips Lock/Unlock while it is zero.
BOOL WINAPI InitializeCriticalSectionAndSpinCount(LPCRITICAL_SECTION cs, DWORD spin)
{
	memset(cs, 0, sizeof(*cs));
	cs->DebugInfo = (void *)(intptr_t)-1;
	cs->SpinCount = spin;
	return TRUE;
}
void WINAPI InitializeCriticalSection(LPCRITICAL_SECTION cs) { InitializeCriticalSectionAndSpinCount(cs, 0); }
BOOL WINAPI InitializeCriticalSectionEx(LPCRITICAL_SECTION cs, DWORD spin, DWORD) { return InitializeCriticalSectionAndSpinCount(cs, spin); }
DWORD WINAPI SetCriticalSectionSpinCount(LPCRITICAL_SECTION cs, DWORD spin) { DWORD old = (DWORD)cs->SpinCount; cs->SpinCount = spin; return old; }
void WINAPI DeleteCriticalSection(LPCRITICAL_SECTION) {}

void WINAPI EnterCriticalSection(LPCRITICAL_SECTION cs)
{
	const uintptr_t tid = CurrentThreadId();
	if ((uintptr_t)__atomic_load_n(&cs->OwningThread, __ATOMIC_RELAXED) == tid) { cs->RecursionCount++; return; }
	os_unfair_lock_lock(CSLock(cs));
	__atomic_store_n(&cs->OwningThread, (HANDLE)tid, __ATOMIC_RELAXED);
	cs->RecursionCount = 1;
}
BOOL WINAPI TryEnterCriticalSection(LPCRITICAL_SECTION cs)
{
	const uintptr_t tid = CurrentThreadId();
	if ((uintptr_t)__atomic_load_n(&cs->OwningThread, __ATOMIC_RELAXED) == tid) { cs->RecursionCount++; return TRUE; }
	if (!os_unfair_lock_trylock(CSLock(cs))) return FALSE;
	__atomic_store_n(&cs->OwningThread, (HANDLE)tid, __ATOMIC_RELAXED);
	cs->RecursionCount = 1;
	return TRUE;
}
void WINAPI LeaveCriticalSection(LPCRITICAL_SECTION cs)
{
	if (--cs->RecursionCount == 0)
	{
		__atomic_store_n(&cs->OwningThread, (HANDLE)0, __ATOMIC_RELAXED);
		os_unfair_lock_unlock(CSLock(cs));
	}
}

// ---------------------------------------------------------------- SRW locks (pthread rwlock, created on first use)
void WINAPI InitializeSRWLock(PSRWLOCK l) { l->Ptr = nullptr; }
void WINAPI AcquireSRWLockExclusive(PSRWLOCK l) { pthread_rwlock_wrlock(SRW(l)); }
void WINAPI ReleaseSRWLockExclusive(PSRWLOCK l) { pthread_rwlock_unlock(SRW(l)); }
void WINAPI AcquireSRWLockShared(PSRWLOCK l) { pthread_rwlock_rdlock(SRW(l)); }
void WINAPI ReleaseSRWLockShared(PSRWLOCK l) { pthread_rwlock_unlock(SRW(l)); }
BOOLEAN WINAPI TryAcquireSRWLockExclusive(PSRWLOCK l) { return pthread_rwlock_trywrlock(SRW(l)) == 0; }
BOOLEAN WINAPI TryAcquireSRWLockShared(PSRWLOCK l) { return pthread_rwlock_tryrdlock(SRW(l)) == 0; }

// ---------------------------------------------------------------- condition variables
void WINAPI InitializeConditionVariable(PCONDITION_VARIABLE cv) { cv->Ptr = nullptr; }
BOOL WINAPI SleepConditionVariableCS(PCONDITION_VARIABLE cv, PCRITICAL_SECTION cs, DWORD ms)
{
	LONG depth = cs->RecursionCount;
	return CVWait(cv, ms,
		[&] { cs->RecursionCount = 1; LeaveCriticalSection(cs); },
		[&] { EnterCriticalSection(cs); cs->RecursionCount = depth; });
}
BOOL WINAPI SleepConditionVariableSRW(PCONDITION_VARIABLE cv, PSRWLOCK l, DWORD ms, ULONG flags)
{
	const bool shared = (flags & CONDITION_VARIABLE_LOCKMODE_SHARED) != 0;
	return CVWait(cv, ms,
		[&] { pthread_rwlock_unlock(SRW(l)); },
		[&] { if (shared) pthread_rwlock_rdlock(SRW(l)); else pthread_rwlock_wrlock(SRW(l)); });
}
void WINAPI WakeConditionVariable(PCONDITION_VARIABLE cvp)
{
	CondVar *cv = CV(cvp);
	pthread_mutex_lock(&cv->m);
	if (cv->signals < cv->waiters) { cv->signals++; pthread_cond_signal(&cv->c); }
	pthread_mutex_unlock(&cv->m);
}
void WINAPI WakeAllConditionVariable(PCONDITION_VARIABLE cvp)
{
	CondVar *cv = CV(cvp);
	pthread_mutex_lock(&cv->m);
	if (cv->signals < cv->waiters) { cv->signals = cv->waiters; pthread_cond_broadcast(&cv->c); }
	pthread_mutex_unlock(&cv->m);
}

} // extern "C"
