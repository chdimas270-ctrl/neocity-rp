// The Darwin calls the shared compat code makes, on Android. Each <mach/...>, <os/lock.h>, ... in this folder includes only this.
// Implementations that aren't inline are in ../apple_shim.cpp. Mach thread ports are pthread_t values here.
#pragma once
#include <errno.h>
#include <fcntl.h>
#include <linux/futex.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define MACPORT_EXPORT __attribute__((visibility("default")))

#ifdef __cplusplus
extern "C" {
#endif

typedef int kern_return_t;
typedef uintptr_t mach_port_t;
typedef unsigned mach_msg_type_number_t;
typedef int clock_res_t;
typedef struct { unsigned tv_sec; clock_res_t tv_nsec; } mach_timespec_t;
#define MACH_PORT_NULL 0
#define KERN_SUCCESS 0
#define KERN_FAILURE 5
#define KERN_ABORTED 14
#define KERN_OPERATION_TIMED_OUT 49
#define SYNC_POLICY_FIFO 0
static inline mach_port_t mach_task_self(void) { return 1; }
static inline mach_port_t mach_host_self(void) { return 1; }

// ---------------------------------------------------------------- semaphores (one per waiting thread in kernel32_sync.cpp)
typedef sem_t *semaphore_t;
static inline kern_return_t semaphore_create(mach_port_t, semaphore_t *s, int, int value)
{
	*s = (sem_t *)malloc(sizeof(sem_t));
	return sem_init(*s, 0, (unsigned)value) == 0 ? KERN_SUCCESS : KERN_FAILURE;
}
static inline kern_return_t semaphore_destroy(mach_port_t, semaphore_t s) { sem_destroy(s); free(s); return KERN_SUCCESS; }
static inline kern_return_t semaphore_signal(semaphore_t s) { sem_post(s); return KERN_SUCCESS; }
static inline kern_return_t semaphore_wait(semaphore_t s) { return sem_wait(s) == 0 ? KERN_SUCCESS : KERN_ABORTED; }
static inline kern_return_t semaphore_timedwait(semaphore_t s, mach_timespec_t wait)
{
	struct timespec due;
	clock_gettime(CLOCK_MONOTONIC, &due);
	due.tv_sec += wait.tv_sec;
	due.tv_nsec += wait.tv_nsec;
	if (due.tv_nsec >= 1000000000) { due.tv_sec++; due.tv_nsec -= 1000000000; }
	if (sem_timedwait_monotonic_np(s, &due) == 0) return KERN_SUCCESS;
	return errno == ETIMEDOUT ? KERN_OPERATION_TIMED_OUT : KERN_ABORTED;
}

// ---------------------------------------------------------------- os_unfair_lock: a 4-byte futex lock (critical sections keep it in LockCount)
typedef struct { int32_t state; } os_unfair_lock;
typedef os_unfair_lock *os_unfair_lock_t;
#define OS_UNFAIR_LOCK_INIT { 0 }
static inline void os_unfair_lock_lock(os_unfair_lock_t l)
{
	int32_t c = 0;
	if (__atomic_compare_exchange_n(&l->state, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) return;
	if (c != 2) c = __atomic_exchange_n(&l->state, 2, __ATOMIC_ACQUIRE);
	while (c != 0)
	{
		syscall(__NR_futex, &l->state, FUTEX_WAIT_PRIVATE, 2, NULL, NULL, 0);
		c = __atomic_exchange_n(&l->state, 2, __ATOMIC_ACQUIRE);
	}
}
static inline bool os_unfair_lock_trylock(os_unfair_lock_t l)
{
	int32_t c = 0;
	return __atomic_compare_exchange_n(&l->state, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}
static inline void os_unfair_lock_unlock(os_unfair_lock_t l)
{
	if (__atomic_exchange_n(&l->state, 0, __ATOMIC_RELEASE) == 2)
		syscall(__NR_futex, &l->state, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0);
}

// ---------------------------------------------------------------- time
typedef struct { uint32_t numer, denom; } mach_timebase_info_data_t;
static inline uint64_t mach_absolute_time(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}
static inline kern_return_t mach_timebase_info(mach_timebase_info_data_t *t) { t->numer = t->denom = 1; return KERN_SUCCESS; }

// ---------------------------------------------------------------- threads
typedef int qos_class_t;
#define QOS_CLASS_USER_INTERACTIVE 0x21
#define QOS_CLASS_USER_INITIATED 0x19
#define QOS_CLASS_DEFAULT 0x15
#define QOS_CLASS_UTILITY 0x11
#define QOS_CLASS_BACKGROUND 0x09
static inline mach_port_t pthread_mach_thread_np(pthread_t t) { return (mach_port_t)t; }
static inline int pthread_set_qos_class_self_np(qos_class_t q, int)
{
	return setpriority(PRIO_PROCESS, (id_t)gettid(), q >= QOS_CLASS_USER_INTERACTIVE ? -8 : q >= QOS_CLASS_USER_INITIATED ? -2 : q >= QOS_CLASS_UTILITY ? 4 : 10);
}
static inline int pthread_attr_set_qos_class_np(pthread_attr_t *, qos_class_t, int) { return 0; }
static inline int macport_setname(const char *name)
{
	char n[16];
	snprintf(n, sizeof(n), "%s", name);
	return pthread_setname_np(pthread_self(), n);
}
#undef pthread_setname_np
#define pthread_setname_np(name) macport_setname(name)
static inline kern_return_t thread_suspend(mach_port_t) { return KERN_FAILURE; }	// only rage's debug stack walk asks
static inline kern_return_t thread_resume(mach_port_t) { return KERN_FAILURE; }
typedef struct { int seconds, microseconds; } time_value_t;
typedef struct { time_value_t user_time, system_time; } thread_basic_info_data_t;
typedef int *thread_info_t;
#define THREAD_BASIC_INFO 3
#define THREAD_BASIC_INFO_COUNT 10
MACPORT_EXPORT kern_return_t thread_info(mach_port_t thread, int flavor, thread_info_t info, mach_msg_type_number_t *count);

// ---------------------------------------------------------------- memory
typedef uintptr_t vm_address_t;
typedef size_t vm_size_t;
typedef struct { int protection; } vm_region_basic_info_data_64_t;
typedef int *vm_region_info_t;
#define VM_REGION_BASIC_INFO_64 9
#define VM_REGION_BASIC_INFO_COUNT_64 9
#define VM_PROT_READ 1
#define VM_PROT_WRITE 2
#define VM_PROT_EXECUTE 4
#define VM_MAKE_TAG(tag) (-1)		// mmap's file descriptor argument: anonymous memory here has no tag
#define VM_FLAGS_ANYWHERE 1
MACPORT_EXPORT kern_return_t vm_region_64(mach_port_t, vm_address_t *address, vm_size_t *size, int flavor, vm_region_info_t info, mach_msg_type_number_t *count, mach_port_t *object);
typedef struct { uint64_t free_count, inactive_count, purgeable_count, external_page_count; } vm_statistics64_data_t;
typedef int *host_info64_t;
#define HOST_VM_INFO64 4
#define HOST_VM_INFO64_COUNT 38
MACPORT_EXPORT kern_return_t host_statistics64(mach_port_t, int flavor, host_info64_t info, mach_msg_type_number_t *count);
#define vm_page_size ((vm_size_t)sysconf(_SC_PAGESIZE))
typedef struct { uint64_t phys_footprint, ledger_phys_footprint_peak, virtual_size, resident_size, max_address; } task_vm_info_data_t;
typedef int *task_info_t;
#define TASK_VM_INFO 22
#define TASK_VM_INFO_COUNT 90
// kernel32_misc.cpp's AddressSpaceTop (VirtualQuery's end, 2026-11-19): task_info here always fills max_address
#define TASK_VM_INFO_REV2_COUNT TASK_VM_INFO_COUNT
#define MACH_VM_MAX_ADDRESS (1ull << 39)	// arm64 Linux's smallest user address space; only if task_info had no answer
MACPORT_EXPORT kern_return_t task_info(mach_port_t, int flavor, task_info_t info, mach_msg_type_number_t *count);

// ---------------------------------------------------------------- <sys/sysctl.h>, <crt_externs.h>, dyld, copyfile
MACPORT_EXPORT int sysctlbyname(const char *name, void *out, size_t *outSize, void *newp, size_t newlen);
#define CTL_KERN 1
#define KERN_PROC 14
#define KERN_PROC_PID 1
struct kinfo_proc { struct { int p_flag; } kp_proc; };
#define P_TRACED 0x800
static inline int sysctl(int *, unsigned, void *, size_t *, void *, size_t) { return -1; }
MACPORT_EXPORT int *_NSGetArgc(void);
MACPORT_EXPORT char ***_NSGetArgv(void);
MACPORT_EXPORT char ***_NSGetEnviron(void);
MACPORT_EXPORT int _NSGetExecutablePath(char *buf, uint32_t *size);
MACPORT_EXPORT const void *_dyld_get_image_header(uint32_t index);
#define COPYFILE_ALL 15
MACPORT_EXPORT int copyfile(const char *from, const char *to, void *state, unsigned flags);

#ifdef __cplusplus
}
#endif
