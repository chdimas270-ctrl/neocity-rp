// Android's version of exceptions.cpp (structured exceptions, crash reports, process start-up), which is built on Mach and dyld:
// the same exports and the same order of events, with a shorter report. Reports go to Documents/Logs/crash-*.txt and to logcat.
#include "../kobject.h"
#include "../macwin.h"
#include "../paths.h"

#include <android/log.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <time.h>
#include <unistd.h>

#include <atomic>

extern "C" double macport_android_foreground_seconds(void);
namespace compat { void InitPaths(); }
using namespace compat;

static LPTOP_LEVEL_EXCEPTION_FILTER s_filter = nullptr;
static const int kMaxVectored = 8;
static PVECTORED_EXCEPTION_HANDLER s_vectored[kMaxVectored];
static std::atomic<int> s_crashing{0};
static char s_context[1536], s_fatal[1024], s_logDir[512];
static struct timespec s_start;
static volatile sig_atomic_t s_screenshotRequested = 0;

static double Uptime()
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (double)(now.tv_sec - s_start.tv_sec) + (double)(now.tv_nsec - s_start.tv_nsec) * 1e-9;
}

static void MakeDirs(char *dir)
{
	for (char *p = dir + 1; *p; p++)
		if (*p == '/') { *p = 0; mkdir(dir, 0755); *p = '/'; }
	mkdir(dir, 0755);
}

static const char *LogDir()
{
	if (!s_logDir[0])
	{
		const char *chosen = getenv("MACPORT_LOG_DIR");		// the setup screen's: Download/GTAV-logs, which a file manager can open
		const char *home = getenv("HOME");
		if (chosen && *chosen) snprintf(s_logDir, sizeof(s_logDir), "%s", chosen);
		else snprintf(s_logDir, sizeof(s_logDir), "%s/Documents/Logs", home ? home : ".");
		MakeDirs(s_logDir);
	}
	return s_logDir;
}

static void Line(int fd, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void Line(int fd, const char *fmt, ...)
{
	char buf[1024];
	va_list ap;
	va_start(ap, fmt);
	int n = vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	if (n <= 0) return;
	if (n >= (int)sizeof(buf)) n = sizeof(buf) - 1;
	if (fd >= 0) write(fd, buf, (size_t)n);
	__android_log_write(ANDROID_LOG_FATAL, "GTA5", buf);
}

static void Frame(int fd, int i, uint64_t pc)
{
	Dl_info info = {};
	if (dladdr((void *)pc, &info) && info.dli_fname)
	{
		const char *base = strrchr(info.dli_fname, '/');
		Line(fd, "#%02d 0x%016llx %s+0x%llx %s\n", i, (unsigned long long)pc, base ? base + 1 : info.dli_fname, (unsigned long long)(pc - (uint64_t)info.dli_fbase), info.dli_sname ? info.dli_sname : "");
	}
	else
		Line(fd, "#%02d 0x%016llx\n", i, (unsigned long long)pc);
}

static void Report(const char *what, void *addr, ucontext_t *uc)
{
	char path[640];
	time_t now = time(nullptr);
	struct tm tm;
	localtime_r(&now, &tm);
	char stamp[32];
	strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tm);
	snprintf(path, sizeof(path), "%s/crash-%s.txt", LogDir(), stamp);
	const int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	Line(fd, "%s at %p, %.1f s after start\n", what, addr, Uptime());
	if (s_fatal[0]) Line(fd, "fatal message: %s\n", s_fatal);
	if (s_context[0]) Line(fd, "game state: %s\n", s_context);
	if (uc)
	{
		const mcontext_t &m = uc->uc_mcontext;
		for (int i = 0; i < 31; i++) Line(fd, "x%-2d 0x%016llx\n", i, (unsigned long long)m.regs[i]);
		Line(fd, "sp  0x%016llx\npc  0x%016llx\n", (unsigned long long)m.sp, (unsigned long long)m.pc);
		Frame(fd, 0, m.pc);
		Frame(fd, 1, m.regs[30]);
		uint64_t fp = m.regs[29];
		for (int i = 2; i < 64 && fp && !(fp & 7); i++)
		{
			const uint64_t *rec = (const uint64_t *)fp;
			if (rec[0] <= fp || !rec[1]) break;
			Frame(fd, i, rec[1]);
			fp = rec[0];
		}
	}
	if (fd >= 0) close(fd);
	fprintf(stderr, "crash log: %s\n", path);
	fflush(NULL);
	usleep(300000);		// the log thread writes what's left in its pipe to run.log before the process ends
}

static LONG Dispatch(DWORD code, void *addr)
{
	EXCEPTION_RECORD rec;
	memset(&rec, 0, sizeof(rec));
	rec.ExceptionCode = code;
	rec.ExceptionFlags = 1;		// EXCEPTION_NONCONTINUABLE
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
	if (s_crashing.exchange(1)) _exit(128 + sig);
	DWORD code = 0xC0000409;
	const char *what = "SIGABRT";
	switch (sig)
	{
	case SIGSEGV: code = EXCEPTION_ACCESS_VIOLATION; what = "SIGSEGV (access violation)"; break;
	case SIGBUS: code = EXCEPTION_ACCESS_VIOLATION; what = "SIGBUS"; break;
	case SIGILL: code = EXCEPTION_ILLEGAL_INSTRUCTION; what = "SIGILL"; break;
	case SIGFPE: code = EXCEPTION_INT_DIVIDE_BY_ZERO; what = "SIGFPE"; break;
	case SIGTRAP: code = EXCEPTION_BREAKPOINT; what = "SIGTRAP (__debugbreak)"; break;
	}
	void *addr = info ? info->si_addr : nullptr;
	Report(what, addr, (ucontext_t *)ucv);
	Dispatch(code, addr);
	_exit(128 + sig);
}

static void OnScreenshotSignal(int) { s_screenshotRequested = 1; }

// stdout and stderr into Documents/Logs/run.log and logcat
static int s_logFd = -1;
static void *LogPump(void *arg)
{
	const int pipeFd = (int)(intptr_t)arg;
	char buf[4096];
	std::string pending;
	for (ssize_t n; (n = read(pipeFd, buf, sizeof(buf))) > 0;)
	{
		if (s_logFd >= 0) write(s_logFd, buf, (size_t)n);
		pending.append(buf, (size_t)n);
		for (size_t nl; (nl = pending.find('\n')) != std::string::npos; pending.erase(0, nl + 1))
			__android_log_write(ANDROID_LOG_INFO, "GTA5", pending.substr(0, nl).c_str());
	}
	return nullptr;
}

extern "C" {

__attribute__((visibility("default"))) void compat_DumpAllThreads(int fd) { if (fd >= 0) write(fd, "(no thread dump on Android)\n", 28); }
__attribute__((visibility("default"))) const char *compat_LogDir(void) { return LogDir(); }
// Android stops the frame loop while the app is in the background, and the first frame after coming back is late:
// neither is a hang (9 Nov: a report was written after the user switched away).
__attribute__((visibility("default"))) void compat_HangReport(const char *why)
{
	if (macport_android_foreground_seconds() < 20.0)
	{
		fprintf(stderr, "[macport] hang report skipped (%s): the app is in the background or has just come back\n", why ? why : "hang");
		return;
	}
	Report(why ? why : "hang", nullptr, nullptr);
}
__attribute__((visibility("default"))) void compat_SetCrashContext(const char *text) { snprintf(s_context, sizeof(s_context), "%s", text ? text : ""); }
__attribute__((visibility("default"))) void compat_SetFatalMessage(const char *text) { snprintf(s_fatal, sizeof(s_fatal), "%s", text ? text : ""); }
__attribute__((visibility("default"))) void compat_ArmExitTrace(void) {}
__attribute__((visibility("default"))) double compat_Uptime(void) { return Uptime(); }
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
	if (s_crashing.exchange(1)) _exit(3);
	Report(what, __builtin_return_address(0), nullptr);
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
		if ((PVOID)s_vectored[i] == h)
		{
			memmove(&s_vectored[i], &s_vectored[i + 1], (size_t)(kMaxVectored - 1 - i) * sizeof(s_vectored[0]));
			s_vectored[kMaxVectored - 1] = nullptr;
			return 1;
		}
	return 0;
}

// exceptions.cpp's start-up. On Android the activity's code calls this before it loads libgta5.so (HOME isn't known at load time).
__attribute__((visibility("default"))) void compat_AndroidStartup(void)
{
	clock_gettime(CLOCK_MONOTONIC, &s_start);
	struct rlimit rl;
	if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur < 4096)
	{
		rl.rlim_cur = rl.rlim_max < 4096 ? rl.rlim_max : 4096;
		setrlimit(RLIMIT_NOFILE, &rl);
	}
	char path[640], prev[640];
	snprintf(path, sizeof(path), "%s/run.log", LogDir());
	snprintf(prev, sizeof(prev), "%s/run.prev.log", LogDir());
	rename(path, prev);
	s_logFd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	int fds[2];
	if (pipe(fds) == 0)
	{
		dup2(fds[1], 1);
		dup2(fds[1], 2);
		close(fds[1]);
		setvbuf(stdout, NULL, _IOLBF, 0);
		pthread_t t;
		pthread_create(&t, nullptr, LogPump, (void *)(intptr_t)fds[0]);
		pthread_detach(t);
	}
	char model[92] = "", release[92] = "";
	size_t n = sizeof(model);
	sysctlbyname("hw.model", model, &n, NULL, 0);
	n = sizeof(release);
	sysctlbyname("kern.osproductversion", release, &n, NULL, 0);
	fprintf(stderr, "[macport] Android %s, %s (compat built %s %s)\n", release, model, __DATE__, __TIME__);
	InitPaths();
	signal(SIGUSR2, OnScreenshotSignal);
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

} // extern "C"
