// Kernel objects behind Win32 HANDLEs in the compat runtime.
//
// A HANDLE is a KObject* (reference counted; CloseHandle drops one reference). Waitable objects
// (events, mutexes, semaphores, threads) share one global wait lock: their state changes and the
// wait queues are protected by it, which makes WaitForMultipleObjects (any/all) straightforward.
// Each waiting thread sleeps on its own Mach semaphore; a signaller that satisfies a wait consumes
// the objects on the waiter's behalf and records which one woke it.
#pragma once
#include <windows.h>
#include "missing.h"
#include <atomic>
#include <stdint.h>

namespace compat {

enum class KType : uint32_t { Event = 1, Mutex, Semaphore, Thread, Process, File, Find, Generic };

struct KObject
{
	static constexpr uint32_t kMagic = 0x4B4F424A;	// 'KOBJ'
	uint32_t magic = kMagic;
	KType type;
	std::atomic<int> refs{1};

	explicit KObject(KType t) : type(t) {}
	virtual ~KObject() { magic = 0; }
	virtual bool IsWaitable() const { return false; }
};

struct WaitBlock;

struct KWaitable : KObject
{
	WaitBlock *waitHead = nullptr;	// FIFO of blocked waiters (global wait lock)
	WaitBlock *waitTail = nullptr;

	explicit KWaitable(KType t) : KObject(t) {}
	bool IsWaitable() const override { return true; }

	// Under the global wait lock:
	virtual bool IsSignaled(DWORD tid) const = 0;	// could thread `tid` acquire it now?
	virtual void Acquire(DWORD tid) = 0;			// take it (auto-reset, count--, mutex ownership)
};

// Handle helpers. Get() validates and returns the object (no reference taken) or nullptr.
HANDLE MakeHandle(KObject *o);
KObject *GetObject(HANDLE h);
template <class T> T *Get(HANDLE h, KType t)
{
	KObject *o = GetObject(h);
	return (o && o->type == t) ? static_cast<T *>(o) : nullptr;
}
void AddRef(KObject *o);
void Release(KObject *o);

// Global wait lock + wakeup, for objects defined in other files (threads).
void WaitLock();
void WaitUnlock();
void WakeWaiters(KWaitable *o);	// call with the wait lock held, after o became signaled

// Thread ids: small unique DWORDs (Windows-like, multiples of 4), assigned on first use.
DWORD CurrentThreadId();

// Monotonic milliseconds (GetTickCount64 base).
uint64_t NowMs();

} // namespace compat
