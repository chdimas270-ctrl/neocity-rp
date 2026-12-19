// macOS stand-in for Orbis <sce_atomic.h>: rage's Orbis interlocked code (system/interlocked.inl)
// is reused as-is. Every function returns the value *before* the operation, like the SCE originals.
//
// Ordering: rage's lock-free code was written for x86, where every interlocked operation (a LOCK-prefixed
// instruction) is a full barrier. A seq_cst read-modify-write on arm64 (ldaddal, swpal, casal) orders earlier
// accesses before it, but a later load (ldr, or the ldapr that -fms-volatile makes of a volatile read) may still be
// satisfied before its write is visible to other cores. That breaks Dekker-style handshakes ("publish, then check
// the other side's flag"): sysDependencyScheduler's worker wake-up lost jobs that way and the game froze with every
// worker asleep. Full fences on both sides of each operation give the x86 behaviour (the leading one orders an
// earlier plain store before the operation's read).
#pragma once

#include <stdint.h>

#define SCE_ATOMIC_FENCE() __atomic_thread_fence(__ATOMIC_SEQ_CST)

#define SCE_ATOMIC_OP(name, type, builtin) \
	static inline type name(volatile type* p, type v) { SCE_ATOMIC_FENCE(); type r = builtin(p, v, __ATOMIC_SEQ_CST); SCE_ATOMIC_FENCE(); return r; }

SCE_ATOMIC_OP(sceAtomicAdd32, int32_t, __atomic_fetch_add)
SCE_ATOMIC_OP(sceAtomicAdd64, int64_t, __atomic_fetch_add)
SCE_ATOMIC_OP(sceAtomicAnd32, int32_t, __atomic_fetch_and)
SCE_ATOMIC_OP(sceAtomicAnd64, int64_t, __atomic_fetch_and)
SCE_ATOMIC_OP(sceAtomicOr32, int32_t, __atomic_fetch_or)
SCE_ATOMIC_OP(sceAtomicOr64, int64_t, __atomic_fetch_or)
SCE_ATOMIC_OP(sceAtomicExchange32, int32_t, __atomic_exchange_n)
SCE_ATOMIC_OP(sceAtomicExchange64, int64_t, __atomic_exchange_n)
#undef SCE_ATOMIC_OP

#define SCE_ATOMIC_INCDEC(name, type, builtin) \
	static inline type name(volatile type* p) { SCE_ATOMIC_FENCE(); type r = builtin(p, (type)1, __ATOMIC_SEQ_CST); SCE_ATOMIC_FENCE(); return r; }

SCE_ATOMIC_INCDEC(sceAtomicIncrement8, int8_t, __atomic_fetch_add)
SCE_ATOMIC_INCDEC(sceAtomicIncrement16, int16_t, __atomic_fetch_add)
SCE_ATOMIC_INCDEC(sceAtomicIncrement32, int32_t, __atomic_fetch_add)
SCE_ATOMIC_INCDEC(sceAtomicIncrement64, int64_t, __atomic_fetch_add)
SCE_ATOMIC_INCDEC(sceAtomicDecrement8, int8_t, __atomic_fetch_sub)
SCE_ATOMIC_INCDEC(sceAtomicDecrement16, int16_t, __atomic_fetch_sub)
SCE_ATOMIC_INCDEC(sceAtomicDecrement32, int32_t, __atomic_fetch_sub)
SCE_ATOMIC_INCDEC(sceAtomicDecrement64, int64_t, __atomic_fetch_sub)
#undef SCE_ATOMIC_INCDEC

// (ptr, comparand, exchange) -> old value
static inline int32_t sceAtomicCompareAndSwap32(volatile int32_t* p, int32_t comparand, int32_t exchange)
{
	SCE_ATOMIC_FENCE();
	__atomic_compare_exchange_n(p, &comparand, exchange, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
	SCE_ATOMIC_FENCE();
	return comparand;
}

static inline int64_t sceAtomicCompareAndSwap64(volatile int64_t* p, int64_t comparand, int64_t exchange)
{
	SCE_ATOMIC_FENCE();
	__atomic_compare_exchange_n(p, &comparand, exchange, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
	SCE_ATOMIC_FENCE();
	return comparand;
}
