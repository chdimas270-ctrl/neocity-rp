// Implementations behind compat/src/android/shim (see macport_apple_shim.h): what the shared compat code expects from Darwin.
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>
#include <dispatch/dispatch.h>
#include <execinfo.h>
#include <macport_apple_shim.h>

#include <dlfcn.h>
#include <sys/stat.h>
#include <sys/sysinfo.h>
#include <sys/system_properties.h>
#include <unistd.h>
#include <unwind.h>

#include <algorithm>
#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

extern "C" char **environ;

// Set by android_activity.cpp before anything asks.
__attribute__((visibility("default"))) int g_macportArgc = 1;
static char s_arg0[] = "GTA5";
static char *s_argvDefault[] = { s_arg0, nullptr };
__attribute__((visibility("default"))) char **g_macportArgv = s_argvDefault;
__attribute__((visibility("default"))) char g_macportLibDir[512] = ".";

extern "C" {

int *_NSGetArgc(void) { return &g_macportArgc; }
char ***_NSGetArgv(void) { return &g_macportArgv; }
char ***_NSGetEnviron(void) { return &environ; }

int _NSGetExecutablePath(char *buf, uint32_t *size)
{
	int n = snprintf(buf, *size, "%s/GTA5", g_macportLibDir);
	return n >= 0 && (uint32_t)n < *size ? 0 : -1;
}

const void *_dyld_get_image_header(uint32_t)
{
	Dl_info info;
	return dladdr((void *)_dyld_get_image_header, &info) ? info.dli_fbase : nullptr;
}

kern_return_t thread_info(mach_port_t thread, int, thread_info_t info, mach_msg_type_number_t *)
{
	clockid_t clock;
	if (pthread_getcpuclockid((pthread_t)thread, &clock) != 0) return KERN_FAILURE;
	struct timespec ts;
	if (clock_gettime(clock, &ts) != 0) return KERN_FAILURE;
	thread_basic_info_data_t *out = (thread_basic_info_data_t *)info;
	out->user_time.seconds = (int)ts.tv_sec;
	out->user_time.microseconds = (int)(ts.tv_nsec / 1000);
	out->system_time.seconds = out->system_time.microseconds = 0;
	return KERN_SUCCESS;
}

// VirtualQuery's fallback for memory compat didn't allocate
kern_return_t vm_region_64(mach_port_t, vm_address_t *address, vm_size_t *size, int, vm_region_info_t info, mach_msg_type_number_t *, mach_port_t *)
{
	FILE *f = fopen("/proc/self/maps", "r");
	if (!f) return KERN_FAILURE;
	char line[512];
	kern_return_t result = KERN_FAILURE;
	while (fgets(line, sizeof(line), f))
	{
		uintptr_t start, end;
		char perms[8];
		if (sscanf(line, "%lx-%lx %7s", &start, &end, perms) != 3 || end <= *address) continue;
		*address = start;
		*size = end - start;
		((vm_region_basic_info_data_64_t *)info)->protection = (perms[0] == 'r' ? VM_PROT_READ : 0) | (perms[1] == 'w' ? VM_PROT_WRITE : 0) | (perms[2] == 'x' ? VM_PROT_EXECUTE : 0);
		result = KERN_SUCCESS;
		break;
	}
	fclose(f);
	return result;
}

static uint64_t MemInfoKb(const char *key)
{
	FILE *f = fopen("/proc/meminfo", "r");
	if (!f) return 0;
	char line[128];
	uint64_t value = 0;
	const size_t n = strlen(key);
	while (fgets(line, sizeof(line), f))
		if (!strncmp(line, key, n) && line[n] == ':') { value = strtoull(line + n + 1, nullptr, 10); break; }
	fclose(f);
	return value;
}

kern_return_t host_statistics64(mach_port_t, int, host_info64_t info, mach_msg_type_number_t *)
{
	vm_statistics64_data_t *vm = (vm_statistics64_data_t *)info;
	memset(vm, 0, sizeof(*vm));
	vm->free_count = MemInfoKb("MemAvailable") * 1024 / vm_page_size;
	return KERN_SUCCESS;
}

// The top of user space: arm64 Linux ends it at 1 << VA_BITS (39 or 48 bits, the kernel's choice) and puts the stack just under it,
// so the highest mapping rounded up to a power of two is that top (2026-11-25: kernel32_misc.cpp's AddressSpaceTop asks for it)
static uint64_t AddressSpaceTop()
{
	uint64_t high = 0;
	if (FILE *f = fopen("/proc/self/maps", "r"))
	{
		char line[512];
		unsigned long long start, end;
		while (fgets(line, sizeof(line), f))
			if (sscanf(line, "%llx-%llx", &start, &end) == 2 && end > high) high = end;
		fclose(f);
	}
	uint64_t top = 1ull << 39;
	while (top < high && top < (1ull << 52)) top <<= 1;
	return top;
}

kern_return_t task_info(mach_port_t, int, task_info_t info, mach_msg_type_number_t *)
{
	task_vm_info_data_t *vm = (task_vm_info_data_t *)info;
	memset(vm, 0, sizeof(*vm));
	static const uint64_t s_top = AddressSpaceTop();
	vm->max_address = s_top;
	long pages[2] = { 0, 0 };
	if (FILE *f = fopen("/proc/self/statm", "r"))
	{
		fscanf(f, "%ld %ld", &pages[0], &pages[1]);
		fclose(f);
	}
	vm->virtual_size = (uint64_t)pages[0] * vm_page_size;
	vm->resident_size = vm->phys_footprint = (uint64_t)pages[1] * vm_page_size;
	struct rusage ru;
	if (getrusage(RUSAGE_SELF, &ru) == 0) vm->ledger_phys_footprint_peak = (uint64_t)ru.ru_maxrss * 1024;
	return KERN_SUCCESS;
}

static int SysctlString(const char *value, void *out, size_t *size)
{
	const size_t n = strlen(value) + 1;
	if (out && *size) { memcpy(out, value, std::min(n, *size)); ((char *)out)[std::min(n, *size) - 1] = 0; }
	*size = n;
	return 0;
}

int sysctlbyname(const char *name, void *out, size_t *size, void *, size_t)
{
	char prop[PROP_VALUE_MAX] = "";
	if (!strcmp(name, "hw.memsize"))
	{
		struct sysinfo si;
		sysinfo(&si);
		if (out && *size >= sizeof(uint64_t)) *(uint64_t *)out = (uint64_t)si.totalram * si.mem_unit;
		*size = sizeof(uint64_t);
		return 0;
	}
	if (!strcmp(name, "hw.ncpu"))
	{
		if (out && *size >= sizeof(int)) *(int *)out = (int)sysconf(_SC_NPROCESSORS_CONF);
		*size = sizeof(int);
		return 0;
	}
	if (!strcmp(name, "hw.machine") || !strcmp(name, "hw.model"))
	{
		__system_property_get("ro.product.model", prop);
		return SysctlString(prop, out, size);
	}
	if (!strcmp(name, "kern.osproductversion") || !strcmp(name, "kern.osversion"))
	{
		__system_property_get("ro.build.version.release", prop);
		return SysctlString(prop, out, size);
	}
	if (!strcmp(name, "machdep.cpu.brand_string"))
	{
		__system_property_get("ro.hardware", prop);
		return SysctlString(prop, out, size);
	}
	errno = ENOENT;
	return -1;
}

int copyfile(const char *from, const char *to, void *, unsigned)
{
	int in = open(from, O_RDONLY | O_CLOEXEC);
	if (in < 0) return -1;
	struct stat st;
	fstat(in, &st);
	int outFd = open(to, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, st.st_mode & 0777);
	if (outFd < 0) { close(in); return -1; }
	std::vector<char> buf(1 << 20);
	ssize_t n;
	int result = 0;
	while ((n = read(in, buf.data(), buf.size())) > 0)
		for (ssize_t done = 0; done < n;)
		{
			ssize_t w = write(outFd, buf.data() + done, (size_t)(n - done));
			if (w <= 0) { result = -1; n = 0; break; }
			done += w;
		}
	if (n < 0) result = -1;
	close(in);
	close(outFd);
	return result;
}

// ---------------------------------------------------------------- backtrace (bionic has it from API 33)
struct BacktraceState { void **frames; int size, count; };
static _Unwind_Reason_Code BacktraceFrame(struct _Unwind_Context *c, void *arg)
{
	BacktraceState *s = (BacktraceState *)arg;
	uintptr_t pc = _Unwind_GetIP(c);
	if (pc && s->count < s->size) s->frames[s->count++] = (void *)pc;
	return s->count < s->size ? _URC_NO_REASON : _URC_END_OF_STACK;
}
int backtrace(void **frames, int size)
{
	BacktraceState s = { frames, size, 0 };
	_Unwind_Backtrace(BacktraceFrame, &s);
	return s.count;
}
char **backtrace_symbols(void *const *frames, int size)
{
	std::string text;
	std::vector<size_t> offsets;
	for (int i = 0; i < size; i++)
	{
		Dl_info info = {};
		char line[512];
		dladdr(frames[i], &info);
		snprintf(line, sizeof(line), "%s+0x%lx", info.dli_fname ? info.dli_fname : "?", (unsigned long)((char *)frames[i] - (char *)info.dli_fbase));
		offsets.push_back(text.size());
		text.append(line).push_back('\0');
	}
	char **out = (char **)malloc(sizeof(char *) * (size_t)size + text.size());
	if (!out) return nullptr;
	char *strings = (char *)(out + size);
	memcpy(strings, text.data(), text.size());
	for (int i = 0; i < size; i++) out[i] = strings + offsets[(size_t)i];
	return out;
}

// ---------------------------------------------------------------- SHA-1, SHA-256, HMAC
static inline uint32_t Rotl(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }
static inline uint32_t Rotr(uint32_t v, int n) { return (v >> n) | (v << (32 - n)); }

static std::vector<uint8_t> PadMessage(const uint8_t *data, size_t len)
{
	std::vector<uint8_t> m(data, data + len);
	m.push_back(0x80);
	while (m.size() % 64 != 56) m.push_back(0);
	const uint64_t bits = (uint64_t)len * 8;
	for (int i = 7; i >= 0; i--) m.push_back((uint8_t)(bits >> (i * 8)));
	return m;
}

unsigned char *CC_SHA1(const void *data, CC_LONG len, unsigned char *md)
{
	uint32_t h[5] = { 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0 };
	const std::vector<uint8_t> m = PadMessage((const uint8_t *)data, len);
	for (size_t o = 0; o < m.size(); o += 64)
	{
		uint32_t w[80];
		for (int i = 0; i < 16; i++) w[i] = (uint32_t)m[o + i * 4] << 24 | m[o + i * 4 + 1] << 16 | m[o + i * 4 + 2] << 8 | m[o + i * 4 + 3];
		for (int i = 16; i < 80; i++) w[i] = Rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
		uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
		for (int i = 0; i < 80; i++)
		{
			uint32_t f, k;
			if (i < 20) { f = (b & c) | (~b & d); k = 0x5A827999; }
			else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
			else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; }
			else { f = b ^ c ^ d; k = 0xCA62C1D6; }
			const uint32_t t = Rotl(a, 5) + f + e + k + w[i];
			e = d; d = c; c = Rotl(b, 30); b = a; a = t;
		}
		h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
	}
	for (int i = 0; i < 5; i++) for (int j = 0; j < 4; j++) md[i * 4 + j] = (uint8_t)(h[i] >> (24 - j * 8));
	return md;
}

unsigned char *CC_SHA256(const void *data, CC_LONG len, unsigned char *md)
{
	static const uint32_t K[64] = {
		0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
		0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
		0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
		0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2 };
	uint32_t h[8] = { 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19 };
	const std::vector<uint8_t> m = PadMessage((const uint8_t *)data, len);
	for (size_t o = 0; o < m.size(); o += 64)
	{
		uint32_t w[64];
		for (int i = 0; i < 16; i++) w[i] = (uint32_t)m[o + i * 4] << 24 | m[o + i * 4 + 1] << 16 | m[o + i * 4 + 2] << 8 | m[o + i * 4 + 3];
		for (int i = 16; i < 64; i++)
		{
			const uint32_t s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
			const uint32_t s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
			w[i] = w[i - 16] + s0 + w[i - 7] + s1;
		}
		uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
		for (int i = 0; i < 64; i++)
		{
			const uint32_t t1 = hh + (Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i];
			const uint32_t t2 = (Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
			hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
		}
		h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
	}
	for (int i = 0; i < 8; i++) for (int j = 0; j < 4; j++) md[i * 4 + j] = (uint8_t)(h[i] >> (24 - j * 8));
	return md;
}

void CCHmac(int algorithm, const void *key, size_t keyLength, const void *data, size_t dataLength, void *macOut)
{
	const size_t digest = algorithm == kCCHmacAlgSHA1 ? 20 : 32;
	auto hash = [&](const uint8_t *p, size_t n, uint8_t *out) { if (digest == 20) CC_SHA1(p, (CC_LONG)n, out); else CC_SHA256(p, (CC_LONG)n, out); };
	uint8_t block[64] = {};
	if (keyLength > 64) hash((const uint8_t *)key, keyLength, block);
	else memcpy(block, key, keyLength);
	std::vector<uint8_t> inner(64 + dataLength), outer(64 + digest);
	for (int i = 0; i < 64; i++) { inner[(size_t)i] = block[i] ^ 0x36; outer[(size_t)i] = block[i] ^ 0x5c; }
	memcpy(inner.data() + 64, data, dataLength);
	hash(inner.data(), inner.size(), outer.data() + 64);
	hash(outer.data(), outer.size(), (uint8_t *)macOut);
}

} // extern "C"

// ---------------------------------------------------------------- libdispatch
struct macport_dispatch_queue
{
	std::mutex lock;
	std::condition_variable wake;
	std::deque<std::function<void()>> work;
	bool running = false;
};

dispatch_queue_t dispatch_queue_create(const char *, void *) { return new macport_dispatch_queue(); }

void dispatch_async_f(dispatch_queue_t q, void *context, void (*work)(void *))
{
	std::unique_lock<std::mutex> hold(q->lock);
	q->work.push_back([=] { work(context); });
	q->wake.notify_one();
	if (q->running) return;
	q->running = true;
	std::thread([q] {
		std::unique_lock<std::mutex> l(q->lock);
		for (;;)
		{
			q->wake.wait(l, [q] { return !q->work.empty(); });
			auto job = std::move(q->work.front());
			q->work.pop_front();
			l.unlock();
			job();
			l.lock();
		}
	}).detach();
}

void dispatch_apply_f(size_t iterations, dispatch_queue_t, void *context, void (*work)(void *, size_t))
{
	const size_t workers = std::min<size_t>(iterations, std::max(1l, sysconf(_SC_NPROCESSORS_ONLN)));
	if (workers <= 1) { for (size_t i = 0; i < iterations; i++) work(context, i); return; }
	std::atomic<size_t> next{0};
	auto run = [&] { for (size_t i; (i = next.fetch_add(1)) < iterations;) work(context, i); };
	std::vector<std::thread> threads;
	for (size_t i = 1; i < workers; i++) threads.emplace_back(run);
	run();
	for (auto &t : threads) t.join();
}
