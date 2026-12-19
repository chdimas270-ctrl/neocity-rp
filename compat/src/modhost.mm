// The add-on host, libgtacompat's half (2026-11-03, game batch 123; macport_modhost.h). The ScriptHook add-on
// (ScriptHookV.dylib in the app: posthook 3.4 by hihellohejo, ported) loads only when the ScriptHook pack is in the mods
// folder and switched on: a folder there whose mod.json says kind "scripthook" (IMPORT MOD puts it there; its switch
// renames it with a '_' as any mod's). Opened once, the first time the launcher or the game asks (a switch takes
// effect at the next start: an image with Objective-C classes can't be closed again). The add-on gets the UI's half
// of the host here: its trainer category, its Mods page buttons, the keyboard's keys, and where things are.
#import <Foundation/Foundation.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <mutex>
#include <string>
#include <vector>
#include <macport/macport_modhost.h>
#include "modhost.h"
#include "paths.h"

extern "C" const char *compat_LogDir(void);	// exceptions.cpp

static NSDictionary *ReadJson(NSString *path)
{
	NSData *d = [NSData dataWithContentsOfFile:path];
	id o = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	return [o isKindOfClass:NSDictionary.class] ? o : nil;
}

// 2026-11-03 (game batch 128): a "native" mod, a feature of the game's own that a mod switches on: a folder in the mods
// folder whose mod.json says kind "native" and its "feature" (the speedometer: macport_speedometer.cpp). Whether one
// for that feature is there and switched on, and its mod.json "settings" as "key=value" lines. The folder is read
// again when it changed (a switch renames, the bin deletes, IMPORT MOD adds), and the mod.json when it did (a setting
// edited by hand), looked at every 2 s: the game asks every frame.
extern "C" __attribute__((visibility("default"))) int compat_ModNative(const char *feature, char *settings, unsigned len)
{
	struct Seen { uint64_t checkedMs = 0; struct timespec dirTime = {}, jsonTime = {}; std::string json, settings; };
	static std::mutex lock;
	static std::vector<std::pair<std::string, Seen>> seen;	// by feature
	const std::string want = feature ? feature : "";
	const uint64_t nowMs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000;
	std::lock_guard<std::mutex> hold(lock);
	Seen *s = nullptr;
	for (auto &x : seen)
		if (x.first == want) s = &x.second;
	if (!s)
	{
		seen.push_back({ want, Seen() });
		s = &seen.back().second;
	}
	if (!s->checkedMs || nowMs - s->checkedMs >= 2000)
	{
		s->checkedMs = nowMs;
		const std::string mods = compat::DataDir() + "/mods";
		struct stat st = {};
		const struct timespec dirTime = stat(mods.c_str(), &st) == 0 ? st.st_mtimespec : timespec{};
		if (dirTime.tv_sec != s->dirTime.tv_sec || dirTime.tv_nsec != s->dirTime.tv_nsec)
		{
			s->dirTime = dirTime;
			s->json.clear();
			@autoreleasepool {
				NSString *dir = @(mods.c_str());
				for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)])
				{
					if ([n hasPrefix:@"_"] || [n hasPrefix:@"."]) continue;	// switched off, or an import under way
					NSString *path = [[dir stringByAppendingPathComponent:n] stringByAppendingPathComponent:@"mod.json"];
					NSDictionary *j = ReadJson(path);
					if ([j[@"kind"] isEqual:@"native"] && [j[@"feature"] isEqual:@(want.c_str())])
					{
						s->json = path.fileSystemRepresentation;	// the first by name
						break;
					}
				}
			}
			s->jsonTime = timespec{};
			s->settings.clear();
		}
		const struct timespec jsonTime = !s->json.empty() && stat(s->json.c_str(), &st) == 0 ? st.st_mtimespec : timespec{};
		if (!s->json.empty() && (jsonTime.tv_sec != s->jsonTime.tv_sec || jsonTime.tv_nsec != s->jsonTime.tv_nsec))
		{
			s->jsonTime = jsonTime;
			s->settings.clear();
			@autoreleasepool {
				NSDictionary *j = ReadJson(@(s->json.c_str()));
				NSDictionary *set = [j[@"settings"] isKindOfClass:NSDictionary.class] ? j[@"settings"] : @{};
				for (id k in [set.allKeys sortedArrayUsingSelector:@selector(compare:)])
				{
					id v = set[k];
					NSString *text = [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : nil;
					if (text && [k isKindOfClass:NSString.class])
						s->settings += std::string([k UTF8String]) + "=" + text.UTF8String + "\n";
				}
			}
		}
	}
	if (settings && len)
		strlcpy(settings, s->settings.c_str(), len);
	return s->json.empty() ? 0 : 1;
}

// GTA V's pack folder: the switched-on one if there are two
NSString *modhost_gtav_pack_folder(void)
{
	NSString *mods = [@(compat::DataDir().c_str()) stringByAppendingPathComponent:@"mods"];
	NSString *found = nil;
	for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:mods error:nil] sortedArrayUsingSelector:@selector(compare:)])
	{
		if ([n hasPrefix:@".import-"]) continue;
		NSString *p = [mods stringByAppendingPathComponent:n];
		if (![ReadJson([p stringByAppendingPathComponent:@"mod.json"])[@"kind"] isEqual:@"scripthook"]) continue;
		const bool on = ![n hasPrefix:@"_"] && ![n hasPrefix:@"."];
		if (on) return p;
		if (!found) found = p;
	}
	return found;
}

// 2026-11-05 (game batch 133b): Grand Theft Auto VI has a ScriptHook pack of its own, GTA VI/Installed/scripthook (its launcher
// page's INSTALL makes it): while GTA VI is played (MACPORT_GTA6 = GTA VI/Installed) that's the pack, GTA V's otherwise
static NSString *Gta6Pack(void)
{
	const char *gta6 = getenv("MACPORT_GTA6");
	if (!gta6 || !gta6[0] || !strcmp(gta6, "0")) return nil;
	return [@(gta6) stringByAppendingPathComponent:@"scripthook"];
}
NSString *modhost_pack_folder(void)
{
	if (NSString *p = Gta6Pack())
		return [ReadJson([p stringByAppendingPathComponent:@"mod.json"])[@"kind"] isEqual:@"scripthook"] ? p : nil;
	return modhost_gtav_pack_folder();
}

static NSString *FrameworksDir()
{
#if TARGET_OS_IPHONE
	return NSBundle.mainBundle.privateFrameworksPath;
#else
	// the Mac: GTA V.app/Contents/Frameworks (tools/make_mac_app.sh), else the game's folder (~/gtamac/bin)
	NSString *fw = NSBundle.mainBundle.privateFrameworksPath;
	if (fw && [NSFileManager.defaultManager fileExistsAtPath:[fw stringByAppendingPathComponent:@"ScriptHookV.dylib"]]) return fw;
	return NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
#endif
}

// ---- what the add-on hands over ----

struct TrainerCategory { std::string title, symbol; void *(*make)(void); };
struct ModsButton { const char *(*label)(void); void (*tapped)(void *); };
static std::mutex s_lock;
static std::vector<TrainerCategory> s_categories;
static std::vector<ModsButton> s_buttons;
static void (*s_keyListener)(int, int);

static void UiLog(const char *line) { fprintf(stderr, "[posthook] %s\n", line ? line : ""); }
static void UiTrainerCategory(const char *title, const char *symbol, void *(*make)(void))
{
	if (!title || !make) return;
	std::lock_guard<std::mutex> g(s_lock);
	s_categories.push_back({ title, symbol ? symbol : "puzzlepiece.extension", make });
}
static void UiModsButton(const char *(*label)(void), void (*tapped)(void *))
{
	if (!label || !tapped) return;
	std::lock_guard<std::mutex> g(s_lock);
	s_buttons.push_back({ label, tapped });
}
static void UiImportMod(void *viewController, const char *path)
{
	if (!viewController || !path) return;
	NSURL *url = [NSURL fileURLWithPath:@(path)];
	dispatch_async(dispatch_get_main_queue(), ^{
		id vc = (__bridge id)viewController;
		if ([vc respondsToSelector:@selector(importModsFrom:)]) [vc performSelector:@selector(importModsFrom:) withObject:@[url]];
	});
}
static void UiKeyListener(void (*fn)(int, int)) { s_keyListener = fn; }

void modhost_key(int vk, bool down)
{
	if (void (*fn)(int, int) = s_keyListener) fn(vk, down ? 1 : 0);
}

NSUInteger modhost_trainer_count(void) { std::lock_guard<std::mutex> g(s_lock); return s_categories.size(); }
NSString *modhost_trainer_title(NSUInteger i) { std::lock_guard<std::mutex> g(s_lock); return i < s_categories.size() ? @(s_categories[i].title.c_str()) : @""; }
NSString *modhost_trainer_symbol(NSUInteger i) { std::lock_guard<std::mutex> g(s_lock); return i < s_categories.size() ? @(s_categories[i].symbol.c_str()) : nil; }
id modhost_trainer_make(NSUInteger i)
{
	void *(*make)(void) = NULL;
	{
		std::lock_guard<std::mutex> g(s_lock);
		if (i < s_categories.size()) make = s_categories[i].make;
	}
	void *vc = make ? make() : NULL;
	return vc ? (__bridge_transfer id)vc : nil;
}
NSUInteger modhost_mods_count(void) { std::lock_guard<std::mutex> g(s_lock); return s_buttons.size(); }
NSString *modhost_mods_label(NSUInteger i)
{
	const char *(*label)(void) = NULL;
	{
		std::lock_guard<std::mutex> g(s_lock);
		if (i < s_buttons.size()) label = s_buttons[i].label;
	}
	const char *t = label ? label() : NULL;
	return t ? @(t) : @"";
}
void modhost_mods_tap(NSUInteger i, id viewController)
{
	void (*tapped)(void *) = NULL;
	{
		std::lock_guard<std::mutex> g(s_lock);
		if (i < s_buttons.size()) tapped = s_buttons[i].tapped;
	}
	if (tapped) tapped((__bridge void *)viewController);
}

// ---- loading it ----

static void *s_handle;
bool modhost_loaded(void) { return s_handle != NULL; }
// GTA VI's Play (launcher.mm Gta6SetLaunch): the launcher loaded the add-on with GTA V's pack before a game was picked; it reads its
// pack again here, before the game (its .NET, plugins and script mods) starts
void modhost_repack(void)
{
	NSString *pack = modhost_pack_folder();
	if (!s_handle || !pack) return;
	if (void (*repack)(const char *) = (void (*)(const char *))dlsym(s_handle, "macport_addon_repack")) repack(pack.fileSystemRepresentation);
}

// Without the pack (or with it off) it looks again next time: IMPORT MOD can bring it while the launcher shows
extern "C" __attribute__((visibility("default"))) void *compat_ModAddon(void)
{
	static std::mutex s_loadLock;
	static bool s_tried;	// a load was tried (once: a failure isn't tried again)
	std::lock_guard<std::mutex> guard(s_loadLock);
	if (s_handle || s_tried) return s_handle;
	{
		NSString *pack = modhost_pack_folder();
		if (!pack) return NULL;
		NSString *name = pack.lastPathComponent;
		if ([name hasPrefix:@"_"] || [name hasPrefix:@"."])
		{
			static bool s_said;
			if (!s_said) fprintf(stderr, "[macport] add-on: the ScriptHook pack (mods/%s) is switched off\n", name.UTF8String);
			s_said = true;
			return NULL;
		}
		s_tried = true;
		NSString *lib = [FrameworksDir() stringByAppendingPathComponent:@"ScriptHookV.dylib"];
		if (![NSFileManager.defaultManager fileExistsAtPath:lib])
		{
			fprintf(stderr, "[macport] add-on: the ScriptHook pack is in mods/%s, but this app has no ScriptHookV.dylib\n", name.UTF8String);
			return NULL;
		}
		// local: its exports for ScriptHookV .NET (GetCurrentThreadId, ...) mustn't stand in for the Win32 layer's
		void *h = dlopen(lib.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
		if (!h)
		{
			fprintf(stderr, "[macport] add-on: ScriptHookV.dylib didn't load: %s\n", dlerror());
			return NULL;
		}
		static std::string s_docs, s_logs, s_pack, s_frameworks;
		s_docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject.UTF8String ?: "";
		s_logs = compat_LogDir();
		s_pack = pack.UTF8String;
		s_frameworks = FrameworksDir().UTF8String ?: "";
		static macport_uihost s_ui;
		s_ui.version = MACPORT_UIHOST_VERSION;
		s_ui.docs = s_docs.c_str();
		s_ui.logs = s_logs.c_str();
		s_ui.pack = s_pack.c_str();
		s_ui.frameworks = s_frameworks.c_str();
		s_ui.log = UiLog;
		s_ui.trainer_category = UiTrainerCategory;
		s_ui.mods_button = UiModsButton;
		s_ui.import_mod = UiImportMod;
		s_ui.key_listener = UiKeyListener;
		s_handle = h;
		if (macport_addon_ui_fn ui = (macport_addon_ui_fn)dlsym(h, "macport_addon_ui")) ui(&s_ui);
		fprintf(stderr, "[macport] add-on: ScriptHook pack %s%s, ScriptHookV.dylib loaded\n", Gta6Pack() ? "of GTA VI, " : "mods/", Gta6Pack() ? pack.UTF8String : name.UTF8String);
	}
	return s_handle;
}
