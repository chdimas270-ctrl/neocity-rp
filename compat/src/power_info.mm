// Thermal state, temperature and power for the FPS counter's third line and the memory log (macOS and iOS).
//
// - Thermal state: NSProcessInfo.thermalState, what iOS throttles by (nominal / fair / serious / critical).
// - Temperature: the battery's, from its IORegistry entry (AppleSmartBattery, else AppleARMPMUCharger), if the app
//   sandbox lets the app read it; the SoC's own sensors aren't readable by apps.
// - CPU power: the energy the kernel counts for this process (proc_pid_rusage ri_energy_nj, nanojoules, from the
//   cores' energy counters; task_info's task_energy as a second source) over the last second, and how many cores'
//   worth of CPU time it used. The GPU and the display aren't in it. The 10 s memory log has both sources and the
//   performance cores' share (macwin_power_detail): on the phone (2026-10-13) task_energy read 0.0-0.7 W while the
//   game transcoded for 6.5 s of every 10.
// - Total power: the battery gauge's system load (PowerTelemetryData SystemLoad) where it has one, else voltage x
//   current while running on battery (on the charger the current is the charge, so nothing is shown).
// The first sample logs what was readable ("[macport] power: ...").
#import <Foundation/Foundation.h>
#include "macwin.h"
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <math.h>
#include <stdio.h>
#include <time.h>
#include <sys/resource.h>
#include <unistd.h>
#include <string.h>

extern "C" int proc_pid_rusage(int pid, int flavor, rusage_info_t *buffer);	// libSystem (libproc.h isn't in the iOS SDK)

static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static macwin_power s_last = { 0, NAN, NAN, NAN, NAN, NAN, NAN };
static uint64_t s_lastNs, s_lastEnergy, s_lastRusageEnergy, s_lastPEnergy, s_lastCpuTicks;
static io_service_t s_battery;
static bool s_probed;

static double NumberProperty(CFDictionaryRef dict, const char *key)
{
	if (!dict) return NAN;
	CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
	CFTypeRef v = CFDictionaryGetValue(dict, k);
	CFRelease(k);
	double d = NAN;
	if (v && CFGetTypeID(v) == CFNumberGetTypeID())
		CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d);
	return d;
}

static double RegistryNumber(io_service_t s, const char *key)
{
	CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
	CFTypeRef v = IORegistryEntryCreateCFProperty(s, k, kCFAllocatorDefault, 0);
	CFRelease(k);
	double d = NAN;
	if (v)
	{
		if (CFGetTypeID(v) == CFNumberGetTypeID())
			CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d);
		CFRelease(v);
	}
	return d;
}

static void Probe()
{
	static const char *const classes[] = { "AppleSmartBattery", "AppleARMPMUCharger" };
	for (const char *c : classes)
	{
		s_battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(c));
		if (!s_battery) continue;
		CFMutableDictionaryRef props = NULL;
		const kern_return_t kr = IORegistryEntryCreateCFProperties(s_battery, &props, kCFAllocatorDefault, 0);
		if (kr != KERN_SUCCESS || !props)
		{
			fprintf(stderr, "[macport] power: %s found, its properties aren't readable (0x%x)\n", c, kr);
			IOObjectRelease(s_battery);
			s_battery = 0;
			continue;
		}
		NSDictionary *d = (__bridge NSDictionary *)props;
		NSArray *keys = [d.allKeys sortedArrayUsingSelector:@selector(compare:)];
		NSDictionary *telemetry = [d[@"PowerTelemetryData"] isKindOfClass:NSDictionary.class] ? d[@"PowerTelemetryData"] : nil;
		fprintf(stderr, "[macport] power: %s readable, Temperature %s, Voltage %s, InstantAmperage %s, telemetry %s\n  keys: %s\n", c,
		        [[d[@"Temperature"] description] UTF8String] ?: "-", [[d[@"Voltage"] description] UTF8String] ?: "-",
		        [[d[@"InstantAmperage"] description] UTF8String] ?: "-",
		        telemetry ? [[telemetry.allKeys componentsJoinedByString:@","] UTF8String] : "-",
		        [[keys componentsJoinedByString:@","] UTF8String]);
		CFRelease(props);
		return;
	}
	fprintf(stderr, "[macport] power: no readable battery entry; temperature and total power not shown\n");
}

static double BatteryTemperature()
{
	if (!s_battery) return NAN;
	const double centi = RegistryNumber(s_battery, "Temperature");
	const double c = centi / 100.0;
	return (c > -20.0 && c < 90.0) ? c : NAN;
}

static double TotalPower()
{
	if (!s_battery) return NAN;
	CFTypeRef t = IORegistryEntryCreateCFProperty(s_battery, CFSTR("PowerTelemetryData"), kCFAllocatorDefault, 0);
	double w = NAN;
	if (t)
	{
		if (CFGetTypeID(t) == CFDictionaryGetTypeID())
		{
			const double load = NumberProperty((CFDictionaryRef)t, "SystemLoad");	// mW
			if (load > 0) w = load / 1000.0;
		}
		CFRelease(t);
	}
	if (!isnan(w)) return w;
	const double mA = RegistryNumber(s_battery, "InstantAmperage"), mV = RegistryNumber(s_battery, "Voltage");
	if (mA < 0 && mV > 0)	// discharging
		return -mA * mV / 1e6;
	return NAN;
}

macwin_power macwin_power_sample(void)
{
	const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	os_unfair_lock_lock(&s_lock);
	if (!s_probed)
	{
		s_probed = true;
		Probe();
	}
	if (now - s_lastNs >= 1000000000ull)
	{
		const double dt = (double)(now - s_lastNs);
		task_power_info_v2_data_t p = {};
		mach_msg_type_number_t count = TASK_POWER_INFO_V2_COUNT;
		const bool ok = task_info(mach_task_self(), TASK_POWER_INFO_V2, (task_info_t)&p, &count) == KERN_SUCCESS;
		rusage_info_v6 ru = {};
		const bool ruOk = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&ru) == 0;
		static mach_timebase_info_data_t tb;
		if (!tb.denom) mach_timebase_info(&tb);
		const uint64_t cpuTicks = ru.ri_user_time + ru.ri_system_time;	// mach absolute time units
		s_last.thermal = (int)NSProcessInfo.processInfo.thermalState;
		if (s_lastNs)
		{
			if (ok && p.task_energy >= s_lastEnergy)
				s_last.task_w = (double)(p.task_energy - s_lastEnergy) / dt;	// nJ / ns = W
			if (ruOk && ru.ri_energy_nj >= s_lastRusageEnergy)
				s_last.cpu_w = (double)(ru.ri_energy_nj - s_lastRusageEnergy) / dt;
			if (ruOk && ru.ri_penergy_nj >= s_lastPEnergy)
				s_last.pcore_w = (double)(ru.ri_penergy_nj - s_lastPEnergy) / dt;
			if (ruOk && cpuTicks >= s_lastCpuTicks)
				s_last.cores = (double)(cpuTicks - s_lastCpuTicks) * tb.numer / tb.denom / dt;
			if (!ruOk)
				s_last.cpu_w = s_last.task_w;
		}
		s_lastEnergy = ok ? p.task_energy : 0;
		s_lastRusageEnergy = ru.ri_energy_nj;
		s_lastPEnergy = ru.ri_penergy_nj;
		s_lastCpuTicks = cpuTicks;
		s_last.temp_c = BatteryTemperature();
		s_last.total_w = TotalPower();
		s_lastNs = now;
	}
	const macwin_power r = s_last;
	os_unfair_lock_unlock(&s_lock);
	return r;
}

// The thermal state of the last sample (the FPS counter's and the memory log's), -1 before one: for crash reports,
// which can't ask NSProcessInfo from a signal handler.
int macwin_thermal_cached(void)
{
	return s_lastNs ? s_last.thermal : -1;
}

const char *macwin_thermal_name(int state)
{
	static const char *const names[] = { "nominal", "fair", "serious", "critical" };
	return (unsigned)state < 4 ? names[state] : "?";
}

void macwin_power_text(char *buf, size_t size)
{
	const macwin_power p = macwin_power_sample();
	int n = snprintf(buf, size, "%s", macwin_thermal_name(p.thermal));
	if (!isnan(p.temp_c) && n < (int)size) n += snprintf(buf + n, size - n, "  %.1f°C", p.temp_c);
	if (!isnan(p.cpu_w) && n < (int)size) n += snprintf(buf + n, size - n, "  CPU %.1f W", p.cpu_w);
	if (!isnan(p.cores) && n < (int)size) n += snprintf(buf + n, size - n, " %.1f cores", p.cores);
	if (!isnan(p.total_w) && n < (int)size) n += snprintf(buf + n, size - n, "  total %.1f W", p.total_w);
	// 2026-11-14: Low Power Mode caps a ProMotion screen at 60 Hz and slows the CPU and GPU (a 13 Pro log: the display
	// link at 60 Hz all session, the performance cores at 0.3 W at thermal nominal, a 40 FPS limit giving 30.0). Shown
	// on the FPS counter and in the log, and said once in the log whenever it turns on or off.
	static int s_lowLogged = -1;
	const int low = [NSProcessInfo processInfo].isLowPowerModeEnabled ? 1 : 0;
	if (low && n < (int)size) n += snprintf(buf + n, size - n, "  LOW POWER");
	if (low != s_lowLogged)
	{
		s_lowLogged = low;
		fprintf(stderr, "[macport] Low Power Mode %s\n", low ? "ON: iOS limits the screen to 60 Hz and slows the CPU and GPU" : "off");
	}
}

void macwin_power_detail(char *buf, size_t size)
{
	const macwin_power p = macwin_power_sample();
	snprintf(buf, size, "rusage %.2f W (performance cores %.2f W), task_energy %.2f W, CPU time %.2f cores", p.cpu_w, p.pcore_w,
	         p.task_w, p.cores);
}

// 2026-11-14: the threads that used the most CPU since the last call, as a share of one core over that time ("RenderThread
// 81%, Update 64%, ..."), from thread_extended_info (user + system time, the pthread name). Says which thread holds the
// frame back when the GPU isn't the limit (13 Pro, city driving at thermal serious: 26-28 ms frames, GPU 73-77% busy).
void macwin_thread_cpu(char *buf, size_t size)
{
	enum { kMax = 256 };
	struct Prev { uint64_t id, ns; };
	static Prev s_prev[kMax];
	static int s_prevCount;
	static uint64_t s_prevWall;
	struct Row { uint64_t id, ns, delta; char name[32]; };
	static Row rows[kMax];
	int nr = 0;
	thread_act_array_t threads = nullptr;
	mach_msg_type_number_t n = 0;
	buf[0] = 0;
	if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS)
		return;
	for (mach_msg_type_number_t i = 0; i < n; i++)
	{
		thread_identifier_info_data_t idi;
		thread_extended_info_data_t ext;
		mach_msg_type_number_t c1 = THREAD_IDENTIFIER_INFO_COUNT, c2 = THREAD_EXTENDED_INFO_COUNT;
		if (nr < kMax && thread_info(threads[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&idi, &c1) == KERN_SUCCESS &&
		    thread_info(threads[i], THREAD_EXTENDED_INFO, (thread_info_t)&ext, &c2) == KERN_SUCCESS)
		{
			Row &r = rows[nr++];
			r.id = idi.thread_id;
			r.ns = ext.pth_user_time + ext.pth_system_time;
			r.delta = r.ns;
			for (int k = 0; k < s_prevCount; k++)
				if (s_prev[k].id == r.id)
				{
					r.delta = r.ns >= s_prev[k].ns ? r.ns - s_prev[k].ns : 0;
					break;
				}
			const char *nm = ext.pth_name[0] ? ext.pth_name : "?";
			if (!strncmp(nm, "[RAGE] ", 7))	// "[RAGE] Main Application Thread" -> "Main Application Thread"
				nm += 7;
			snprintf(r.name, sizeof r.name, "%s", nm);
		}
		mach_port_deallocate(mach_task_self(), threads[i]);
	}
	vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof(thread_act_t));
	const uint64_t wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
	const double span = s_prevWall ? (double)(wall - s_prevWall) : 0;
	s_prevWall = wall;
	s_prevCount = nr;
	for (int i = 0; i < nr; i++)
		s_prev[i] = { rows[i].id, rows[i].ns };
	if (span <= 0)
		return;
	size_t len = 0;
	for (int shown = 0; shown < 8; shown++)
	{
		int best = -1;
		for (int i = 0; i < nr; i++)
			if (rows[i].delta && (best < 0 || rows[i].delta > rows[best].delta))
				best = i;
		if (best < 0 || rows[best].delta < span / 50)	// under 2%: not worth a place
			break;
		const int w = snprintf(buf + len, size - len, "%s%s %.0f%%", shown ? ", " : "", rows[best].name, 100.0 * rows[best].delta / span);
		if (w < 0 || (size_t)w >= size - len)
			break;
		len += (size_t)w;
		rows[best].delta = 0;
	}
}

// 2026-11-18 (NATIVE_METAL.md "The slow frames"): for the game's automatic frame limit (game.cpp MacportAutoFrameLimit),
// asked twice a second. iOS's thermal state, 0 nominal .. 3 critical (a hot 13 Pro at "serious" moves the game onto
// its efficiency cores and can't hold 60 FPS); Low Power Mode, which holds a ProMotion screen at 60 Hz, so 40 FPS
// doesn't divide it there.
extern "C" __attribute__((visibility("default"))) int compat_ThermalState(void)
{
	return (int)NSProcessInfo.processInfo.thermalState;
}
extern "C" __attribute__((visibility("default"))) int compat_LowPowerMode(void)
{
	return NSProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0;
}
