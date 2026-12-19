// Performance log, core placement and sampling profiler of the Android build (ANDROID.md, "Performance").
//  - Every 10 s, two lines in run.log: the busiest threads (share of one core, the core each last ran on), and per cluster
//    the average frequency, the limit the system allows right now and the hardware's top, plus thermal status.
//    MACPORT_PERFLOG=0 turns the lines off.
//  - The frame threads (the game's main and render threads, dxvk-cs, dxvk-submit, dxvk-queue, the Mali driver's submission thread) are kept off the little cores.
//    MACPORT_BIGCORES=0 turns that off.
//  - MACPORT_PROFILE=1 samples the busy threads 50 times per second of their CPU time and writes the call stacks to
//    profile.log next to run.log. tools/android/symbolize_profile.py turns that into function names on the Mac.
// Nothing here is called by the game: one thread, started by macwin_android.cpp before the game loads.
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/ucontext.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <string>
#include <vector>

extern "C" const char *compat_LogDir(void);
extern "C" double compat_Uptime(void);
extern "C" int macport_android_in_background(void);

namespace {

const int kMaxCpu = 16;
const int kWindow = 10;		// seconds per line

struct Cluster { int first, last; long hwMax; double curSum; long limitLow; int samples; };
struct Task { int tid; char name[20]; unsigned long long ticks; int cpu; };

int s_cpus, s_mainTid;
long s_rank[kMaxCpu];		// cpu_capacity, or the top frequency where the phone doesn't publish capacities
std::vector<Cluster> s_clusters;
cpu_set_t s_bigMask, s_allMask;
bool s_bigCores = true, s_perfLog = true, s_profile = false;

bool EnvOff(const char *name) { const char *v = getenv(name); return v && v[0] == '0'; }
bool EnvOn(const char *name) { const char *v = getenv(name); return v && v[0] && v[0] != '0'; }

long ReadLong(const char *path)
{
	const int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return -1;
	char text[32];
	const ssize_t n = read(fd, text, sizeof(text) - 1);
	close(fd);
	if (n <= 0) return -1;
	text[n] = 0;
	return strtol(text, nullptr, 10);
}

long CpuValue(int cpu, const char *leaf)
{
	char path[96];
	snprintf(path, sizeof(path), "/sys/devices/system/cpu/cpu%d/%s", cpu, leaf);
	return ReadLong(path);
}

void ReadTopology()
{
	s_cpus = (int)sysconf(_SC_NPROCESSORS_CONF);
	if (s_cpus < 1) s_cpus = 1;
	if (s_cpus > kMaxCpu) s_cpus = kMaxCpu;
	bool capacities = true;
	for (int i = 0; i < s_cpus; i++)
		if ((s_rank[i] = CpuValue(i, "cpu_capacity")) <= 0) capacities = false;
	if (!capacities)
		for (int i = 0; i < s_cpus; i++) s_rank[i] = CpuValue(i, "cpufreq/cpuinfo_max_freq");
	long low = s_rank[0];
	bool known = true;
	CPU_ZERO(&s_bigMask);
	CPU_ZERO(&s_allMask);
	for (int i = 0; i < s_cpus; i++)
	{
		CPU_SET(i, &s_allMask);
		if (s_rank[i] <= 0) known = false;
		if (s_rank[i] < low) low = s_rank[i];
		if (s_clusters.empty() || s_rank[i] != s_rank[s_clusters.back().first])
			s_clusters.push_back({i, i, CpuValue(i, "cpufreq/cpuinfo_max_freq"), 0.0, 0, 0});
		else
			s_clusters.back().last = i;
	}
	int big = 0;
	if (known)
		for (int i = 0; i < s_cpus; i++)
			if (s_rank[i] > low) { CPU_SET(i, &s_bigMask); big++; }
	if (big < 2) s_bigCores = false;		// all cores alike, or the phone doesn't say
	std::string line;
	char part[96];
	for (const Cluster &c : s_clusters)
	{
		snprintf(part, sizeof(part), "%scpu%d-%d %ld MHz (%s %ld)", line.empty() ? "" : ", ", c.first, c.last, c.hwMax / 1000, capacities ? "capacity" : "rank", s_rank[c.first]);
		line += part;
	}
	fprintf(stderr, "[macport] perf: %d cores: %s; frame threads %s\n", s_cpus, line.c_str(),
		!s_bigCores ? "stay where the system puts them" : "are kept off the slowest cores");
}

bool ReadTask(int tid, Task &t)
{
	char path[64], text[640];
	snprintf(path, sizeof(path), "/proc/self/task/%d/stat", tid);
	const int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return false;
	const ssize_t n = read(fd, text, sizeof(text) - 1);
	close(fd);
	if (n <= 0) return false;
	text[n] = 0;
	char *lp = strchr(text, '('), *shut = strrchr(text, ')');
	if (!lp || !shut || shut < lp || !shut[1]) return false;
	size_t len = (size_t)(shut - lp - 1);
	if (len > sizeof(t.name) - 1) len = sizeof(t.name) - 1;
	memcpy(t.name, lp + 1, len);
	t.name[len] = 0;
	// the token after ") " is field 3; utime is field 14, stime 15, the core it last ran on 39
	unsigned long long user = 0, sys = 0;
	int cpu = -1, field = 3;
	char *save = nullptr;
	for (char *tok = strtok_r(shut + 2, " ", &save); tok; tok = strtok_r(nullptr, " ", &save), field++)
	{
		if (field == 14) user = strtoull(tok, nullptr, 10);
		else if (field == 15) sys = strtoull(tok, nullptr, 10);
		else if (field == 39) { cpu = atoi(tok); break; }
	}
	t.tid = tid;
	t.ticks = user + sys;
	t.cpu = cpu;
	return true;
}

void ListTasks(std::vector<Task> &out)
{
	out.clear();
	DIR *dir = opendir("/proc/self/task");
	if (!dir) return;
	while (struct dirent *e = readdir(dir))
	{
		const int tid = atoi(e->d_name);
		Task t;
		if (tid > 0 && ReadTask(tid, t)) out.push_back(t);
	}
	closedir(dir);
}

bool IsFrameThread(const Task &t)
{
	if (t.tid == s_mainTid) return true;
	// names as the kernel keeps them, 15 characters. "RenderThread" alone is Android's own, drawing the touch controls.
	for (const char *name : {"[RAGE] RenderTh", "[RAGE] Main App", "dxvk-cs", "dxvk-submit", "dxvk-queue", "mali-cmar-backe"})
		if (!strcmp(t.name, name)) return true;
	return false;
}

const char *NameOf(const Task &t) { return t.tid == s_mainTid ? "GameMain" : t.name; }

// A thread a frame thread starts inherits its cores, so the others are given all cores back. A frame thread is moved again
// at most every 30 s: Android takes the cores away while the app is in the background, and core hot-plugging resets them too.
void PlaceThreads(const std::vector<Task> &tasks)
{
	static std::map<int, double> moved;
	if (!s_bigCores || macport_android_in_background()) return;
	const double now = compat_Uptime();
	for (const Task &t : tasks)
	{
		cpu_set_t has;
		CPU_ZERO(&has);
		if (sched_getaffinity(t.tid, sizeof(has), &has) != 0) continue;
		const bool onBig = CPU_EQUAL(&has, &s_bigMask);
		if (IsFrameThread(t))
		{
			if (onBig) continue;
			auto it = moved.find(t.tid);
			if (it != moved.end() && now - it->second < 30.0) continue;
			const int r = sched_setaffinity(t.tid, sizeof(s_bigMask), &s_bigMask);
			if (it == moved.end() || r != 0)
				fprintf(stderr, "[macport] perf: %s (thread %d) %s\n", NameOf(t), t.tid, r == 0 ? "is kept off the slowest cores" : strerror(errno));
			moved[t.tid] = now;
		}
		else if (onBig)
			sched_setaffinity(t.tid, sizeof(s_allMask), &s_allMask);
	}
}

// The GPU's clock moves many times a second: an average says more than one reading every 10 s.
struct GpuAverage { double busy = 0.0, clock = 0.0; long limitLow = 0, limitHigh = 0; int samples = 0; } s_gpu;
long GpuMHz(long value) { return value >= 100000 ? value / 1000 : value; }		// Exynos's files are in kHz

void SampleFrequencies()
{
	const long gpuBusy = ReadLong("/sys/kernel/gpu/gpu_busy"), gpuClock = ReadLong("/sys/kernel/gpu/gpu_clock"), gpuLimit = ReadLong("/sys/kernel/gpu/gpu_max_clock");
	if (gpuBusy >= 0 && gpuClock > 0)
	{
		s_gpu.busy += (double)gpuBusy;
		s_gpu.clock += (double)GpuMHz(gpuClock);
		const long limit = gpuLimit > 0 ? GpuMHz(gpuLimit) : 0;
		s_gpu.limitLow = s_gpu.samples && s_gpu.limitLow < limit ? s_gpu.limitLow : limit;
		s_gpu.limitHigh = limit > s_gpu.limitHigh ? limit : s_gpu.limitHigh;
		s_gpu.samples++;
	}
	for (Cluster &c : s_clusters)
	{
		const long cur = CpuValue(c.first, "cpufreq/scaling_cur_freq"), limit = CpuValue(c.first, "cpufreq/scaling_max_freq");
		if (cur <= 0) continue;
		c.curSum += (double)cur;
		if (limit > 0 && (c.samples == 0 || limit < c.limitLow)) c.limitLow = limit;
		c.samples++;
	}
}

int ThermalStatus()
{
	static void *manager;
	static int (*status)(void *);
	static bool tried;
	if (!tried)
	{
		tried = true;
		auto acquire = (void *(*)(void))dlsym(RTLD_DEFAULT, "AThermal_acquireManager");		// Android 11 and later
		status = (int (*)(void *))dlsym(RTLD_DEFAULT, "AThermal_getCurrentThermalStatus");
		if (acquire && status) manager = acquire();
	}
	return manager && status ? status(manager) : -1;
}

void CoresLine(std::string &line)
{
	char part[128];
	for (Cluster &c : s_clusters)
	{
		if (c.samples) snprintf(part, sizeof(part), "cpu%d-%d %.0f MHz (limit %ld of %ld) | ", c.first, c.last, c.curSum / c.samples / 1000.0, c.limitLow / 1000, c.hwMax / 1000);
		else snprintf(part, sizeof(part), "cpu%d-%d unreadable | ", c.first, c.last);
		line += part;
		c.curSum = 0.0;
		c.limitLow = 0;
		c.samples = 0;
	}
	char online[64] = "";
	const int fd = open("/sys/devices/system/cpu/online", O_RDONLY | O_CLOEXEC);
	if (fd >= 0)
	{
		const ssize_t n = read(fd, online, sizeof(online) - 1);
		close(fd);
		if (n > 0) { online[n] = 0; if (char *nl = strchr(online, '\n')) *nl = 0; }
	}
	static const char *const kThermal[] = {"none", "light", "moderate", "severe", "critical", "emergency", "shutdown"};
	const int thermal = ThermalStatus();
	snprintf(part, sizeof(part), "online %s | thermal %s", online[0] ? online : "?", thermal >= 0 && thermal <= 6 ? kThermal[thermal] : "unknown");
	line += part;
	const long battery = ReadLong("/sys/class/power_supply/battery/temp");		// tenths of a degree
	if (battery > 0) { snprintf(part, sizeof(part), " | battery %.1f C", (double)battery / 10.0); line += part; }
	if (s_gpu.samples)
	{
		snprintf(part, sizeof(part), " | gpu %.0f%% at %.0f MHz (limit %ld of %ld)", s_gpu.busy / s_gpu.samples, s_gpu.clock / s_gpu.samples, s_gpu.limitLow, s_gpu.limitHigh);
		line += part;
		s_gpu.busy = s_gpu.clock = 0.0;
		s_gpu.limitLow = 0;
		s_gpu.samples = 0;
	}
}

// ---------------------------------------------------------------- sampling profiler (MACPORT_PROFILE=1)
// One CPU-time timer per busy thread sends SIGPROF to that thread; the handler stores the interrupted address, the link
// register and the frame-pointer chain (read only inside the thread's own stack) in memory set aside beforehand.
const int kSlots = 12, kDepth = 26, kRows = 768;		// 50 samples a second of CPU time, flushed every 10 s
const long kSampleNs = 20000000;
const long long kProfileCap = 48ll << 20;

struct Slot
{
	bool live;
	int tid;
	char name[20];
	uintptr_t stackLo, stackHi;
	timer_t timer;
	std::atomic<int> active;
	std::atomic<uint32_t> count[2];
	uintptr_t (*rows[2])[kDepth];
};
Slot s_slots[kSlots];
FILE *s_profFile;
long long s_profBytes;

void OnProf(int, siginfo_t *info, void *context)
{
	const int savedErrno = errno;
	const int i = info->si_value.sival_int;
	if (info->si_code == SI_TIMER && i >= 0 && i < kSlots)
	{
		Slot &s = s_slots[i];
		const int b = s.active.load(std::memory_order_relaxed) & 1;
		uintptr_t (*rows)[kDepth] = s.rows[b];
		const uint32_t n = rows ? s.count[b].fetch_add(1, std::memory_order_relaxed) : (uint32_t)kRows;
		if (n < (uint32_t)kRows)
		{
			const ucontext_t *uc = (const ucontext_t *)context;
			uintptr_t *row = rows[n];
			const uintptr_t sp = (uintptr_t)uc->uc_mcontext.sp;
			uintptr_t fp = (uintptr_t)uc->uc_mcontext.regs[29];
			int depth = 0;
			row[depth++] = (uintptr_t)uc->uc_mcontext.pc;
			row[depth++] = (uintptr_t)uc->uc_mcontext.regs[30];
			if (sp >= s.stackLo && sp < s.stackHi)
				while (depth < kDepth && fp >= sp && fp + 16 <= s.stackHi && !(fp & 7))
				{
					const uintptr_t next = ((const uintptr_t *)fp)[0], ret = ((const uintptr_t *)fp)[1];
					if (!ret) break;
					row[depth++] = ret;
					if (next <= fp) break;
					fp = next;
				}
			if (depth < kDepth) row[depth] = 0;
		}
	}
	errno = savedErrno;
}

bool StackOf(int tid, uintptr_t &lo, uintptr_t &hi)
{
	FILE *maps = fopen("/proc/self/maps", "re");
	if (!maps) return false;
	char want[48], line[512];
	snprintf(want, sizeof(want), "stack_and_tls:%d]", tid);
	bool found = false;
	while (!found && fgets(line, sizeof(line), maps))
	{
		unsigned long long a = 0, b = 0;
		char perms[8] = "";
		if (strstr(line, want) && sscanf(line, "%llx-%llx %7s", &a, &b, perms) == 3 && perms[0] == 'r' && perms[1] == 'w')
		{
			lo = (uintptr_t)a;
			hi = (uintptr_t)b;
			found = true;
		}
	}
	fclose(maps);
	return found;
}

struct Module { uintptr_t start, end, bias; std::string name, build; int index; };
std::vector<Module> s_modules;
int s_moduleCount;

int OnModule(struct dl_phdr_info *info, size_t, void *)
{
	const char *name = info->dlpi_name && info->dlpi_name[0] ? info->dlpi_name : "app_process";
	if (const char *slash = strrchr(name, '/')) name = slash + 1;
	std::string build = "-";		// the linker's build ID: the symbolizer checks it against the library it has
	for (int i = 0; i < info->dlpi_phnum && build == "-"; i++)
	{
		const ElfW(Phdr) &ph = info->dlpi_phdr[i];
		if (ph.p_type != PT_NOTE) continue;
		const unsigned char *at = (const unsigned char *)(info->dlpi_addr + ph.p_vaddr), *end = at + ph.p_memsz;
		while (at + sizeof(ElfW(Nhdr)) <= end)
		{
			const ElfW(Nhdr) *note = (const ElfW(Nhdr) *)at;
			const unsigned char *noteName = at + sizeof(*note), *desc = noteName + ((note->n_namesz + 3u) & ~3u);
			at = desc + ((note->n_descsz + 3u) & ~3u);
			if (at > end || at < desc) break;
			if (note->n_type != 3 /* NT_GNU_BUILD_ID */ || note->n_namesz != 4 || memcmp(noteName, "GNU", 4) || note->n_descsz > 32) continue;
			build.clear();
			char hex[4];
			for (unsigned b = 0; b < note->n_descsz; b++) { snprintf(hex, sizeof(hex), "%02x", desc[b]); build += hex; }
			break;
		}
	}
	for (int i = 0; i < info->dlpi_phnum; i++)
	{
		const ElfW(Phdr) &ph = info->dlpi_phdr[i];
		if (ph.p_type != PT_LOAD || !(ph.p_flags & PF_X)) continue;
		const uintptr_t start = (uintptr_t)info->dlpi_addr + (uintptr_t)ph.p_vaddr;
		bool have = false;
		for (const Module &m : s_modules) if (m.start == start) { have = true; break; }
		if (!have) s_modules.push_back({start, start + (uintptr_t)ph.p_memsz, (uintptr_t)info->dlpi_addr, name, build, -1});
	}
	return 0;
}

Module *ModuleOf(uintptr_t pc)
{
	for (Module &m : s_modules)
		if (pc >= m.start && pc < m.end) return &m;
	return nullptr;
}

void StartProfile()
{
	char path[640];
	snprintf(path, sizeof(path), "%s/profile.log", compat_LogDir());
	s_profFile = fopen(path, "we");
	if (!s_profFile) { fprintf(stderr, "[macport] perf: can't write %s (%s), no profile\n", path, strerror(errno)); s_profile = false; return; }
	s_profBytes += fprintf(s_profFile, "# macport profile 1: %ld samples per second of each thread's CPU time; M lines are <index> <library> <build ID>, T lines <slot> <thread id> <name>, W lines the uptime of a 10 s flush; a sample is <slot> <module>:<offset> ... from the interrupted address outwards, the second entry being the link register\n", 1000000000l / kSampleNs);
	struct sigaction sa;
	memset(&sa, 0, sizeof(sa));
	sa.sa_sigaction = OnProf;
	sa.sa_flags = SA_SIGINFO | SA_RESTART;
	sigemptyset(&sa.sa_mask);
	sigaction(SIGPROF, &sa, nullptr);
	fprintf(stderr, "[macport] perf: profile on, written to %s\n", path);
}

void StopSlot(Slot &s)
{
	if (!s.live) return;
	timer_delete(s.timer);
	s.live = false;
}

void AssignSlots(const std::vector<Task> &tasks, const std::map<int, double> &share)
{
	for (Slot &s : s_slots)		// threads that ended
	{
		bool there = false;
		for (const Task &t : tasks) if (t.tid == s.tid) { there = true; break; }
		if (s.live && !there) StopSlot(s);
	}
	const int self = gettid();
	for (const Task &t : tasks)
	{
		const auto it = share.find(t.tid);
		if (t.tid == self || !(IsFrameThread(t) || (it != share.end() && it->second >= 8.0))) continue;
		int slot = -1;
		bool have = false;
		for (int i = 0; i < kSlots; i++)
		{
			if (s_slots[i].live && s_slots[i].tid == t.tid) have = true;
			else if (!s_slots[i].live && slot < 0) slot = i;
		}
		if (have || slot < 0) continue;
		Slot &s = s_slots[slot];
		for (int b = 0; b < 2; b++)
		{
			if (!s.rows[b]) s.rows[b] = (uintptr_t (*)[kDepth])calloc(kRows, sizeof(uintptr_t[kDepth]));
			s.count[b].store(0);
		}
		if (!s.rows[0] || !s.rows[1]) continue;
		s.tid = t.tid;
		snprintf(s.name, sizeof(s.name), "%s", NameOf(t));
		s.stackLo = s.stackHi = 0;
		StackOf(t.tid, s.stackLo, s.stackHi);
		struct sigevent ev;
		memset(&ev, 0, sizeof(ev));
		ev.sigev_notify = SIGEV_THREAD_ID;
		ev.sigev_signo = SIGPROF;
		ev.sigev_value.sival_int = slot;
		ev.sigev_notify_thread_id = t.tid;
		const clockid_t clock = (clockid_t)((~(unsigned)t.tid << 3) | 6u);		// that thread's CPU-time clock
		if (timer_create(clock, &ev, &s.timer) != 0)
		{
			fprintf(stderr, "[macport] perf: no profile timer for %s (thread %d): %s\n", s.name, t.tid, strerror(errno));
			continue;
		}
		struct itimerspec every = {{0, kSampleNs}, {0, kSampleNs}};
		timer_settime(s.timer, 0, &every, nullptr);
		s.live = true;
		s_profBytes += fprintf(s_profFile, "T %d %d %s%s\n", slot, t.tid, s.name, s.stackHi ? "" : " (stack unknown: two frames only)");
	}
}

void FlushProfile()
{
	int old[kSlots];
	for (int i = 0; i < kSlots; i++)
	{
		old[i] = s_slots[i].active.load() & 1;
		s_slots[i].active.store(old[i] ^ 1);
	}
	usleep(5000);		// a handler that had already picked the old half finishes its row
	s_profBytes += fprintf(s_profFile, "W %.1f\n", compat_Uptime());
	bool refreshed = false;
	for (int i = 0; i < kSlots; i++)
	{
		Slot &s = s_slots[i];
		if (!s.rows[old[i]]) continue;
		uint32_t n = s.count[old[i]].load();
		if (n > (uint32_t)kRows) n = kRows;
		for (uint32_t r = 0; r < n; r++)
		{
			const uintptr_t *row = s.rows[old[i]][r];
			for (int d = 0; d < kDepth && row[d]; d++)		// a module's line comes before the first row that names it
			{
				Module *m = ModuleOf(row[d]);
				if (!m && !refreshed) { refreshed = true; dl_iterate_phdr(OnModule, nullptr); m = ModuleOf(row[d]); }
				if (m && m->index < 0)
				{
					m->index = s_moduleCount++;
					s_profBytes += fprintf(s_profFile, "M %d %s %s\n", m->index, m->name.c_str(), m->build.c_str());
				}
			}
			s_profBytes += fprintf(s_profFile, "%d", i);
			for (int d = 0; d < kDepth && row[d]; d++)
			{
				const Module *m = ModuleOf(row[d]);
				if (m) s_profBytes += fprintf(s_profFile, " %d:%llx", m->index, (unsigned long long)(row[d] - m->bias));
				else s_profBytes += fprintf(s_profFile, " -:%llx", (unsigned long long)row[d]);
			}
			s_profBytes += fprintf(s_profFile, "\n");
		}
		s.count[old[i]].store(0);
	}
	fflush(s_profFile);
	if (s_profBytes > kProfileCap)
	{
		for (Slot &s : s_slots) StopSlot(s);
		fprintf(s_profFile, "# stopped: the file reached its size limit\n");
		fclose(s_profFile);
		s_profFile = nullptr;
		s_profile = false;
		fprintf(stderr, "[macport] perf: profile.log is full, profiling stopped\n");
	}
}

// ---------------------------------------------------------------- the thread
void *PerfMain(void *)
{
	prctl(PR_SET_NAME, "PerfLog");
	ReadTopology();
	if (s_profile) StartProfile();
	std::vector<Task> tasks;
	std::map<int, unsigned long long> before;
	const double ticksPerSecond = (double)sysconf(_SC_CLK_TCK);
	double windowStart = compat_Uptime();
	for (int tick = 1;; tick++)
	{
		struct timespec second = {1, 0};
		while (nanosleep(&second, &second) != 0 && errno == EINTR) {}
		if (s_perfLog) SampleFrequencies();
		const bool window = tick % kWindow == 0;
		if (!window && !(s_bigCores && tick < 120 && tick % 2 == 0)) continue;		// threads are placed quickly while the game starts
		ListTasks(tasks);
		PlaceThreads(tasks);
		if (!window) continue;
		const double now = compat_Uptime(), seconds = now - windowStart > 0.5 ? now - windowStart : 0.5;
		windowStart = now;
		std::map<int, double> share;
		std::map<int, unsigned long long> after;
		std::vector<std::pair<double, const Task *>> busy;
		double total = 0.0;
		for (const Task &t : tasks)
		{
			after[t.tid] = t.ticks;
			const auto it = before.find(t.tid);
			const unsigned long long was = it != before.end() ? it->second : 0;
			const double pct = t.ticks >= was ? (double)(t.ticks - was) / ticksPerSecond / seconds * 100.0 : 0.0;
			share[t.tid] = pct;
			total += pct;
			if (pct >= 3.0) busy.push_back({pct, &t});
		}
		before.swap(after);
		if (s_perfLog && !(macport_android_in_background() && total < 5.0))
		{
			std::sort(busy.begin(), busy.end(), [](const std::pair<double, const Task *> &a, const std::pair<double, const Task *> &b) { return a.first > b.first; });
			std::string line;
			char part[96];
			for (size_t i = 0; i < busy.size() && i < 14; i++)
			{
				snprintf(part, sizeof(part), " | %s %.0f%% cpu%d", NameOf(*busy[i].second), busy[i].first, busy[i].second->cpu);
				line += part;
			}
			fprintf(stderr, "[macport] perf threads: all %.0f%% of one core, %d threads%s\n", total, (int)tasks.size(), line.c_str());
			line.clear();
			CoresLine(line);
			fprintf(stderr, "[macport] perf cores: %s\n", line.c_str());
		}
		if (s_profile && s_profFile)
		{
			FlushProfile();
			if (s_profile) AssignSlots(tasks, share);
		}
	}
	return nullptr;
}

}	// namespace

extern "C" __attribute__((visibility("default"))) void macport_perf_start(int mainTid)
{
	static bool started;
	if (started) return;
	started = true;
	s_mainTid = mainTid;
	s_perfLog = !EnvOff("MACPORT_PERFLOG");
	s_bigCores = !EnvOff("MACPORT_BIGCORES");
	s_profile = EnvOn("MACPORT_PROFILE");
	if (!s_perfLog && !s_bigCores && !s_profile) return;
	pthread_t thread;
	if (pthread_create(&thread, nullptr, PerfMain, nullptr) == 0) pthread_detach(thread);
}
