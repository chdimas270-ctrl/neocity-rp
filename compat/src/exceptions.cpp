// Structured-exception emulation, crash reporting and process start-up for the compat runtime.
//
// Fatal signals (SIGSEGV/SIGBUS/SIGILL/SIGFPE/SIGTRAP/SIGABRT) are turned into an EXCEPTION_RECORD
// and offered to the game's vectored handlers and unhandled-exception filter, after a backtrace has
// been written to stderr and to the Logs folder (LogDir). RaiseException with a real exception code
// (rage's Quitf/FatalAssert paths) takes the same route.
//
// A report (2026-10-19) has, besides the stacks: the fault decoded (read/write, null pointer, the 0xDD fill of freed
// memory, which image), rage's Quitf message (compat_SetFatalMessage), memory and thermal state, the device and the
// build (GTA5's UUID), every register, the game's state of at most a second before (compat_SetCrashContext: player,
// vehicle, cutscene, running scripts), where exit() was called from if the game was exiting, the images with their
// load addresses (atos -l) and the log's last 64 KB. On iOS the previous run's log stays as run.prev.log, and the
// start of run.log says how that run ended.
#include "kobject.h"
#include "macwin.h"
#include "paths.h"

#include <dirent.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sys/sysctl.h>
#if MACPORT_IOS
#include <os/proc.h>
#endif
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <dsound.h>

namespace compat {

static LPTOP_LEVEL_EXCEPTION_FILTER s_filter = nullptr;
static const int kMaxVectored = 8;
static PVECTORED_EXCEPTION_HANDLER s_vectored[kMaxVectored];
// The thread writing the crash report. A second thread that faults meanwhile (shader workers hitting the same bad
// data) used to _exit at once, which cut the report off after its first line (tester reports from iOS 16,
// 2026-10-17); it now leaves its registers here for the report and waits for the reporting thread to end the process.
static std::atomic<pthread_t> s_crashOwner{nullptr};
struct LateCrash
{
	std::atomic<int> state{0};	// 0 free, 1 being filled, 2 ready
	const char *what;
	void *addr;
	DWORD tid;
	uint64_t pc, lr, fp;
	char name[64];
};
static LateCrash s_late[4];

static void WriteAll(int fd, const char *s) { if (fd >= 0) write(fd, s, strlen(s)); }

static void MakeDirs(char *dir)
{
	for (char *p = dir + 1; *p; p++)	// the folders above it too
		if (*p == '/') { *p = 0; mkdir(dir, 0755); *p = '/'; }
	mkdir(dir, 0755);
}

// Logs and reports go to Documents/Logs on iOS (the app's Documents show in Files) and, since 2026-10-31 (the user: "add
// logging into macos version too - Logs folder doesnt generate on that build"), to Documents/Rockstar Games/GTA V/Logs on
// macOS, beside the game's settings and saves, where players look. Before, ~/Library/Logs/GTA5: written, but hidden in
// Library; still the place when Documents can't be written (access to it refused).
static void LogDir(char *dir, size_t size)
{
	const char *home = getenv("HOME");
#if MACPORT_IOS
	snprintf(dir, size, "%s/Documents/Logs", home ? home : ".");
	MakeDirs(dir);
#else
	snprintf(dir, size, "%s/Documents/Rockstar Games/GTA V/Logs", home ? home : ".");
	MakeDirs(dir);
	if (access(dir, W_OK) != 0)
	{
		snprintf(dir, size, "%s/Library/Logs/GTA5", home ? home : ".");
		MakeDirs(dir);
	}
#endif
}

static int OpenCrashLog(char *pathOut, size_t size)
{
	char dir[512];
	LogDir(dir, sizeof(dir));
	time_t now = time(NULL);
	struct tm tm; localtime_r(&now, &tm);
	snprintf(pathOut, size, "%s/crash-%04d%02d%02d-%02d%02d%02d.txt", dir, tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec);
	return open(pathOut, O_WRONLY | O_CREAT | O_TRUNC, 0644);
}

// ---------------------------------------------------------------- what a report says besides the stacks
// Everything here is either filled before a crash (start-up, the game's main thread) or read with plain memory
// accesses and system calls, so the signal handler can print it.
static char s_device[640];					// device, OS, RAM, build: filled at start-up
static char s_context[2][1536];				// the game's state, refreshed once a second (compat_SetCrashContext)
static std::atomic<int> s_contextSlot{-1};
static char s_fatal[1024];					// rage's Quitf message (compat_SetFatalMessage), set just before it breaks
static char s_logPath[1024];				// the file stdout goes to, if it is one (the log's tail goes into reports)
static struct timespec s_start;				// process start
static uint64_t s_exitFrames[40];			// where exit() was called from (compat_ArmExitTrace)
static std::atomic<int> s_exitFrameCount{0};

#if MACPORT_IOS
static const char *const kPlatform = "iOS";
#else
static const char *const kPlatform = "macOS";
#endif

static double Uptime()
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (double)(now.tv_sec - s_start.tv_sec) + (now.tv_nsec - s_start.tv_nsec) / 1e9;
}

static void ImageUUID(const struct mach_header *mh, char *out, size_t size)
{
	snprintf(out, size, "?");
	if (!mh || mh->magic != MH_MAGIC_64) return;
	const uint8_t *p = (const uint8_t *)mh + sizeof(struct mach_header_64);
	for (uint32_t i = 0; i < mh->ncmds; i++)
	{
		const struct load_command *lc = (const struct load_command *)p;
		if (lc->cmd == LC_UUID)
		{
			const uint8_t *u = ((const struct uuid_command *)lc)->uuid;
			snprintf(out, size, "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X", u[0], u[1], u[2], u[3], u[4],
			         u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
			return;
		}
		p += lc->cmdsize;
	}
}

static void FillDeviceInfo()
{
	char model[64] = "?", os[32] = "?", build[32] = "?";
	size_t len = sizeof(model);
#if MACPORT_IOS
	sysctlbyname("hw.machine", model, &len, NULL, 0);	// iPhone14,2, iPad13,1, ...
#else
	sysctlbyname("hw.model", model, &len, NULL, 0);	// MacBookAir10,1, ...
#endif
	len = sizeof(os);
	sysctlbyname("kern.osproductversion", os, &len, NULL, 0);
	len = sizeof(build);
	sysctlbyname("kern.osversion", build, &len, NULL, 0);
	uint64_t mem = 0;
	len = sizeof(mem);
	sysctlbyname("hw.memsize", &mem, &len, NULL, 0);
	int cpus = 0;
	len = sizeof(cpus);
	sysctlbyname("hw.ncpu", &cpus, &len, NULL, 0);
	char uuid[40];
	ImageUUID(_dyld_get_image_header(0), uuid, sizeof(uuid));
	snprintf(s_device, sizeof(s_device), "%s, %s %s (%s), %llu MB RAM, %d cores; GTA5 UUID %s, compat built %s %s", model,
	         kPlatform, os, build, (unsigned long long)(mem >> 20), cpus, uuid, __DATE__, __TIME__);
}

// The file behind stdout, if it is a regular one (iOS: Documents/Logs/run.log; the Mac's launcher: ~/gtamac/run.log).
static void RememberLogPath()
{
	struct stat st;
	char path[MAXPATHLEN];
	if (fstat(1, &st) == 0 && S_ISREG(st.st_mode) && fcntl(1, F_GETPATH, path) == 0)
		snprintf(s_logPath, sizeof(s_logPath), "%s", path);
}

// What an address is: a null pointer plus an offset, the fill of freed memory, inside an image, near the stack.
static void DescribeAddress(char *out, size_t size, uint64_t a, uint64_t sp)
{
	out[0] = 0;
	Dl_info info;
	const uint8_t b = (uint8_t)a;
	bool fill = a > 0xFFFFFF;
	for (int i = 1; i < 8 && fill; i++) fill = (uint8_t)(a >> (8 * i)) == b;
	if (a < 0x10000)
		snprintf(out, size, "a null pointer + 0x%llx", (unsigned long long)a);
	else if ((a >> 32) == 0xDDDDDDDDu || ((a + 0x100000) >> 32) == 0xDDDDDDDDu)
		snprintf(out, size, "freed memory: the port fills freed game-heap blocks with 0xDD, so a use-after-free (+0x%llx)",
		         (unsigned long long)(a - 0xDDDDDDDDDDDDDDDDull));
	else if (fill)
		snprintf(out, size, "a fill pattern (0x%02x bytes): uninitialised or freed memory", b);
	else if (dladdr((void *)a, &info) && info.dli_fname)
	{
		const char *img = strrchr(info.dli_fname, '/');
		img = img ? img + 1 : info.dli_fname;
		if (info.dli_sname)
			snprintf(out, size, "in %s: %s + %llu", img, info.dli_sname, (unsigned long long)(a - (uint64_t)info.dli_saddr));
		else
			snprintf(out, size, "in %s (+0x%llx)", img, (unsigned long long)(a - (uint64_t)info.dli_fbase));
	}
	else if (sp && a < sp && sp - a < (1u << 20))
		snprintf(out, size, "just below the stack pointer: a stack overflow?");
}

static void WriteDeviceAndMemory(int fd)
{
	char line[700];
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	const double up = Uptime();
#if MACPORT_IOS
	char left[64];
	snprintf(left, sizeof(left), ", %zu MB left before iOS ends the app", os_proc_available_memory() >> 20);
#else
	const char *left = "";
#endif
	snprintf(line, sizeof(line), "memory: footprint %llu MB (peak %llu MB)%s; thermal %s; running %d:%02d (%.0f s)\n",
	         (unsigned long long)(vm.phys_footprint >> 20), (unsigned long long)(vm.ledger_phys_footprint_peak >> 20), left,
	         macwin_thermal_name(macwin_thermal_cached()), (int)up / 60, (int)up % 60, up);
	WriteAll(fd, line);
	snprintf(line, sizeof(line), "device: %s\n", s_device);
	WriteAll(fd, line);
}

static void WriteContext(int fd)
{
	const int slot = s_contextSlot.load(std::memory_order_acquire);
	if (slot < 0) return;
	WriteAll(fd, "\n--- the game, at most a second before ---\n");
	WriteAll(fd, s_context[slot]);
	WriteAll(fd, "\n");
}

static void WriteExitTrace(int fd);

// The images that aren't Apple's, with their load addresses: atos -o <image> -l <address> <pc> symbolises a frame.
static void WriteImages(int fd)
{
	WriteAll(fd, "\n--- images (atos -o <image> -l <address> <pc>) ---\n");
	const uint32_t n = _dyld_image_count();
	for (uint32_t i = 0; i < n; i++)
	{
		const char *name = _dyld_get_image_name(i);
		if (!name || !strncmp(name, "/usr/", 5) || !strncmp(name, "/System/", 8) || !strncmp(name, "/Library/", 9) ||
		    strstr(name, "/Cryptexes/"))
			continue;
		const char *base = strrchr(name, '/');
		base = base ? base + 1 : name;
		char uuid[40], line[256];
		ImageUUID(_dyld_get_image_header(i), uuid, sizeof(uuid));
		snprintf(line, sizeof(line), "%-22s 0x%016llx slide 0x%llx UUID %s\n", base, (unsigned long long)(uintptr_t)_dyld_get_image_header(i),
		         (unsigned long long)_dyld_get_image_vmaddr_slide(i), uuid);
		WriteAll(fd, line);
	}
}

// The last maxBytes of the log, from a line start.
static void WriteLogTail(int fd, size_t maxBytes)
{
	if (fd < 0 || !s_logPath[0]) return;
	const int log = open(s_logPath, O_RDONLY);
	if (log < 0) return;
	struct stat st;
	if (fstat(log, &st) == 0 && st.st_size > 0)
	{
		char head[160];
		snprintf(head, sizeof(head), "\n--- the log's last %llu KB (%s) ---\n",
		         (unsigned long long)((st.st_size < (off_t)maxBytes ? st.st_size : (off_t)maxBytes) >> 10), strrchr(s_logPath, '/') ? strrchr(s_logPath, '/') + 1 : s_logPath);
		WriteAll(fd, head);
		off_t pos = st.st_size > (off_t)maxBytes ? st.st_size - (off_t)maxBytes : 0;
		bool skipToLine = pos > 0;
		char buf[8192];
		for (;;)
		{
			const ssize_t got = pread(log, buf, sizeof(buf), pos);
			if (got <= 0) break;
			pos += got;
			const char *p = buf;
			size_t len = (size_t)got;
			if (skipToLine)
			{
				const char *nl = (const char *)memchr(buf, '\n', len);
				if (!nl) continue;
				len -= (size_t)(nl + 1 - buf);
				p = nl + 1;
				skipToLine = false;
			}
			write(fd, p, len);
		}
		WriteAll(fd, "--- end of the log ---\n");
	}
	close(log);
}

// ---------------------------------------------------------------- all-thread stack dumps
// Every other thread is suspended in turn and its frame-pointer chain walked (arm64 keeps x29 as
// the frame pointer), symbolized with dladdr. Used for crashes, rage's hang detector and SIGUSR1.
static void WriteFrame(int fd, int i, uint64_t pc)
{
	char line[512];
	Dl_info info;
	if (dladdr((void *)pc, &info) && info.dli_fname)
	{
		const char *img = strrchr(info.dli_fname, '/');
		img = img ? img + 1 : info.dli_fname;
		if (info.dli_sname)
			snprintf(line, sizeof(line), "  %2d %-20s 0x%016llx %s + %llu\n", i, img, (unsigned long long)pc, info.dli_sname,
			         (unsigned long long)(pc - (uint64_t)info.dli_saddr));
		else
			snprintf(line, sizeof(line), "  %2d %-20s 0x%016llx (+0x%llx)\n", i, img, (unsigned long long)pc,
			         (unsigned long long)(pc - (uint64_t)info.dli_fbase));
	}
	else
		snprintf(line, sizeof(line), "  %2d %-20s 0x%016llx\n", i, "?", (unsigned long long)pc);
	WriteAll(fd, line);
}

static void WalkFrames(int fd, uint64_t pc, uint64_t lr, uint64_t fp)
{
	WriteFrame(fd, 0, pc);
	WriteFrame(fd, 1, lr);
	for (int i = 2; i < 48 && fp && !(fp & 7); i++)
	{
		const uint64_t *frame = (const uint64_t *)fp;
		vm_size_t got = 0;
		uint64_t pair[2];
		if (vm_read_overwrite(mach_task_self(), (vm_address_t)frame, sizeof(pair), (vm_address_t)pair, &got) != KERN_SUCCESS) break;
		uint64_t next = pair[0], ret = pair[1] & 0x0000FFFFFFFFFFFFull;	// strip pointer authentication bits
		if (!ret) break;
		WriteFrame(fd, i, ret);
		if (next <= fp) break;
		fp = next;
	}
}

// 2026-11-15: a thread's frames are taken while it is suspended with mach calls only (its registers, then its frame chain
// read with vm_read_overwrite into a local array); its name, the symbols (dladdr) and the writing come after it is
// resumed. Before, the name (pthread_from_mach_thread_np / pthread_getname_np: libpthread's thread-list lock) and every
// frame's dladdr (dyld's lock) were asked for while the thread stood suspended: one suspended while holding such a lock
// left the dumper waiting on it for ever and the thread never resumed. The hitch watch (several dumps a run) froze the
// game on the 13 Pro so: its log ended after the main thread's stack, with the render thread suspended.
struct ThreadFrames { uint64_t pc[50]; int n; };
static bool TakeFrames(thread_t t, ThreadFrames &f)	// the thread is suspended: nothing here may take a lock
{
	f.n = 0;
	arm_thread_state64_t st;
	mach_msg_type_number_t cnt = ARM_THREAD_STATE64_COUNT;
	if (thread_get_state(t, ARM_THREAD_STATE64, (thread_state_t)&st, &cnt) != KERN_SUCCESS) return false;
	f.pc[f.n++] = (uint64_t)arm_thread_state64_get_pc(st);
	f.pc[f.n++] = (uint64_t)arm_thread_state64_get_lr(st);
	uint64_t fp = (uint64_t)arm_thread_state64_get_fp(st);
	while (f.n < 48 && fp && !(fp & 7))
	{
		vm_size_t got = 0;
		uint64_t pair[2];
		if (vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof(pair), (vm_address_t)pair, &got) != KERN_SUCCESS) break;
		uint64_t next = pair[0], ret = pair[1] & 0x0000FFFFFFFFFFFFull;	// strip pointer authentication bits
		if (!ret) break;
		f.pc[f.n++] = ret;
		if (next <= fp) break;
		fp = next;
	}
	return true;
}

static void ThreadName(thread_t t, char *name, size_t size)	// (takes libpthread's list lock: never with a thread suspended)
{
	name[0] = 0;
	pthread_t pt = pthread_from_mach_thread_np(t);
	if (pt) pthread_getname_np(pt, name, size);
}

static void DumpThread(int fd, thread_t t, const char *name)	// t running: suspended only while its frames are taken
{
	// The header first, with the kernel's view of the thread (thread_info needs no stop): if taking the frames never
	// returns (thread_get_state waits for the thread to stop, and one spinning in the kernel - a GPU driver wait - can't),
	// the log still says which thread and in what state (2026-11-15: a freeze on the 13 Pro ended a hitch dump right
	// after the main thread's stack, so it was this step or the name lookup before it, for the render thread).
	char line[256];
	thread_basic_info_data_t bi;
	mach_msg_type_number_t bc = THREAD_BASIC_INFO_COUNT;
	static const char *const states[] = { "?", "running", "stopped", "waiting", "uninterruptible", "halted" };
	if (thread_info(t, THREAD_BASIC_INFO, (thread_info_t)&bi, &bc) == KERN_SUCCESS)
		snprintf(line, sizeof(line), "Thread 0x%x \"%s\" (%s%s, %d.%01d%% cpu, suspended %d)\n", (unsigned)t, name,
		         bi.run_state >= 1 && bi.run_state <= 5 ? states[bi.run_state] : states[0], (bi.flags & TH_FLAGS_IDLE) ? ", idle" : "",
		         bi.cpu_usage / 10, bi.cpu_usage % 10, bi.suspend_count);
	else
		snprintf(line, sizeof(line), "Thread 0x%x \"%s\"\n", (unsigned)t, name);
	WriteAll(fd, line);
	ThreadFrames f;
	bool ok = false;
	if (thread_suspend(t) == KERN_SUCCESS)
	{
		ok = TakeFrames(t, f);
		thread_resume(t);
	}
	if (!ok)
	{
		WriteAll(fd, "  (its frames couldn't be read)\n");
		return;
	}
	for (int i = 0; i < f.n; i++) WriteFrame(fd, i, f.pc[i]);
}

static void DumpAllThreads(int fd)
{
	thread_act_array_t threads;
	mach_msg_type_number_t n = 0;
	if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS) return;
	thread_t self = mach_thread_self();
	WriteAll(fd, "\n--- all threads ---\n");
	{
		// the calling thread can't suspend itself: walk its own frames
		char line[128], name[64] = "";
		pthread_getname_np(pthread_self(), name, sizeof(name));
		snprintf(line, sizeof(line), "Thread 0x%x \"%s\" (dumping)%s\n", (unsigned)self, name, pthread_main_np() ? " [main]" : "");
		WriteAll(fd, line);
		void *frames[64];
		int got = backtrace(frames, 64);
		for (int i = 0; i < got; i++) WriteFrame(fd, i, (uint64_t)frames[i]);
	}
	for (mach_msg_type_number_t i = 0; i < n; i++)
	{
		if (threads[i] == self) continue;
		char name[64];
		ThreadName(threads[i], name, sizeof(name));
		DumpThread(fd, threads[i], name);
	}
	WriteAll(fd, "--- end ---\n");
	for (mach_msg_type_number_t i = 0; i < n; i++) mach_port_deallocate(mach_task_self(), threads[i]);
	vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof(thread_t));
	mach_port_deallocate(mach_task_self(), self);
}

// exit() while the game runs (armed by compat_ArmExitTrace once it is in its main loop): its stack goes to the log and
// into a crash report that follows (a static destructor faulting as the game closes, as libjpeg's exit() did).
static void WriteExitTrace(int fd)
{
	const int n = s_exitFrameCount.load(std::memory_order_acquire);
	if (!n) return;
	WriteAll(fd, "\n--- the game had called exit(): this came after, while it closed. exit() was called from ---\n");
	for (int i = 0; i < n; i++) WriteFrame(fd, i, s_exitFrames[i]);
}

static void ExitTrace()
{
	void *frames[40];
	const int n = backtrace(frames, 40);
	for (int i = 0; i < n; i++) s_exitFrames[i] = (uint64_t)frames[i];
	s_exitFrameCount.store(n, std::memory_order_release);
	char line[128];
	snprintf(line, sizeof(line), "\n[macport] exit() called at %.1f s, from:\n", Uptime());
	WriteAll(2, line);
	for (int i = 0; i < n; i++) WriteFrame(2, i, (uint64_t)frames[i]);
}

static void WriteRegisters(int fd, ucontext_t *uc)
{
	if (fd < 0 || !uc) return;
	const auto &ss = uc->uc_mcontext->__ss;
	char line[256];
	WriteAll(fd, "\n--- registers ---\n");
	for (int i = 0; i < 29; i += 4)
	{
		int n = 0;
		for (int j = i; j < i + 4 && j < 29; j++)
			n += snprintf(line + n, sizeof(line) - n, "x%-2d %016llx  ", j, (unsigned long long)ss.__x[j]);
		snprintf(line + n, sizeof(line) - n, "\n");
		WriteAll(fd, line);
	}
	snprintf(line, sizeof(line), "fp  %016llx  lr  %016llx  sp  %016llx  pc  %016llx  cpsr %08x\n", (unsigned long long)ss.__fp,
	         (unsigned long long)ss.__lr, (unsigned long long)ss.__sp, (unsigned long long)ss.__pc, (unsigned)ss.__cpsr);
	WriteAll(fd, line);
	// the ones that point at something recognisable
	for (int j = 0; j < 31; j++)
	{
		const uint64_t v = j < 29 ? ss.__x[j] : j == 29 ? ss.__fp : ss.__lr;
		if (v < 0x10000) continue;
		char desc[400];
		DescribeAddress(desc, sizeof(desc), v, ss.__sp);
		if (!desc[0] || !strncmp(desc, "just below", 10)) continue;
		if (j < 29)
			snprintf(line, sizeof(line), "  x%d = %s\n", j, desc);
		else
			snprintf(line, sizeof(line), "  %s = %s\n", j == 29 ? "fp" : "lr", desc);
		WriteAll(fd, line);
	}
}

// Makes the calling thread the one that reports. False if it already is (it faulted inside the report). While another
// thread reports, this one leaves its registers in s_late for that report and waits: the reporter ends the process.
static bool ClaimCrash(const char *what, void *addr, ucontext_t *uc)
{
	pthread_t self = pthread_self(), owner = nullptr;
	if (s_crashOwner.compare_exchange_strong(owner, self)) return true;
	if (owner == self) return false;
	for (LateCrash &l : s_late)
	{
		int expected = 0;
		if (!l.state.compare_exchange_strong(expected, 1)) continue;
		l.what = what;
		l.addr = addr;
		l.tid = CurrentThreadId();
		l.pc = uc ? (uint64_t)uc->uc_mcontext->__ss.__pc : (uint64_t)__builtin_return_address(0);
		l.lr = uc ? (uint64_t)uc->uc_mcontext->__ss.__lr : 0;
		l.fp = uc ? (uint64_t)uc->uc_mcontext->__ss.__fp : (uint64_t)__builtin_frame_address(0);
		l.name[0] = 0;
		pthread_getname_np(self, l.name, sizeof(l.name));
		l.state.store(2, std::memory_order_release);
		break;
	}
	for (;;) pause();
}

static void WriteLateCrashes(int fd)
{
	bool any = false;
	for (LateCrash &l : s_late)
	{
		if (l.state.load(std::memory_order_acquire) != 2) continue;
		if (!any) WriteAll(fd, "\n--- also crashed while this report was written ---\n");
		any = true;
		char line[512];
		snprintf(line, sizeof(line), "Thread %u \"%s\": %s at %p\npc=%016llx lr=%016llx fp=%016llx\n", (unsigned)l.tid, l.name,
		         l.what, l.addr, (unsigned long long)l.pc, (unsigned long long)l.lr, (unsigned long long)l.fp);
		WriteAll(fd, line);
		WalkFrames(fd, l.pc, l.lr, l.fp);
	}
}

// sig: the signal, 0 for RaiseException.
static void Report(const char *what, void *addr, ucontext_t *uc, int sig)
{
	char path[600] = "";
	int fd = OpenCrashLog(path, sizeof(path));
	char line[1600], thread[64] = "";
	pthread_getname_np(pthread_self(), thread, sizeof(thread));
	snprintf(line, sizeof(line), "\n*** GTA V (%s) crashed: %s at %p, thread %u \"%s\"\n", kPlatform, what, addr, (unsigned)CurrentThreadId(), thread);
	WriteAll(2, line); WriteAll(fd, line);
	const uint64_t sp = uc ? (uint64_t)uc->uc_mcontext->__ss.__sp : 0;
	char desc[400];
	if (uc && (sig == SIGSEGV || sig == SIGBUS))
	{
		// what the instruction did, and what the address is
		const uint32_t esr = uc->uc_mcontext->__es.__esr;
		const unsigned ec = esr >> 26;
		const char *kind = (ec == 0x24 || ec == 0x25) ? (((esr >> 6) & 1) ? "write to" : "read from")
		                 : (ec == 0x20 || ec == 0x21) ? "jump to (instruction fetch from)" : "access to";
		DescribeAddress(desc, sizeof(desc), (uint64_t)addr, sp);
		snprintf(line, sizeof(line), "fault: %s %p%s%s (ESR 0x%08x)\n", kind, addr, desc[0] ? ": " : "", desc, esr);
		WriteAll(2, line); WriteAll(fd, line);
	}
	else if (sig == SIGTRAP)
	{
		snprintf(line, sizeof(line), "a break (brk): rage's Quitf or a fatal check%s\n", s_fatal[0] ? "" : " (no Quitf message recorded)");
		WriteAll(2, line); WriteAll(fd, line);
	}
	else if (sig == SIGABRT)
	{
		WriteAll(2, "abort() (an uncaught C++ exception, a failed system check, or the game's own abort)\n");
		WriteAll(fd, "abort() (an uncaught C++ exception, a failed system check, or the game's own abort)\n");
	}
	if (s_fatal[0])
	{
		snprintf(line, sizeof(line), "fatal error: %s\n", s_fatal);
		WriteAll(2, line); WriteAll(fd, line);
	}
	if (uc)
	{
		DescribeAddress(desc, sizeof(desc), (uint64_t)uc->uc_mcontext->__ss.__pc, 0);
		snprintf(line, sizeof(line), "pc=%016llx lr=%016llx sp=%016llx fp=%016llx%s%s\n",
		         (unsigned long long)uc->uc_mcontext->__ss.__pc, (unsigned long long)uc->uc_mcontext->__ss.__lr,
		         (unsigned long long)uc->uc_mcontext->__ss.__sp, (unsigned long long)uc->uc_mcontext->__ss.__fp,
		         desc[0] ? "\npc is " : "", desc);
		WriteAll(2, line); WriteAll(fd, line);
	}
	WriteDeviceAndMemory(2);
	WriteDeviceAndMemory(fd);
	void *frames[96];
	int n = backtrace(frames, 96);
	backtrace_symbols_fd(frames, n, 2);
	if (fd >= 0) backtrace_symbols_fd(frames, n, fd);
	WriteRegisters(fd, uc);
	WriteContext(fd);
	WriteExitTrace(fd);
	if (fd >= 0) DumpAllThreads(fd);
	WriteLateCrashes(2);
	WriteLateCrashes(fd);
	WriteImages(fd);
	WriteLogTail(fd, 64 * 1024);
	if (fd >= 0)
	{
		close(fd);
		snprintf(line, sizeof(line), "crash log: %s\n", path);
		WriteAll(2, line);
	}
}

static LONG Dispatch(DWORD code, void *addr)
{
	EXCEPTION_RECORD rec;
	memset(&rec, 0, sizeof(rec));
	rec.ExceptionCode = code;
	rec.ExceptionFlags = 1;	// EXCEPTION_NONCONTINUABLE
	rec.ExceptionAddress = addr;
	CONTEXT ctx;
	memset(&ctx, 0, sizeof(ctx));
	EXCEPTION_POINTERS ep = { &rec, &ctx };
	for (int i = 0; i < kMaxVectored; i++)
		if (s_vectored[i] && s_vectored[i](&ep) == EXCEPTION_CONTINUE_EXECUTION) return EXCEPTION_CONTINUE_EXECUTION;
	if (s_filter) return s_filter(&ep);
	return EXCEPTION_CONTINUE_SEARCH;
}

static void OnSignal(int sig, siginfo_t *info, void *ucv)
{
	ucontext_t *uc = (ucontext_t *)ucv;
	DWORD code;
	const char *what;
	switch (sig)
	{
	case SIGSEGV: case SIGBUS: code = EXCEPTION_ACCESS_VIOLATION; what = sig == SIGSEGV ? "SIGSEGV (access violation)" : "SIGBUS (bus error)"; break;
	case SIGILL: code = EXCEPTION_ILLEGAL_INSTRUCTION; what = "SIGILL"; break;
	case SIGFPE: code = EXCEPTION_INT_DIVIDE_BY_ZERO; what = "SIGFPE"; break;
	case SIGTRAP: code = EXCEPTION_BREAKPOINT; what = "SIGTRAP (__debugbreak)"; break;
	default: code = 0xC0000409; what = "SIGABRT"; break;	// STATUS_STACK_BUFFER_OVERRUN, what abort() raises on Windows
	}
	void *addr = info ? info->si_addr : nullptr;
	if (!ClaimCrash(what, addr, uc)) _exit(128 + sig);	// faulted again inside the report
	Report(what, addr, uc, sig);
	Dispatch(code, addr);
	_exit(128 + sig);
}

// Who is making a Metal resource right now (DXMT's winemetal, tools/patch_dxmt_gpualloc.py): the iOS 18 hangs of
// 2026-11 stopped inside the driver's creation call. Hang reports only: dlsym isn't for a signal handler.
static void WriteGpuAllocs(int fd)
{
	typedef void (*WriteFn)(int);
	static WriteFn write_fn = (WriteFn)dlsym(RTLD_DEFAULT, "macport_WriteGpuAllocs");
	if (write_fn && fd >= 0) write_fn(fd);
}

// Every thread's stack to stderr and a crash-*.txt in ~/Library/Logs/GTA5, after a line saying why; the report also
// has the device and memory, the game's state, the images and the log's last 32 KB.
static void HangReport(const char *why)
{
	char path[600] = "";
	int fd = OpenCrashLog(path, sizeof(path));
	char line[700];
	snprintf(line, sizeof(line), "\n*** %s\n", why);
	WriteAll(2, line); WriteAll(fd, line);
	WriteDeviceAndMemory(2);
	WriteGpuAllocs(2);
	DumpAllThreads(2);
	if (fd >= 0)
	{
		WriteDeviceAndMemory(fd);
		WriteGpuAllocs(fd);
		WriteContext(fd);
		WriteExitTrace(fd);
		DumpAllThreads(fd);
		WriteImages(fd);
		WriteLogTail(fd, 32 * 1024);
		close(fd);
		snprintf(line, sizeof(line), "report: %s\n", path);
		WriteAll(2, line);
	}
}

static void OnDumpSignal(int) { HangReport("SIGUSR1: thread stacks"); }

// Ctrl+C, closing the Terminal window, kill: a game stuck in a hang leaves its stacks behind.
static void OnTerminateSignal(int sig)
{
	char why[64];
	snprintf(why, sizeof(why), "terminated by signal %d", sig);
	HangReport(why);
	_exit(128 + sig);
}

static volatile sig_atomic_t s_screenshotRequested = 0;
static void OnScreenshotSignal(int) { s_screenshotRequested = 1; }

static void InstallSignals()
{
	signal(SIGUSR1, OnDumpSignal);	// kill -USR1 <pid>: stacks of every thread (stderr + ~/Library/Logs/GTA5)
	signal(SIGUSR2, OnScreenshotSignal);	// kill -USR2 <pid>: the renderer saves the next frame (compat_TakeScreenshotRequest)
	signal(SIGINT, OnTerminateSignal);	// Ctrl+C, kill, closing the Terminal: stacks first
	signal(SIGTERM, OnTerminateSignal);
	signal(SIGHUP, OnTerminateSignal);
	static char altstack[256 * 1024];
	stack_t ss;
	ss.ss_sp = altstack;
	ss.ss_size = sizeof(altstack);
	ss.ss_flags = 0;
	sigaltstack(&ss, NULL);
	struct sigaction sa;
	memset(&sa, 0, sizeof(sa));
	sa.sa_sigaction = OnSignal;
	sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
	sigemptyset(&sa.sa_mask);
	const int sigs[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGTRAP };
	for (int s : sigs) sigaction(s, &sa, NULL);
	signal(SIGPIPE, SIG_IGN);	// sockets: errors come back as EPIPE, as on Windows
}

} // namespace compat

using namespace compat;

extern "C" {

__attribute__((visibility("default"))) void compat_DumpAllThreads(int fd) { DumpAllThreads(fd); }

// 2026-11-14: a frame stall in play (the native renderer's watch, mtl_core.mm HitchWatch): the stacks of the game's main
// thread and render thread at that moment, to stderr (the log), so a hitch with no renderer cause (a script starting, an
// audio bank, streaming) shows where the game's thread was. Each is suspended for its walk, as the hang detector does.
__attribute__((visibility("default"))) void compat_HitchStacks(const char *why)
{
	thread_act_array_t threads;
	mach_msg_type_number_t n = 0;
	if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS) return;
	thread_t self = mach_thread_self();
	char head[200];
	snprintf(head, sizeof(head), "\n--- hitch: %s ---\n", why ? why : "");
	WriteAll(2, head);
	for (mach_msg_type_number_t i = 0; i < n; i++)
	{
		if (threads[i] == self) continue;
		char name[64];
		ThreadName(threads[i], name, sizeof(name));
		if (strcmp(name, "[RAGE] Main Application Thread") && strcmp(name, "[RAGE] RenderThread")) continue;
		DumpThread(2, threads[i], name);
	}
	WriteAll(2, "--- end ---\n");
	for (mach_msg_type_number_t i = 0; i < n; i++) mach_port_deallocate(mach_task_self(), threads[i]);
	vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof(thread_t));
	mach_port_deallocate(mach_task_self(), self);
}

// The Logs folder (2026-10-31): the launcher's DATA page shows it
__attribute__((visibility("default"))) const char *compat_LogDir(void)
{
	static char dir[512];
	LogDir(dir, sizeof(dir));
	return dir;
}
__attribute__((visibility("default"))) void compat_HangReport(const char *why) { HangReport(why); }

// The game's state for crash and hang reports (main thread, once a second): two slots, so a report never reads the
// one being written.
__attribute__((visibility("default"))) void compat_SetCrashContext(const char *text)
{
	const int slot = s_contextSlot.load(std::memory_order_relaxed) == 0 ? 1 : 0;
	snprintf(s_context[slot], sizeof(s_context[slot]), "%s", text ? text : "");
	s_contextSlot.store(slot, std::memory_order_release);
}

// rage's Quitf message, just before its break turns into the crash report.
__attribute__((visibility("default"))) void compat_SetFatalMessage(const char *text)
{
	snprintf(s_fatal, sizeof(s_fatal), "%s", text ? text : "");
}

// Once the game runs its main loop: exit() from then on logs where it was called from (atexit runs the handlers in
// reverse order, so this one comes before the destructors registered at start-up).
__attribute__((visibility("default"))) void compat_ArmExitTrace(void)
{
	static std::atomic<bool> s_armed{false};
	if (!s_armed.exchange(true)) atexit(ExitTrace);
}

// Seconds since the process started: the log's timestamps.
__attribute__((visibility("default"))) double compat_Uptime(void) { return Uptime(); }

// True once per SIGUSR2: ssh sessions can't capture the screen (no Screen Recording permission), so the game saves
// its own frame.
__attribute__((visibility("default"))) int compat_TakeScreenshotRequest(void)
{
	if (!s_screenshotRequested) return 0;
	s_screenshotRequested = 0;
	return 1;
}

DECLSPEC_NORETURN void compat_RaiseFatal(DWORD code, DWORD)
{
	char what[64];
	snprintf(what, sizeof(what), "RaiseException(0x%08X)", (unsigned)code);
	if (!ClaimCrash("RaiseException", __builtin_return_address(0), nullptr)) _exit(3);
	Report(what, __builtin_return_address(0), nullptr, 0);
	Dispatch(code, __builtin_return_address(0));
	_exit(3);
}

LPTOP_LEVEL_EXCEPTION_FILTER WINAPI SetUnhandledExceptionFilter(LPTOP_LEVEL_EXCEPTION_FILTER f)
{
	LPTOP_LEVEL_EXCEPTION_FILTER old = s_filter;
	s_filter = f;
	return old;
}
LONG WINAPI UnhandledExceptionFilter(PEXCEPTION_POINTERS) { return EXCEPTION_EXECUTE_HANDLER; }
PVOID WINAPI AddVectoredExceptionHandler(ULONG first, PVECTORED_EXCEPTION_HANDLER h)
{
	for (int i = 0; i < kMaxVectored; i++)
		if (!s_vectored[i])
		{
			if (first && i > 0) { memmove(&s_vectored[1], &s_vectored[0], (size_t)i * sizeof(h)); s_vectored[0] = h; return (PVOID)h; }
			s_vectored[i] = h;
			return (PVOID)h;
		}
	return NULL;
}
ULONG WINAPI RemoveVectoredExceptionHandler(PVOID h)
{
	for (int i = 0; i < kMaxVectored; i++)
		if ((PVOID)s_vectored[i] == h) { memmove(&s_vectored[i], &s_vectored[i + 1], (size_t)(kMaxVectored - 1 - i) * sizeof(s_vectored[0])); s_vectored[kMaxVectored - 1] = nullptr; return 1; }
	return 0;
}

// DirectSound (voice chat): dsound_voice.mm (2026-11-01)

} // extern "C"

// ---------------------------------------------------------------- process start-up
// The last line of text that contains `key` (or the last non-empty line for nullptr), from the end of buf.
static bool LastLine(const char *buf, size_t len, const char *key, char *out, size_t size)
{
	size_t end = len;
	while (end > 0)
	{
		size_t start = end;
		while (start > 0 && buf[start - 1] != '\n') start--;
		const size_t n = end - start;
		if (n > 1 && (!key || memmem(buf + start, n, key, strlen(key))))
		{
			snprintf(out, size, "%.*s", (int)(n < size ? n : size - 1), buf + start);
			return true;
		}
		end = start ? start - 1 : 0;
	}
	return false;
}

// How the previous run ended, at the top of this run's log: a crash or hang report written while its log was, or
// none (iOS ended it in the background or for memory, or the player closed it), with its last memory line, app event
// and line.
static void LogPreviousRun(const char *dir, const char *prev)
{
	struct stat st;
	if (stat(prev, &st) != 0) return;
	// Only a log this code started (its device line says "compat built") was a new file at its run's start, so its
	// creation time is that start; older builds reused run.log, whose creation time could be days earlier.
	bool fresh = false;
	if (const int fd = open(prev, O_RDONLY); fd >= 0)
	{
		char head[4096];
		const ssize_t n = read(fd, head, sizeof(head) - 1);
		close(fd);
		if (n > 0)
		{
			head[n] = 0;
			fresh = strstr(head, "compat built") != NULL;
		}
	}
	char report[256] = "";
	if (DIR *d = fresh ? opendir(dir) : NULL)
	{
		time_t best = 0;
		while (struct dirent *e = readdir(d))
		{
			if (strncmp(e->d_name, "crash-", 6)) continue;
			char p[1024];
			struct stat cs;
			snprintf(p, sizeof(p), "%s/%s", dir, e->d_name);
			if (stat(p, &cs) == 0 && cs.st_mtime >= st.st_birthtime && cs.st_mtime <= st.st_mtime + 5 && cs.st_mtime >= best)
			{
				best = cs.st_mtime;
				snprintf(report, sizeof(report), "%s", e->d_name);
			}
		}
		closedir(d);
	}
	char when[64];
	struct tm tm;
	localtime_r(&st.st_mtime, &tm);
	strftime(when, sizeof(when), "%Y-%m-%d %H:%M:%S", &tm);
	fprintf(stderr, "[macport] previous run: log run.prev.log, last written %s; %s%s\n", when,
	        !fresh      ? "an older build's log, so which crash report is its own can't be told"
	        : report[0] ? "its report: "
	                    : "no crash or hang report (iOS ended it, in the background or for memory, or it was closed)",
	        report);
	const int fd = open(prev, O_RDONLY);
	if (fd < 0) return;
	static char tail[32768];
	const off_t from = st.st_size > (off_t)sizeof(tail) ? st.st_size - (off_t)sizeof(tail) : 0;
	const ssize_t got = pread(fd, tail, sizeof(tail), from);
	close(fd);
	if (got <= 0) return;
	char line[600];
	if (LastLine(tail, (size_t)got, "[macport] memory", line, sizeof(line))) fprintf(stderr, "[macport] previous run's last memory line: %s\n", line);
	if (LastLine(tail, (size_t)got, "[macport] app:", line, sizeof(line))) fprintf(stderr, "[macport] previous run's last app event: %s\n", line);
	if (LastLine(tail, (size_t)got, "[macport] state: player", line, sizeof(line))) fprintf(stderr, "[macport] previous run's last state: %s\n", line);
	if (LastLine(tail, (size_t)got, nullptr, line, sizeof(line))) fprintf(stderr, "[macport] previous run's last line: %s\n", line);
}

__attribute__((constructor)) static void CompatStartup()
{
	clock_gettime(CLOCK_MONOTONIC, &s_start);
	struct rlimit rl;
	if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur < 4096)
	{
		rl.rlim_cur = rl.rlim_max < 4096 ? rl.rlim_max : 4096;
		setrlimit(RLIMIT_NOFILE, &rl);
	}
#if MACPORT_IOS
	// An app started from the home screen has no console: stdout/stderr (the game's -output log) go to
	// Documents/Logs/run.log, unless GTA5_CONSOLE is set (devicectl launches with --console). The previous run's log
	// stays as run.prev.log: a tester who starts the game again after a crash still has it.
	const bool toFile = !getenv("GTA5_CONSOLE");
#else
	// 2026-10-25, the Mac app for others (tools/make_mac_app.sh): started from Finder its output goes to /dev/null, so
	// to the Logs folder's run.log as on the phone (Documents/Rockstar Games/GTA V/Logs since 2026-10-31). A terminal or a
	// launcher's own log file (~/gtamac/run.log) keeps it.
	struct stat out;
	const bool toFile = !getenv("GTA5_CONSOLE") && fstat(1, &out) == 0 && S_ISCHR(out.st_mode) && !isatty(1);
#endif
	if (toFile)
	{
		char dir[512], path[600], prev[600];
		LogDir(dir, sizeof(dir));
		snprintf(path, sizeof(path), "%s/run.log", dir);
		snprintf(prev, sizeof(prev), "%s/run.prev.log", dir);
		{	// 2026-11-17 (the user's long session on the 13 Pro was gone when they sent its logs: a launcher-only start and a
			// short crashing run came after it, and only two logs were kept): the three runs before this one stay, as
			// run.prev.log, run.prev2.log and run.prev3.log (the oldest is dropped)
			char prev2[600], prev3[600];
			snprintf(prev2, sizeof(prev2), "%s/run.prev2.log", dir);
			snprintf(prev3, sizeof(prev3), "%s/run.prev3.log", dir);
			rename(prev2, prev3);
			rename(prev, prev2);
		}
		rename(path, prev);
		if (freopen(path, "w", stdout)) dup2(fileno(stdout), 2);
		setvbuf(stdout, NULL, _IOLBF, 0);
		LogPreviousRun(dir, prev);
	}
	FillDeviceInfo();
	RememberLogPath();
	fprintf(stderr, "[macport] %s\n", s_device);
	InitPaths();			// working directory = game data
	InstallSignals();
}
