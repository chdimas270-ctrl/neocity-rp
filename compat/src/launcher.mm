// The launcher (iOS; the Mac since 2026-10-28), see launcher.h. Laid out like the Rockstar Games Launcher: a black sidebar with the R* mark and
// the game, GAMES / DATA / SETTINGS along the top over the game's artwork, the logo with a white Play button, a row
// of cards (here the presets) and a scan notice in the corner.
//
// Options live where the game already keeps them, so the launcher, the pause menu and hand-edited files stay in step:
//   settings.xml      graphics and resolution (Documents/Rockstar Games/GTA V; only values the file already has)
//   pc_settings.bin   the Frame Limiter (profile setting 713, a flat array of {id, value} pairs)
//   macport.ini       MetalFX, Temporal AA, FPS counter, draw distance, aim FOV (the port's own menu rows)
//   commandline.txt   memory budgets, population, minimap position (Documents/GTAV, the game's working folder)
// The launcher reads them all when it opens and writes only what was changed in it, when Play is pressed. A file's
// first change leaves a copy of the original next to it (<name>.launcher-backup).
// The Mac (2026-10-28, the user: "macOS build - add trainer and launcher from iOS build"): the options, presets, mods,
// saves and the files they're kept in below are shared; the screens here are UIKit's (iOS and the Catalyst harness),
// the Mac's window is AppKit's, launcher_mac.mm, included at the end.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>	// 2026-11-01: the microphone's permission (voice chat)
#import "neocity_rp.h"
#else
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#endif
extern "C" NSString *compat_FnLine(void);	// freenotice.mm: 2026-11-08
extern "C" int compat_FnOk(void);
extern "C" int compat_ArtOk(void);	// launcherseal.mm (batch 153): the pictures as sealed
extern "C" NSString *compat_FnPart(int part);	// 2026-11-10: 1 the first-start reminder's title, 2 the words before its link
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <mach/mach.h>
#include <math.h>
#include <os/proc.h>
#include <stdlib.h>
#include <sys/sysctl.h>
#include <zlib.h>
#include <algorithm>
#include <atomic>
#include <functional>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <unordered_set>
#include <vector>

#include "launcher.h"
#include <macport/macport_modhost.h>	// 2026-11-03: the ScriptHook add-on (modhost.mm)
#include <macport/macport_online.h>
#include "modhost.h"
#include "discord_mark.h"	// 2026-11-03: the Discord link's mark
#include "github_mark.h"	// 2026-11-08: the GitHub link's mark
#if TARGET_OS_IPHONE
#include "padfocus.h"
#endif
#include "paths.h"
#if TARGET_OS_IPHONE
#include "touchpad.h"
#endif

// ---------------------------------------------------------------- look
static const uint32_t kRockstarYellow = 0xFCAF17;	// Rockstar's yellow
// 2026-11-05 (game batch 133b): while the launcher shows Grand Theft Auto VI (its page, its own Settings and Data) the accent is
// the GTA VI logo's pink instead (the user: "restyle it based on gta 6 art"): what's drawn then takes it, Rockstar's yellow again
// for GTA V's
static bool s_launcherGta6;
static const uint32_t kGta6Pink = 0xF2549E;
static inline uint32_t AccentColor() { return s_launcherGta6 ? kGta6Pink : kRockstarYellow; }
#define kYellow AccentColor()
static const uint32_t kGrey = 0x8E8E8E;		// inactive tabs, descriptions

#if TARGET_OS_IPHONE	// the Mac's are launcher_mac.mm's
static UIColor *Hex(uint32_t rgb, CGFloat alpha = 1)
{
	return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}
static UIFont *Font(CGFloat size, UIFontWeight weight) { return [UIFont systemFontOfSize:size weight:weight]; }
static UIFont *Italic(UIFont *font)
{
	UIFontDescriptor *d = [font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitItalic];
	return d ? [UIFont fontWithDescriptor:d size:font.pointSize] : font;
}
static NSAttributedString *Spaced(NSString *text, UIFont *font, UIColor *color, CGFloat kern)
{
	return [[NSAttributedString alloc] initWithString:text attributes:@{
		NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSKernAttributeName: @(kern) }];
}
static UILabel *Label(UIFont *font, UIColor *color)
{
	UILabel *l = [UILabel new];
	l.font = font;
	l.textColor = color;
	return l;
}
static UIImage *Symbol(NSString *name, CGFloat size, UIImageSymbolWeight weight, UIColor *color)
{
	UIImageSymbolConfiguration *c = [UIImageSymbolConfiguration configurationWithPointSize:size weight:weight];
	return [[UIImage systemImageNamed:name withConfiguration:c] imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
}
static UIBezierPath *Star(CGPoint c, CGFloat r)
{
	UIBezierPath *p = [UIBezierPath bezierPath];
	for (int i = 0; i < 10; i++)
	{
		const CGFloat a = -M_PI_2 + i * M_PI / 5, rr = i % 2 ? r * 0.42 : r;
		const CGPoint q = CGPointMake(c.x + rr * cos(a), c.y + rr * sin(a));
		if (i) [p addLineToPoint:q]; else [p moveToPoint:q];
	}
	[p closePath];
	return p;
}
#endif

// ---------------------------------------------------------------- files
static NSString *DocsDir() { return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]; }
static NSString *GameDir() { return [NSString stringWithUTF8String:compat::DataDir().c_str()]; }
// 2026-11-05 (game batch 133b): while the launcher shows Grand Theft Auto VI (s_launcherGta6), its Settings and Data are its own: the
// player's folder Rockstar Games/GTA VI (settings.xml, profile, saves) and its launch options GTA VI/commandline.txt, as the game reads
// them then
static NSString *UserDir() { return [DocsDir() stringByAppendingPathComponent:s_launcherGta6 ? @"Rockstar Games/GTA VI" : @"Rockstar Games/GTA V"]; }
static NSString *CmdPath() { return [GameDir() stringByAppendingPathComponent:s_launcherGta6 ? @"GTA VI/commandline.txt" : @"commandline.txt"]; }
static NSString *IniPath() { return [UserDir() stringByAppendingPathComponent:@"macport.ini"]; }
static NSString *XmlPath() { return [UserDir() stringByAppendingPathComponent:@"settings.xml"]; }
static NSString *ProfilePath() { return [UserDir() stringByAppendingPathComponent:@"pc_settings.bin"]; }
static NSString *BenchmarkMark() { return [GameDir() stringByAppendingPathComponent:@".launcher-benchmark"]; }
// Self Radio's tracks (2026-10-25, game batch 86): the folder the PC's game scans, Documents\Rockstar Games\GTA V\User Music
static NSString *MusicDir() { return [UserDir() stringByAppendingPathComponent:@"User Music"]; }
// what the game's scan takes (game batch 86's list, mediareader.cpp)
static NSArray<NSString *> *MusicExtensions() { return @[@"mp3", @"m4a", @"aac", @"wav", @"flac", @"aif", @"aiff", @"caf", @"mp4"]; }
static NSUInteger MusicTrackCount()
{
	NSUInteger n = 0;
	for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:MusicDir()])
		if ([MusicExtensions() containsObject:f.pathExtension.lowercaseString]) n++;
	return n;
}
// The Logs folder (2026-10-31, compat exceptions.cpp LogDir): Documents/Logs on iOS, Documents/Rockstar Games/GTA V/Logs
// on the Mac (the user: "add logging into macos version too - Logs folder doesnt generate on that build"); DATA's LOGS card
extern "C" const char *compat_LogDir(void);
static NSString *LogsDir() { return @(compat_LogDir()); }
static NSUInteger CrashReportCount()
{
	NSUInteger n = 0;
	for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:LogsDir() error:nil])
		if ([f hasPrefix:@"crash-"] && [f hasSuffix:@".txt"]) n++;
	return n;
}
static NSString *CrashReportText()
{
	const NSUInteger n = CrashReportCount();
	return n ? [NSString stringWithFormat:@"%lu crash report%@", (unsigned long)n, n == 1 ? @"" : @"s"] : @"No crash reports";
}

static NSString *ReadText(NSString *path)
{
	NSData *d = [NSData dataWithContentsOfFile:path];
	if (!d) return nil;
	return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
}
static bool WriteData(NSString *path, NSData *data)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *backup = [path stringByAppendingString:@".launcher-backup"];
	if ([fm fileExistsAtPath:path] && ![fm fileExistsAtPath:backup]) [fm copyItemAtPath:path toPath:backup error:nil];
	[fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	NSError *err = nil;
	if ([data writeToFile:path options:NSDataWritingAtomic error:&err])
	{
		fprintf(stderr, "[launcher] wrote %s\n", path.lastPathComponent.UTF8String);
		return true;
	}
	fprintf(stderr, "[launcher] couldn't write %s: %s\n", path.UTF8String, err.localizedDescription.UTF8String);
	return false;
}
static bool WriteText(NSString *path, NSString *text) { return WriteData(path, [text dataUsingEncoding:NSUTF8StringEncoding]); }

// commandline.txt as rage reads it (main.cpp RecurseResponseFile): options separated by white space; one starting
// with ';', '#' or '//' makes the rest of its line a comment. sysParam compares names without case.
static bool IsComment(NSString *token) { return [token hasPrefix:@"#"] || [token hasPrefix:@";"] || [token hasPrefix:@"//"]; }
static NSArray<NSString *> *CmdTokens(NSString *text)
{
	NSMutableArray<NSString *> *out = [NSMutableArray array];
	for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
		for (NSString *t in [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
		{
			if (!t.length) continue;
			if (IsComment(t)) break;
			[out addObject:t];
		}
	return out;
}
// "-name=" matches the option with any value, "-name" only the bare option
static bool CmdMatches(NSString *token, NSString *pattern)
{
	if ([pattern hasSuffix:@"="]) return [token.lowercaseString hasPrefix:pattern.lowercaseString];
	return [token caseInsensitiveCompare:pattern] == NSOrderedSame;
}
static bool CmdHas(NSArray<NSString *> *tokens, NSString *pattern)
{
	for (NSString *t in tokens) if (CmdMatches(t, pattern)) return true;
	return false;
}
static NSString *CmdValue(NSArray<NSString *> *tokens, NSString *name)	// the value of the first "name=value"
{
	NSString *prefix = [name stringByAppendingString:@"="];
	for (NSString *t in tokens) if (CmdMatches(t, prefix)) return [t substringFromIndex:prefix.length];
	return nil;
}
// The file with every option an `owned` pattern matches taken out and `add` placed under the launcher's comment line.
// Everything else (other options, comments, their order) stays as it was.
static NSString *const kCmdMarker = @"# Set by the launcher (its Settings page writes these when you press Play)";
static NSString *CmdRewrite(NSString *text, NSArray<NSString *> *owned, NSArray<NSString *> *add)
{
	NSMutableArray<NSString *> *lines = [NSMutableArray array];
	NSInteger marker = -1;
	for (NSString *raw in [text componentsSeparatedByString:@"\n"])
	{
		NSString *line = [raw hasSuffix:@"\r"] ? [raw substringToIndex:raw.length - 1] : raw;
		if ([line isEqualToString:kCmdMarker]) { marker = (NSInteger)lines.count; [lines addObject:line]; continue; }
		NSArray<NSString *> *parts = [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		NSMutableArray<NSString *> *kept = [NSMutableArray array];
		NSString *comment = nil;
		bool removed = false;
		for (NSUInteger i = 0; i < parts.count; i++)
		{
			NSString *t = parts[i];
			if (!t.length) continue;
			if (IsComment(t)) { comment = [[parts subarrayWithRange:NSMakeRange(i, parts.count - i)] componentsJoinedByString:@" "]; break; }
			bool drop = false;
			for (NSString *p in owned) drop = drop || CmdMatches(t, p);
			if (drop) removed = true;
			else [kept addObject:t];
		}
		if (!removed) { [lines addObject:line]; continue; }
		if (!kept.count && !comment) continue;	// the line only held options the launcher replaces
		if (comment) [kept addObject:comment];
		[lines addObject:[kept componentsJoinedByString:@" "]];
	}
	while (lines.count && !lines.lastObject.length && (NSInteger)lines.count - 1 > marker) [lines removeLastObject];
	if (add.count)
	{
		if (marker < 0)
		{
			if (lines.count) [lines addObject:@""];
			[lines addObject:kCmdMarker];
			marker = (NSInteger)lines.count - 1;
		}
		[lines insertObjects:add atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(marker + 1, add.count)]];
	}
	return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

// MSAA (2026-10-31, the user: "add hardcoded msaa off via commandline txt, so if user changes his settings it wont go
// through only if the user changes the commandline itself. if it is changed, show a warning in the settings section that
// msaa is turned on - turn it off with a simple tap - why? msaa makes purple lines glitching"): game batch 113 makes MSAA
// commandline.txt's -multiSample and nothing else (two of its pixel shaders don't build on Apple GPUs). Settings ›
// Display warns while commandline.txt turns it on, with TURN OFF (CmdMSAAOff).
static int CmdMSAA()	// the samples commandline.txt asks for, 0 none
{
	NSString *v = CmdValue(CmdTokens(ReadText(CmdPath()) ?: @""), @"-multiSample");
	return v ? MAX(0, v.intValue) : 0;
}
static bool CmdMSAAOff()	// -multiSample out of commandline.txt (its other lines and comments stay)
{
	NSString *text = ReadText(CmdPath());
	return !text || WriteText(CmdPath(), CmdRewrite(text, @[@"-multiSample="], @[]));
}
static NSString *const kMSAAWarning = @"commandline.txt turns it on (-multiSample). On Apple GPUs it draws glitching purple lines or crashes the game.";

// macport.ini: "key=value" lines, written like the game's MacportIniSet (others kept, the key's line last)
static NSDictionary<NSString *, NSString *> *IniRead()
{
	NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
	for (NSString *line in [ReadText(IniPath()) componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
	{
		NSRange eq = [line rangeOfString:@"="];
		if (eq.location != NSNotFound && eq.location > 0)
			out[[line substringToIndex:eq.location]] = [line substringFromIndex:eq.location + 1];
	}
	return out;
}
static bool IniWrite(NSDictionary<NSString *, NSString *> *changes)
{
	NSMutableString *text = [NSMutableString string];
	for (NSString *line in [ReadText(IniPath()) componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
	{
		NSRange eq = [line rangeOfString:@"="];
		if (!line.length || (eq.location != NSNotFound && changes[[line substringToIndex:eq.location]])) continue;
		[text appendFormat:@"%@\n", line];
	}
	for (NSString *key in [changes.allKeys sortedArrayUsingSelector:@selector(compare:)])
		[text appendFormat:@"%@=%@\n", key, changes[key]];
	return WriteText(IniPath(), text);
}

// 2026-11-17 (the user: "DXMT/Metal/Metal 4 - allow Metal 4 only on devices that support it as well as DXMT"): which
// renderers this device runs. DXMT: every Mac; on iOS 17 or later and the A12 (Apple5, its tier 1 path) or later: its
// libraries need iOS 16.3, iOS 16's GPU compiler refused every one of its pipelines (October, an iPhone 13 on 16.6.1),
// and it has no formats below Apple5. iOS 17 never ran it here. Metal 4: iOS 26 / macOS 26 and a GPU of Metal 4's family
// (A14 / M1 and later), as the native renderer's InitMtl4 asks.
static bool DxmtRunsHere()
{
#if MACPORT_METAL && TARGET_OS_IPHONE
	static int s_Can = -1;
	if (s_Can < 0)
		@autoreleasepool
		{
			bool can = false;
			if (@available(iOS 17.0, *))
			{
				id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
				can = dev && [dev supportsFamily:MTLGPUFamilyApple5];
			}
			s_Can = can ? 1 : 0;
		}
	return s_Can != 0;
#else
	return true;
#endif
}
static bool Metal4RunsHere()
{
#if MACPORT_METAL
	if (@available(iOS 26.0, macOS 26.0, *))
	{
		static int s_Can = -1;
		if (s_Can < 0)
			@autoreleasepool
			{
				id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
				s_Can = dev && [dev supportsFamily:(MTLGPUFamily)5002] ? 1 : 0; // MTLGPUFamilyMetal4 (Xcode 26 / iOS 26 SDK)
			}
		return s_Can != 0;
	}
#endif
	return false;
}
// The Renderer row's value from macport.ini (dxmt=1 / metal4=1, the keys the game reads), as this device runs it
static NSString *RendererFromIni(NSDictionary<NSString *, NSString *> *ini)
{
	if ([ini[@"dxmt"] isEqualToString:@"1"] && DxmtRunsHere()) return @"dxmt";
	if ([ini[@"metal4"] isEqualToString:@"1"] && Metal4RunsHere()) return @"metal4";
	return @"metal";
}

// 2026-11-14 (the user: "a DXMT switch in the launcher - DXMT/Metal (BETA) ... available for everyone, even if it means a
// crash"): the native Metal build carries DXMT too. Which one runs: the test runner's MACPORT_RENDERER=dxmt|metal, else
// the launcher's Renderer row (macport.ini dxmt=1: DXMT), else Metal. LauncherWantsMetal reads it as it is now (the
// launcher's own pages); compat_NativeMetal decides once, when the game makes its device (device_d3d11.cpp
// MacportNativeMetal), so a change in the launcher applies at that start. 2026-11-17: DXMT only where it runs
// (DxmtRunsHere): a macport.ini from another device, or from before, can't pick it elsewhere.
static bool LauncherWantsMetal()
{
#if MACPORT_METAL
#if TARGET_OS_IPHONE
	// 2026-11-16 (iOS 15): DXMT's libraries need iOS 16.3 and its shaders Metal 3: below iOS 16 only the native renderer
	// (mtl_core.mm OldOs) runs, whatever the row says
	if (@available(iOS 16.0, *)) {}
	else
		return true;
#endif
	if (const char *e = getenv("MACPORT_RENDERER"))
		if (*e)
			return strcmp(e, "dxmt") != 0;
	@autoreleasepool
	{
		return ![RendererFromIni(IniRead()) isEqualToString:@"dxmt"];
	}
#else
	return false;	// the DXMT build: no native renderer in it
#endif
}

// 2026-11-17 (the user: "add an option to log the later debugs in the logs ... toggle on/off (maybe all that excessive
// logging we implemented to catch imperfections costs performance too). of course run.log in its best state would still
// be generating, just not that cluttered"): the launcher's Detailed Logging row (macport.ini debuglog=1), else
// MACPORT_DEBUGLOG=0|1 (the test runners set 1: their tools read the detailed lines). Off, the default: run.log keeps the
// device, the settings, the renderer's choices, errors, crashes, the FPS / memory / power lines and slow frames; the
// renderer's per-frame statistics, the pipeline timings, the hitch watch's stack dumps, thread and memory breakdowns and
// the game's own warnings and messages are left out, and the measuring behind them doesn't run. Read again after the
// launcher saves (compat_DetailedLogReset), so Play applies the row at once.
static std::atomic<int> s_DetailedLog{-1};
extern "C" __attribute__((visibility("default"))) int compat_DetailedLog(void)
{
	int v = s_DetailedLog.load(std::memory_order_relaxed);
	if (v < 0)
	{
		const char *e = getenv("MACPORT_DEBUGLOG");
		if (e && *e)
			v = atoi(e) != 0;
		else
			@autoreleasepool
			{
				v = [IniRead()[@"debuglog"] isEqualToString:@"1"] ? 1 : 0;
			}
		s_DetailedLog.store(v, std::memory_order_relaxed);
	}
	return v;
}
static void compat_DetailedLogReset() { s_DetailedLog.store(-1, std::memory_order_relaxed); }

extern "C" __attribute__((visibility("default"))) int compat_NativeMetal(void)
{
	static int s_Native = -1;
	if (s_Native < 0)
	{
		s_Native = LauncherWantsMetal() ? 1 : 0;
		fprintf(stderr, "[macport] renderer: %s\n", s_Native ? "Metal (the native renderer)" : "DXMT");
	}
	return s_Native;
}

// settings.xml: <Name value="..." /> elements
static NSRegularExpression *XmlPattern(NSString *key)
{
	NSString *p = [NSString stringWithFormat:@"<%@ value=\"([^\"]*)\"", [NSRegularExpression escapedPatternForString:key]];
	return [NSRegularExpression regularExpressionWithPattern:p options:0 error:nil];
}
static NSString *XmlGet(NSString *xml, NSString *key)
{
	if (!xml) return nil;
	NSTextCheckingResult *m = [XmlPattern(key) firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)];
	return m ? [xml substringWithRange:[m rangeAtIndex:1]] : nil;
}
static NSString *XmlSet(NSString *xml, NSString *key, NSString *value)
{
	NSTextCheckingResult *m = [XmlPattern(key) firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)];
	return m ? [xml stringByReplacingCharactersInRange:[m rangeAtIndex:1] withString:value] : xml;
}

// pc_settings.bin: CProfileSettings::CustomSetting {s32 id; s32 value;} one after another, nothing else
static const int32_t kFrameLimiterId = 713;	// PC_FRAME_LIMITER: index into CPauseMenu::sm_FrameLimitValues (FrameLimiterRow)
static const int32_t kVidOverrideId = 710;	// PC_GFX_VID_OVERRIDE: the Graphics page's Ignore Suggested Limits
static NSString *ProfileGet(NSData *data, int32_t id)
{
	const int32_t *p = (const int32_t *)data.bytes;
	for (NSUInteger i = 0; i + 1 < data.length / 4; i += 2)
		if (p[i] == id) return [NSString stringWithFormat:@"%d", p[i + 1]];
	return nil;
}
static NSData *ProfileSet(NSData *data, int32_t id, int32_t value)
{
	NSMutableData *out = [data mutableCopy];
	out.length = out.length / 8 * 8;
	int32_t *p = (int32_t *)out.mutableBytes;
	for (NSUInteger i = 0; i + 1 < out.length / 4; i += 2)
		if (p[i] == id) { p[i + 1] = value; return out; }
	const int32_t rec[2] = { id, value };
	[out appendBytes:rec length:sizeof(rec)];
	return out;
}

// ---------------------------------------------------------------- device
static unsigned long long RamBytes() { return NSProcessInfo.processInfo.physicalMemory; }
static int RamGB() { return (int)lround(RamBytes() / 1073741824.0); }
// What iOS lets the game use (2026-10-21): the footprint plus what's left before the limit. iOS ends the app at that
// limit, which isn't the RAM: ~4.1 GB on a 6 GB iPhone 13 Pro with the increased-memory-limit entitlement, ~3.3 GB on
// 8 GB phones whose signer drops the entitlement, and the 12 GB presets' 1600 MB texture cache crashed an iPhone 17 Pro.
// 0 if iOS doesn't say. The game (main.cpp, batch 69) caps its budgets by it at start (compat_MemoryCaps).
extern "C" __attribute__((visibility("default"))) unsigned compat_AppMemoryLimitMB(void)
{
#if !TARGET_OS_IPHONE
	return 0;	// the Mac: no limit but the RAM (macOS pages out rather than ending the game)
#endif
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
#if TARGET_OS_IPHONE
	const size_t available = os_proc_available_memory();
#else
	const size_t available = 0;
#endif
	return available ? (unsigned)((available + vm.phys_footprint) >> 20) : 0;
}
// The tier the presets and the game's budgets are made for: 4, 6, 8 or 12 (the GB of RAM it stands for), the lower of
// the RAM's and the limit's. physicalMemory reports a little under the size on the box, so each RAM tier starts half a
// GB above the one below; 4 is the game's low-memory profile (main.cpp: 4.5 GB or less). By the limit: under 3000 MB
// 4 (its config peaked at 1.91 GB), under 4400 MB 6 (the 13 Pro's: ~2.4-2.6 GB in play), under 5800 MB 8, else 12.
// 2026-11-12: 2 below 2.5 GB of RAM or a limit under 1600 MB (the 2 GB profile, main.cpp: the iPhone 8 and the 2 GB
// iPads the native Metal renderer reaches; the XR's 3 GB gave a 1850 MB limit, so it stays 4)
extern "C" __attribute__((visibility("default"))) int compat_MemoryTier(void)
{
	const double gb = RamBytes() / 1073741824.0;
	const int ram = gb <= 2.5 ? 2 : gb <= 4.5 ? 4 : gb <= 6.5 ? 6 : gb <= 10 ? 8 : 12;
	const unsigned limit = compat_AppMemoryLimitMB();
	const int byLimit = !limit ? 12 : limit < 1600 ? 2 : limit < 3000 ? 4 : limit < 4400 ? 6 : limit < 5800 ? 8 : 12;
	return MIN(ram, byLimit);
}
// A tier's texture cache (-memrestrict) and streaming buffers (-streamingVirtualMB, -streamingPhysicalMB), MB: 4 the
// low-memory profile's, 6 the 13 Pro's commandline.txt, 8 a cache 1.5x High's, 12 gameconfig.xml's own
extern "C" __attribute__((visibility("default"))) void compat_TierBudgets(int tier, int *cache, int *streamingVirtual, int *streamingPhysical)
{
	switch (tier)
	{
	case 2: *cache = 300; *streamingVirtual = 400; *streamingPhysical = 96; break;	// the 2 GB profile's (main.cpp: less virtual loses the map)
	case 4: *cache = 400; *streamingVirtual = 400; *streamingPhysical = 128; break;
	case 6: *cache = 850; *streamingVirtual = 600; *streamingPhysical = 160; break;
	case 8: *cache = 1300; *streamingVirtual = 800; *streamingPhysical = 200; break;
	default: *cache = 1600; *streamingVirtual = 1000; *streamingPhysical = 252; break;
	}
}
// The most the game gives its texture cache and streaming buffers under this limit (main.cpp lowers what asks for more,
// and fills in what isn't given, at start): roomier than the presets, which leave headroom, so that a hand-picked
// budget that fits stays. Peaks measured on the 13 Pro (4095 MB limit): 1.91 GB with 400 / 400 + 128 (the 4 GB profile),
// 2.68 GB with 1000 / 800 + 200 and Very High textures (the user's options, 2026-10-20). Returns false: no cap (a
// limit of 5800 MB or more, or iOS doesn't say).
extern "C" __attribute__((visibility("default"))) bool compat_MemoryCaps(int *cache, int *streamingVirtual, int *streamingPhysical)
{
	const unsigned limit = compat_AppMemoryLimitMB();
	if (!limit || limit >= 5800) return false;
	if (limit < 1600) compat_TierBudgets(2, cache, streamingVirtual, streamingPhysical);			// the 2 GB profile
	else if (limit < 3000) compat_TierBudgets(4, cache, streamingVirtual, streamingPhysical);	// the low-memory profile
	else if (limit < 3700) compat_TierBudgets(6, cache, streamingVirtual, streamingPhysical);	// ~3.3 GB: 8 GB phones without the entitlement
	else if (limit < 4400) compat_TierBudgets(8, cache, streamingVirtual, streamingPhysical);	// ~4.1 GB: 6 GB phones with it
	else compat_TierBudgets(12, cache, streamingVirtual, streamingPhysical);
	return true;
}
static int RamTier()
{
	if (const char *fake = getenv("MACPORT_LAUNCHER_TIER")) if (*fake) return atoi(fake);	// the launcher harness (2026-11-21: "twogb")
	return compat_MemoryTier();
}
// "3.3 GB" of the limit, for the cards and the DATA page
static NSString *LimitText()
{
	const unsigned mb = compat_AppMemoryLimitMB();
	return mb ? [NSString stringWithFormat:@"%.1f GB", mb / 1024.0] : [NSString stringWithFormat:@"%d GB", (int)lround(RamBytes() / 1073741824.0)];
}
#if TARGET_OS_IPHONE
static bool IsPad() { return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad; }
static NSString *DeviceWord() { return IsPad() ? @"iPad" : @"iPhone"; }
static NSString *MachineId()
{
	char buf[64] = "";
	size_t n = sizeof(buf);
	sysctlbyname("hw.machine", buf, &n, NULL, 0);
	return [NSString stringWithUTF8String:buf];
}
#else
static bool IsPad() { return false; }
static NSString *DeviceWord() { return @"Mac"; }
static NSString *MachineId()	// "MacBookAir10,1" (hw.machine says only "arm64" on a Mac)
{
	char buf[64] = "";
	size_t n = sizeof(buf);
	sysctlbyname("hw.model", buf, &n, NULL, 0);
	return [NSString stringWithUTF8String:buf];
}
#endif
// 2026-11-18 (NATIVE_METAL.md "The tile-GPU frame", stage 1): the Upscaler row's default, as the game takes macport.ini
// upscaler unset (adapter_d3d11.cpp MacportMetalFXEnvironment): the sharpening pass on an iPhone, MetalFX on an iPad or a Mac;
// the same test as the game's (hw.machine "iPhone...")
static NSString *UpscalerDefault() { return TARGET_OS_IPHONE && [MachineId() hasPrefix:@"iPhone"] ? @"2" : @"1"; }
// ---- Settings › Language (2026-10-31, the user: "make an option for language change in the launcher - it will be its own
// folder On My iPhone/GTA V/launcherlang"): compat l10n.mm has the translations and applies a pick at once; the launcher
// makes its views again in it (useLanguage:)
extern "C" NSArray<NSDictionary *> *compat_L10nLanguages(void);
extern "C" NSString *compat_L10nFolder(void);
extern "C" NSString *compat_L10nChoice(void);
extern "C" NSString *compat_L10nInUse(void);
extern "C" void compat_L10nChoose(NSString *choice);
extern "C" void compat_L10nPrepareFolder(void);
static NSString *LanguageFolderText()	// where a player finds the folder
{
#if TARGET_OS_IPHONE
	return [NSString stringWithFormat:@"Files › On My %@ › GTA V › launcherlang", DeviceWord()];
#else
	return @"Documents › Rockstar Games › GTA V › launcherlang";
#endif
}
// The page's rows: title, detail, choice (compat_L10nChoose's), inUse. Automatic, English, then each translation.
static NSArray<NSDictionary *> *LanguageRows()
{
	NSArray<NSDictionary *> *languages = compat_L10nLanguages();
	NSString *choice = compat_L10nChoice(), *inUse = compat_L10nInUse();
	BOOL picked = [choice isEqualToString:@"en"];	// a pick that is still there; else Automatic is what's on
	for (NSDictionary *l in languages) picked |= [l[@"id"] isEqualToString:choice];
	NSString *now = @"English";
	for (NSDictionary *l in languages) if ([l[@"id"] isEqualToString:inUse]) now = l[@"name"];
	NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
	NSString *automatic = [NSString stringWithFormat:@"Your %@'s language when there's a translation for it, else English.", DeviceWord()];
	[rows addObject:@{@"title": @"Automatic", @"choice": @"", @"inUse": @(!picked),
	                  @"detail": picked ? automatic : [automatic stringByAppendingFormat:@" Now: %@.", now]}];
	[rows addObject:@{@"title": @"English", @"choice": @"en", @"inUse": @([choice isEqualToString:@"en"]),
	                  @"detail": @"The text as the port is written."}];
	for (NSDictionary *l in languages)
	{
		NSString *where = [l[@"folder"] boolValue] ? [NSString stringWithFormat:@"%@ › %@", LanguageFolderText(), [l[@"path"] lastPathComponent]]
		                                           : @"Comes with the app";
		[rows addObject:@{@"title": l[@"name"], @"choice": l[@"id"], @"inUse": @([l[@"id"] isEqualToString:choice]),
		                  @"detail": [NSString stringWithFormat:@"%@ · %@ texts translated.", where, l[@"texts"]]}];
	}
	return rows;
}
static NSString *LanguageFolderDetail()
{
	return [NSString stringWithFormat:@"%@: put a translation's .json file there, then pick it above. \"English texts to translate.json\" in it has every text to fill in.",
	        LanguageFolderText()];
}
// 2026-11-02 evening (the user: "english and chinese are separately listed like its their own setting - it should be a
// dropdown to choose the language"): the page is one Language row, its menu says where more languages come from
static NSString *const kLanguageMenuNote = @"More languages: a translation's .json file in the languages folder (the button above)";
extern "C" const char *compat_L10nGame(const char *text);
// A text the hooked views never get (a menu's) in the translation in use, matched as theirs are (l10n.mm)
static NSString *MenuText(NSString *s)
{
	const char *t = s ? compat_L10nGame(s.UTF8String) : NULL;
	return t ? @(t) : s;
}

// Marketing names (newer models than the table say just iPhone or iPad: the DEVICE card names the chip next to it); the
// iPads from before the A13 floor are named too, so the DATA page can say which one it is. 2026-10-22: iPhone 17, Air,
// 17e, 18 Pro, iPad Air M4 and iPad Pro M5 from EveryMac's identifier lists (a 17 Pro had shown its "iPhone18,x")
#if TARGET_OS_IPHONE
static NSString *DeviceName()
{
	static NSDictionary<NSString *, NSString *> *names = @{
		@"iPhone11,2": @"iPhone XS", @"iPhone11,4": @"iPhone XS Max", @"iPhone11,6": @"iPhone XS Max", @"iPhone11,8": @"iPhone XR",	// A12 (A12Path)
		@"iPhone12,1": @"iPhone 11", @"iPhone12,3": @"iPhone 11 Pro", @"iPhone12,5": @"iPhone 11 Pro Max", @"iPhone12,8": @"iPhone SE (2nd gen)",
		@"iPhone13,1": @"iPhone 12 mini", @"iPhone13,2": @"iPhone 12", @"iPhone13,3": @"iPhone 12 Pro", @"iPhone13,4": @"iPhone 12 Pro Max",
		@"iPhone14,4": @"iPhone 13 mini", @"iPhone14,5": @"iPhone 13", @"iPhone14,2": @"iPhone 13 Pro", @"iPhone14,3": @"iPhone 13 Pro Max",
		@"iPhone14,6": @"iPhone SE (3rd gen)", @"iPhone14,7": @"iPhone 14", @"iPhone14,8": @"iPhone 14 Plus",
		@"iPhone15,2": @"iPhone 14 Pro", @"iPhone15,3": @"iPhone 14 Pro Max", @"iPhone15,4": @"iPhone 15", @"iPhone15,5": @"iPhone 15 Plus",
		@"iPhone16,1": @"iPhone 15 Pro", @"iPhone16,2": @"iPhone 15 Pro Max", @"iPhone17,1": @"iPhone 16 Pro", @"iPhone17,2": @"iPhone 16 Pro Max",
		@"iPhone17,3": @"iPhone 16", @"iPhone17,4": @"iPhone 16 Plus", @"iPhone17,5": @"iPhone 16e",
		@"iPhone18,1": @"iPhone 17 Pro", @"iPhone18,2": @"iPhone 17 Pro Max", @"iPhone18,3": @"iPhone 17", @"iPhone18,4": @"iPhone Air",
		@"iPhone18,5": @"iPhone 17e", @"iPhone19,2": @"iPhone 18 Pro", @"iPhone19,4": @"iPhone Duo",@"iPhone19,3": @"iPhone 18 Pro Max", @"iPhone19,7": @"iPhone 18 Pro Max",
		@"iPad8,1": @"iPad Pro 11\" (1st gen)", @"iPad8,2": @"iPad Pro 11\" (1st gen)", @"iPad8,3": @"iPad Pro 11\" (1st gen)", @"iPad8,4": @"iPad Pro 11\" (1st gen)",
		@"iPad8,5": @"iPad Pro 12.9\" (3rd gen)", @"iPad8,6": @"iPad Pro 12.9\" (3rd gen)", @"iPad8,7": @"iPad Pro 12.9\" (3rd gen)", @"iPad8,8": @"iPad Pro 12.9\" (3rd gen)",
		@"iPad8,9": @"iPad Pro 11\" (2nd gen)", @"iPad8,10": @"iPad Pro 11\" (2nd gen)", @"iPad8,11": @"iPad Pro 12.9\" (4th gen)", @"iPad8,12": @"iPad Pro 12.9\" (4th gen)",
		@"iPad11,1": @"iPad mini (5th gen)", @"iPad11,2": @"iPad mini (5th gen)", @"iPad11,3": @"iPad Air (3rd gen)", @"iPad11,4": @"iPad Air (3rd gen)",
		@"iPad11,6": @"iPad (8th gen)", @"iPad11,7": @"iPad (8th gen)", @"iPad12,1": @"iPad (9th gen)", @"iPad12,2": @"iPad (9th gen)",
		@"iPad13,1": @"iPad Air (4th gen)", @"iPad13,2": @"iPad Air (4th gen)",
		@"iPad13,4": @"iPad Pro 11\" (3rd gen)", @"iPad13,5": @"iPad Pro 11\" (3rd gen)", @"iPad13,6": @"iPad Pro 11\" (3rd gen)", @"iPad13,7": @"iPad Pro 11\" (3rd gen)",
		@"iPad13,8": @"iPad Pro 12.9\" (5th gen)", @"iPad13,9": @"iPad Pro 12.9\" (5th gen)", @"iPad13,10": @"iPad Pro 12.9\" (5th gen)", @"iPad13,11": @"iPad Pro 12.9\" (5th gen)",
		@"iPad13,16": @"iPad Air (5th gen)", @"iPad13,17": @"iPad Air (5th gen)", @"iPad13,18": @"iPad (10th gen)", @"iPad13,19": @"iPad (10th gen)",
		@"iPad14,1": @"iPad mini (6th gen)", @"iPad14,2": @"iPad mini (6th gen)",
		@"iPad14,3": @"iPad Pro 11\" (4th gen)", @"iPad14,4": @"iPad Pro 11\" (4th gen)", @"iPad14,5": @"iPad Pro 12.9\" (6th gen)", @"iPad14,6": @"iPad Pro 12.9\" (6th gen)",
		@"iPad14,8": @"iPad Air 11\" (M2)", @"iPad14,9": @"iPad Air 11\" (M2)", @"iPad14,10": @"iPad Air 13\" (M2)", @"iPad14,11": @"iPad Air 13\" (M2)",
		@"iPad15,3": @"iPad Air 11\" (M3)", @"iPad15,4": @"iPad Air 11\" (M3)", @"iPad15,5": @"iPad Air 13\" (M3)", @"iPad15,6": @"iPad Air 13\" (M3)",
		@"iPad15,7": @"iPad (A16)", @"iPad15,8": @"iPad (A16)", @"iPad16,1": @"iPad mini (A17 Pro)", @"iPad16,2": @"iPad mini (A17 Pro)",
		@"iPad16,3": @"iPad Pro 11\" (M4)", @"iPad16,4": @"iPad Pro 11\" (M4)", @"iPad16,5": @"iPad Pro 13\" (M4)", @"iPad16,6": @"iPad Pro 13\" (M4)",
		@"iPad16,8": @"iPad Air 11\" (M4)", @"iPad16,9": @"iPad Air 11\" (M4)", @"iPad16,10": @"iPad Air 13\" (M4)", @"iPad16,11": @"iPad Air 13\" (M4)",
		@"iPad17,1": @"iPad Pro 11\" (M5)", @"iPad17,2": @"iPad Pro 11\" (M5)", @"iPad17,3": @"iPad Pro 13\" (M5)", @"iPad17,4": @"iPad Pro 13\" (M5)",
	};
#if MACPORT_METAL
	// the native Metal renderer's tier 1 path also takes the A11 and A10/A10X (2026-11-11): their models named too
	static NSDictionary<NSString *, NSString *> *older = @{
		@"iPhone10,1": @"iPhone 8", @"iPhone10,4": @"iPhone 8", @"iPhone10,2": @"iPhone 8 Plus", @"iPhone10,5": @"iPhone 8 Plus",
		@"iPhone10,3": @"iPhone X", @"iPhone10,6": @"iPhone X",
		@"iPad7,1": @"iPad Pro 12.9\" (2nd gen)", @"iPad7,2": @"iPad Pro 12.9\" (2nd gen)", @"iPad7,3": @"iPad Pro 10.5\"",
		@"iPad7,4": @"iPad Pro 10.5\"", @"iPad7,5": @"iPad (6th gen)", @"iPad7,6": @"iPad (6th gen)", @"iPad7,11": @"iPad (7th gen)",
		@"iPad7,12": @"iPad (7th gen)",
		// 2026-11-19 (the iPhone 6s ran it on iOS 15 that night): the iOS 15 devices, A8 to A10
		@"iPhone8,1": @"iPhone 6s", @"iPhone8,2": @"iPhone 6s Plus", @"iPhone8,4": @"iPhone SE (1st gen)",
		@"iPhone9,1": @"iPhone 7", @"iPhone9,3": @"iPhone 7", @"iPhone9,2": @"iPhone 7 Plus", @"iPhone9,4": @"iPhone 7 Plus",
		@"iPod9,1": @"iPod touch (7th gen)",
		@"iPad5,1": @"iPad mini 4", @"iPad5,2": @"iPad mini 4", @"iPad5,3": @"iPad Air 2", @"iPad5,4": @"iPad Air 2",
		@"iPad6,3": @"iPad Pro 9.7\"", @"iPad6,4": @"iPad Pro 9.7\"", @"iPad6,7": @"iPad Pro 12.9\" (1st gen)", @"iPad6,8": @"iPad Pro 12.9\" (1st gen)",
		@"iPad6,11": @"iPad (5th gen)", @"iPad6,12": @"iPad (5th gen)",
	};
	if (NSString *n = older[MachineId()]) return n;
#endif
	return names[MachineId()] ?: DeviceWord();
}
#else
// The Mac's family from its model id; the newer ids ("Mac14,2") don't say it, and the chip is named next to it anyway
static NSString *DeviceName()
{
	NSString *m = MachineId();
	for (NSArray<NSString *> *f in @[@[@"MacBookAir", @"MacBook Air"], @[@"MacBookPro", @"MacBook Pro"], @[@"Macmini", @"Mac mini"],
	                                  @[@"iMac", @"iMac"], @[@"MacPro", @"Mac Pro"]])
		if ([m hasPrefix:f[0]]) return f[1];
	return @"Mac";
}
#endif
// The chip, from the GPU's name ("Apple A15 GPU", "Apple M2 GPU"), so models newer than the table above are covered
static NSString *ChipName()
{
	static NSString *chip = ^NSString *{
		if (const char *fake = getenv("MACPORT_LAUNCHER_CHIP")) return @(fake);	// the launcher harness (tools/launcherharness)
		NSString *gpu = MTLCreateSystemDefaultDevice().name ?: @"";
		if ([gpu hasPrefix:@"Apple "]) gpu = [gpu substringFromIndex:6];
		if ([gpu hasSuffix:@" GPU"]) gpu = [gpu substringToIndex:gpu.length - 4];
		return gpu;
	}();
	return chip;
}
// The A12 (iPhone XS / XS Max / XR, the A12X/Z iPad Pros, A12 iPads): argument buffers tier 1, which DXMT has had an
// experimental path for since 2026-10-24 (tools/patch_dxmt_tier1.py: DirectX 10, its DirectX 11 compute shaders can't
// run there); no A12 has run it yet
static bool A12Path()
{
	static bool a12 = ^bool {
#if MACPORT_METAL
		// The native Metal renderer (2026-11-11, mtl_core.mm Tier1) takes every argument buffers tier 1 GPU the same way:
		// the A11 (Apple4) and the A9/A10/A10X (Apple3) as well as the A12, DirectX 10 on all of them. With DXMT picked
		// in the Renderer row (2026-11-14), DXMT's rule below (as the launcher starts: a change shows at the next start)
		if (LauncherWantsMetal())
		{
			if (const char *fake = getenv("MACPORT_LAUNCHER_CHIP"))	// the launcher harness
				return !strncmp(fake, "A12", 3) || !strncmp(fake, "A11", 3) || !strncmp(fake, "A10", 3);
			id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
			return [gpu supportsFamily:MTLGPUFamilyApple3] && ![gpu supportsFamily:MTLGPUFamilyApple6] &&
			       gpu.argumentBuffersSupport == MTLArgumentBuffersTier1;
		}
#endif
		{
		if (const char *fake = getenv("MACPORT_LAUNCHER_CHIP")) return !strncmp(fake, "A12", 3);	// the launcher harness
		id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
		return [gpu supportsFamily:MTLGPUFamilyApple5] && ![gpu supportsFamily:MTLGPUFamilyApple6] &&
		       gpu.argumentBuffersSupport == MTLArgumentBuffersTier1;
		}
	}();
	return a12;
}
static bool GpuSamplesBC()
{
	if (@available(iOS 16.4, *)) return MTLCreateSystemDefaultDevice().supportsBCTextureCompression;
	return false;	// iOS 16.0-16.3 can't say; no iPhone samples BC anyway
}
#if TARGET_OS_IPHONE
static int ScreenMaxFps() { return (int)UIScreen.mainScreen.maximumFramesPerSecond; }
#else
static int ScreenMaxFps() { return (int)NSScreen.mainScreen.maximumFramesPerSecond ?: 60; }
// UIKit's NSValue sizes, which the shared code keeps its mode lists in
@interface NSValue (MPLSize)
+ (NSValue *)valueWithCGSize:(CGSize)size;
@property (nonatomic, readonly) CGSize CGSizeValue;
@end
@implementation NSValue (MPLSize)
+ (NSValue *)valueWithCGSize:(CGSize)size { return [NSValue valueWithSize:size]; }
- (CGSize)CGSizeValue { return self.sizeValue; }
@end
#endif

// The game's Resolution list (compat, user32_window.cpp): on an iPad all in the screen's own shape, the last one the
// screen's own size
extern "C" int compat_GetDisplayModes(int *w, int *h, int max);
static NSArray<NSValue *> *DisplayModes()
{
	int w[64], h[64];
	const int n = compat_GetDisplayModes(w, h, 64);
	NSMutableArray<NSValue *> *out = [NSMutableArray array];
	for (int i = 0; i < n; i++) [out addObject:[NSValue valueWithCGSize:CGSizeMake(w[i], h[i])]];
	return out;
}
// 2026-11-07: the list up to the screen's own size (an iPhone lists its panel's larger sizes after it): what the presets
// choose from, so none of them draws more than before
extern "C" int compat_GetCurrentDisplayMode(void);
static NSArray<NSValue *> *PresetModes()
{
	NSArray<NSValue *> *all = DisplayModes();
	const int current = compat_GetCurrentDisplayMode();
	return current >= 0 && current < (int)all.count ? [all subarrayWithRange:NSMakeRange(0, (NSUInteger)current + 1)] : all;
}
// An iPad's stand-in for a preset's 16:9 iPhone resolution: the screen-shaped mode nearest it in pixels (so about the
// same render targets and memory); the iPhone's when there's no list. Also an iPhone's for a size its list hasn't.
static NSString *PadRes(NSString *phoneRes)
{
	int pw = 0, ph = 0;
	sscanf(phoneRes.UTF8String, "%dx%d", &pw, &ph);
	const double want = (double)pw * ph;
	CGSize best = CGSizeZero;
	for (NSValue *v in PresetModes())
	{
		const CGSize m = v.CGSizeValue;
		if (best.width == 0 || fabs(m.width * m.height - want) < fabs(best.width * best.height - want)) best = m;
	}
	return best.width > 0 ? [NSString stringWithFormat:@"%.0fx%.0f", best.width, best.height] : phoneRes;
}

// ---------------------------------------------------------------- the options
enum { kXml, kIni, kCmd, kProfile, kApp };

static bool SameValue(NSString *a, NSString *b)
{
	if ([a isEqualToString:b]) return true;
	NSScanner *sa = [NSScanner scannerWithString:a], *sb = [NSScanner scannerWithString:b];
	double x, y;
	return a.length && b.length && [sa scanDouble:&x] && sa.atEnd && [sb scanDouble:&y] && sb.atEnd && fabs(x - y) < 1e-4;
}

@interface MPLSetting : NSObject
@property (nonatomic, copy) NSString *key, *title, *detail, *custom;	// custom: label format for a value not in the list
@property (nonatomic) int store;
@property (nonatomic, strong) NSMutableArray<NSString *> *labels, *values;
@property (nonatomic) NSInteger index, saved;	// the current choice, and the one the files have
@property (nonatomic) BOOL toggle, available;
@property (nonatomic, copy) NSArray<NSString *> *alsoKeys;	// kXml: more keys written with the same value (Population Variety)
@property (nonatomic) int32_t profileId;	// kProfile: the CProfileSettings id in pc_settings.bin
@property (nonatomic) BOOL slider;	// one of the pause menu's 0-10 sliders: settings.xml keeps base + notch / 10
@property (nonatomic) float base;
@property (nonatomic, copy) NSString *ceiling;	// the highest number the row allows; a saved one above it loads as this
// 2026-11-17: what the row shows while something else decides it (the DirectX Version and Tessellation rows with Metal
// picked in Renderer), else nil. A locked row can't be changed in the launcher or by a preset; its file keeps its value.
@property (nonatomic, copy) NSString *(^lockedLabel)(void);
@end

@implementation MPLSetting
- (NSString *)locked { return self.lockedLabel ? self.lockedLabel() : nil; }
- (NSString *)value { return self.values[self.index]; }
- (NSString *)label
{
	if (NSString *l = self.locked) return l;
	return self.available ? self.labels[self.index] : @"—";
}
- (BOOL)dirty { return self.available && self.index != self.saved; }
- (NSInteger)find:(NSString *)v
{
	for (NSUInteger i = 0; i < self.values.count; i++) if (SameValue(self.values[i], v)) return (NSInteger)i;
	return -1;
}
- (void)load:(NSString *)v
{
	// above the ceiling (8x MSAA from an older launcher or the menu; Apple GPUs stop at 4x): shown as the ceiling, and
	// saved = -1 makes it a change, so Play writes the ceiling over the file's value
	if (v && self.ceiling && v.doubleValue > self.ceiling.doubleValue)
	{
		self.index = [self find:self.ceiling];
		self.saved = -1;
		return;
	}
	NSInteger i = v ? [self find:v] : 0;
	if (i < 0)
	{
		[self.values addObject:v];
		// a slider between two notches (e.g. 0.15 from an older launcher): the notch it's at, to a tenth
		[self.labels addObject:self.slider ? [NSString stringWithFormat:@"%.1f", (v.floatValue - self.base) * 10.0f]
		                                   : [NSString stringWithFormat:self.custom ?: @"%@", v]];
		i = (NSInteger)self.values.count - 1;
	}
	self.index = self.saved = i;
}
- (void)choose:(NSString *)v { NSInteger i = [self find:v]; if (i >= 0 && self.available && !self.locked) self.index = i; }
@end

static MPLSetting *Choice(int store, NSString *key, NSString *title, NSString *detail, NSArray<NSString *> *labels, NSArray<NSString *> *values)
{
	MPLSetting *s = [MPLSetting new];
	s.store = store;
	s.key = key;
	s.title = title;
	s.detail = detail;
	s.labels = [labels mutableCopy];
	s.values = [values mutableCopy];
	s.available = YES;
	return s;
}
// MSAA and Reflection MSAA (2026-10-27): Apple GPUs resolve at most 4 samples; 8x made DXMT refuse the reflection targets
// and the game crash after loading (the game caps it too, batch 92)
static MPLSetting *MSAAChoice(NSString *key, NSString *title, NSString *detail)
{
	MPLSetting *s = Choice(kXml, key, title, detail, @[@"Off", @"2×", @"4×"], @[@"0", @"2", @"4"]);
	s.ceiling = @"4";
	return s;
}
static MPLSetting *Toggle(int store, NSString *key, NSString *title, NSString *detail)
{
	const bool xml = store == kXml;
	MPLSetting *s = Choice(store, key, title, detail, @[@"Off", @"On"], xml ? @[@"false", @"true"] : @[@"0", @"1"]);
	s.toggle = YES;
	return s;
}
static NSArray<NSString *> *Numbers(int from, int to)
{
	NSMutableArray *out = [NSMutableArray array];
	for (int i = from; i <= to; i++) [out addObject:[NSString stringWithFormat:@"%d", i]];
	return out;
}
// A switch for a settings.xml value the game writes as 0 / 1 (PauseOnFocusLoss), not false / true
static MPLSetting *NumberToggle(NSString *key, NSString *title, NSString *detail)
{
	MPLSetting *s = Choice(kXml, key, title, detail, @[@"Off", @"On"], @[@"0", @"1"]);
	s.toggle = YES;
	return s;
}
// One of the pause menu's sliders (2026-10-23, the user: every in-game Graphics and Advanced Graphics setting here):
// 0-10 notches, settings.xml keeps base + notch / 10 as "%f" (GetMenuGraphicsSettings)
static MPLSetting *Slider(NSString *key, NSString *title, NSString *detail, float base)
{
	NSMutableArray<NSString *> *values = [NSMutableArray array];
	for (int i = 0; i <= 10; i++) [values addObject:[NSString stringWithFormat:@"%f", base + i / 10.0f]];
	MPLSetting *s = Choice(kXml, key, title, detail, Numbers(0, 10), values);
	s.slider = YES;
	s.base = base;
	return s;
}

// The Frame Limiter: indices into CPauseMenu::sm_FrameLimitValues {0, 24, 25, 30, 45, 50, 60, 90, 120, 144, 40}. The
// steps above 60 (game batch 71, experimental) only up to the screen's top rate: presents wait for the screen, so 144
// never shows on an iPhone or iPad, and 90 / 120 only on a 120 Hz one. 40 (game batch 89, last so saved indices keep
// their meaning) goes between 30 and 45.
static MPLSetting *FrameLimiterRow()
{
	NSMutableArray<NSString *> *labels = [@[ @"Off", @"24 FPS", @"25 FPS", @"30 FPS", @"40 FPS", @"45 FPS", @"50 FPS", @"60 FPS" ] mutableCopy];
	NSMutableArray<NSString *> *values = [@[ @"0", @"1", @"2", @"3", @"10", @"4", @"5", @"6" ] mutableCopy];
	static const int kHigh[] = { 90, 120, 144 };
	for (int i = 0; i < 3; i++)
		if (kHigh[i] <= ScreenMaxFps())
		{
			[labels addObject:[NSString stringWithFormat:@"%d FPS", kHigh[i]]];
			[values addObject:[NSString stringWithFormat:@"%d", 7 + i]];
		}
	NSString *detail = ScreenMaxFps() % 24
		? @"30 FPS divides this 60 Hz screen evenly, so every frame stays up equally long; 24, 25 and 40 don't. Lower runs cooler."
		: @"24, 30, 40, 60 and 120 FPS divide the 120 Hz screen evenly, so every frame stays up equally long; 40 is the step between 30 "
		  @"and 60. 90 and 120 are experimental: they need VSync Off, and run hot and drain the battery. Lower runs cooler.";
	MPLSetting *s = Choice(kProfile, @"limit", @"Frame Limiter", detail, labels, values);
	s.profileId = kFrameLimiterId;
	return s;
}

// The population options: the low-memory profile's values (main.cpp), the phone's commandline.txt, a busier step
static NSArray<NSString *> *PopulationOptions(NSString *level)
{
	if ([level isEqualToString:@"0.2"]) return @[@"-minPeds=0.2", @"-minVehicles=0.2", @"-vehiclesUpperLimit=8", @"-parkedVehiclesUpperLimit=4", @"-pedBudgetScale=0.2", @"-vehBudgetScale=0.2"];	// the 2 GB profile's
	if ([level isEqualToString:@"0.3"]) return @[@"-minPeds=0.3", @"-minVehicles=0.3", @"-vehiclesUpperLimit=12", @"-parkedVehiclesUpperLimit=8", @"-pedBudgetScale=0.3", @"-vehBudgetScale=0.3"];
	if ([level isEqualToString:@"0.5"]) return @[@"-minPeds=0.5", @"-minVehicles=0.5", @"-vehiclesUpperLimit=20", @"-parkedVehiclesUpperLimit=15", @"-pedBudgetScale=0.5", @"-vehBudgetScale=0.5"];
	if ([level isEqualToString:@"0.7"]) return @[@"-minPeds=0.7", @"-minVehicles=0.7", @"-vehiclesUpperLimit=30", @"-parkedVehiclesUpperLimit=22", @"-pedBudgetScale=0.7", @"-vehBudgetScale=0.7"];
	return @[];
}
// what each launcher-owned commandline.txt setting may replace
static NSArray<NSString *> *CmdOwned(NSString *key)
{
	static NSDictionary<NSString *, NSArray<NSString *> *> *owned = @{
		@"lowmem": @[@"-lowMemoryProfile", @"-noLowMemoryProfile", @"-twoGBProfile", @"-noTwoGBProfile"],
		@"memrestrict": @[@"-memrestrict="],
		@"streaming": @[@"-streamingVirtualMB=", @"-streamingPhysicalMB="],
		@"population": @[@"-minPeds=", @"-minVehicles=", @"-vehiclesUpperLimit=", @"-parkedVehiclesUpperLimit=", @"-pedBudgetScale=", @"-vehBudgetScale="],
		@"lod": @[@"-lodRootScale="],
		@"minimap": @[@"-minimapTopLeft"],
		@"metalfxFactor": @[@"-metalfx", @"-metalfx="],
	};
	return owned[key] ?: @[];
}
static NSArray<NSString *> *CmdOptions(NSString *key, NSString *value)
{
	if (!value.length) return @[];
	if ([key isEqualToString:@"lowmem"])
		return [value isEqualToString:@"on"] ? @[@"-lowMemoryProfile", @"-noTwoGBProfile"] : [value isEqualToString:@"2gb"] ? @[@"-twoGBProfile"]
		     : [value isEqualToString:@"off"] ? @[@"-noLowMemoryProfile", @"-noTwoGBProfile"] : @[];
	if ([key isEqualToString:@"memrestrict"]) return @[[@"-memrestrict=" stringByAppendingString:value]];
	if ([key isEqualToString:@"streaming"])
	{
		NSArray<NSString *> *vp = [value componentsSeparatedByString:@"/"];
		return vp.count == 2 ? @[[@"-streamingVirtualMB=" stringByAppendingString:vp[0]], [@"-streamingPhysicalMB=" stringByAppendingString:vp[1]]] : @[];
	}
	if ([key isEqualToString:@"population"]) return PopulationOptions(value);
	if ([key isEqualToString:@"lod"]) return @[[@"-lodRootScale=" stringByAppendingString:value]];
	if ([key isEqualToString:@"minimap"]) return [value isEqualToString:@"1"] ? @[@"-minimapTopLeft"] : @[];
	if ([key isEqualToString:@"metalfxFactor"]) return @[[@"-metalfx=" stringByAppendingString:value]];
	return @[];
}

// The game's own Resolution list (compat's, so the two always match; testers saw sizes here the game didn't have): on an
// iPhone the 16:9 sizes that fit the screen and sizes in the screen's own shape (the HUD keeps to a 16:9 band either
// way), on an iPad sizes in its shape only, since a 16:9 frame stretched over it would squeeze the HUD
// Aspect Ratio (the pause menu's): Auto and the shapes up to the screen's, then 19.5:9 (game batch 75). While a
// Vertical Mode is on, settings.xml holds that mode's own and the landscape one waits aside (ApplyVerticalShape), so this
// row is the landscape one then (load / save)
static MPLSetting *AspectRatioChoice()
{
	NSMutableArray<NSString *> *labels = [@[@"Auto", @"3:2", @"4:3", @"5:3", @"5:4", @"16:9", @"16:10"] mutableCopy];
	NSMutableArray<NSString *> *values = [Numbers(0, 6) mutableCopy];
	if (!IsPad())	// the menu offers 17:9 and 21:9 on a screen wider than 16:9
	{
		[labels addObjectsFromArray:@[@"17:9", @"21:9"]];
		[values addObjectsFromArray:@[@"7", @"8"]];
	}
#if TARGET_OS_IPHONE
	[labels addObject:@"19.5:9"];
	[values addObject:@"9"];
	return Choice(kXml, @"AspectRatio", @"Aspect Ratio", @"The shape the game draws for. Auto follows the Resolution; 19.5:9 fits the 16:9 frame stretched over a 19.5:9 iPhone. "
	              @"The Vertical Modes use their own while they're on: this is the one for holding it sideways.", labels, values);
#else
	return Choice(kXml, @"AspectRatio", @"Aspect Ratio", @"The shape the game draws for. Auto follows the Resolution.", labels, values);
#endif
}
// A switch kept in pc_settings.bin (the menu's Ignore Suggested Limits)
static MPLSetting *ProfileToggle(NSString *key, int32_t profileId, NSString *title, NSString *detail)
{
	MPLSetting *s = Toggle(kProfile, key, title, detail);
	s.profileId = profileId;
	return s;
}
static NSInteger VerticalStyle();	// below
#if !TARGET_OS_IPHONE
// The Mac's screens, as the game's menu lists them (NSScreen's order: the one with the menu bar first)
static MPLSetting *ScreenChoice()
{
	NSMutableArray<NSString *> *labels = [NSMutableArray array], *values = [NSMutableArray array];
	for (NSScreen *screen in NSScreen.screens)
	{
		[labels addObject:screen.localizedName.length ? screen.localizedName : [NSString stringWithFormat:@"Display %lu", (unsigned long)labels.count + 1]];
		[values addObject:[NSString stringWithFormat:@"%lu", (unsigned long)values.count]];
	}
	if (!labels.count) { [labels addObject:@"Built-in Display"]; [values addObject:@"0"]; }
	return Choice(kXml, @"OutputIndex", @"Output Monitor", @"The screen the game draws on.", labels, values);
}
#endif

static MPLSetting *ResolutionChoice()
{
	NSString *detail = @"The size the game draws its frame and HUD at. The frame is then stretched over the whole screen.";
	NSMutableArray<NSString *> *labels = [NSMutableArray array], *values = [NSMutableArray array];
	for (NSValue *v in DisplayModes())
	{
		const CGSize m = v.CGSizeValue;
		[labels addObject:[NSString stringWithFormat:@"%.0f × %.0f", m.width, m.height]];
		[values addObject:[NSString stringWithFormat:@"%.0fx%.0f", m.width, m.height]];
	}
	if (!values.count)	// no list (can't happen on a device): the iPhone's 16:9 sizes
		return Choice(kXml, @"res", @"Resolution", detail,
		              @[@"854 × 480", @"960 × 540", @"1024 × 576", @"1152 × 648", @"1280 × 720"],
		              @[@"854x480", @"960x540", @"1024x576", @"1152x648", @"1280x720"]);
#if TARGET_OS_IPHONE
	NSArray<NSValue *> *own = PresetModes();
	NSString *more = own.count < labels.count	// 2026-11-07: the panel's own pixels past the screen's size
		? [NSString stringWithFormat:@" Sizes above %.0f × %.0f use more of the screen's own pixels, up to all of them: sharper, but slower and heavier on memory (MetalFX adds nothing there).",
		   own.lastObject.CGSizeValue.width, own.lastObject.CGSizeValue.height] : @"";
	return Choice(kXml, @"res", @"Resolution", [[detail stringByAppendingString:IsPad() ? @" These are in this iPad's shape."
	                                            : @" The same list as the game's menu: 16:9 sizes and sizes in this iPhone's shape."] stringByAppendingString:more], labels, values);
#else
	return Choice(kXml, @"res", @"Resolution", @"The size the game draws its frame and HUD at; in Fullscreen the frame is then stretched over the "
	              @"whole screen. The same list as the game's menu.", labels, values);
#endif
}

@interface MPLauncherConfig : NSObject
@property (nonatomic, strong) NSArray<MPLSetting *> *all;
@property (nonatomic, strong) NSDictionary<NSString *, MPLSetting *> *byKey;
@property (nonatomic, strong) NSArray<NSDictionary *> *categories;	// title, detail, keys
@property (nonatomic) BOOL hasXml, hasProfile;
- (NSData *)graphicsExport;
- (NSString *)graphicsImport:(NSData *)data summary:(NSString **)summary;
@end

#if MACPORT_METAL
// 2026-11-17 (the user: "DXMT/Metal/Metal 4 - allow Metal 4 only on devices that support it as well as DXMT"): one
// Renderer row instead of the Renderer row (macport.ini dxmt=1) and the Metal 4 (BETA) row (metal4=1, since 16 Nov night),
// with only the renderers this device runs (DxmtRunsHere, Metal4RunsHere). It keeps the two keys the game reads: load
// (RendererFromIni) and save (saveWithBenchmark) translate.
static MPLSetting *RendererChoice()
{
	NSMutableArray<NSString *> *labels = [NSMutableArray array], *values = [NSMutableArray array];
	if (DxmtRunsHere()) { [labels addObject:@"DXMT"]; [values addObject:@"dxmt"]; }
	[labels addObject:@"Metal 3"]; [values addObject:@"metal"];	// (2026-11-18, the user: "rename metal to metal 3"; the value stays)
	if (Metal4RunsHere()) { [labels addObject:@"Metal 4 (BETA)"]; [values addObject:@"metal4"]; }
	// (two lines show: the short version)
	NSMutableString *detail = [NSMutableString stringWithString:Metal4RunsHere() ? @"Metal 3 is the game's own renderer, the faster one today; Metal 4 (BETA) runs it on Apple's newer Metal 4."
	                                                                              : @"Metal 3 is the game's own renderer, with faster shaders and fewer first-time freezes."];
	[detail appendString:DxmtRunsHere() ? @" Only DXMT, the earlier one, can change the DirectX Version." : @" DXMT doesn't run on this device."];
	return Choice(kIni, @"renderer", @"Renderer", detail, labels, values);
}
#endif
extern "C" int compat_GpuHasMeshShaders(void);	// gpu_caps.mm (batch 114)
// An argument buffers tier 1 GPU (the A12 and older): the native renderer runs the game at DirectX 10 there
// (device_d3d11.cpp MacportNativeMetalDxVersion)
static bool GpuTier1()
{
	static int s_Tier1 = -1;
	if (s_Tier1 < 0)
		@autoreleasepool
		{
			id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
			s_Tier1 = dev && dev.argumentBuffersSupport == MTLArgumentBuffersTier1 ? 1 : 0;
		}
	return s_Tier1 != 0;
}

@implementation MPLauncherConfig
- (instancetype)init
{
	if (!(self = [super init])) return nil;
	// 2026-11-17 (the user: "make the directx option changeable for only dxmt"): the native renderer runs one DirectX level
	// (device_d3d11.cpp MacportNativeMetalDxVersion: 11, 10 on a tier 1 GPU) and no tessellation, so with Metal or Metal 4
	// in the Renderer row those rows show what runs and can't change; settings.xml keeps DXMT's choice
	// A tier 1 GPU runs DirectX 10 with either renderer (DXMT's tier 1 path too: KeepDirectX10OnTier1)
	NSString *dxDetail = GpuTier1() ? @"This chip runs the game at DirectX 10, whichever renderer is picked."
	                                : @"DirectX 11 is the default. DirectX 10 leaves out tessellation and a few DirectX 11 effects.";
	NSString *tessellationDetail = @"Rounder trees, rocks and other surfaces up close. DirectX 11 only.";
#if MACPORT_METAL
	MPLSetting *renderer = RendererChoice();
	__weak MPLSetting *weakRenderer = renderer;
	NSString *(^nativeDx)(void) = ^NSString *{
		if (GpuTier1()) return @"DirectX 10";
		MPLSetting *r = weakRenderer;
		return r && ![r.value isEqualToString:@"dxmt"] ? @"DirectX 11" : nil;
	};
	NSString *(^nativeTessellation)(void) = ^NSString *{
		if (GpuTier1() || !compat_GpuHasMeshShaders()) return @"Off";	// (DXMT draws it as mesh shaders: A14 / Mac)
		MPLSetting *r = weakRenderer;
		return r && ![r.value isEqualToString:@"dxmt"] ? @"Off" : nil;
	};
	if (!GpuTier1())
		dxDetail = DxmtRunsHere() ? @"Metal 3 and Metal 4 run DirectX 11. With DXMT picked in Renderer it can change: 10 leaves out tessellation and a few DirectX 11 effects."
		                          : @"The Metal renderer runs the game at DirectX 11, with all of its effects.";
	tessellationDetail = DxmtRunsHere() && compat_GpuHasMeshShaders()
		? @"Rounder trees, rocks and other surfaces up close. Only DXMT draws it, at DirectX 11."
		: @"Rounder trees, rocks and other surfaces up close. Not drawn on this device: only DXMT draws it, on an A14 or later.";
#endif
	MPLSetting *dxVersion = Choice(kXml, @"DX_Version", @"DirectX Version", dxDetail,
		@[@"DirectX 10", @"DirectX 10.1", @"DirectX 11"], @[@"0", @"1", @"2"]);
	MPLSetting *tessellation = Choice(kXml, @"Tessellation", @"Tessellation", tessellationDetail,
		@[@"Off", @"Normal", @"High", @"Very High"], Numbers(0, 3));
#if MACPORT_METAL
	dxVersion.lockedLabel = nativeDx;
	tessellation.lockedLabel = nativeTessellation;
#else
	if (GpuTier1()) dxVersion.lockedLabel = ^NSString *{ return @"DirectX 10"; };
#endif
	// 2026-11-18 (NATIVE_METAL.md "The tile-GPU frame", stage 1): how Upscaling enlarges the frame (macport.ini upscaler: 2 the
	// sharpening pass, 1 MetalFX; unset = UpscalerDefault). Measured on a hot iPhone 13 Pro: MetalFX at the screen's 3 MP cost
	// 3-4 ms of GPU a frame, the sharpening ~0.3 ms (+11.6% FPS), the pictures close. DXMT has only MetalFX: the row shows it.
	MPLSetting *upscaler = Choice(kIni, @"upscaler", @"Upscaler",
		@"How Upscaling enlarges the frame. Sharpen: one quick sharpening pass, about as crisp as MetalFX and much lighter "
		@"(12% more FPS on a hot iPhone 13 Pro). MetalFX: Apple's upscaler, a little smoother on slanted edges, heavier on the GPU. "
		@"DXMT always uses MetalFX.",
		@[@"Sharpen", @"MetalFX"], @[@"2", @"1"]);
#if MACPORT_METAL
	upscaler.lockedLabel = ^NSString *{
		MPLSetting *r = weakRenderer;
		return r && [r.value isEqualToString:@"dxmt"] ? @"MetalFX" : nil;
	};
#else
	upscaler.lockedLabel = ^NSString *{ return @"MetalFX"; };	// (the DXMT build: MetalFX only)
#endif
	NSArray<MPLSetting *> *display = @[
		ResolutionChoice(),
#if TARGET_OS_IPHONE
		Choice(kXml, @"Windowed", @"Screen Type", @"Fullscreen draws at the Resolution above and stretches the frame over the screen. Windowed doesn't follow the Resolution setting.",
		       @[@"Fullscreen", @"Windowed", @"Windowed Borderless"], @[@"0", @"1", @"2"]),
		AspectRatioChoice(),
		Choice(kXml, @"RefreshRate", @"Refresh Rate", @"What the game is told about the screen: 60 Hz, as in its menu. The screen still shows up to its own rate (120 Hz on ProMotion); the Frame Limiter sets the pace.",
		       @[@"60 Hz"], @[@"60"]),
		Choice(kXml, @"OutputIndex", @"Output Monitor", @"The screen the game draws on. A phone or an iPad has one.", @[@"Built-in Display"], @[@"0"]),
#else
		Choice(kXml, @"Windowed", @"Screen Type", @"Fullscreen covers the screen at the Resolution above (the menu bar and the Dock hide). Windowed is a window of that size; "
		       @"Windowed Borderless covers the screen at its own size.", @[@"Fullscreen", @"Windowed", @"Windowed Borderless"], @[@"0", @"1", @"2"]),
		AspectRatioChoice(),
		Choice(kXml, @"RefreshRate", @"Refresh Rate", @"What the game is told about the screen: 60 Hz, as in its menu. The screen still shows up to its own rate (120 Hz on ProMotion); the Frame Limiter sets the pace.",
		       @[@"60 Hz"], @[@"60"]),
		ScreenChoice(),
#endif
#if MACPORT_METAL
		// 2026-11-14 (the user: "a DXMT switch in the launcher - DXMT/Metal (BETA)", for everyone "even if it means a crash");
		// 2026-11-17: DXMT / Metal / Metal 4 in one row, each where it runs (RendererChoice)
		renderer,
#endif
		Toggle(kIni, @"metalfx", @"Upscaling", @"Enlarges and sharpens the frame to the screen's own pixels on its way to the screen (the Upscaler below). "
		       @"Off leaves the enlarging to the screen: softer, a little lighter. Uses up to 100 MB more."),
		upscaler,
		Choice(kCmd, @"metalfxFactor", @"Upscaling Factor", @"How much Upscaling enlarges the frame: 960 × 540 at 2× becomes 1920 × 1080 (at most the screen's pixels).",
		       @[@"1.5×", @"2×", @"2.5×", @"3×"], @[@"1.5", @"2", @"2.5", @"3"]),
		Toggle(kXml, @"FXAA_Enabled", @"FXAA", @"Fast edge smoothing within each frame."),
		// 2026-10-31 (game batch 113): no MSAA row: commandline.txt's -multiSample alone turns it on (CmdMSAA, below)
		Toggle(kIni, @"taa", @"Temporal AA", @"Smooths thin wires, poles and fences over several frames. A little softer in motion."),
		dxVersion,
		ProfileToggle(@"vidoverride", kVidOverrideId, @"Ignore Suggested Limits", @"Lets the pause menu's Graphics page apply settings above its video memory estimate. The launcher never checks it."),
#if TARGET_OS_IPHONE
		NumberToggle(@"PauseOnFocusLoss", @"Pause Game on Focus Loss", @"Pauses when another app or the Control Center comes over the game."),
#else
		NumberToggle(@"PauseOnFocusLoss", @"Pause Game on Focus Loss", @"Pauses when you switch to another app."),
#endif
	];
	MPLSetting *variety = Slider(@"PedVarietyMultiplier", @"Population Variety", @"How many different people and vehicles are loaded at once. More uses more memory.", 0.0f);
	variety.alsoKeys = @[@"VehicleVarietyMultiplier"];
	NSArray<MPLSetting *> *graphics = @[
		Slider(@"CityDensity", @"Population Density", @"How many people and vehicles are around. The Performance page's Population can go lower.", 0.0f),
		variety,
		Slider(@"LodScale", @"Distance Scaling", @"How far away detailed models and objects are drawn.", 0.0f),
		// 2026-11-13 (game batch 156; the user: "one more resolution down for texture quality (a low setting)"): Low = Normal in
		// settings.xml and macport.ini texturelow=1 (load and save below); the game loads textures one mip level below Normal
		Choice(kXml, @"TextureQuality", @"Texture Quality", @"Low fits 2-3 GB devices (half of Normal's detail), Normal 4 GB, High 6 GB or more, Very High 8 GB or more.",
		       @[@"Low", @"Normal", @"High", @"Very High"], @[@"low", @"0", @"1", @"2"]),
		Choice(kXml, @"ShaderQuality", @"Shader Quality", @"Detail of lighting and materials.", @[@"Normal", @"High", @"Very High"], Numbers(0, 2)),
		Choice(kXml, @"ShadowQuality", @"Shadow Quality", @"Off saves the shadow passes, which are among the frame's most expensive.", @[@"Off", @"Normal", @"High", @"Very High"], Numbers(0, 3)),
		Choice(kXml, @"Shadow_SoftShadows", @"Soft Shadows", @"How blurred shadow edges are.", @[@"Sharp", @"Soft", @"Softer", @"Softest"], Numbers(0, 3)),
		Choice(kXml, @"ReflectionQuality", @"Reflection Quality", @"Detail of the reflections on cars, windows and water.", @[@"Normal", @"High", @"Very High", @"Ultra"], Numbers(0, 3)),
		MSAAChoice(@"ReflectionMSAA", @"Reflection MSAA", @"Smooth edges in the reflections. Costs memory and GPU time like MSAA. Apple GPUs go up to 4×."),
		Choice(kXml, @"WaterQuality", @"Water Quality", @"Detail of the sea, lakes and pools.", @[@"Normal", @"High", @"Very High"], Numbers(0, 2)),
		Choice(kXml, @"ParticleQuality", @"Particles Quality", @"Smoke, sparks, explosions.", @[@"Normal", @"High", @"Very High", @"Ultra"], Numbers(0, 3)),
		Choice(kXml, @"GrassQuality", @"Grass Quality", @"Density and reach of grass and bushes.", @[@"Normal", @"High", @"Very High", @"Ultra"], Numbers(0, 3)),
		Choice(kXml, @"SSAO", @"Ambient Occlusion", @"Soft shading where surfaces meet.", @[@"Off", @"Normal", @"High"], Numbers(0, 2)),
		Choice(kXml, @"PostFX", @"Post FX", @"Bloom, motion blur and other screen effects.", @[@"Normal", @"High", @"Very High", @"Ultra"], Numbers(0, 3)),
		Slider(@"MotionBlurStrength", @"Motion Blur Strength", @"Blur when the camera moves fast. Needs Post FX High or above.", 0.0f),
		Toggle(kXml, @"DoF", @"In-Game Depth of Field Effects", @"Depth of field in gameplay (aiming, the phone's camera). Needs Post FX Very High or Ultra. Cutscenes stay sharp."),
		Choice(kXml, @"AnisotropicFiltering", @"Anisotropic Filtering", @"Keeps roads and floors sharp at an angle. Cheap on Apple GPUs.",
		       @[@"Off", @"2×", @"4×", @"8×", @"16×"], @[@"0", @"2", @"4", @"8", @"16"]),
		tessellation,
		Choice(kIni, @"drawdistance", @"Draw Distance", @"Where the world fades into haze. Shorter is lighter on the GPU and on memory.",
		       @[@"250 m", @"350 m", @"450 m", @"600 m", @"800 m", @"1000 m", @"1500 m", @"2000 m", @"3000 m", @"5000 m", @"Full"],
		       @[@"250", @"350", @"450", @"600", @"800", @"1000", @"1500", @"2000", @"3000", @"5000", @"0"]),
	];
	// the pause menu's Advanced Graphics page, with the port's rows on it (game batch 43)
	NSArray<MPLSetting *> *advanced = @[
		Toggle(kXml, @"Shadow_LongShadows", @"Long Shadows", @"Longer shadows at dawn and dusk."),
		Toggle(kXml, @"UltraShadows_Enabled", @"High Resolution Shadows", @"Sun shadow maps 4096 pixels across with Shadow Quality Very High. Uses a lot of memory."),
		Toggle(kXml, @"HdStreamingInFlight", @"High Detail Streaming While Flying", @"Keeps loading detailed models while flying. More memory and storage traffic."),
		Slider(@"MaxLodScale", @"Extended Distance Scaling", @"Pushes detailed models out even beyond Distance Scaling. Heavy on memory.", 0.0f),
		Slider(@"Shadow_Distance", @"Extended Shadows Distance", @"How far away shadows are drawn. Only with Shadow Quality Very High.", 1.0f),
		Choice(kXml, @"SamplingMode", @"Frame Scaling Mode", @"Renders the 3D scene smaller (or larger) than the resolution and scales it. The HUD stays sharp. Above 1 costs much more.",
		       @[@"Off", @"1/2", @"2/3", @"3/4", @"5/6", @"5/4", @"3/2", @"7/4", @"2/1", @"5/2"], Numbers(0, 9)),
		Toggle(kXml, @"Lighting_FogVolumes", @"Volumetric Light Fog", @"The glow around lamps and headlights in fog and at night."),
		Toggle(kXml, @"Shadow_ParticleShadows", @"Particle Shadows", @"Smoke and dust cast shadows."),
		Toggle(kXml, @"Shadow_DisableScreenSizeCheck", @"Shadows of Small Objects", @"Small and distant objects cast shadows too."),
		Toggle(kXml, @"Reflection_MipBlur", @"Reflection Blur", @"Blurs rough reflections, as the game draws them."),
		Slider(@"PedLodBias", @"Pedestrian Detail Distance", @"How far away people keep their detailed models.", 0.0f),
		Slider(@"VehicleLodBias", @"Vehicle Detail Distance", @"How far away vehicles keep their detailed models.", 0.0f),
	];
	NSArray<MPLSetting *> *performance = @[
		FrameLimiterRow(),
		// 2026-11-18 (game.cpp MacportAutoFrameLimit; NATIVE_METAL.md "The automatic frame limit"): unset, the game's default:
		// on on iPhone and iPad, off on the Mac (the kIni load below shows the same)
		Toggle(kIni, @"autofps", @"Lower FPS When Hot", @"When the device gets hot and can't keep up with the Frame Limiter, the game "
		       @"switches to 40 FPS (30 on a 60 Hz screen or in Low Power Mode), which stays smooth, and goes back up once it has "
		       @"cooled down. The FPS counter shows \"hot: 40\" meanwhile."),
		Choice(kXml, @"VSync", @"VSync", @"Off leaves the pace to the Frame Limiter. On caps the game at 60 FPS, Half at 30 FPS, whatever the Frame Limiter says.",
		       @[@"Off", @"On", @"Half"], @[@"0", @"1", @"2"]),
#if TARGET_OS_IPHONE
		Choice(kCmd, @"lowmem", @"Low-Memory Profile", @"Smaller memory budgets for 4 GB devices; 2 GB is stricter still. Auto turns it on at 4.5 GB of RAM or less, and 2 GB at 2.5 GB or less.",
		       @[@"Auto", @"On", @"2 GB", @"Off"], @[@"auto", @"on", @"2gb", @"off"]),
		Choice(kCmd, @"memrestrict", @"Texture Cache", @"Memory for the textures in use. More means less pop-in, but iOS ends the game at its memory limit.",
#else
		Choice(kCmd, @"memrestrict", @"Texture Cache", @"Memory for the textures in use. More means less pop-in and more of the Mac's memory in use.",
#endif
		       @[@"Auto", @"320 MB", @"400 MB", @"600 MB", @"850 MB", @"1000 MB", @"1300 MB", @"1600 MB"], @[@"", @"320", @"400", @"600", @"850", @"1000", @"1300", @"1600"]),
		Choice(kCmd, @"streaming", @"Streaming Memory", @"Room for the world loading in around you. Full is the game's own (gameconfig.xml).",
		       @[@"Auto", @"Low", @"Medium", @"High", @"Very High", @"Full"], @[@"", @"300/96", @"400/128", @"600/160", @"800/200", @"1000/252"]),
		Choice(kCmd, @"population", @"Population", @"People and traffic, below the menu's lowest Population Density.",
		       @[@"Game Default", @"Sparse", @"Light", @"Busy"], @[@"", @"0.3", @"0.5", @"0.7"]),
		Choice(kCmd, @"lod", @"Detail Distance", @"How far away models keep their detailed versions.",
		       @[@"Auto", @"0.4", @"0.5", @"0.7", @"1.0"], @[@"", @"0.4", @"0.5", @"0.7", @"1.0"]),
		// 2026-11-17 (the user: "add an option to log the later debugs ... toggle on/off"): compat_DetailedLog
		Toggle(kIni, @"debuglog", @"Detailed Logging", @"Adds frame statistics, stack dumps of stalls and the game's own messages to the log, to track down a problem. Costs some speed."),
	];
#if TARGET_OS_IPHONE
	NSArray<MPLSetting *> *hud = @[
		Choice(kApp, @"touchLookSensitivity", @"Touch Look Sensitivity", @"How far the camera turns as your finger moves. It follows the zoom, so aiming stays precise.",
		       @[@"0.5×", @"0.75×", @"1×", @"1.25×", @"1.5×", @"2×", @"2.5×"], @[@"0.5", @"0.75", @"1", @"1.25", @"1.5", @"2", @"2.5"]),
		Choice(kApp, @"vehicleSteering", @"Vehicle Steering", @"Cars, bikes and bicycles: steer with the floating stick, or with ◀ ▶ buttons where the stick was. Edit controls in the pause menu switches it too.",
		       @[@"Stick", @"Arrows"], @[@"0", @"1"]),
		// 2026-11-09 (the user's list: "gyroscope support while driving (toggle on/off)"): touchpad.mm GyroSteering
		Toggle(kApp, @"gyroSteering", @"Gyroscope Steering", @"Turn the device like a steering wheel to steer cars, bikes and boats. A thumb on the stick or ◀ ▶ takes over. Edit controls in the pause menu switches it too."),
		// batch 157 (a tester: "toggle sprinting with a single tap, or automatically sprint when pushing the movement joystick
		// forward"): touchpad.mm SprintMode
		Choice(kApp, @"touchSprintMode", @"Sprint", @"Hold: sprint while Sprint is held, as before (taps run faster). Tap to Toggle: a tap keeps sprinting until the next tap or a vehicle. Auto: the stick pushed all the way sprints.",
		       @[@"Hold", @"Tap to Toggle", @"Auto"], @[@"0", @"1", @"2"]),
		// 2026-11-07 (the user's list: "static joystick toggle"): touchpad.mm StaticStick
		Toggle(kApp, @"staticJoystick", @"Static Joystick", @"The stick for walking and steering stays in one place, its ring always shown; a thumb anywhere near it moves it. Off: it appears where your thumb lands and hides when you let go."),
		// 2026-11-01 (the user's list: "put a finger down (hold) on the screen to look in front (R3 functionality without a touch button)")
		Choice(kApp, @"holdToLook", @"Hold to Look Behind", @"A finger held still on the camera side for a moment does R3: the camera looks behind until you lift it. Moving the finger first turns the camera as before.",
		       @[@"On Foot and in Vehicles", @"Also While Aiming", @"Off"], @[@"0", @"1", @"2"]),
		Choice(kApp, @"touchOpacity", @"Touch Controls Opacity", @"How much the buttons and sticks show over the game. A pressed button shows fully. Edit controls in the pause menu has it too.",
		       @[@"20%", @"35%", @"50%", @"65%", @"80%", @"100%"], @[@"0.2", @"0.35", @"0.5", @"0.65", @"0.8", @"1"]),
		// 2026-11-10 (a tester's list): touchpad.mm HideTags
		Toggle(kApp, @"touchHideTags", @"Hide Touch Button Labels", @"Buttons show only their icons: no names and no controller keys. Buttons the game asks for at that moment keep its words."),
		// 2026-11-05 (a tester's suggestion: a finger resting on Shoot moved the crosshair; touchpad.mm FireSlideAims)
		Toggle(kApp, @"fireSlideAims", @"Aim by Sliding Shoot", @"A finger on Shoot or Attack that slides turns the camera too. Off: Shoot only fires, and the camera side of the screen turns the camera as before."),
		Toggle(kIni, @"fpscounter", @"FPS Counter", @"Frame rate, memory, temperature and power in the top-right corner."),
		Toggle(kCmd, @"minimap", @"Minimap Top Left", @"Moves the minimap up, where the thumbs don't cover it."),
		// 2026-11-02 evening (game batch 122): no Cutscene Black Bars and Cutscene Depth of Field rows: both are off always
		Choice(kIni, @"fpsaimfov", @"First Person Aim FOV", @"Field of view while aiming in first person, like the slider in Settings > Camera.", Numbers(0, 10), Numbers(0, 10)),
		Toggle(kApp, @"metalhud", @"Metal Performance HUD", @"Apple's overlay with GPU time, frame interval and memory, for this session."),
	];
	// 2026-10-22: the device upright (user32_uikit.mm, hudpanel.mm); iPads too since the evening. 2026-10-23: two
	// styles, Full Screen (the game upright over the whole screen, game batch 76) and Dual Screen (the strip and panel;
	// the old switch's on is 1, so it stays that)
	hud = [@[Choice(kApp, @"verticalMode", @"Vertical Mode",
	                [NSString stringWithFormat:@"Hold the %@ upright. Full Screen: the game fills the screen, its menus in a 16:9 band across the middle, the minimap top left and the touch controls over the lower part. "
	                 @"Dual Screen: the game in a 16:9 strip at the top, the minimap enlarged and a panel with health, armour, the special ability, the weapon, the clock and the wanted stars under it, the touch controls below.", IsPad() ? @"iPad" : @"phone"],
	                @[@"Off", @"Full Screen", @"Dual Screen"], @[@"0", @"2", @"1"])]
	       arrayByAddingObjectsFromArray:hud];
	// 2026-11-05 (the user's list: "haptic feedback in general without a controller"): the phone's own vibration plays
	// the game's rumble while no controller is connected (macpad.mm); an iPad has no Taptic Engine for it
	if (!IsPad())
		hud = [hud arrayByAddingObject:Choice(kApp, @"phoneVibration", @"Vibration Without a Controller",
			@"The phone vibrates with the game's rumble (shots, hits, crashes, rough ground) while no controller is connected. A controller always rumbles. The game's own Vibration setting (Settings > Controls) turns both off.",
			@[@"Off", @"Light", @"Medium", @"Strong"], @[@"0", @"0.5", @"0.75", @"1"])];
#else
	NSArray<MPLSetting *> *hud = @[
		Toggle(kIni, @"fpscounter", @"FPS Counter", @"Frame rate, memory, temperature and power in the top-right corner."),
		Choice(kIni, @"fpsaimfov", @"First Person Aim FOV", @"Field of view while aiming in first person, like the slider in Settings > Camera.", Numbers(0, 10), Numbers(0, 10)),
		Toggle(kApp, @"metalhud", @"Metal Performance HUD", @"Apple's overlay with GPU time, frame interval and memory, for this session."),
	];
#endif
	// 2026-10-25: the audio session (user32_uikit.mm SetAudioCategory) and Self Radio's tracks (rows of their own, reloadRows)
#if TARGET_OS_IPHONE
	NSArray<MPLSetting *> *audio = @[
		Choice(kApp, @"otherAppsAudio", @"Music From Other Apps", @"Play Along: Spotify, Apple Music and podcasts play over the game (its radio can go off in Audio settings). Stop It: they stop.",
		       @[@"Play Along", @"Stop It"], @[@"0", @"1"]),
	];
	// 2026-10-29: no Launcher page any more. Its Show Launcher at Start row went (the user:
	// "when a player toggles it off, it cannot be turned back on really"): the launcher opens at every start
#else
	NSArray<MPLSetting *> *audio = @[];	// the Mac's music plays along anyway; Self Radio's rows are the page's own
#endif
	self.categories = @[
		@{@"title": @"Display", @"detail": @"Resolution, upscaling and anti-aliasing.", @"items": display},
		@{@"title": @"Graphics", @"detail": @"The pause menu's Graphics page (its display rows are under Display).", @"items": graphics},
		@{@"title": @"Advanced Graphics", @"detail": @"The pause menu's Advanced Graphics page.", @"items": advanced},
		@{@"title": @"Performance", @"detail": @"Frame rate and the memory budgets the menu doesn't show.", @"items": performance},
#if TARGET_OS_IPHONE
		@{@"title": @"HUD & Controls", @"detail": @"What's on screen, and how the touch controls feel.", @"items": hud},
		@{@"title": @"Audio", @"detail": @"Other apps' music, and your own for Self Radio.", @"items": audio},
#else
		@{@"title": @"HUD", @"detail": @"What's on screen.", @"items": hud},
		@{@"title": @"Audio", @"detail": @"Your own music for Self Radio.", @"items": audio},
#endif
		// 2026-10-31: the community server (rows of its own, reloadRows); before Language, which stays last
		@{@"title": @"GTA Online", @"detail": @"Sessions with other players: your group's own server.", @"items": @[]},
		// 2026-11-06: GTA VI's install, folder, start save and its HUD's switches (rows of its own, reloadRows); only while GTA VI
		// is shown, as GTA Online's only while it isn't
		@{@"title": @"GTA VI", @"detail": @"Its install, its folder and its HUD's own settings.", @"items": @[]},
		// 2026-10-31: the launcher's, the trainer's and the character creator's language (rows of its own, reloadRows)
		@{@"title": @"Language", @"detail": @"The launcher's, the trainer's and the character creator's text.", @"items": @[]},
	];
	NSMutableArray *all = [NSMutableArray array];
	NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
	for (NSDictionary *c in self.categories)
		for (MPLSetting *s in c[@"items"]) { [all addObject:s]; byKey[s.key] = s; }
	self.all = all;
	self.byKey = byKey;
	// what the game lowers at start (main.cpp, batch 69): this device's caps
	int cache, streamingVirtual, streamingPhysical;
	if (compat_MemoryCaps(&cache, &streamingVirtual, &streamingPhysical) && cache < 1600)
	{
		self[@"memrestrict"].detail = [self[@"memrestrict"].detail stringByAppendingFormat:@" iOS gives the game %@ here: above %d MB, the game lowers it when it starts.", LimitText(), cache];
		self[@"streaming"].detail = [self[@"streaming"].detail stringByAppendingFormat:@" Here the game keeps it to %d + %d MB at most.", streamingVirtual, streamingPhysical];
	}
	self[@"memrestrict"].custom = @"%@ MB";
	self[@"population"].custom = @"Custom (%@)";
	self[@"metalfxFactor"].custom = @"%@×";
	self[@"drawdistance"].custom = @"%@ m";
	[self load];
	return self;
}
- (MPLSetting *)objectForKeyedSubscript:(NSString *)key { return self.byKey[key]; }

- (void)load
{
	NSArray<NSString *> *cmd = CmdTokens(ReadText(CmdPath()) ?: @"");
	NSDictionary<NSString *, NSString *> *ini = IniRead();
	NSString *xml = ReadText(XmlPath());
	NSData *profile = [NSData dataWithContentsOfFile:ProfilePath()];
	NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
	self.hasXml = xml != nil;
	self.hasProfile = profile != nil;
	for (MPLSetting *s in self.all)
	{
		NSString *v = nil;
		s.available = YES;
		switch (s.store)
		{
		case kXml:
			if ([s.key isEqualToString:@"res"])
			{
				NSString *w = XmlGet(xml, @"ScreenWidth"), *h = XmlGet(xml, @"ScreenHeight");
				v = w && h ? [NSString stringWithFormat:@"%@x%@", w, h] : nil;
				if (v && [s find:v] < 0) s.custom = [NSString stringWithFormat:@"%@ × %@", w, h];
			}
			else
			{
				v = XmlGet(xml, s.key);
				// 2026-11-13: Texture Quality Low is Normal plus macport.ini's texturelow=1
				if (v && [s.key isEqualToString:@"TextureQuality"] && SameValue(v, @"0") && [ini[@"texturelow"] isEqualToString:@"1"])
					v = @"low";
				// the landscape Aspect Ratio waits aside while a Vertical Mode is on (ApplyVerticalShape)
				if (v && [s.key isEqualToString:@"AspectRatio"] && VerticalStyle() != 0 && [defaults stringForKey:@"landscapeAspectRatio"])
					v = [defaults stringForKey:@"landscapeAspectRatio"];
			}
			s.available = v != nil;
			break;
		case kProfile:
			s.available = profile != nil;
			v = profile ? (ProfileGet(profile, s.profileId) ?: @"0") : nil;
			break;
		case kIni:
			v = ini[s.key];
			// not set in the menu yet: what the game falls back on
			if (!v && [s.key isEqualToString:@"metalfx"]) v = CmdHas(cmd, @"-metalfx") || CmdHas(cmd, @"-metalfx=") ? @"1" : @"0";
			if (!v && [s.key isEqualToString:@"upscaler"]) v = UpscalerDefault();	// 2026-11-18: the sharpening on an iPhone
			if (!v && [s.key isEqualToString:@"autofps"]) v = TARGET_OS_IPHONE ? @"1" : @"0";	// 2026-11-18: Lower FPS When Hot
			if (!v && [s.key isEqualToString:@"fpscounter"]) v = CmdHas(cmd, @"-fpsCounter") ? @"1" : @"0";
			if (!v && [s.key isEqualToString:@"taa"]) v = CmdHas(cmd, @"-taa") ? @"1" : @"0";
			if (!v && [s.key isEqualToString:@"drawdistance"]) v = CmdValue(cmd, @"-drawDistance") ?: @"0";
			if (!v && [s.key isEqualToString:@"fpsaimfov"]) v = @"5";
			// 2026-11-17: the Renderer row stands for dxmt=1 / metal4=1 (RendererChoice), as this device runs them
			if ([s.key isEqualToString:@"renderer"]) v = RendererFromIni(ini);
			break;
		case kCmd:
			if ([s.key isEqualToString:@"lowmem"])
				v = CmdHas(cmd, @"-twoGBProfile") ? @"2gb" : CmdHas(cmd, @"-lowMemoryProfile") ? @"on" : CmdHas(cmd, @"-noLowMemoryProfile") ? @"off" : @"auto";
			else if ([s.key isEqualToString:@"memrestrict"]) v = CmdValue(cmd, @"-memrestrict") ?: @"";
			else if ([s.key isEqualToString:@"streaming"])
			{
				NSString *virt = CmdValue(cmd, @"-streamingVirtualMB"), *phys = CmdValue(cmd, @"-streamingPhysicalMB");
				v = virt || phys ? [NSString stringWithFormat:@"%@/%@", virt ?: @"?", phys ?: @"?"] : @"";
				s.custom = [NSString stringWithFormat:@"%@ + %@ MB", virt ?: @"?", phys ?: @"?"];
			}
			else if ([s.key isEqualToString:@"population"]) v = CmdValue(cmd, @"-minPeds") ?: @"";
			else if ([s.key isEqualToString:@"lod"]) v = CmdValue(cmd, @"-lodRootScale") ?: @"";
			else if ([s.key isEqualToString:@"minimap"]) v = CmdHas(cmd, @"-minimapTopLeft") ? @"1" : @"0";
			else if ([s.key isEqualToString:@"metalfxFactor"]) v = CmdValue(cmd, @"-metalfx") ?: @"2";
			break;
		case kApp:
			if (id stored = [defaults objectForKey:s.key]) v = [NSString stringWithFormat:@"%@", stored];	// "1"/"0", or a number
			else if ([s.key isEqualToString:@"phoneVibration"]) v = @"0.75";	// 2026-11-05: Medium, as macpad.mm takes it unset
			else v = [s.key isEqualToString:@"metalhud"] || [s.key isEqualToString:@"vehicleSteering"] || [s.key isEqualToString:@"verticalMode"]
			         || [s.key isEqualToString:@"otherAppsAudio"] || [s.key isEqualToString:@"staticJoystick"] || [s.key isEqualToString:@"gyroSteering"]
			         || [s.key isEqualToString:@"touchHideTags"]	// 2026-11-10: shown as On while the touch code, reading no value, kept the names
			         || [s.key isEqualToString:@"touchSprintMode"]	// batch 157: Hold
			         ? @"0" : @"1";	// sensitivity 1×; MetalHUD, arrow steering and the vertical mode off; others' audio plays along
			break;
		}
		[s load:v];
	}
}

- (BOOL)anyDirty
{
	for (MPLSetting *s in self.all) if (s.dirty) return YES;
	return NO;
}
- (void)revert { for (MPLSetting *s in self.all) if (s.saved >= 0) s.index = s.saved; }

// ---- graphics settings for others (2026-10-25, the user's list): the Display, Graphics, Advanced Graphics and
// Performance pages as a small JSON file or text, and back. An import only moves the rows (UNDO CHANGES takes it back);
// Play writes them as any change. Values this device doesn't have (a resolution, a custom budget) are left as they are.
static NSArray<NSString *> *GraphicsPages() { return @[@"Display", @"Graphics", @"Advanced Graphics", @"Performance"]; }
static NSString *const kGraphicsFormat = @"gtav-graphics-settings";
- (NSArray<MPLSetting *> *)graphicsSettings
{
	NSMutableArray<MPLSetting *> *out = [NSMutableArray array];
	for (NSDictionary *c in self.categories)
		if ([GraphicsPages() containsObject:c[@"title"]]) [out addObjectsFromArray:c[@"items"]];
	return out;
}
- (NSData *)graphicsExport
{
	NSMutableDictionary *values = [NSMutableDictionary dictionary], *readable = [NSMutableDictionary dictionary];
	for (MPLSetting *s in self.graphicsSettings)
	{
		if (!s.available) continue;
		values[s.key] = s.value;	// what the rows show now, changed or not
		readable[s.title] = s.label;
	}
	NSDictionary *doc = @{
		@"format": kGraphicsFormat, @"version": @1,
		@"from": [NSString stringWithFormat:@"%@ (%@, %d GB)", DeviceName(), ChipName(), RamGB()], @"ramGB": @(RamGB()),
		@"settings": values, @"readable": readable,
	};
	return [NSJSONSerialization dataWithJSONObject:doc options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
}
// nil and *summary on success (some rows may be left out, said in it), else the reason it wasn't imported
- (NSString *)graphicsImport:(NSData *)data summary:(NSString **)summary
{
	id doc = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
	if (![doc isKindOfClass:NSDictionary.class] || ![doc[@"format"] isEqual:kGraphicsFormat] || ![doc[@"settings"] isKindOfClass:NSDictionary.class])
		return @"That isn't a GTA V graphics settings file (the launcher's Settings › Import / Export › Export makes them).";
	NSDictionary *values = doc[@"settings"];
	NSUInteger moved = 0, same = 0;
	NSMutableArray<NSString *> *left = [NSMutableArray array];
	for (MPLSetting *s in self.graphicsSettings)
	{
		id v = values[s.key];
		if (!v) continue;
		NSString *value = [NSString stringWithFormat:@"%@", v];
		const NSInteger i = [s find:value];
		if (!s.available || s.locked || i < 0) { [left addObject:s.title]; continue; }
		if (i == s.index) { same++; continue; }
		s.index = i;
		moved++;
	}
	if (!moved && !same) return @"None of its settings fit this device.";
	NSMutableString *text = [NSMutableString stringWithFormat:@"%lu changed, %lu already the same", (unsigned long)moved, (unsigned long)same];
	if (left.count) [text appendFormat:@"; kept yours for %@ (not available here)", [left componentsJoinedByString:@", "]];
	[text appendString:@". Press Play to use them, or UNDO CHANGES."];
	NSNumber *ram = [doc[@"ramGB"] isKindOfClass:NSNumber.class] ? doc[@"ramGB"] : nil;
	if (ram && ram.intValue > RamGB())
		[text appendFormat:@" They're from a %d GB device (this one has %d GB): if the game closes, lower Texture Quality or the Performance budgets.", ram.intValue, RamGB()];
	NSString *from = [doc[@"from"] isKindOfClass:NSString.class] ? doc[@"from"] : nil;
	if (summary) *summary = from.length ? [NSString stringWithFormat:@"From %@: %@", from, text] : text;
	return nil;
}

// Writes what changed; returns the files it couldn't write, or nil
- (NSString *)saveWithBenchmark:(BOOL)benchmark
{
	NSMutableArray<NSString *> *failed = [NSMutableArray array];
	NSMutableArray<MPLSetting *> *xmlDirty = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSString *> *ini = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *owned = [NSMutableArray array], *add = [NSMutableArray array];
	for (MPLSetting *s in self.all)
	{
		if (!s.dirty) continue;
		switch (s.store)
		{
		case kXml: [xmlDirty addObject:s]; break;
		case kIni:
			if ([s.key isEqualToString:@"renderer"])
			{	// (2026-11-17) the keys the game reads, one of them on at most
				ini[@"dxmt"] = [s.value isEqualToString:@"dxmt"] ? @"1" : @"0";
				ini[@"metal4"] = [s.value isEqualToString:@"metal4"] ? @"1" : @"0";
			}
			else
				ini[s.key] = s.value;
			break;
		case kCmd: [owned addObjectsFromArray:CmdOwned(s.key)]; [add addObjectsFromArray:CmdOptions(s.key, s.value)]; break;
		case kApp:
			if (s.toggle) [NSUserDefaults.standardUserDefaults setBool:[s.value isEqualToString:@"1"] forKey:s.key];
			else if ([s.key isEqualToString:@"verticalMode"] || [s.key isEqualToString:@"otherAppsAudio"])
				[NSUserDefaults.standardUserDefaults setInteger:s.value.integerValue forKey:s.key];
			else [NSUserDefaults.standardUserDefaults setFloat:s.value.floatValue forKey:s.key];	// touchpad.mm reads it
			break;
		case kProfile:
		{
			NSData *profile = [NSData dataWithContentsOfFile:ProfilePath()];
			if (profile && !WriteData(ProfilePath(), ProfileSet(profile, s.profileId, (int32_t)s.value.intValue)))
				[failed addObject:@"pc_settings.bin"];
			break;
		}
		}
	}
	// -metalfx=N with no macport.ini line would also switch MetalFX on: pin the switch down with the factor
	if (self[@"metalfxFactor"].dirty) ini[@"metalfx"] = self[@"metalfx"].value;
	if (xmlDirty.count)
	{
		NSString *xml = ReadText(XmlPath());
		for (MPLSetting *s in xml ? xmlDirty : @[])
		{
			if ([s.key isEqualToString:@"res"])
			{
				NSArray<NSString *> *wh = [s.value componentsSeparatedByString:@"x"];
				if (wh.count == 2) xml = XmlSet(XmlSet(xml, @"ScreenWidth", wh[0]), @"ScreenHeight", wh[1]);
			}
			else if ([s.key isEqualToString:@"AspectRatio"] && VerticalStyle() != 0 && [NSUserDefaults.standardUserDefaults stringForKey:@"landscapeAspectRatio"])
				[NSUserDefaults.standardUserDefaults setObject:s.value forKey:@"landscapeAspectRatio"];	// in settings.xml again when the mode is off
			else if ([s.key isEqualToString:@"TextureQuality"])	// 2026-11-13 (game batch 156): Low = Normal + texturelow=1
			{
				const bool low = [s.value isEqualToString:@"low"];
				xml = XmlSet(xml, s.key, low ? @"0" : s.value);
				ini[@"texturelow"] = low ? @"1" : @"0";
			}
			else
			{
				xml = XmlSet(xml, s.key, s.value);
				for (NSString *k in s.alsoKeys) xml = XmlSet(xml, k, s.value);
			}
		}
		if (xml && !WriteText(XmlPath(), xml)) [failed addObject:@"settings.xml"];
	}
	if (ini.count && !IniWrite(ini)) [failed addObject:@"macport.ini"];
	compat_DetailedLogReset();	// (2026-11-17) the Detailed Logging row applies to this start
	if (benchmark)
	{
		[owned addObjectsFromArray:@[@"-benchmark", @"-benchmarkIterations="]];
		[add addObjectsFromArray:@[@"-benchmark", @"-benchmarkIterations=1"]];
	}
	if (owned.count && !WriteText(CmdPath(), CmdRewrite(ReadText(CmdPath()) ?: @"", owned, add))) [failed addObject:@"commandline.txt"];
	if (benchmark) [NSData.data writeToFile:BenchmarkMark() atomically:YES];
	for (MPLSetting *s in self.all) s.saved = s.index;
	return failed.count ? [failed componentsJoinedByString:@", "] : nil;
}
@end

static NSString *ThermalName()
{
	switch (NSProcessInfo.processInfo.thermalState)
	{
	case NSProcessInfoThermalStateNominal: return @"Nominal";
	case NSProcessInfoThermalStateFair: return @"Fair";
	case NSProcessInfoThermalStateSerious: return @"Serious";
	default: return @"Critical";
	}
}
static NSString *ByteText(unsigned long long b)
{
	return b >= (1ull << 30) ? [NSString stringWithFormat:@"%.1f GB", b / 1073741824.0] : [NSString stringWithFormat:@"%llu MB", b >> 20];
}

// The October 18 patch (2026-10-31, the user: "add a october 18 patch check. if they dont have it write a message, like
// all the other warning messages that its not installed and what will happen if they dont install it. no direct links,
// just tell the user to reach out to the official channel where he got the game install from"): datapatch.cpp reads the
// five scripts of update2.rpf the data conversion left encrypted; the scan's notice and the DATA page say it. On the scan's
// thread; 1 installed, 0 not, -1 can't tell (no warning then)
static int CheckOct18Patch()
{
	std::vector<std::string> broken;
	const int r = compat::CheckOct18Fix(compat::DataDir(), &broken);
	std::string names;
	for (const std::string &b : broken) names += (names.empty() ? "" : ", ") + b;
	fprintf(stderr, "[launcher] October 18 patch: %s%s\n", r > 0 ? "installed" : r == 0 ? "NOT installed, still encrypted: " : "can't tell (no update2.rpf with those scripts)",
	        names.c_str());
	return r;
}
static NSString *Oct18Warning()
{
	return @"The October 18 patch isn't installed. Without it the game crashes near the Paleto Bay barber shop (a random event there), when Trevor's mission "
	       @"Friends Reunited starts and at Tonya's towing jobs, so the story can't go past Trevor's first missions. Reach out to the official channel you "
	       @"got the game install from for the October 18 patch.";
}

// ---------------------------------------------------------------- presets (the cards on GAMES)
// Tailored to the device (2026-10-23, the user's request; by RAM alone since 2026-10-16): each card's values come from
// two things the device has.
// - Its GPU class (GpuClass): how much the GPU draws in a frame decides the resolution, the upscaling and the effects.
//   A card has a row per class, made from the rows tuned for each RAM tier before: the 4 GB rows were made for the A14
//   and the 4-core A15, the 6 GB ones on the 13 Pro (A15, 5-core GPU), the 8 GB ones for the A17 Pro and A18, the 12 GB
//   ones for the A19 Pro, so on such a device a card is what it was. The A13 gets a lighter row than the A14, the 4-core
//   A15 one between the A14's and the 5-core A15's, M3 and later iPads a heavier one than the M1 and M2.
// - Its memory tier (RamTier: the RAM, and since 2026-10-21 what iOS lets the game use): the tier's budgets
//   (TierBudgets) go into every card, and its caps (TierCaps) keep what costs memory inside what was measured: the
//   resolution, MetalFX, the draw and detail distances, the population and the shadow maps.
// What costs memory, from the game's own estimate (SettingsDefaults.cpp) and the phone's logs: textures and the texture
// cache, streaming, Detail Distance, Draw Distance, population, MetalFX (~100 MB), the resolution (~100 bytes a pixel of
// render targets) and Temporal AA (~20 MB at 540p). Shadows (Normal 4 MB, High 16 MB, Very High 64 MB), reflections,
// water, SSAO, particles, grass, shaders and AF cost GPU time but next to no memory, so those follow the GPU class.
// - 4 GB (iPhone 11, 12, 13, 13 mini, SE 3; iPad 9, 10, Air 4): iOS ends the game at ~2.2-2.3 GB. The low-memory
//   profile's budgets (main.cpp) peaked at 1.91 GB in a 4-minute drive on the 13 Pro (-lowMemoryProfile, 960x540 at
//   3/4, High shaders, 2026-10-15), so no card goes past 960x540 or has MetalFX. Quality adds ~60 MB on that.
// - 6 GB (12 Pro, 13 Pro, 14, 15; iPad A16, mini 6): the 13 Pro's own budgets (High textures, 850 MB cache, 600 + 160 MB
//   streaming) come to ~2.35 GB in world (limit ~4.1 GB).
// - 8 GB (15 Pro, 16, 16e, 17; M1-M3 iPads, mini A17 Pro) and 12 GB or more (17 Pro, Air; 16 GB iPad Pros): Very High
//   textures with a cache 1.5x High's (Rockstar's own Very High/High ratio is 1600/1100), and on 12 GB the game's own
//   streaming buffers. The 12 GB Quality card's Ultra rows were drawn right by DXMT on the Mac (M1, 960x540: 121 fps
//   uncapped, 2.83 GB footprint with the Mac's larger data, 2026-10-16).
// Every card is DirectX 11, the default since 2026-10-21 (the user's choice, after DirectX 10's marker walls: fixed in
// game batch 69). Not run on most of these devices: the 13 Pro is the one the rows were checked on.
enum GpuClass { kGpuA13, kGpuA14, kGpuA15Lite, kGpuA15, kGpuA17, kGpuA19, kGpuM3, kGpuClasses };
static NSString *GpuClassName(int c)
{
	static NSString *const names[kGpuClasses] = { @"A13", @"A14", @"A15 (4-core GPU)", @"A15 / A16", @"A17 Pro / A18",
	                                             @"A19 / M1 / M2", @"M3 or later" };
	return names[MAX(0, MIN(kGpuClasses - 1, c))];
}
// The class: by model where the chip's GPU differs within a name (the 4-core A15 of the 13, 13 mini and SE 3; the 16e's
// 4-core A18), else by the chip in the GPU's name; models newer than the tables land by chip number
static int GpuClassFor(NSString *machine, NSString *chip)
{
	static NSDictionary<NSString *, NSNumber *> *byModel = @{
		@"iPhone14,4": @(kGpuA15Lite), @"iPhone14,5": @(kGpuA15Lite), @"iPhone14,6": @(kGpuA15Lite),
		@"iPhone17,5": @(kGpuA15),	// iPhone 16e: an A18 with a 4-core GPU, about the 5-core A15's
	};
	if (NSNumber *c = byModel[machine]) return c.intValue;
	int n = 0;
	if ([chip hasPrefix:@"M"] && sscanf(chip.UTF8String + 1, "%d", &n) == 1) return n >= 3 ? kGpuM3 : kGpuA19;
	if ([chip hasPrefix:@"A"] && sscanf(chip.UTF8String + 1, "%d", &n) == 1)
		return n <= 13 ? kGpuA13 : n == 14 ? kGpuA14 : n <= 16 ? kGpuA15 : n <= 18 ? kGpuA17 : n <= 19 ? kGpuA19 : kGpuM3;
	return kGpuA15;	// unknown: the middle, the class the cards were made on
}
static int GpuClass() { static int c = GpuClassFor(MachineId(), ChipName()); return c; }
// MetalFX's spatial scaler on this GPU (iOS 16+); no MetalFX in a card without it
static bool MetalFXSupported()
{
	static bool ok = ^bool {
#if !TARGET_OS_IPHONE
		dlopen("/System/Library/Frameworks/MetalFX.framework/MetalFX", RTLD_LAZY);	// the launcher runs before DXMT loads it
#endif
		Class desc = NSClassFromString(@"MTLFXSpatialScalerDescriptor");
		SEL sel = NSSelectorFromString(@"supportsDevice:");
		if (!desc || ![desc respondsToSelector:sel]) return false;
		BOOL (*supports)(id, SEL, id<MTLDevice>) = (BOOL (*)(id, SEL, id<MTLDevice>))[desc methodForSelector:sel];
		return supports(desc, sel, MTLCreateSystemDefaultDevice());
	}();
	return ok;
}

static NSDictionary<NSString *, NSString *> *TierBudgets(int tier)
{
	int cache, streamingVirtual, streamingPhysical;
	compat_TierBudgets(tier, &cache, &streamingVirtual, &streamingPhysical);
	return @{@"TextureQuality": tier <= 2 ? @"low" : tier <= 4 ? @"0" : tier == 6 ? @"1" : @"2", @"DX_Version": @"2",
	         @"memrestrict": [NSString stringWithFormat:@"%d", cache],
	         @"streaming": [NSString stringWithFormat:@"%d/%d", streamingVirtual, streamingPhysical]};
}
// What a tier lets a card have of what costs memory (the measured configs above): pixels of the frame, MetalFX, Draw
// Distance (m, 0 = full), Detail Distance, the busiest population (0.3 / 0.5 / 0.7, 1 = the game's own) and the shadows
struct TierCap { int pixels; bool metalfx; int draw; float lod; float population; int shadows; };
static TierCap TierCaps(int tier)
{
	switch (tier)
	{
	case 2: return { 854 * 480, false, 400, 0.3f, 0.2f, 1 };	// the 2 GB profile (2026-11-12)
	case 4: return { 960 * 540, false, 600, 0.5f, 0.3f, 2 };
	case 6: return { 1280 * 720, true, 3000, 0.7f, 0.5f, 2 };
	case 8: return { 1600 * 900, true, 0, 1.0f, 0.7f, 3 };
	default: return { 1 << 30, true, 0, 1.0f, 1.0f, 3 };
	}
}
// A card's row for the GPU class, inside the tier's caps (`notes` collects what the caps changed, for the toast)
static NSDictionary<NSString *, NSString *> *Capped(NSDictionary<NSString *, NSString *> *row, int tier, NSMutableArray<NSString *> *notes)
{
	const TierCap cap = TierCaps(tier);
	NSMutableDictionary<NSString *, NSString *> *v = [row mutableCopy];
	int w = 0, h = 0;
	if (sscanf(v[@"res"].UTF8String, "%dx%d", &w, &h) == 2 && w * h > cap.pixels)
	{
		static const int sizes[][2] = { {1920,1080}, {1600,900}, {1280,720}, {1152,648}, {1024,576}, {960,540} };
		for (auto &z : sizes)
			if (z[0] * z[1] <= cap.pixels) { v[@"res"] = [NSString stringWithFormat:@"%dx%d", z[0], z[1]]; break; }
		[notes addObject:@"resolution"];
	}
	if ([v[@"metalfx"] isEqualToString:@"1"] && !(cap.metalfx && MetalFXSupported()))
	{
		v[@"metalfx"] = @"0";
		[v removeObjectForKey:@"metalfxFactor"];
		[notes addObject:@"MetalFX"];
	}
	const int draw = v[@"drawdistance"].intValue;
	if (cap.draw && (draw == 0 || draw > cap.draw)) { v[@"drawdistance"] = [NSString stringWithFormat:@"%d", cap.draw]; [notes addObject:@"draw distance"]; }
	if (v[@"lod"].length && v[@"lod"].floatValue > cap.lod + 1e-3f) { v[@"lod"] = [NSString stringWithFormat:@"%.1f", cap.lod]; [notes addObject:@"detail distance"]; }
	const float population = v[@"population"].length ? v[@"population"].floatValue : 1.0f;
	if (population > cap.population + 1e-3f) { v[@"population"] = cap.population >= 1 ? @"" : [NSString stringWithFormat:@"%.1f", cap.population]; [notes addObject:@"population"]; }
	if (v[@"ShadowQuality"].intValue > cap.shadows) { v[@"ShadowQuality"] = [NSString stringWithFormat:@"%d", cap.shadows]; [notes addObject:@"shadows"]; }
	return v;
}
// 2026-11-21 (the user, with the settings they tested on the iPhone 6s exported from Settings › Import / Export: "set this as the
// default settings and the only settings for any of the 2gb ram devices (under any of the presets). if a user wants to increase
// some stuff, he will be able to do it himself"): the 6s's set (A9, 2 GB, iOS 15: ~23 FPS at its lowest, 1.32 GB peak of the
// 1.45 GB iOS gives it), every card's on a 2 GB device (RamTier 2, Presets) and its first settings (ApplyTwoGBSettings; the game's
// first start writes the settings.xml part itself, SettingsManager.cpp MacportLowMemoryDefaults). Detailed Logging, on in the
// file from the 6s tests, stays off (the user: "Off by default"). Values as the rows keep them (graphicsExport's "settings").
static NSDictionary<NSString *, NSString *> *TwoGBValues()
{
	return @{
		// Display
		@"res": @"800x450", @"Windowed": @"0", @"AspectRatio": @"0", @"RefreshRate": @"60", @"OutputIndex": @"0", @"renderer": @"metal",
		@"metalfx": @"0", @"upscaler": @"2", @"metalfxFactor": @"2", @"FXAA_Enabled": @"false", @"taa": @"0", @"DX_Version": @"0",
		@"vidoverride": @"0", @"PauseOnFocusLoss": @"1",
		// Graphics
		@"CityDensity": @"0.000000", @"PedVarietyMultiplier": @"0.000000", @"LodScale": @"0.000000", @"TextureQuality": @"low",
		@"ShaderQuality": @"0", @"ShadowQuality": @"0", @"Shadow_SoftShadows": @"0", @"ReflectionQuality": @"0", @"ReflectionMSAA": @"0",
		@"WaterQuality": @"0", @"ParticleQuality": @"0", @"GrassQuality": @"0", @"SSAO": @"0", @"PostFX": @"0",
		@"MotionBlurStrength": @"0.000000", @"DoF": @"false", @"AnisotropicFiltering": @"0", @"Tessellation": @"0", @"drawdistance": @"250",
		// Advanced Graphics
		@"Shadow_LongShadows": @"false", @"UltraShadows_Enabled": @"false", @"HdStreamingInFlight": @"false", @"MaxLodScale": @"0.000000",
		@"Shadow_Distance": @"1.000000", @"SamplingMode": @"1", @"Lighting_FogVolumes": @"false", @"Shadow_ParticleShadows": @"false",
		@"Shadow_DisableScreenSizeCheck": @"false", @"Reflection_MipBlur": @"false", @"PedLodBias": @"0.000000", @"VehicleLodBias": @"0.000000",
		// Performance
		@"limit": @"1", @"autofps": @"1", @"VSync": @"0", @"lowmem": @"2gb", @"memrestrict": @"320", @"streaming": @"300/96",
		@"population": @"0.3", @"lod": @"0.4",
	};
}
static NSDictionary *Row(NSString *caption, NSDictionary<NSString *, NSString *> *values) { return @{@"caption": caption, @"values": values}; }
// A row from the shared values and the class's own
static NSDictionary *RowOf(NSString *caption, NSDictionary<NSString *, NSString *> *base, NSDictionary<NSString *, NSString *> *own)
{
	NSMutableDictionary *v = [base mutableCopy];
	[v addEntriesFromDictionary:own];
	return Row(caption, v);
}
static NSArray<NSDictionary *> *Presets()
{
	// everything at its lowest: what the lighter rows start from
	NSDictionary<NSString *, NSString *> *low = @{@"SamplingMode": @"0", @"metalfx": @"0", @"FXAA_Enabled": @"true", @"taa": @"0",
		@"ShaderQuality": @"0", @"ShadowQuality": @"0", @"Shadow_SoftShadows": @"0", @"ReflectionQuality": @"0", @"WaterQuality": @"0",
		@"ParticleQuality": @"0", @"GrassQuality": @"0", @"SSAO": @"0", @"PostFX": @"0"};
	NSArray<NSDictionary *> *presets = @[
		@{@"name": @"Battery Saver", @"art": @[@[@"launcher-card-trevor.jpg", @0.60, @0.40, @1.0]], @"fps": @"24", @"symbol": @"leaf.fill", @"colors": @[@0x0B2B3A, @0x1F6F6A], @"wide": @NO,
		  @"classes": @{
			@(kGpuA13): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"854x480", @"SamplingMode": @"3", @"AnisotropicFiltering": @"4", @"drawdistance": @"600", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA14): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"960x540", @"SamplingMode": @"3", @"AnisotropicFiltering": @"4", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA15Lite): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"960x540", @"SamplingMode": @"3", @"AnisotropicFiltering": @"4", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA15): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"AnisotropicFiltering": @"4", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA17): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"AnisotropicFiltering": @"8", @"drawdistance": @"1000", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA19): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"AnisotropicFiltering": @"8", @"drawdistance": @"1000", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuM3): RowOf(@"Battery Saver: runs cool", low, @{@"limit": @"1", @"res": @"1280x720", @"metalfx": @"1", @"metalfxFactor": @"2", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"})}},
		@{@"name": @"Balanced", @"art": @[@[@"launcher-card-driveby.jpg", @0.50, @0.50, @1.0]], @"fps": @"30", @"symbol": @"gauge.with.dots.needle.50percent", @"colors": @[@0x3A1035, @0xE0782E], @"wide": @YES, @"badge": @"RECOMMENDED",
		  @"classes": @{
			@(kGpuA13): RowOf(@"Balanced: 540p with shadows", low, @{@"limit": @"3", @"res": @"960x540", @"SamplingMode": @"4", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA14): RowOf(@"Balanced: 540p with shadows", low, @{@"limit": @"3", @"res": @"960x540", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"1000", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA15Lite): RowOf(@"Balanced: 540p, shadows and reflections", low, @{@"limit": @"3", @"res": @"960x540", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA15): RowOf(@"Balanced: High textures and shadows", low, @{@"limit": @"3", @"res": @"1152x648", @"SamplingMode": @"3", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"SSAO": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA17): RowOf(@"Balanced: 720p, Very High textures", low, @{@"limit": @"3", @"res": @"1280x720", @"metalfx": @"1", @"metalfxFactor": @"2", @"ShaderQuality": @"1", @"ShadowQuality": @"2",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"ParticleQuality": @"1", @"GrassQuality": @"1", @"SSAO": @"1", @"PostFX": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"3000", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA19): RowOf(@"Balanced: 720p, Very High detail", low, @{@"limit": @"3", @"res": @"1280x720", @"metalfx": @"1", @"metalfxFactor": @"2", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"2", @"ShadowQuality": @"2", @"Shadow_SoftShadows": @"2", @"ReflectionQuality": @"2", @"WaterQuality": @"2", @"ParticleQuality": @"1",
			        @"GrassQuality": @"1", @"SSAO": @"1", @"PostFX": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"5000", @"population": @"0.7", @"lod": @"1.0"}),
			@(kGpuM3): RowOf(@"Balanced: 900p, Very High", low, @{@"limit": @"3", @"res": @"1600x900", @"metalfx": @"1", @"metalfxFactor": @"1.5", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"2", @"ShadowQuality": @"3", @"Shadow_SoftShadows": @"2", @"ReflectionQuality": @"2", @"WaterQuality": @"2", @"ParticleQuality": @"2",
			        @"GrassQuality": @"2", @"SSAO": @"2", @"PostFX": @"2", @"AnisotropicFiltering": @"16", @"drawdistance": @"0", @"population": @"0.7", @"lod": @"1.0"})}},
		@{@"name": @"Performance", @"art": @[@[@"launcher-card-heist.jpg", @0.68, @0.42, @1.1], @[@"launcher-card-driveby.jpg", @0.27, @0.45, @1.15]], @"fps": @"60", @"symbol": @"bolt.fill", @"colors": @[@0x2A0606, @0xC2261B], @"wide": @NO,
		  @"classes": @{
			@(kGpuA13): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"854x480", @"SamplingMode": @"3", @"AnisotropicFiltering": @"4", @"drawdistance": @"600", @"population": @"0.3", @"lod": @"0.4"}),
			@(kGpuA14): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"960x540", @"SamplingMode": @"3", @"AnisotropicFiltering": @"8", @"drawdistance": @"600", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA15Lite): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"960x540", @"SamplingMode": @"4", @"AnisotropicFiltering": @"8", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA15): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"AnisotropicFiltering": @"8", @"drawdistance": @"1000", @"population": @"0.5", @"lod": @"0.5"}),
			@(kGpuA17): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"ReflectionQuality": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA19): RowOf(@"Performance: 60 FPS", low, @{@"limit": @"6", @"res": @"960x540", @"metalfx": @"1", @"metalfxFactor": @"2", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"ParticleQuality": @"1", @"SSAO": @"1", @"AnisotropicFiltering": @"16",
			        @"drawdistance": @"2000", @"population": @"0.7", @"lod": @"0.7"}),
			@(kGpuM3): RowOf(@"Performance: 60 FPS at 720p", low, @{@"limit": @"6", @"res": @"1280x720", @"metalfx": @"1", @"metalfxFactor": @"2", @"ShaderQuality": @"2", @"ShadowQuality": @"2",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"2", @"WaterQuality": @"1", @"ParticleQuality": @"1", @"GrassQuality": @"1", @"SSAO": @"1", @"PostFX": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"3000", @"population": @"0.7", @"lod": @"1.0"})}},
		@{@"name": @"Quality", @"art": @[@[@"launcher-card-michael.jpg", @0.63, @0.42, @1.0], @[@"launcher-card-trevor.jpg", @0.47, @0.42, @1.25]], @"fps": @"30", @"symbol": @"sparkles", @"colors": @[@0x8A4A12, @0xF6C453], @"wide": @NO,
		  @"classes": @{
			@(kGpuA13): RowOf(@"Quality: TAA and shadows", low, @{@"limit": @"3", @"res": @"960x540", @"FXAA_Enabled": @"false", @"taa": @"1", @"ShaderQuality": @"1", @"ShadowQuality": @"1",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"800", @"population": @"0.3", @"lod": @"0.5"}),
			@(kGpuA14): RowOf(@"Quality: TAA and High shadows", low, @{@"limit": @"3", @"res": @"960x540", @"FXAA_Enabled": @"false", @"taa": @"1", @"ShaderQuality": @"1", @"ShadowQuality": @"2",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"ParticleQuality": @"1", @"GrassQuality": @"1", @"SSAO": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA15Lite): RowOf(@"Quality: TAA and High shadows", low, @{@"limit": @"3", @"res": @"960x540", @"FXAA_Enabled": @"false", @"taa": @"1", @"ShaderQuality": @"1", @"ShadowQuality": @"2",
			        @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"1", @"ParticleQuality": @"1", @"GrassQuality": @"1", @"SSAO": @"1", @"PostFX": @"1",
			        @"AnisotropicFiltering": @"16", @"drawdistance": @"1500", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA15): RowOf(@"Quality: 720p, far view", low, @{@"limit": @"3", @"res": @"1280x720", @"metalfx": @"1", @"metalfxFactor": @"2", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"1", @"ShadowQuality": @"2", @"Shadow_SoftShadows": @"1", @"ReflectionQuality": @"1", @"WaterQuality": @"2", @"ParticleQuality": @"1",
			        @"GrassQuality": @"1", @"SSAO": @"1", @"PostFX": @"1", @"AnisotropicFiltering": @"16", @"drawdistance": @"3000", @"population": @"0.5", @"lod": @"0.7"}),
			@(kGpuA17): RowOf(@"Quality: 900p, Very High", low, @{@"limit": @"3", @"res": @"1600x900", @"metalfx": @"1", @"metalfxFactor": @"1.5", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"2", @"ShadowQuality": @"3", @"Shadow_SoftShadows": @"2", @"ReflectionQuality": @"2", @"WaterQuality": @"2", @"ParticleQuality": @"2",
			        @"GrassQuality": @"2", @"SSAO": @"2", @"PostFX": @"2", @"AnisotropicFiltering": @"16", @"drawdistance": @"0", @"population": @"0.7", @"lod": @"1.0"}),
			@(kGpuA19): RowOf(@"Quality: 1080p, maxed out", low, @{@"limit": @"3", @"res": @"1920x1080", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"2", @"ShadowQuality": @"3", @"Shadow_SoftShadows": @"3", @"ReflectionQuality": @"3", @"WaterQuality": @"2", @"ParticleQuality": @"3",
			        @"GrassQuality": @"3", @"SSAO": @"2", @"PostFX": @"3", @"AnisotropicFiltering": @"16", @"drawdistance": @"0", @"population": @"", @"lod": @"1.0"}),
			@(kGpuM3): RowOf(@"Quality: 1440p, maxed out", low, @{@"limit": @"3", @"res": @"2560x1440", @"FXAA_Enabled": @"false", @"taa": @"1",
			        @"ShaderQuality": @"2", @"ShadowQuality": @"3", @"Shadow_SoftShadows": @"3", @"ReflectionQuality": @"3", @"WaterQuality": @"2", @"ParticleQuality": @"3",
			        @"GrassQuality": @"3", @"SSAO": @"2", @"PostFX": @"3", @"AnisotropicFiltering": @"16", @"drawdistance": @"0", @"population": @"", @"lod": @"1.0"})}},
		@{@"name": @"Custom", @"art": @[@[@"launcher-card-franklin.jpg", @0.60, @0.42, @1.0], @[@"launcher-card-driveby.jpg", @0.74, @0.50, @1.3]], @"symbol": @"slider.horizontal.3", @"colors": @[@0x161616, @0x3C3C3C], @"wide": @NO,
		  @"caption": @"Custom settings", @"values": @{}},
	];
	// this device's row of each card (its GPU class), inside its tier's caps, on top of the tier's budgets
	const int tier = RamTier(), gpu = GpuClass();
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	for (NSDictionary *p in presets)
	{
		NSDictionary *row = p[@"classes"][@(gpu)];
		if (!row) { [out addObject:p]; continue; }
		if (tier <= 2)	// 2026-11-21: on a 2 GB device every card is the 2 GB set, value for value ("exact": PresetValue, TileArt)
		{
			NSMutableDictionary *m = [p mutableCopy];
			m[@"caption"] = [NSString stringWithFormat:@"%@: 2 GB set, 450p", p[@"name"]];	// (the card shows its 24 FPS)
			m[@"values"] = TwoGBValues();
			m[@"fps"] = @"24";
			m[@"exact"] = @YES;
			[out addObject:m];
			continue;
		}
		NSMutableArray<NSString *> *notes = [NSMutableArray array];
		NSMutableDictionary *values = [TierBudgets(tier) mutableCopy];
		[values addEntriesFromDictionary:Capped(row[@"values"], tier, notes)];
		if (A12Path()) values[@"DX_Version"] = @"0";	// DirectX 10: no compute shaders with writable textures
		NSMutableDictionary *m = [p mutableCopy];
		m[@"caption"] = row[@"caption"];
		m[@"values"] = values;
		m[@"capped"] = notes;
		[out addObject:m];
	}
	return out;
}
// The Grand Theft Auto VI page's cards (2026-11-06, the user: "just do the same kind of cards (performance etc.) as in gta 5
// page"): the same presets, for GTA VI's own settings (the shown game's _config), each on one of the user's GTA VI pictures
// (ios/launcher/launcher-gta6-1..5.jpg, tools/make_gta6_art.swift), GTA V's pictures after it for an app without them
static NSArray<NSDictionary *> *Gta6Presets()
{
	NSDictionary<NSString *, NSArray *> *art = @{
		@"Battery Saver": @[@"launcher-gta6-4.jpg", @0.46, @0.30, @1.2],	// by the pool
		@"Balanced": @[@"launcher-gta6-1.jpg", @0.60, @0.40, @1.0],		// Jason and Lucia (the wide card)
		@"Performance": @[@"launcher-gta6-3.jpg", @0.555, @0.35, @1.0],
		@"Quality": @[@"launcher-gta6-5.jpg", @0.475, @0.35, @1.0],		// the two of them
		@"Custom": @[@"launcher-gta6-2.jpg", @0.50, @0.30, @1.0],
	};
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	for (NSDictionary *p in Presets())
	{
		NSMutableDictionary *m = [p mutableCopy];
		if (NSArray *mine = art[p[@"name"]]) m[@"art"] = [@[mine] arrayByAddingObjectsFromArray:p[@"art"] ?: @[]];
		[out addObject:m];
	}
	return out;
}
// Whether the game's Resolution list has this size ("WxH")
static bool HasMode(NSString *res)
{
	int w = 0, h = 0;
	sscanf(res.UTF8String, "%dx%d", &w, &h);
	for (NSValue *v in PresetModes())
		if ((int)v.CGSizeValue.width == w && (int)v.CGSizeValue.height == h) return true;
	return false;
}
// A preset's value for a setting on this device: a 60 Hz screen (iPad Air, mini, the plain iPad) gets 30 FPS for 24,
// which it can't show evenly; an iPad gets a resolution in its own shape (PadRes) and a MetalFX factor that ends near
// its screen's height rather than past it; an iPhone whose list hasn't the preset's size (900p and 1080p are taller
// than any iPhone's list) the nearest one it has, which the game would otherwise pick itself and the launcher not show
// The 2 GB set's cards ("exact", 2026-11-21) keep their 24 FPS and factor: only a resolution this device hasn't moves.
static NSString *PresetValue(NSDictionary *preset, NSString *key)
{
	NSString *v = preset[@"values"][key];
	if (!v) return nil;
	const bool exact = [preset[@"exact"] boolValue];
	if ([key isEqualToString:@"limit"] && [v isEqualToString:@"1"] && ScreenMaxFps() % 24 && !exact) v = @"3";
	if ([key isEqualToString:@"res"] && (IsPad() || !HasMode(v))) v = PadRes(v);
	if (IsPad() && [key isEqualToString:@"metalfxFactor"] && !exact)
	{
		int w = 0, h = 0;
		sscanf(PadRes(preset[@"values"][@"res"]).UTF8String, "%dx%d", &w, &h);
		const double screenH = PresetModes().lastObject.CGSizeValue.height;
		const double f = h > 0 ? screenH / h : 2;
		v = f < 1.75 ? @"1.5" : f < 2.25 ? @"2" : f < 2.75 ? @"2.5" : @"3";
	}
	return v;
}
// The card's line: "720p" is the iPhone's; an iPad, or an iPhone whose list hasn't the size, says the height it gets
static NSString *PresetCaption(NSDictionary *preset)
{
	NSString *caption = preset[@"caption"];
	NSString *res = PresetValue(preset, @"res");
	int w = 0, h = 0;
	if (res && ![res isEqualToString:preset[@"values"][@"res"]] && sscanf(res.UTF8String, "%dx%d", &w, &h) == 2)
		caption = [caption stringByReplacingOccurrencesOfString:@"\\b[0-9]{3,4}p\\b" withString:[NSString stringWithFormat:@"%dp", h]
		                                                options:NSRegularExpressionSearch range:NSMakeRange(0, caption.length)];
	return caption;
}

#if TARGET_OS_IPHONE	// the artwork and the controls: the Mac's are launcher_mac.mm's
// ---------------------------------------------------------------- artwork, drawn (no image files besides the logo)
// The Los Santos sunset behind the GAMES page, in the orange duotone of the Rockstar launcher's GTA V page: sky and sun,
// hills, downtown, power pylons and lines, palms and a freeway. Documents/Launcher/background.jpg (or .png) replaces it.
static void FillRGB(CGContextRef c, double r, double g, double b, double a = 1) { CGContextSetRGBFillColor(c, r, g, b, a); }
static void StrokeRGB(CGContextRef c, double r, double g, double b, double a = 1) { CGContextSetRGBStrokeColor(c, r, g, b, a); }
static void LinearGradient(CGContextRef c, CGPoint from, CGPoint to, NSArray<UIColor *> *colors, const CGFloat *locations)
{
	NSMutableArray *cg = [NSMutableArray array];
	for (UIColor *u in colors) [cg addObject:(__bridge id)u.CGColor];
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)cg, locations);
	CGContextDrawLinearGradient(c, g, from, to, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
	CGGradientRelease(g);
	CGColorSpaceRelease(space);
}
static void RadialGradient(CGContextRef c, CGPoint center, CGFloat radius, UIColor *inner, UIColor *outer)
{
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)@[(__bridge id)inner.CGColor, (__bridge id)outer.CGColor], NULL);
	CGContextDrawRadialGradient(c, g, center, 0, center, radius, 0);
	CGGradientRelease(g);
	CGColorSpaceRelease(space);
}
static void Hatch(CGContextRef c, CGRect r, CGFloat spacing, CGFloat alpha)
{
	CGContextSaveGState(c);
	CGContextClipToRect(c, r);
	StrokeRGB(c, 0.2, 0.07, 0.02, alpha);
	CGContextSetLineWidth(c, 0.7);
	for (CGFloat x = r.origin.x - r.size.height; x < CGRectGetMaxX(r); x += spacing)
	{
		CGContextMoveToPoint(c, x, CGRectGetMaxY(r));
		CGContextAddLineToPoint(c, x + r.size.height * 0.6, r.origin.y);
	}
	CGContextStrokePath(c);
	CGContextRestoreGState(c);
}
// A lattice power pylon: legs that taper fast then run straight, braced panels, cross arms with insulators.
// Returns the arm tips (for the lines) in tips[0..3]: lower left, lower right, upper left, upper right.
static void Pylon(CGContextRef c, CGFloat cx, CGFloat baseY, CGFloat topY, CGFloat baseW, CGFloat topW, CGFloat lw, CGPoint *tips)
{
	const CGFloat H = baseY - topY;
	auto half = [&](CGFloat y) { const CGFloat t = (baseY - y) / H; return baseW / 2 + (topW / 2 - baseW / 2) * pow(fmax(0, t), 0.45); };
	CGContextSetLineCap(c, kCGLineCapSquare);
	CGContextSetLineWidth(c, lw * 2);
	for (int side = -1; side <= 1; side += 2)
	{
		for (int i = 0; i <= 30; i++)
		{
			const CGFloat y = baseY - H * i / 30.0;
			if (i) CGContextAddLineToPoint(c, cx + side * half(y), y); else CGContextMoveToPoint(c, cx + side * half(y), y);
		}
	}
	CGContextStrokePath(c);
	CGContextSetLineWidth(c, lw);
	const int panels = 11;
	CGFloat ya = baseY;
	for (int k = 1; k <= panels; k++)
	{
		const CGFloat yb = baseY - H * (1 - pow(1 - k / (double)panels, 1.35));
		const CGFloat ha = half(ya), hb = half(yb);
		CGContextMoveToPoint(c, cx - hb, yb); CGContextAddLineToPoint(c, cx + hb, yb);
		CGContextMoveToPoint(c, cx - ha, ya); CGContextAddLineToPoint(c, cx + hb, yb);
		CGContextMoveToPoint(c, cx + ha, ya); CGContextAddLineToPoint(c, cx - hb, yb);
		ya = yb;
	}
	// cross arms at two heights, a short one on top
	const CGFloat armY[3] = { baseY - H * 0.62, baseY - H * 0.80, baseY - H * 0.95 };
	const CGFloat armLen[3] = { baseW * 0.85, baseW * 0.70, baseW * 0.38 };
	for (int a = 0; a < 3; a++)
	{
		const CGFloat y = armY[a], h = half(y), depth = H * 0.035;
		for (int side = -1; side <= 1; side += 2)
		{
			const CGPoint tip = CGPointMake(cx + side * (h + armLen[a]), y);
			CGContextMoveToPoint(c, cx + side * h, y); CGContextAddLineToPoint(c, tip.x, tip.y);
			CGContextMoveToPoint(c, cx + side * half(y + depth), y + depth); CGContextAddLineToPoint(c, tip.x, tip.y);
			CGContextMoveToPoint(c, cx + side * half(y - depth), y - depth); CGContextAddLineToPoint(c, tip.x, tip.y);
			for (CGFloat f = 0.3; f < 1; f += 0.3)	// arm lattice
			{
				CGContextMoveToPoint(c, cx + side * (h + armLen[a] * f), y);
				CGContextAddLineToPoint(c, cx + side * (h + armLen[a] * (f - 0.15)), y + depth * (1 - f));
			}
			CGContextStrokePath(c);
			CGContextSetLineWidth(c, lw * 2.4);	// insulator string
			CGContextMoveToPoint(c, tip.x, tip.y); CGContextAddLineToPoint(c, tip.x, tip.y + H * 0.045);
			CGContextStrokePath(c);
			CGContextSetLineWidth(c, lw);
			if (tips && a < 2) tips[a * 2 + (side > 0)] = CGPointMake(tip.x, tip.y + H * 0.045);
		}
	}
	CGContextStrokePath(c);
}
static void PowerLine(CGContextRef c, CGPoint a, CGPoint b, CGFloat sag)
{
	CGContextMoveToPoint(c, a.x, a.y);
	CGContextAddQuadCurveToPoint(c, (a.x + b.x) / 2, fmax(a.y, b.y) + sag, b.x, b.y);
}
// A palm: a thin, slightly bowed trunk and a crown of drooping fronds
static void Palm(CGContextRef c, CGFloat x, CGFloat baseY, CGFloat height, CGFloat lean, CGFloat crown)
{
	const CGPoint top = CGPointMake(x + lean, baseY - height);
	const CGFloat w0 = crown * 0.09, w1 = crown * 0.045;
	CGContextMoveToPoint(c, x - w0, baseY);
	CGContextAddQuadCurveToPoint(c, x + lean * 0.15 - w0, baseY - height * 0.55, top.x - w1, top.y);
	CGContextAddLineToPoint(c, top.x + w1, top.y);
	CGContextAddQuadCurveToPoint(c, x + lean * 0.15 + w0, baseY - height * 0.55, x + w0, baseY);
	CGContextClosePath(c);
	CGContextFillPath(c);
	const double angles[] = { -175, -150, -125, -100, -65, -35, -8, 15, -195 };
	for (double deg : angles)
	{
		const double a = deg * M_PI / 180;
		const CGFloat len = crown * (0.8 + 0.2 * fabs(sin(a * 3)));
		const CGPoint tip = CGPointMake(top.x + cos(a) * len, top.y + sin(a) * len * 0.45 + crown * 0.42);
		const CGPoint mid = CGPointMake(top.x + cos(a) * len * 0.55, top.y + sin(a) * len * 0.55 - crown * 0.12);
		const CGFloat t = crown * 0.07;
		CGContextMoveToPoint(c, top.x, top.y);
		CGContextAddQuadCurveToPoint(c, mid.x, mid.y - t, tip.x, tip.y);
		CGContextAddQuadCurveToPoint(c, mid.x, mid.y + t, top.x, top.y + t * 0.5);
		CGContextFillPath(c);
	}
}
static UIImage *BundleImage(NSString *name)	// the user's artwork, ios/launcher (tools/make_launcher_art.swift)
{
	NSString *path = [NSBundle.mainBundle pathForResource:name ofType:nil];
	return path ? [UIImage imageWithContentsOfFile:path] : nil;
}
// Fills the rect with the picture, cropped rather than stretched, around focus (0..1 across the picture); zoom > 1
// crops tighter
static void DrawFilled(UIImage *img, CGRect rect, CGPoint focus, CGFloat zoom)
{
	const CGSize is = img.size;
	const CGFloat k = fmax(rect.size.width / is.width, rect.size.height / is.height) * fmax(1, zoom);
	const CGSize ds = CGSizeMake(is.width * k, is.height * k);
	const CGFloat x = rect.origin.x + rect.size.width / 2 - focus.x * ds.width;
	const CGFloat y = rect.origin.y + rect.size.height / 2 - focus.y * ds.height;
	[img drawInRect:CGRectMake(fmin(rect.origin.x, fmax(CGRectGetMaxX(rect) - ds.width, x)),
	                           fmin(rect.origin.y, fmax(CGRectGetMaxY(rect) - ds.height, y)), ds.width, ds.height)];
}
// Darker at the top (tabs), the left (logo) and the bottom (cards), over any picture
static void HeroShade(CGContextRef c, CGFloat w, CGFloat h)
{
	const CGFloat stops[2] = { 0, 1 };
	LinearGradient(c, CGPointMake(0, 0), CGPointMake(0, h * 0.22), @[Hex(0, 0.45), Hex(0, 0)], stops);
	CGContextSaveGState(c);
	CGContextClipToRect(c, CGRectMake(0, h * 0.55, w, h * 0.45));
	LinearGradient(c, CGPointMake(0, h * 0.55), CGPointMake(0, h), @[Hex(0, 0), Hex(0, 0.6)], stops);
	CGContextRestoreGState(c);
	CGContextSaveGState(c);
	CGContextClipToRect(c, CGRectMake(0, 0, w * 0.5, h));
	LinearGradient(c, CGPointMake(0, 0), CGPointMake(w * 0.5, 0), @[Hex(0, 0.30), Hex(0, 0)], stops);
	CGContextRestoreGState(c);
}
// The GAMES page's picture: Documents/Launcher/background.jpg (or .png/.heic) if there is one, else the bundled
// artwork (Vinewood at sunset), else the drawn scene
static UIImage *HeroArt(CGSize size)
{
	UIImage *picture = nil;
	for (NSString *name in @[@"background.jpg", @"background.png", @"background.heic"])
		if (!picture) picture = [UIImage imageWithContentsOfFile:[DocsDir() stringByAppendingPathComponent:[@"Launcher" stringByAppendingPathComponent:name]]];
	if (!picture) picture = BundleImage(@"launcher-background.jpg");
	UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
	format.opaque = YES;
	return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
		CGContextRef c = rc.CGContext;
		const CGFloat w = size.width, h = size.height, lw = fmax(1, w / 900);
		if (picture)
		{
			DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake(0.5, 0.55), 1);
			HeroShade(c, w, h);
			return;
		}
		uint32_t seed = 20131917;
		auto rnd = [&seed]() { seed = seed * 1664525u + 1013904223u; return (seed >> 8) / 16777216.0; };

		// sky, sun
		const CGFloat skyStops[3] = { 0, 0.55, 1 };
		LinearGradient(c, CGPointMake(0, 0), CGPointMake(0, h), @[Hex(0xFCCB8A), Hex(0xF7A85A), Hex(0xEB8A3E)], skyStops);
		const CGPoint sun = CGPointMake(w * 0.66, h * 0.50);
		RadialGradient(c, sun, h * 0.75, [UIColor colorWithRed:1 green:0.93 blue:0.72 alpha:0.9], [UIColor colorWithRed:1 green:0.75 blue:0.45 alpha:0]);
		FillRGB(c, 1, 0.95, 0.80);
		CGContextFillEllipseInRect(c, CGRectMake(sun.x - h * 0.07, sun.y - h * 0.07, h * 0.14, h * 0.14));
		Hatch(c, CGRectMake(0, 0, w, h * 0.66), 5, 0.06);

		// hills, then downtown
		FillRGB(c, 0.95, 0.60, 0.31);
		CGContextMoveToPoint(c, 0, h);
		for (int i = 0; i <= 60; i++)
		{
			const CGFloat x = w * i / 60.0;
			CGContextAddLineToPoint(c, x, h * (0.60 - 0.06 * sin(x / w * 4.6 + 0.8) - 0.025 * sin(x / w * 15 + 2)));
		}
		CGContextAddLineToPoint(c, w, h);
		CGContextFillPath(c);
		FillRGB(c, 0.86, 0.48, 0.22);
		const CGFloat ground = h * 0.70;
		for (int i = 0; i < 46; i++)
		{
			const CGFloat bw = w * (0.010 + rnd() * 0.024), bh = h * (0.04 + rnd() * rnd() * 0.24), bx = w * (0.38 + rnd() * 0.60);
			CGContextFillRect(c, CGRectMake(bx, ground - bh, bw, bh));
		}
		// two towers with cut tops
		const CGFloat towers[2][3] = { { 0.705, 0.032, 0.40 }, { 0.752, 0.026, 0.31 } };
		for (const auto &t : towers)
		{
			const CGFloat bx = w * t[0], bw = w * t[1], top = ground - h * t[2];
			CGContextMoveToPoint(c, bx, ground);
			CGContextAddLineToPoint(c, bx, top + bw * 0.6);
			CGContextAddLineToPoint(c, bx + bw, top);
			CGContextAddLineToPoint(c, bx + bw, ground);
			CGContextFillPath(c);
		}
		FillRGB(c, 1, 0.85, 0.6, 0.22);	// lit windows
		for (int i = 0; i < 160; i++)
			CGContextFillRect(c, CGRectMake(w * (0.40 + rnd() * 0.58), ground - h * rnd() * rnd() * 0.3, lw * 1.5, lw * 1.5));
		FillRGB(c, 0.80, 0.42, 0.19);
		CGContextFillRect(c, CGRectMake(0, ground, w, h - ground));
		FillRGB(c, 0.66, 0.31, 0.14);
		for (int i = 0; i < 22; i++)
		{
			const CGFloat bw = w * (0.03 + rnd() * 0.05), bh = h * (0.02 + rnd() * 0.07), bx = w * rnd();
			CGContextFillRect(c, CGRectMake(bx, h * 0.78 - bh, bw, bh + h * 0.3));
		}

		// pylons and lines: a small one far off, a big one through the left of the picture
		CGPoint far[4], near[4];
		StrokeRGB(c, 0.62, 0.30, 0.13);
		Pylon(c, w * 0.88, h * 0.80, h * 0.34, w * 0.06, w * 0.012, lw * 0.8, far);
		StrokeRGB(c, 0.27, 0.11, 0.04);
		Pylon(c, w * 0.20, h * 1.04, -h * 0.06, w * 0.22, w * 0.04, lw * 1.4, near);
		CGContextSetLineWidth(c, lw * 0.9);
		StrokeRGB(c, 0.30, 0.12, 0.05, 0.75);
		for (int i = 0; i < 4; i++)
		{
			PowerLine(c, near[i], far[i], h * 0.10);
			PowerLine(c, CGPointMake(-w * 0.02, near[i].y + h * 0.10), near[i], h * 0.02);
		}
		CGContextStrokePath(c);

		// palms
		FillRGB(c, 0.45, 0.19, 0.07);
		Palm(c, w * 0.575, h * 0.80, h * 0.38, -w * 0.015, w * 0.045);
		Palm(c, w * 0.612, h * 0.80, h * 0.31, w * 0.012, w * 0.040);
		FillRGB(c, 0.24, 0.09, 0.03);
		Palm(c, w * 0.035, h * 1.02, h * 0.66, w * 0.035, w * 0.075);
		Palm(c, w * 0.955, h * 1.0, h * 0.58, -w * 0.03, w * 0.07);

		// the freeway sweeping across the bottom, on pillars
		CGMutablePathRef road = CGPathCreateMutable();
		CGPathMoveToPoint(road, NULL, w * 0.18, h * 1.25);
		CGPathAddQuadCurveToPoint(road, NULL, w * 0.50, h * 0.80, w * 1.10, h * 0.86);
		FillRGB(c, 0.30, 0.12, 0.04);
		for (int i = 0; i < 9; i++)
		{
			const CGFloat t = 0.25 + i * 0.085, x = w * (0.18 + t * 0.92);
			CGContextFillRect(c, CGRectMake(x, h * 0.86, w * 0.012, h * 0.2));
		}
		CGContextAddPath(c, road);
		CGContextSetLineWidth(c, h * 0.12);
		StrokeRGB(c, 0.22, 0.08, 0.03);
		CGContextStrokePath(c);
		CGContextSaveGState(c);
		CGContextTranslateCTM(c, 0, -h * 0.062);
		CGContextAddPath(c, road);
		CGContextSetLineWidth(c, lw * 2);
		StrokeRGB(c, 0.98, 0.70, 0.40, 0.8);	// sunlit edge
		CGContextStrokePath(c);
		CGContextRestoreGState(c);
		const CGFloat dash[2] = { w * 0.022, w * 0.016 };
		CGContextSetLineDash(c, 0, dash, 2);
		CGContextSetLineWidth(c, lw * 2);
		StrokeRGB(c, 1, 0.82, 0.45, 0.9);
		for (int lane = -1; lane <= 1; lane += 2)
		{
			CGContextSaveGState(c);
			CGContextTranslateCTM(c, 0, lane * h * 0.02);
			CGContextAddPath(c, road);
			CGContextStrokePath(c);
			CGContextRestoreGState(c);
		}
		CGContextSetLineDash(c, 0, NULL, 0);
		CGPathRelease(road);

		// print texture and shading: tabs, logo and cards stay readable
		Hatch(c, CGRectMake(0, 0, w, h), 3.5, 0.035);
		HeroShade(c, w, h);
	}];
}

// A preset card's picture: its part of the bundled artwork (else its colours, a faint skyline and its symbol), and the
// frame rate in big italics
static UIImage *TileArt(NSDictionary *preset, CGSize size)
{
	// the first of its pictures that is bundled, cropped around a focus point: @[file, focus x, focus y, zoom]
	UIImage *picture = nil;
	NSArray *crop = nil;
	for (NSArray *art in preset[@"art"])
		if (!picture && (picture = BundleImage(art[0]))) crop = art;
	return [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
		CGContextRef c = rc.CGContext;
		const CGFloat w = size.width, h = size.height;
		NSArray<NSNumber *> *colors = preset[@"colors"];
		const CGFloat stops[2] = { 0, 1 };
		if (picture)
		{
			DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake([crop[1] doubleValue], [crop[2] doubleValue]), [crop[3] doubleValue]);
			CGContextSaveGState(c);
			CGContextClipToRect(c, CGRectMake(0, h * 0.4, w, h * 0.6));
			LinearGradient(c, CGPointMake(0, h * 0.4), CGPointMake(0, h), @[Hex(0, 0), Hex(0, 0.65)], stops);
			CGContextRestoreGState(c);
		}
		else
		{
			LinearGradient(c, CGPointMake(0, 0), CGPointMake(w * 0.6, h), @[Hex(colors[0].unsignedIntValue), Hex(colors[1].unsignedIntValue)], stops);
			RadialGradient(c, CGPointMake(w * 0.8, h * 0.25), h * 0.8, Hex(0xFFFFFF, 0.22), Hex(0xFFFFFF, 0));
			CGContextSaveGState(c);
			CGContextClipToRect(c, CGRectMake(0, 0, w, h));
			StrokeRGB(c, 1, 1, 1, 0.06);
			CGContextSetLineWidth(c, 1);
			for (CGFloat x = -h; x < w; x += 7) { CGContextMoveToPoint(c, x, h); CGContextAddLineToPoint(c, x + h, 0); }
			CGContextStrokePath(c);
			CGContextRestoreGState(c);
			uint32_t seed = (uint32_t)[preset[@"name"] hash];
			auto rnd = [&seed]() { seed = seed * 1664525u + 1013904223u; return (seed >> 8) / 16777216.0; };
			FillRGB(c, 0, 0, 0, 0.32);
			for (CGFloat x = 0; x < w;)
			{
				const CGFloat bw = 6 + rnd() * 16, bh = h * (0.06 + rnd() * rnd() * 0.3);
				CGContextFillRect(c, CGRectMake(x, h - bh, bw, bh));
				x += bw + rnd() * 3;
			}
			UIImage *sym = Symbol(preset[@"symbol"], h * 0.30, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.9));
			if (sym) [sym drawAtPoint:CGPointMake(w - sym.size.width - h * 0.10, h * 0.10)];
		}
		NSString *fps = preset[@"fps"];
		if ([fps isEqualToString:@"24"] && ScreenMaxFps() % 24 && ![preset[@"exact"] boolValue]) fps = @"30";	// PresetValue's limit on a 60 Hz screen
		UIFont *big = Italic(Font(h * (fps ? (picture ? 0.30 : 0.40) : 0.15), UIFontWeightBlack));
		NSString *text = fps ?: @"YOUR\nSETTINGS";
		NSDictionary *attrs = @{NSFontAttributeName: big, NSForegroundColorAttributeName: UIColor.whiteColor, NSKernAttributeName: @(-1)};
		const CGSize ts = [text boundingRectWithSize:CGSizeMake(w, h) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs context:nil].size;
		const CGPoint at = CGPointMake(h * 0.09, h - ts.height - h * 0.06);
		CGContextSetShadowWithColor(c, CGSizeMake(0, 2), 6, Hex(0, 0.5).CGColor);
		[text drawWithRect:CGRectMake(at.x, at.y, w, ts.height) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs context:nil];
		if (fps)
			[@"FPS" drawAtPoint:CGPointMake(at.x + ts.width + 4, at.y + ts.height * 0.58)
			     withAttributes:@{NSFontAttributeName: Font(h * 0.08, UIFontWeightHeavy), NSForegroundColorAttributeName: UIColor.whiteColor, NSKernAttributeName: @1.5}];
	}];
}

// The R* mark of the sidebar and the notices
static UIImage *RockstarMark(CGFloat s)
{
	if (UIImage *mark = BundleImage(@"launcher-rstar.png"))
		return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
			const CGFloat k = s / fmax(mark.size.width, mark.size.height);
			const CGSize d = CGSizeMake(mark.size.width * k, mark.size.height * k);
			[mark drawInRect:CGRectMake((s - d.width) / 2, (s - d.height) / 2, d.width, d.height)];
		}];
	return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
		[Hex(kYellow) setFill];
		[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, s, s) cornerRadius:s * 0.2] fill];
		NSDictionary *a = @{NSFontAttributeName: Italic(Font(s * 0.70, UIFontWeightBlack)), NSForegroundColorAttributeName: UIColor.blackColor};
		const CGSize rs = [@"R" sizeWithAttributes:a];
		[@"R" drawAtPoint:CGPointMake(s * 0.42 - rs.width / 2, (s - rs.height) / 2 - s * 0.03) withAttributes:a];
		[UIColor.blackColor setFill];
		[Star(CGPointMake(s * 0.75, s * 0.70), s * 0.17) fill];
	}];
}

static UIImage *LogoImage()
{
	NSString *path = [NSBundle.mainBundle pathForResource:@"launcher-logo" ofType:@"png"];
	UIImage *logo = path ? [UIImage imageWithContentsOfFile:path] : nil;
	if (logo) return logo;
	// not bundled (an app built without ios/launcher): the title in type
	const CGSize size = CGSizeMake(500, 420);
	return [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
		NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
		p.lineHeightMultiple = 0.8;
		NSDictionary *a = @{NSFontAttributeName: Font(120, UIFontWeightBlack), NSForegroundColorAttributeName: UIColor.whiteColor,
		                    NSStrokeColorAttributeName: UIColor.blackColor, NSStrokeWidthAttributeName: @-4, NSParagraphStyleAttributeName: p};
		[@"grand\ntheft\nauto V" drawInRect:CGRectMake(0, 0, size.width, size.height) withAttributes:a];
	}];
}
static UIImage *GameIcon()
{
	return [UIImage imageNamed:@"AppIcon60x60"] ?: LogoImage();
}

// ---------------------------------------------------------------- controls
@interface MPLToggle : UIControl
@property (nonatomic) BOOL on;
@end
@implementation MPLToggle
{
	UIView *_track, *_knob;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	_track = [[UIView alloc] initWithFrame:self.bounds];
	_track.layer.cornerRadius = frame.size.height / 2;
	_track.userInteractionEnabled = NO;
	_knob = [[UIView alloc] initWithFrame:CGRectInset(CGRectMake(0, 0, frame.size.height, frame.size.height), 3, 3)];
	_knob.backgroundColor = UIColor.whiteColor;
	_knob.layer.cornerRadius = _knob.bounds.size.height / 2;
	_knob.userInteractionEnabled = NO;
	[self addSubview:_track];
	[self addSubview:_knob];
	[self addTarget:self action:@selector(flip) forControlEvents:UIControlEventTouchUpInside];
	self.on = NO;
	return self;
}
- (void)setOn:(BOOL)on
{
	_on = on;
	_track.backgroundColor = on ? Hex(kYellow) : Hex(0x3A3A3A);
	CGRect k = _knob.frame;
	k.origin.x = on ? self.bounds.size.width - k.size.width - 3 : 3;
	_knob.frame = k;
	self.accessibilityValue = on ? @"On" : @"Off";
}
- (void)setEnabled:(BOOL)enabled { [super setEnabled:enabled]; self.alpha = enabled ? 1 : 0.35; }
- (void)flip
{
	[UIView animateWithDuration:0.15 animations:^{ self.on = !self.on; }];
	[self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (BOOL)isAccessibilityElement { return YES; }
- (UIAccessibilityTraits)accessibilityTraits { return UIAccessibilityTraitButton; }
@end

// "‹  High  ›": arrows step through the choices, as in the pause menu
@interface MPLStepper : UIView
@property (nonatomic, strong) MPLSetting *setting;
@property (nonatomic, copy) void (^changed)(void);
- (void)refresh;
- (void)step:(NSInteger)d;
@end
@implementation MPLStepper
{
	UIButton *_left, *_right;
	UILabel *_value;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	const CGFloat h = frame.size.height;
	self.backgroundColor = Hex(0x1A1A1A, 0.9);
	self.layer.cornerRadius = 4;
	_left = [UIButton buttonWithType:UIButtonTypeCustom];
	_right = [UIButton buttonWithType:UIButtonTypeCustom];
	[_left setImage:Symbol(@"chevron.left", 13, UIImageSymbolWeightBold, UIColor.whiteColor) forState:UIControlStateNormal];
	[_right setImage:Symbol(@"chevron.right", 13, UIImageSymbolWeightBold, UIColor.whiteColor) forState:UIControlStateNormal];
	_left.frame = CGRectMake(0, 0, 40, h);
	_right.frame = CGRectMake(frame.size.width - 40, 0, 40, h);
	_left.accessibilityLabel = @"Previous";
	_right.accessibilityLabel = @"Next";
	[_left addTarget:self action:@selector(back) forControlEvents:UIControlEventTouchUpInside];
	[_right addTarget:self action:@selector(forward) forControlEvents:UIControlEventTouchUpInside];
	_value = Label(Font(13.5, UIFontWeightBold), UIColor.whiteColor);
	_value.textAlignment = NSTextAlignmentCenter;
	_value.adjustsFontSizeToFitWidth = YES;
	_value.minimumScaleFactor = 0.7;
	_value.frame = CGRectMake(36, 0, frame.size.width - 72, h);
	[self addSubview:_value];
	[self addSubview:_left];
	[self addSubview:_right];
	return self;
}
- (BOOL)padIsFocusUnit { return YES; }	// a controller: one stop, left / right step it (padfocus.h)
- (void)step:(NSInteger)d
{
	const NSInteger i = self.setting.index + d;
	if (!self.setting.available || self.setting.locked || i < 0 || i >= (NSInteger)self.setting.values.count) return;
	self.setting.index = i;
	[self refresh];
	if (self.changed) self.changed();
}
- (void)back { [self step:-1]; }
- (void)forward { [self step:1]; }
- (void)refresh
{
	MPLSetting *s = self.setting;
	const bool locked = s.locked != nil;	// (2026-11-17: what another row decides, greyed)
	_value.text = s.label;
	_value.textColor = locked ? Hex(kGrey) : s.dirty ? Hex(kYellow) : UIColor.whiteColor;	// changed since the last start
	_left.alpha = s.available && !locked && s.index > 0 ? 1 : 0.25;
	_right.alpha = s.available && !locked && s.index + 1 < (NSInteger)s.values.count ? 1 : 0.25;
	_value.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", s.title, s.label];
}
@end

// A card in the GAMES row: picture over a black caption strip, like the launcher's news cards
@interface MPLTile : UIControl
@property (nonatomic, strong) NSDictionary *preset;
@property (nonatomic) BOOL active;
@end
@implementation MPLTile
{
	UIImageView *_art;
	UILabel *_caption, *_badge, *_activeBadge;
	CGSize _artSize;
}
- (instancetype)initWithPreset:(NSDictionary *)preset
{
	if (!(self = [super initWithFrame:CGRectZero])) return nil;
	_preset = preset;
	self.backgroundColor = UIColor.blackColor;
	self.layer.borderColor = UIColor.blackColor.CGColor;
	self.layer.borderWidth = 2;
	self.clipsToBounds = YES;
	_art = [UIImageView new];
	_art.contentMode = UIViewContentModeScaleAspectFill;
	_art.clipsToBounds = YES;
	_caption = Label(Font(10.5, UIFontWeightBold), UIColor.whiteColor);
	_caption.text = PresetCaption(preset);
	_caption.adjustsFontSizeToFitWidth = YES;
	_caption.minimumScaleFactor = 0.75;
	_badge = Label(Font(8.5, UIFontWeightHeavy), UIColor.blackColor);
	_badge.backgroundColor = UIColor.whiteColor;
	_badge.textAlignment = NSTextAlignmentCenter;
	_badge.attributedText = Spaced(preset[@"badge"] ?: @"", Font(8.5, UIFontWeightHeavy), UIColor.blackColor, 0.8);
	_badge.hidden = preset[@"badge"] == nil;
	_activeBadge = Label(Font(8.5, UIFontWeightHeavy), UIColor.blackColor);
	_activeBadge.backgroundColor = Hex(kYellow);
	_activeBadge.textAlignment = NSTextAlignmentCenter;
	_activeBadge.attributedText = Spaced(@"ACTIVE", Font(8.5, UIFontWeightHeavy), UIColor.blackColor, 0.8);
	for (UIView *v in @[_art, _caption, _badge, _activeBadge]) { v.userInteractionEnabled = NO; [self addSubview:v]; }
	self.isAccessibilityElement = YES;
	self.accessibilityLabel = PresetCaption(preset);
	self.accessibilityTraits = UIAccessibilityTraitButton;
	self.active = NO;
	return self;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height, strip = 26;
	_art.frame = CGRectMake(0, 0, w, h - strip);
	_caption.frame = CGRectMake(8, h - strip, w - 16, strip);
	if (!CGSizeEqualToSize(_artSize, _art.bounds.size) && w > 0)
	{
		_artSize = _art.bounds.size;
		_art.image = TileArt(self.preset, _artSize);
	}
	const CGFloat bw = [_badge.attributedText size].width + 12;
	_badge.frame = CGRectMake(w - bw - 6, 6, bw, 16);
	const CGFloat aw = [_activeBadge.attributedText size].width + 12;
	_activeBadge.frame = CGRectMake(6, 6, aw, 16);
}
- (void)setActive:(BOOL)active
{
	_active = active;
	self.layer.borderColor = active ? Hex(kYellow).CGColor : UIColor.blackColor.CGColor;
	_activeBadge.backgroundColor = Hex(kYellow);	// the shown game's (GTA VI's pink on its page)
	_activeBadge.hidden = !active;
	self.accessibilityValue = active ? @"Active" : nil;
}
- (void)setHighlighted:(BOOL)highlighted
{
	[super setHighlighted:highlighted];
	[UIView animateWithDuration:0.12 animations:^{ self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity; }];
}
@end

// A GTA Online mode card (2026-10-29): its picture (ios/launcher/launcher-online-*.jpg, tools/make_online_art.swift)
// cropped as the GAMES cards' are (art: file, focus x, focus y, zoom), a caption strip, the launcher's yellow border and a
// SELECTED badge when picked
@interface MPLModeCard : UIControl
@property (nonatomic) BOOL picked;
- (instancetype)initWithArt:(NSArray *)art title:(NSString *)title;
@end
@implementation MPLModeCard
{
	NSArray *_crop;
	UIImageView *_art;
	UILabel *_caption, *_badge;
	CGSize _artSize;
}
- (instancetype)initWithArt:(NSArray *)art title:(NSString *)title
{
	if (!(self = [super initWithFrame:CGRectZero])) return nil;
	_crop = art;
	self.backgroundColor = UIColor.blackColor;
	self.layer.borderWidth = 2;
	self.clipsToBounds = YES;
	_art = [UIImageView new];
	_art.contentMode = UIViewContentModeScaleAspectFill;
	_art.clipsToBounds = YES;
	_caption = Label(Font(10.5, UIFontWeightBold), UIColor.whiteColor);
	_caption.text = title;
	_caption.adjustsFontSizeToFitWidth = YES;
	_caption.minimumScaleFactor = 0.7;
	_badge = Label(Font(8.5, UIFontWeightHeavy), UIColor.blackColor);
	_badge.backgroundColor = Hex(kYellow);
	_badge.textAlignment = NSTextAlignmentCenter;
	_badge.attributedText = Spaced(@"SELECTED", Font(8.5, UIFontWeightHeavy), UIColor.blackColor, 0.8);
	for (UIView *v in @[_art, _caption, _badge]) { v.userInteractionEnabled = NO; [self addSubview:v]; }
	self.isAccessibilityElement = YES;
	self.accessibilityLabel = title;
	self.accessibilityTraits = UIAccessibilityTraitButton;
	self.picked = NO;
	return self;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height, strip = 26;
	_art.frame = CGRectMake(0, 0, w, h - strip);
	_caption.frame = CGRectMake(8, h - strip, w - 16, strip);
	if (!CGSizeEqualToSize(_artSize, _art.bounds.size) && w > 0)
	{
		_artSize = _art.bounds.size;
		UIImage *picture = BundleImage(_crop[0]);
		const CGPoint focus = CGPointMake([_crop[1] doubleValue], [_crop[2] doubleValue]);
		const CGFloat zoom = [_crop[3] doubleValue];
		UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:_artSize];
		const CGSize size = _artSize;
		_art.image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
			if (picture) DrawFilled(picture, CGRectMake(0, 0, size.width, size.height), focus, zoom);
		}];
	}
	const CGFloat bw = [_badge.attributedText size].width + 12;
	_badge.frame = CGRectMake(6, 6, bw, 16);
}
- (void)setPicked:(BOOL)picked
{
	_picked = picked;
	self.layer.borderColor = picked ? Hex(kYellow).CGColor : UIColor.blackColor.CGColor;
	_badge.hidden = !picked;
	self.accessibilityValue = picked ? @"Selected" : nil;
}
- (void)setHighlighted:(BOOL)highlighted
{
	[super setHighlighted:highlighted];
	[UIView animateWithDuration:0.12 animations:^{ self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity; }];
}
@end

// The GTA Online page's picture: the Diamond heist's planning table, shaded as the GAMES page's
static UIImage *OnlineHeroArt(CGSize size)
{
	UIImage *picture = BundleImage(@"launcher-online-hero.jpg");
	UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
	return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		CGContextRef c = ctx.CGContext;
		const CGFloat w = size.width, h = size.height;
		if (picture) DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake(0.5, 0.45), 1);
		else
		{
			const CGFloat stops[3] = { 0, 0.6, 1 };
			LinearGradient(c, CGPointZero, CGPointMake(0, h), @[Hex(0x1A0B2E), Hex(0x7A1E6E), Hex(0xE0567A)], stops);
		}
		CGContextSetRGBFillColor(c, 0, 0, 0, 0.22);
		CGContextFillRect(c, CGRectMake(0, 0, w, h));
		HeroShade(c, w, h);
	}];
}

// The Grand Theft Auto VI page's picture (2026-11-05): Vice City's skyline at dusk (the user's bg.jpg), shaded as the GAMES page's
static UIImage *Gta6HeroArt(CGSize size)
{
	UIImage *picture = BundleImage(@"launcher-gta6-hero.jpg");
	UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
	return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		CGContextRef c = ctx.CGContext;
		const CGFloat w = size.width, h = size.height;
		if (picture) DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake(0.5, 0.62), 1);
		else
		{
			const CGFloat stops[3] = { 0, 0.6, 1 };
			LinearGradient(c, CGPointZero, CGPointMake(0, h), @[Hex(0xFFA27A), Hex(0xF2B26B), Hex(0x6E64B4)], stops);
		}
		CGContextSetRGBFillColor(c, 0, 0, 0, 0.12);
		CGContextFillRect(c, CGRectMake(0, 0, w, h));
		HeroShade(c, w, h);
	}];
}

// The Play button: a white face with a gradient and an inner highlight, Rockstar's yellow along its bottom edge, a soft
// shadow off the artwork, an icon before the label, a press that sinks it, a spinner while the game starts, and a shine
// that crosses it every few seconds (not with Reduce Motion)
@interface MPLPlayButton : UIControl
- (void)setTitle:(NSString *)title symbol:(NSString *)symbol busy:(BOOL)busy;
@property (nonatomic) BOOL dimmed;	// nothing to play: greyed, no shine
@end
@implementation MPLPlayButton
{
	UIImageView *_face;
	UIView *_shineClip;
	CAGradientLayer *_shine;
	UILabel *_label;
	UIActivityIndicatorView *_spinner;
	CGSize _faceSize;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.layer.shadowColor = UIColor.blackColor.CGColor;
	self.layer.shadowOpacity = 0.55;
	self.layer.shadowRadius = 12;
	self.layer.shadowOffset = CGSizeMake(0, 5);
	_face = [UIImageView new];
	_shineClip = [UIView new];
	_shineClip.clipsToBounds = YES;
	_shine = [CAGradientLayer layer];
	_shine.colors = @[(__bridge id)Hex(0xFFFFFF, 0).CGColor, (__bridge id)Hex(0xFFFFFF, 0.85).CGColor, (__bridge id)Hex(0xFFFFFF, 0).CGColor];
	_shine.startPoint = CGPointMake(0, 0.5);
	_shine.endPoint = CGPointMake(1, 0.5);
	[_shineClip.layer addSublayer:_shine];
	_label = Label(Font(17, UIFontWeightHeavy), Hex(0x111111));
	_label.textAlignment = NSTextAlignmentCenter;
	_spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
	_spinner.color = Hex(0x111111);
	_spinner.hidesWhenStopped = YES;
	for (UIView *v in @[_face, _shineClip, _label, _spinner]) { v.userInteractionEnabled = NO; [self addSubview:v]; }
	self.isAccessibilityElement = YES;
	self.accessibilityTraits = UIAccessibilityTraitButton;
	return self;
}
- (UIImage *)faceImage:(CGSize)s pressed:(BOOL)pressed
{
	return [[[UIGraphicsImageRenderer alloc] initWithSize:s] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
		CGContextRef c = rc.CGContext;
		const CGFloat r = 6;
		UIBezierPath *shape = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, s.width, s.height) cornerRadius:r];
		CGContextSaveGState(c);
		[shape addClip];
		const CGFloat stops[3] = { 0, 0.55, 1 };
		LinearGradient(c, CGPointZero, CGPointMake(0, s.height),
		               pressed ? @[Hex(0xD8D8D8), Hex(0xC9C9C9), Hex(0xB4B4B4)] : @[Hex(0xFFFFFF), Hex(0xF0F0F0), Hex(0xD2D2D2)], stops);
		[Hex(0xFFFFFF, pressed ? 0.25 : 0.95) setFill];	// the lit top edge
		UIRectFill(CGRectMake(0, 1, s.width, 1));
		[Hex(kYellow) setFill];							// Rockstar's yellow along the bottom
		UIRectFill(CGRectMake(0, s.height - 3, s.width, 3));
		[Hex(0, 0.18) setFill];
		UIRectFill(CGRectMake(0, s.height - 4, s.width, 1));
		CGContextRestoreGState(c);
		UIBezierPath *rim = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(CGRectMake(0, 0, s.width, s.height), 0.5, 0.5) cornerRadius:r - 0.5];
		rim.lineWidth = 1;
		[Hex(0, 0.45) setStroke];
		[rim stroke];
	}];
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGRect b = self.bounds;
	if (!CGSizeEqualToSize(_faceSize, b.size) && b.size.width > 0)
	{
		_faceSize = b.size;
		_face.image = [self faceImage:b.size pressed:NO];
		_face.highlightedImage = [self faceImage:b.size pressed:YES];
		self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:6].CGPath;
		[self startShine];
	}
	_face.frame = b;
	_shineClip.frame = CGRectInset(b, 1, 1);
	_shineClip.layer.cornerRadius = 5;
	// the spinner and the label centred together, a 10 pt gap between them
	const CGFloat textW = ceil([_label sizeThatFits:b.size].width);
	const CGFloat spin = _spinner.isAnimating ? _spinner.bounds.size.width + 10 : 0;
	const CGFloat x = (b.size.width - textW - spin) / 2;
	_spinner.center = CGPointMake(x + _spinner.bounds.size.width / 2, (b.size.height - 2) / 2);
	_label.frame = CGRectMake(x + spin, 0, textW, b.size.height - 2);
}
- (void)startShine
{
	[_shine removeAllAnimations];
	const CGSize s = _shineClip.bounds.size.width > 0 ? _shineClip.bounds.size : CGSizeMake(_faceSize.width - 2, _faceSize.height - 2);
	const CGFloat band = s.height * 1.6;
	_shine.frame = CGRectMake(-band * 1.5, -s.height, band, s.height * 3);
	_shine.transform = CATransform3DMakeRotation(0.35, 0, 0, 1);
	if (UIAccessibilityIsReduceMotionEnabled() || _dimmed || !self.enabled) return;
	CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"position.x"];
	sweep.fromValue = @(-band);
	sweep.toValue = @(s.width + band);
	sweep.duration = 0.9;
	sweep.beginTime = 1.2;
	sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
	CAAnimationGroup *group = [CAAnimationGroup animation];
	group.animations = @[sweep];
	group.duration = 4.5;
	group.repeatCount = HUGE_VALF;
	[_shine addAnimation:group forKey:@"shine"];
}
- (void)setTitle:(NSString *)title symbol:(NSString *)symbol busy:(BOOL)busy
{
	NSMutableAttributedString *t = [NSMutableAttributedString new];
	if (symbol && !busy)
	{
		NSTextAttachment *icon = [NSTextAttachment new];
		icon.image = Symbol(symbol, 13, UIImageSymbolWeightBold, Hex(0x111111));
		icon.bounds = CGRectMake(0, -1, icon.image.size.width, icon.image.size.height);
		[t appendAttributedString:[NSAttributedString attributedStringWithAttachment:icon]];
		[t appendAttributedString:Spaced(@"  ", Font(17, UIFontWeightHeavy), Hex(0x111111), 0)];
	}
	[t appendAttributedString:Spaced(title, Font(17, UIFontWeightHeavy), Hex(0x111111), 2.2)];
	_label.attributedText = t;
	if (busy) [_spinner startAnimating]; else [_spinner stopAnimating];
	self.accessibilityLabel = title.capitalizedString;
	[self setNeedsLayout];
}
- (void)setHighlighted:(BOOL)highlighted
{
	[super setHighlighted:highlighted];
	_face.highlighted = highlighted;
	[UIView animateWithDuration:0.12 animations:^{
		self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity;
		self.layer.shadowOpacity = highlighted ? 0.35 : 0.55;
	}];
}
- (void)setDimmed:(BOOL)dimmed
{
	_dimmed = dimmed;
	self.alpha = dimmed ? 0.6 : 1;
	[self startShine];
}
- (void)setEnabled:(BOOL)enabled { [super setEnabled:enabled]; [self startShine]; }	// 2026-10-28: off while a mod imports
@end

// The notice in the corner ("Scan Complete!"). 2026-10-28: while a mod imports, how far (showProgress): the percentage,
// what it's on, the bytes, and Rockstar's yellow filling its bottom edge with a shine running along it, as on Play
@interface MPLToast : UIView
@property (nonatomic, copy) void (^onOpen)(NSString *title, NSString *body);	// a tap: the whole message (MPLMessage)
- (void)showTitle:(NSString *)title body:(NSString *)body sticky:(BOOL)sticky;
- (void)showProgress:(double)at title:(NSString *)title step:(NSString *)step detail:(NSString *)detail;
- (void)hideIfPassing;
- (void)hide;
@end
@implementation MPLToast
{
	UIImageView *_icon;
	UILabel *_title, *_body;
	UILabel *_more;			// 2026-10-29: "Tap to read it all", when the message is longer than the notice shows
	NSString *_fullBody;
	UIButton *_close;
	UILabel *_percent, *_step, *_detail;	// the progress notice's
	UIView *_track, *_fill;
	CAGradientLayer *_shine;
	double _at;
	CGFloat _shineWidth;	// the bar's, when its shine started
	NSUInteger _generation;
	BOOL _sticky, _shown;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.backgroundColor = Hex(0x1C1C1C);
	self.layer.shadowColor = UIColor.blackColor.CGColor;
	self.layer.shadowOpacity = 0.6;
	self.layer.shadowRadius = 12;
	_icon = [[UIImageView alloc] initWithImage:RockstarMark(38)];
	_title = Label(Font(12.5, UIFontWeightBold), UIColor.whiteColor);
	_body = Label(Font(11.5, UIFontWeightRegular), Hex(0xC8C8C8));
	_body.numberOfLines = 2;
	_body.adjustsFontSizeToFitWidth = YES;
	_body.minimumScaleFactor = 0.8;
	_more = Label(Font(10.5, UIFontWeightSemibold), Hex(kYellow));
	_more.text = @"Tap to read it all ›";
	_more.hidden = YES;
	[self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(open)]];
	_close = [UIButton buttonWithType:UIButtonTypeCustom];
	[_close setImage:Symbol(@"xmark", 10, UIImageSymbolWeightBold, UIColor.whiteColor) forState:UIControlStateNormal];
	_close.accessibilityLabel = @"Close";
	[_close addTarget:self action:@selector(hide) forControlEvents:UIControlEventTouchUpInside];
	_percent = Label([UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightHeavy], Hex(kYellow));
	_percent.textAlignment = NSTextAlignmentRight;
	_step = Label(Font(11.5, UIFontWeightRegular), Hex(0xC8C8C8));
	_step.lineBreakMode = NSLineBreakByTruncatingHead;	// "…pack_1.zip › mpxmas_604490 (9 of 15)": the pack and the count tell
	_detail = Label([UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightRegular], Hex(kGrey));
	_track = [UIView new];
	_track.backgroundColor = Hex(0xFFFFFF, 0.08);
	_fill = [UIView new];
	_fill.backgroundColor = Hex(kYellow);
	_fill.clipsToBounds = YES;
	_shine = [CAGradientLayer layer];
	_shine.colors = @[(__bridge id)Hex(0xFFFFFF, 0).CGColor, (__bridge id)Hex(0xFFFFFF, 0.8).CGColor, (__bridge id)Hex(0xFFFFFF, 0).CGColor];
	_shine.startPoint = CGPointMake(0, 0.5);
	_shine.endPoint = CGPointMake(1, 0.5);
	[_fill.layer addSublayer:_shine];
	[_track addSubview:_fill];
	for (UIView *v in @[_icon, _title, _body, _more, _close, _percent, _step, _detail, _track]) [self addSubview:v];
	for (UIView *v in @[_percent, _step, _detail, _track]) v.hidden = YES;
	self.hidden = YES;
	return self;
}
// Whether the message is longer than the notice's two lines (then one line and the hint to tap)
- (BOOL)bodyOverflows
{
	if (!_fullBody.length) return NO;
	const CGFloat width = self.bounds.size.width - 60 - 24;
	const CGRect r = [_fullBody boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
	                                      attributes:@{NSFontAttributeName: _body.font} context:nil];
	return width > 0 && ceil(r.size.height) > ceil(_body.font.lineHeight * 2) + 1;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	_icon.frame = CGRectMake(12, (h - 38) / 2, 38, 38);
	_title.frame = CGRectMake(60, 9, w - 60 - (_track.hidden ? 30 : 58), 16);
	const BOOL more = _track.hidden && [self bodyOverflows];
	_more.hidden = !more;
	_body.numberOfLines = more ? 1 : 2;
	_body.frame = more ? CGRectMake(60, 26, w - 60 - 24, 16) : CGRectMake(60, 26, w - 60 - 24, h - 30);
	_more.frame = CGRectMake(60, 44, w - 60 - 30, 14);
	_close.frame = CGRectMake(w - 30, 0, 30, 30);
	_percent.frame = CGRectMake(w - 12 - 44, 9, 44, 16);
	_step.frame = CGRectMake(60, 27, w - 60 - 12, 15);
	_detail.frame = CGRectMake(60, 43, w - 60 - 12, 14);
	_track.frame = CGRectMake(0, h - 3, w, 3);
	[self layoutFill];
	if (_track.bounds.size.width != _shineWidth) [self startShine];
}
- (void)layoutFill { _fill.frame = CGRectMake(0, 0, round(_track.bounds.size.width * _at), _track.bounds.size.height); }
- (void)startShine	// across the bar every 1.8 s; seen where it's yellow
{
	[_shine removeAllAnimations];
	const CGFloat w = _shineWidth = _track.bounds.size.width, band = 80;
	_shine.frame = CGRectMake(-band, 0, band, _track.bounds.size.height);
	if (UIAccessibilityIsReduceMotionEnabled() || _track.hidden || w <= 0) return;
	CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"position.x"];
	sweep.fromValue = @(-band / 2);
	sweep.toValue = @(w + band / 2);
	sweep.duration = 1.2;
	sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
	CAAnimationGroup *group = [CAAnimationGroup animation];
	group.animations = @[sweep];
	group.duration = 1.8;
	group.repeatCount = HUGE_VALF;
	[_shine addAnimation:group forKey:@"shine"];
}
- (CGAffineTransform)offscreen
{
	const CGFloat minX = self.center.x - self.bounds.size.width / 2;
	return CGAffineTransformMakeTranslation(self.superview.bounds.size.width - minX + 20, 0);
}
- (void)slideIn	// 2026-10-28: also back from sliding out (that notice's hide left a new one off the screen)
{
	if (_shown) return;
	_shown = YES;
	if (self.hidden)
	{
		self.hidden = NO;
		self.transform = [self offscreen];
	}
	[UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState
	                 animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
}
- (void)setProgressShown:(BOOL)on
{
	if (_track.hidden == !on) return;
	for (UIView *v in @[_percent, _step, _detail, _track]) v.hidden = !on;
	for (UIView *v in @[_body, _close]) v.hidden = on;	// nothing to close: the import can't be stopped
	if (on) _more.hidden = YES;
	_at = 0;
	[self setNeedsLayout];
	[self layoutIfNeeded];
	[self startShine];
}
- (void)showTitle:(NSString *)title body:(NSString *)body sticky:(BOOL)sticky
{
	[self setProgressShown:NO];
	_title.text = title;
	_body.text = body;
	_fullBody = [body copy];
	_sticky = sticky;
	[self setNeedsLayout];
	const NSUInteger generation = ++_generation;
	[self slideIn];
	UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [NSString stringWithFormat:@"%@. %@", title, body]);
	if (!sticky)
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			if (generation == self->_generation) [self hide];
		});
}
- (void)showProgress:(double)at title:(NSString *)title step:(NSString *)step detail:(NSString *)detail
{
	if (_track.hidden)
	{
		[self setProgressShown:YES];
		UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, title);
	}
	_title.text = title;
	_step.text = step;
	_detail.text = detail;
	_percent.text = [NSString stringWithFormat:@"%d%%", (int)(at * 100)];
	_sticky = YES;
	++_generation;	// a passing notice's timer leaves it be
	[self slideIn];
	if (at == _at) return;
	_at = at;
	[UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveLinear
	                 animations:^{ [self layoutFill]; } completion:nil];
}
- (void)hide
{
	if (!_shown) return;
	_shown = NO;
	const NSUInteger generation = _generation;	// a notice shown while this one slides out stays
	[UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ self.transform = [self offscreen]; }
	                 completion:^(BOOL) {
		if (generation != self->_generation || self->_shown) return;
		self.hidden = YES;
		self.transform = CGAffineTransformIdentity;
	}];
}
- (void)hideIfPassing { if (!_sticky) [self hide]; }
- (void)open	// a tap on the notice (2026-10-29, the user: "After error when mods import - cannot open the message to read it fully")
{
	if (!_shown || !_track.hidden || !_fullBody.length) return;
	++_generation;	// it stays while it's read
	_sticky = YES;
	if (self.onOpen) self.onOpen(_title.text ?: @"", _fullBody);
}
@end

// A notice's whole message over the launcher (2026-10-29): its title, every line (selectable, scrolling), COPY and
// CLOSE; a tap outside closes it. A controller: A or B closes, X copies, up and down scroll.
@interface MPLMessage : UIView <MPPadTarget>
+ (MPLMessage *)showTitle:(NSString *)title body:(NSString *)body in:(UIView *)host;
@end
@implementation MPLMessage
{
	UIView *_card;
	UIImageView *_icon;
	UILabel *_title;
	UITextView *_text;
	UIButton *_copy, *_close;
	NSString *_body;
}
static UIButton *MessageButton(NSString *text, BOOL primary, id target, SEL action)
{
	UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
	UIColor *color = primary ? UIColor.blackColor : UIColor.whiteColor;
	[b setAttributedTitle:Spaced(text, Font(11, UIFontWeightHeavy), color, 1) forState:UIControlStateNormal];
	[b setAttributedTitle:Spaced(text, Font(11, UIFontWeightHeavy), [color colorWithAlphaComponent:0.6], 1) forState:UIControlStateHighlighted];
	b.backgroundColor = primary ? UIColor.whiteColor : Hex(0xFFFFFF, 0.12);
	b.layer.cornerRadius = 4;
	[b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
	return b;
}
+ (MPLMessage *)showTitle:(NSString *)title body:(NSString *)body in:(UIView *)host
{
	MPLMessage *m = [[MPLMessage alloc] initWithFrame:host.bounds];
	m->_body = [body copy];
	m->_title.text = title;
	NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
	para.paragraphSpacing = 6;
	m->_text.attributedText = [[NSAttributedString alloc] initWithString:body ?: @"" attributes:@{
		NSFontAttributeName: Font(13, UIFontWeightRegular), NSForegroundColorAttributeName: Hex(0xD8D8D8), NSParagraphStyleAttributeName: para }];
	m.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	m.alpha = 0;
	[host addSubview:m];
	[m layoutIfNeeded];
	[UIView animateWithDuration:0.2 animations:^{ m.alpha = 1; }];
	MPPadPush(m);
	UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, m->_title);
	return m;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.backgroundColor = Hex(0x000000, 0.6);
	self.accessibilityViewIsModal = YES;
	[self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)]];
	_card = [UIView new];
	_card.backgroundColor = Hex(0x1C1C1C);
	_card.layer.shadowColor = UIColor.blackColor.CGColor;
	_card.layer.shadowOpacity = 0.6;
	_card.layer.shadowRadius = 16;
	_icon = [[UIImageView alloc] initWithImage:RockstarMark(30)];
	_title = Label(Font(15, UIFontWeightBold), UIColor.whiteColor);
	_title.numberOfLines = 2;
	_text = [UITextView new];
	_text.editable = NO;
	_text.selectable = YES;
	_text.backgroundColor = UIColor.clearColor;
	_text.textContainerInset = UIEdgeInsetsMake(2, 0, 2, 0);
	_text.textContainer.lineFragmentPadding = 0;
	_text.indicatorStyle = UIScrollViewIndicatorStyleWhite;
	_text.alwaysBounceVertical = YES;
	_copy = MessageButton(@"COPY", NO, self, @selector(copyText));
	_copy.accessibilityLabel = @"Copy the message";
	_close = MessageButton(@"CLOSE", YES, self, @selector(close));
	for (UIView *v in @[_icon, _title, _text, _copy, _close]) [_card addSubview:v];
	[self addSubview:_card];
	return self;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGRect b = self.bounds;
	const UIEdgeInsets safe = self.safeAreaInsets;
	const CGFloat w = fmin(560, b.size.width - safe.left - safe.right - 32), pad = 20;
	const CGFloat titleH = ceil([_title sizeThatFits:CGSizeMake(w - pad * 2 - 42, CGFLOAT_MAX)].height);
	const CGFloat textH = ceil([_text sizeThatFits:CGSizeMake(w - pad * 2, CGFLOAT_MAX)].height);
	const CGFloat maxH = b.size.height - fmax(safe.top, 12) - fmax(safe.bottom, 12) - 24;
	const CGFloat head = pad + fmax(30, titleH) + 12, foot = 12 + 34 + pad;
	const CGFloat h = fmin(maxH, head + textH + foot);
	_card.frame = CGRectMake(round(safe.left + (b.size.width - safe.left - safe.right - w) / 2), round((b.size.height - h) / 2), w, h);
	_icon.frame = CGRectMake(pad, pad, 30, 30);
	_title.frame = CGRectMake(pad + 42, pad + (titleH < 30 ? (30 - titleH) / 2 : 0), w - pad * 2 - 42, titleH);
	_text.frame = CGRectMake(pad, head, w - pad * 2, h - head - foot);
	_close.frame = CGRectMake(w - pad - 96, h - pad - 34, 96, 34);
	_copy.frame = CGRectMake(w - pad - 96 - 10 - 86, h - pad - 34, 86, 34);
}
- (void)tapped:(UITapGestureRecognizer *)g
{
	if (!CGRectContainsPoint(_card.frame, [g locationInView:self])) [self close];
}
- (void)copyText
{
	UIPasteboard.generalPasteboard.string = [NSString stringWithFormat:@"%@\n%@", _title.text ?: @"", _body ?: @""];
	[_copy setAttributedTitle:Spaced(@"COPIED", Font(11, UIFontWeightHeavy), Hex(kYellow), 1) forState:UIControlStateNormal];
	UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"Copied");
}
- (void)close
{
	if (!self.superview) return;
	MPPadPop(self);
	[UIView animateWithDuration:0.18 animations:^{ self.alpha = 0; } completion:^(BOOL) { [self removeFromSuperview]; }];
}
- (BOOL)accessibilityPerformEscape { [self close]; return YES; }
- (void)padPressed:(MPPadButton)button
{
	switch (button)
	{
	case MPPadA:
	case MPPadB:
		[self close];
		break;
	case MPPadX:
		[self copyText];
		break;
	case MPPadUp:
	case MPPadDown:
	{
		const CGFloat most = fmax(0, _text.contentSize.height - _text.bounds.size.height);
		const CGFloat y = fmin(most, fmax(0, _text.contentOffset.y + (button == MPPadDown ? 60 : -60)));
		[_text setContentOffset:CGPointMake(0, y) animated:YES];
		break;
	}
	default:
		break;
	}
}
@end
#endif

// ---------------------------------------------------------------- the launcher
enum { kTabGames, kTabData, kTabSettings, kTabMods, kTabOnline, kTabGta6 };	// kTabOnline (2026-10-29), kTabGta6 (2026-11-05): the sidebar's GTA Online and GTA VI, no tab
static NSString *TabTitle(NSInteger tab) { return tab < kTabOnline ? @[@"GAMES", @"DATA", @"SETTINGS", @"MODS"][tab] : tab == kTabGta6 ? @"GTA VI" : @"GTA ONLINE"; }

// ---------------------------------------------------------------- mods (2026-10-23)
// The MODS tab: what's in the game's mods folder and a list of the kinds of mods that work. Two kinds go there:
// replacement archives, mods/<name>.rpf (game batch 77 mounts them over update.rpf; tools/make_mod_rpf.py build makes
// one), and add-on packs, mods/<name>/dlc.rpf (game batch 92 adds them to the game's DLC packs: cars with spawn names
// of their own). A name starting with '_' or '.' is off; deleting it uninstalls it. 2026-10-27: IMPORT MOD, the
// switches and REMOVE work; the list below them names only the kinds of mods that work (no GET, no categories).
// 2026-11-05 (game batch 133): while the Grand Theft Auto VI page's INSTALL runs, on its thread only, the mods folder and the
// .NET scripts' folder are GTA VI's (<data>/GTA VI/Installed): the IMPORT MOD machinery below puts a download there as it would
// in GTA V's. Any other thread (the MODS page's list) still sees GTA V's.
static thread_local std::string s_gta6InstallRoot;
static NSMutableArray<NSString *> *s_gta6ScriptFiles;	// the scripts/ paths .oiv packages put in during it, for its record
static NSString *ModsDir()
{
	if (!s_gta6InstallRoot.empty()) return [@(s_gta6InstallRoot.c_str()) stringByAppendingPathComponent:@"mods"];
	return [GameDir() stringByAppendingPathComponent:@"mods"];
}

// ------------------------------------------------ add-on packs (2026-10-27)
static const uint32_t kRPF7 = 0x52504637, kOPEN = 0x4E45504F;	// OpenIV's archives: 'OPEN' where a key id would be
struct RpfFile { uint64_t offset; uint32_t stored, size; uint32_t encrypted = 0; };	// stored: the deflated size, 0 when kept as it is;
	// encrypted: a file still encrypted for the PC (2026-10-27: OpenIV keeps the files a mod didn't change as they were)
// The files of an RPF7 archive (not those of archives inside it), by lower-case path; false if the game can't read it
// (*encrypted: encrypted for the PC, which needs make_mod_rpf.py car on a computer). resources: its resources too (their
// names only: the entry isn't one RpfRead reads). base (2026-10-30): an archive inside the file, at that offset
static bool RpfFiles(FILE *f, std::map<std::string, RpfFile> &out, bool *encrypted, bool resources = false, uint64_t base = 0)
{
	uint32_t h[4];
	if (fseeko(f, (off_t)base, SEEK_SET) || fread(h, 4, 4, f) != 4 || h[0] != kRPF7) return false;
	if (h[3] && h[3] != kOPEN) { if (encrypted) *encrypted = true; return false; }
	const uint32_t count = h[1], heapSize = h[2] & 0xFFFFFFF, shift = (h[2] >> 28) & 7;
	if (!count || count > 500000 || heapSize > (64u << 20)) return false;
	std::vector<uint8_t> toc((size_t)count * 16 + heapSize + 1, 0);
	if (fread(toc.data(), 1, (size_t)count * 16 + heapSize, f) != (size_t)count * 16 + heapSize) return false;
	const char *heap = (const char *)toc.data() + (size_t)count * 16;
	std::vector<std::string> paths(count);
	for (uint32_t i = 0; i < count; i++)
	{
		uint64_t lo;
		uint32_t a, b;
		memcpy(&lo, &toc[i * 16], 8);
		memcpy(&a, &toc[i * 16 + 8], 4);
		memcpy(&b, &toc[i * 16 + 12], 4);
		if (((lo >> 40) & 0x7FFFFF) != 0x7FFFFF) continue;
		for (uint32_t c = a; c < a + b && c < count; c++)	// a folder: its entries a..a+b-1 (breadth first: after it)
		{
			uint64_t clo;
			memcpy(&clo, &toc[c * 16], 8);
			const size_t at = (size_t)(clo & 0xFFFF) << shift;
			if (at >= heapSize || c <= i) return false;
			std::string name(heap + at, strnlen(heap + at, heapSize - at));
			for (char &ch : name) ch = (char)tolower((unsigned char)ch);
			paths[c] = paths[i].empty() ? name : paths[i] + "/" + name;
		}
	}
	for (uint32_t i = 0; i < count; i++)
	{
		uint64_t lo;
		uint32_t a, b;
		memcpy(&lo, &toc[i * 16], 8);
		memcpy(&a, &toc[i * 16 + 8], 4);
		memcpy(&b, &toc[i * 16 + 12], 4);
		const uint32_t off = (lo >> 40) & 0x7FFFFF, stored = (lo >> 16) & 0xFFFFFF;
		if (off == 0x7FFFFF || ((lo >> 63) && !resources) || paths[i].empty()) continue;	// folders and resources
		out[paths[i]] = { base + ((uint64_t)off << 9), (lo >> 63) ? 0 : stored, (lo >> 63) ? 0 : a, (lo >> 63) ? 0 : b };
	}
	return true;
}
static NSData *RpfRead(FILE *f, const RpfFile &e)
{
	const uint32_t stored = e.stored ? e.stored : e.size;
	if (e.size > (32u << 20) || stored > (32u << 20)) return nil;
	std::vector<uint8_t> raw(stored);
	if (fseeko(f, (off_t)e.offset, SEEK_SET) || fread(raw.data(), 1, stored, f) != stored) return nil;
	if (!e.stored) return [NSData dataWithBytes:raw.data() length:stored];
	NSMutableData *out = [NSMutableData dataWithLength:e.size];
	z_stream z = {};
	if (inflateInit2(&z, -15) != Z_OK) return nil;
	z.next_in = raw.data();
	z.avail_in = stored;
	z.next_out = (Bytef *)out.mutableBytes;
	z.avail_out = e.size;
	const int r = inflate(&z, Z_FINISH);
	inflateEnd(&z);
	return r == Z_STREAM_END ? out : nil;
}
static NSString *XmlValue(NSString *xml, NSString *tag)
{
	NSString *pattern = [NSString stringWithFormat:@"<%@>\\s*([^<]*?)\\s*</%@>", tag, tag];
	NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
	NSTextCheckingResult *m = xml ? [re firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)] : nil;
	return m ? [xml substringWithRange:[m rangeAtIndex:1]] : @"";
}
// What an archive is: @{encrypted: YES}, or a pack's setup2.xml device and nameHash and vehicles.meta's models
// (pack: YES when it has a setup2.xml), or nil (not an RPF7 archive)
// 2026-10-30 (game batch 104): whose clothes a pack's shop apparel meta adds (<pedName>), as the launcher names them
static NSString *ClothesOwner(NSString *ped)
{
	NSString *p = ped.lowercaseString;
	if ([p isEqualToString:@"player_zero"]) return @"Michael";
	if ([p isEqualToString:@"player_one"]) return @"Franklin";
	if ([p isEqualToString:@"player_two"]) return @"Trevor";
	if ([p isEqualToString:@"mp_m_freemode_01"]) return @"the Online character (male)";
	if ([p isEqualToString:@"mp_f_freemode_01"]) return @"the Online character (female)";
	return p;
}
// A file in an archive's listing by name, whatever case it was written with: the game's own archives and
// make_mod_rpf.py keep names lower case; a pack made another way may not have (a first build wrote
// "altLevels.xml", which a lower-case look-up never found, so its level list never came out of the archive)
static const RpfFile *RpfFind(const std::map<std::string, RpfFile> &files, NSString *name)
{
	const std::string want = [name.lowercaseString UTF8String] ?: "";
	for (const auto &kv : files)
		if (!strcasecmp(kv.first.c_str(), want.c_str()))
			return &kv.second;
	return nullptr;
}

static NSDictionary *ArchiveInfo(NSString *path)
{
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	if (!f) return nil;
	std::map<std::string, RpfFile> files;
	bool encrypted = false;
	if (!RpfFiles(f, files, &encrypted))
	{
		fclose(f);
		return encrypted ? @{@"encrypted": @YES} : nil;
	}
	auto text = [&](const RpfFile &e) -> NSString * {
		NSData *d = RpfRead(f, e);
		if (!d) return nil;
		return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
	};
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	auto setup = files.find("setup2.xml");
	if (setup != files.end())
	{
		NSString *xml = text(setup->second);
		info[@"pack"] = @YES;
		info[@"device"] = XmlValue(xml, @"deviceName");
		info[@"nameHash"] = XmlValue(xml, @"nameHash");
	}
	auto alt = files.find("altlevels.xml");	// 2026-11-05 (game batch 134): a level pack (make_universal_rpf_test_pack.py) brings its
	const RpfFile *altFile = alt != files.end() ? &alt->second : RpfFind(files, @"altLevels.xml");
	if (altFile)								// own level list, and the gameconfig its pools need: both read at boot from the
	{											// mod's folder, as loose files beside the dlc.rpf (InstallPack takes them out)
		NSString *xml = text(*altFile);
		static NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"friendlyName\\s*=\\s*\"([^\"]+)\"" options:0 error:nil];
		NSTextCheckingResult *m = [re firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)];
		if (m) info[@"level"] = [xml substringWithRange:[m rangeAtIndex:1]];
		info[@"altLevels"] = @"altLevels.xml";
		if (files.count("gameconfig.xml") || RpfFind(files, @"gameconfig.xml")) info[@"gameconfig"] = @"gameconfig.xml";
	}
	NSMutableArray *vehicles = [NSMutableArray array], *peds = [NSMutableArray array], *clothes = [NSMutableArray array];
	NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<modelName>\\s*([^<\\s]+)\\s*</modelName>" options:0 error:nil];
	NSRegularExpression *pedRe = [NSRegularExpression regularExpressionWithPattern:@"<Name>\\s*([^<\\s]+)\\s*</Name>" options:0 error:nil];
	for (const auto &kv : files)
	{
		const std::string &p = kv.first;
		if (p.size() < 5 || p.compare(p.size() - 5, 5, ".meta")) continue;
		NSString *meta = text(kv.second);
		if ([meta containsString:@"CPedModelInfo__InitDataList"])	// 2026-10-27: peds.meta's characters (game batch 95)
			for (NSTextCheckingResult *m in [pedRe matchesInString:meta options:0 range:NSMakeRange(0, meta.length)])
				[peds addObject:@{@"model": [meta substringWithRange:[m rangeAtIndex:1]].lowercaseString}];
		if ([meta containsString:@"<ShopPedApparel"])	// 2026-10-30: clothes for a character (game batch 104: the trainer's Clothes page)
		{
			NSString *ped = XmlValue(meta, @"pedName");
			if (ped.length && ![clothes containsObject:ClothesOwner(ped)]) [clothes addObject:ClothesOwner(ped)];
		}
		if (![meta containsString:@"CVehicleModelInfo__InitDataList"]) continue;
		for (NSTextCheckingResult *m in [re matchesInString:meta options:0 range:NSMakeRange(0, meta.length)])
			[vehicles addObject:@{@"model": [meta substringWithRange:[m rangeAtIndex:1]].lowercaseString}];
	}
	fclose(f);
	info[@"vehicles"] = vehicles;
	info[@"peds"] = peds;
	info[@"clothes"] = clothes;
	return info;
}

// ------------------------------------------------ import progress (2026-10-28)
// How far IMPORT MOD is, for the bar in its notice (the user: "the importing of such file (dlc pack) is quite long,
// maybe add like a progress bar or loading animation"). Bytes read from the picked files move it: each file fills its
// share of the bar (by size), and in that, what's read next can fill a part of what's left (ImportPartScope: a zip
// inside the download half while it's unpacked, half while its packs are read; a .rar or .7z half while it becomes a
// zip). The import thread writes it (ImportModFiles), the launcher's timer reads it (ImportProgressNow). Nothing moves
// for an ImportModFile called on its own (the launcher harness's).
struct ImportPart { double from, span; uint64_t size, read; };
static std::vector<ImportPart> s_importParts;	// the import thread's; empty: no import running
static std::atomic<double> s_importAt{0};		// 0 to 1, never back
static std::atomic<uint64_t> s_importTotal{0};	// the picked files' bytes
static std::atomic<int> s_importFile{0}, s_importFiles{0};	// which of them (from 1)
static std::mutex s_importStepLock;
static NSString *s_importStep;					// what it's on: "dlc_pack_1.zip › mpheist (2 of 15)"
static void ImportProgressStep(NSString *step)
{
	std::lock_guard<std::mutex> lock(s_importStepLock);
	s_importStep = step;
}
static void ImportProgressTo(double at) { if (at > s_importAt) s_importAt = at; }	// one writer: the import thread
static void ImportProgressRead(uint64_t bytes)	// read from what the innermost part is about
{
	if (s_importParts.empty()) return;
	ImportPart &p = s_importParts.back();
	p.read += bytes;
	if (p.size) ImportProgressTo(p.from + p.span * std::min(1.0, (double)p.read / (double)p.size));
}
struct ImportPartScope	// what's read while it lives (size bytes) fills `share` of what's left of the part it's in
{
	const bool on = !s_importParts.empty();
	ImportPartScope(uint64_t size, double share)
	{
		if (!on) return;
		const ImportPart &in = s_importParts.back();
		const double from = std::max((double)s_importAt, in.from), end = in.from + in.span;
		s_importParts.push_back({from, std::max(0.0, end - from) * share, size, 0});
	}
	~ImportPartScope()	// all of its part, read or not (an entry read twice doesn't overshoot it)
	{
		if (!on) return;
		ImportProgressTo(s_importParts.back().from + s_importParts.back().span);
		s_importParts.pop_back();
	}
};
// For the launcher's timer: how far (0 to 1), what it's on, the picked files' bytes, which file of how many
static double ImportProgressNow(NSString **step, uint64_t *total, int *file, int *files)
{
	{
		std::lock_guard<std::mutex> lock(s_importStepLock);
		*step = s_importStep;
	}
	*total = s_importTotal;
	*file = s_importFile;
	*files = s_importFiles;
	return s_importAt;
}

// A zip (or an OIV package, which is one): its entries, stored or deflated, read without loading them whole
struct ZipEntry { std::string name; uint64_t local, csize, usize; uint16_t method, flags; };
static uint16_t U16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t U32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static uint64_t U64(const uint8_t *p) { return (uint64_t)U32(p) | (uint64_t)U32(p + 4) << 32; }
static bool ZipEntries(FILE *f, std::vector<ZipEntry> &out)
{
	if (fseeko(f, 0, SEEK_END)) return false;
	const off_t size = ftello(f);
	const off_t tail = size < 65557 ? size : 65557;
	std::vector<uint8_t> buf((size_t)tail);
	if (tail < 22 || fseeko(f, size - tail, SEEK_SET) || fread(buf.data(), 1, (size_t)tail, f) != (size_t)tail) return false;
	off_t eocd = -1;
	for (off_t i = tail - 22; i >= 0 && eocd < 0; i--)
		if (U32(&buf[(size_t)i]) == 0x06054b50) eocd = i;
	if (eocd < 0) return false;
	uint64_t entries = U16(&buf[(size_t)eocd + 10]), cdSize = U32(&buf[(size_t)eocd + 12]), cdOff = U32(&buf[(size_t)eocd + 16]);
	if ((cdOff == 0xFFFFFFFF || entries == 0xFFFF || cdSize == 0xFFFFFFFF) && eocd >= 20 && U32(&buf[(size_t)eocd - 20]) == 0x07064b50)
	{
		uint8_t z64[56];
		if (fseeko(f, (off_t)U64(&buf[(size_t)eocd - 12]), SEEK_SET) || fread(z64, 1, 56, f) != 56 || U32(z64) != 0x06064b50) return false;
		entries = U64(z64 + 32);
		cdSize = U64(z64 + 40);
		cdOff = U64(z64 + 48);
	}
	if (cdSize > (64u << 20) || cdOff + cdSize > (uint64_t)size) return false;
	std::vector<uint8_t> cd((size_t)cdSize);
	if (fseeko(f, (off_t)cdOff, SEEK_SET) || fread(cd.data(), 1, (size_t)cdSize, f) != (size_t)cdSize) return false;
	for (size_t at = 0; at + 46 <= cd.size() && out.size() < entries;)
	{
		const uint8_t *e = &cd[at];
		if (U32(e) != 0x02014b50) return false;
		const uint16_t nlen = U16(e + 28), xlen = U16(e + 30), clen = U16(e + 32);
		if (at + 46 + nlen + xlen + clen > cd.size()) return false;
		ZipEntry z = { std::string((const char *)e + 46, nlen), U32(e + 42), U32(e + 20), U32(e + 24), U16(e + 10), U16(e + 8) };
		for (size_t x = at + 46 + nlen; x + 4 <= at + 46 + nlen + xlen;)	// zip64: the sizes and offset too big for 32 bits
		{
			const uint16_t id = U16(&cd[x]), len = U16(&cd[x + 2]);
			size_t v = x + 4;
			if (id == 0x0001)
			{
				if (z.usize == 0xFFFFFFFF && v + 8 <= x + 4 + len) { z.usize = U64(&cd[v]); v += 8; }
				if (z.csize == 0xFFFFFFFF && v + 8 <= x + 4 + len) { z.csize = U64(&cd[v]); v += 8; }
				if (z.local == 0xFFFFFFFF && v + 8 <= x + 4 + len) { z.local = U64(&cd[v]); v += 8; }
			}
			x += 4 + len;
		}
		out.push_back(z);
		at += 46 + nlen + xlen + clen;
	}
	return true;
}
// An entry into a file (stored or deflated; not encrypted); false on anything else
static bool ZipExtract(FILE *f, const ZipEntry &e, const char *dst)
{
	uint8_t lh[30];
	if ((e.flags & 1) || (e.method != 0 && e.method != 8)) return false;
	if (fseeko(f, (off_t)e.local, SEEK_SET) || fread(lh, 1, 30, f) != 30 || U32(lh) != 0x04034b50) return false;
	if (fseeko(f, (off_t)(e.local + 30 + U16(lh + 26) + U16(lh + 28)), SEEK_SET)) return false;
	FILE *o = fopen(dst, "wb");
	if (!o) return false;
	std::vector<uint8_t> in(1 << 20), outBuf(1 << 20);
	uint64_t left = e.csize, written = 0;
	bool ok = true;
	z_stream z = {};
	if (e.method == 8 && inflateInit2(&z, -15) != Z_OK) ok = false;
	int r = Z_OK;
	while (ok && left)
	{
		const size_t n = fread(in.data(), 1, (size_t)(left < in.size() ? left : in.size()), f);
		if (!n) { ok = false; break; }
		left -= n;
		ImportProgressRead(n);	// 2026-10-28: IMPORT MOD's bar
		if (e.method == 0) { ok = fwrite(in.data(), 1, n, o) == n; written += n; continue; }
		z.next_in = in.data();
		z.avail_in = (uInt)n;
		do
		{
			z.next_out = outBuf.data();
			z.avail_out = (uInt)outBuf.size();
			r = inflate(&z, Z_NO_FLUSH);
			if (r != Z_OK && r != Z_STREAM_END) { ok = false; break; }
			const size_t got = outBuf.size() - z.avail_out;
			ok = fwrite(outBuf.data(), 1, got, o) == got;
			written += got;
		} while (ok && z.avail_out == 0 && r != Z_STREAM_END);
		if (r == Z_STREAM_END) break;
	}
	if (e.method == 8) { inflateEnd(&z); ok = ok && r == Z_STREAM_END; }
	ok = fclose(o) == 0 && ok && written == e.usize;
	if (!ok) unlink(dst);
	return ok;
}

static NSString *SafeModName(NSString *n)
{
	NSMutableString *out = [NSMutableString string];
	for (NSUInteger i = 0; i < n.length && out.length < 48; i++)
	{
		const unichar c = [n characterAtIndex:i];
		const bool keep = isascii(c) && (isalnum(c) || c == '-' || c == '_');
		if (keep || ![out hasSuffix:@"_"])	// a run of other characters: one '_' (as make_mod_rpf.py's safe_name)
			[out appendString:keep ? [NSString stringWithCharacters:&c length:1] : @"_"];
	}
	while ([out hasPrefix:@"_"] || [out hasPrefix:@"-"]) [out deleteCharactersInRange:NSMakeRange(0, 1)];
	while ([out hasSuffix:@"_"] || [out hasSuffix:@"-"]) [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
	return out.length ? out.lowercaseString : @"addon";
}
static bool GenericFolder(NSString *n)
{
	static NSSet *generic = [NSSet setWithArray:@[@"", @".", @"content", @"dlc", @"install", @"files", @"mod", @"mods", @"update", @"x64",
	                                              @"dlcpacks", @"addon", @"add-on", @"inbox", @"tmp"]];
	return [generic containsObject:n.lowercaseString];
}
// Where a pack is (on or off), else nil
static NSString *ModFolder(NSString *name)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	for (NSString *n in @[name, [@"_" stringByAppendingString:name]])
	{
		BOOL dir = NO;
		NSString *p = [ModsDir() stringByAppendingPathComponent:n];
		if ([fm fileExistsAtPath:p isDirectory:&dir] && dir) return p;
	}
	return nil;
}
static NSDictionary *ReadModJson(NSString *folder)
{
	NSData *d = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"mod.json"]];
	id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	return [j isKindOfClass:NSDictionary.class] ? j : nil;
}
// The switched-on add-on pack other than `name` that mounts on `device` (setup2.xml's deviceName), else nil: two packs
// on one device mustn't load together
static NSString *DeviceClash(NSString *name, NSString *device)
{
	if (!device.length) return nil;
	for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:ModsDir() error:nil])
	{
		if ([n hasPrefix:@"_"] || [n hasPrefix:@"."] || [n isEqualToString:name]) continue;
		NSDictionary *j = ReadModJson([ModsDir() stringByAppendingPathComponent:n]);
		if ([[j[@"device"] lowercaseString] isEqualToString:device.lowercaseString]) return n;
	}
	return nil;
}
static bool PreparePack(NSString *path, NSString *display, NSString *packName, NSString **note, NSString **problem);	// below
// Moves an imported dlc.rpf (tmp) to mods/<name>/dlc.rpf (an update replaces the old one, on or off as it was; a pack
// on the device of one that's on comes in switched off) with its mod.json; returns a line for the import's report.
// 2026-10-27: first made ready for the game as make_mod_rpf.py car makes a download (PreparePack; info "prepared": done
// already, its "note" says what changed), and refused when it can't load
static NSString *InstallPack(NSString *tmp, NSString *suggested, NSDictionary *info, NSString *source, NSString **problem)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *name = SafeModName(suggested.length ? suggested : ([info[@"nameHash"] length] ? info[@"nameHash"] : info[@"device"] ?: @"addon"));
	NSString *note = info[@"note"];
	if (![info[@"prepared"] boolValue])
	{
		if (!PreparePack(tmp, info[@"entry"] ?: (source.length ? source : name), name, &note, problem))
		{
			[fm removeItemAtPath:tmp error:nil];
			return nil;
		}
		NSDictionary *now = note ? ArchiveInfo(tmp) : nil;	// characters it renamed: their names now
		if ([now[@"pack"] boolValue])
		{
			NSMutableDictionary *merged = [info mutableCopy];
			merged[@"vehicles"] = now[@"vehicles"] ?: @[];
			merged[@"peds"] = now[@"peds"] ?: @[];
			info = merged;
		}
	}
	NSString *folder = ModFolder(name);
	NSString *clash = DeviceClash(name, info[@"device"]);
	if (!folder) folder = [ModsDir() stringByAppendingPathComponent:clash ? [@"_" stringByAppendingString:name] : name];
	if (clash && ![folder.lastPathComponent hasPrefix:@"_"])
	{
		NSString *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:name]];
		if ([fm moveItemAtPath:folder toPath:off error:nil]) folder = off;
	}
	if (clash)
		*problem = [NSString stringWithFormat:@"%@ is switched off: %@ uses the same name inside (%@). Switch %@ off to use it.", name, clash, info[@"device"], clash];
	NSString *dst = [folder stringByAppendingPathComponent:@"dlc.rpf"];
	[fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
	[fm removeItemAtPath:dst error:nil];
	NSError *err = nil;
	if (![fm moveItemAtPath:tmp toPath:dst error:&err])
	{
		*problem = [NSString stringWithFormat:@"%@: %@", name, err.localizedDescription];
		return nil;
	}
	if (info[@"level"])	// 2026-11-05 (game batch 134): a level pack's altLevels.xml and gameconfig.xml come out of the
	{					// archive, for the game's -altLevelsXml and -altGameConfig (the GTA VI page writes the options)
		if (FILE *f = fopen(dst.fileSystemRepresentation, "rb"))
		{
			std::map<std::string, RpfFile> files;
			if (RpfFiles(f, files, nullptr))
			{
				NSDictionary *take = @{@"altLevels.xml": info[@"altLevels"] ?: @"altLevels.xml",
				                       @"gameconfig.xml": info[@"gameconfig"] ?: @""};
				for (NSString *as in [take.allKeys sortedArrayUsingSelector:@selector(compare:)])
				{
					const RpfFile *e = [take[as] length] ? RpfFind(files, take[as]) : nullptr;
					NSData *d = e ? RpfRead(f, *e) : nil;
					if (d) [d writeToFile:[folder stringByAppendingPathComponent:as] atomically:YES];
				}
			}
			fclose(f);
		}
	}
	NSArray *vehicles = info[@"vehicles"] ?: @[], *peds = info[@"peds"] ?: @[];
	NSDictionary *a = [fm attributesOfItemAtPath:dst error:nil];
	NSString *title = [info[@"title"] isKindOfClass:NSString.class] && [info[@"title"] length] ? info[@"title"] : name;	// a release's mod.json
	NSMutableDictionary *json = [@{@"format": @1, @"kind": @"addon", @"name": name, @"title": title,
	                               @"device": info[@"device"] ?: @"", @"nameHash": info[@"nameHash"] ?: @"", @"vehicles": vehicles, @"peds": peds,
	                               @"etc": @NO, @"bytes": a[NSFileSize] ?: @0, @"source": source ?: @""} mutableCopy];
	if (info[@"maps"])	// a map pack (ImportMapFiles): how many .ymap files
	{
		json[@"kind"] = @"map";
		json[@"maps"] = info[@"maps"];
	}
	if (info[@"level"])	// 2026-11-05 (game batch 134): a level pack (make_universal_rpf_test_pack.py): the level it boots the game into
	{
		json[@"kind"] = @"level";
		json[@"level"] = info[@"level"];
		if ([info[@"startup"] length]) json[@"startup"] = info[@"startup"];
	}
	NSArray *clothes = info[@"clothes"] ?: @[];	// 2026-10-30: whose clothes it adds
	if (clothes.count) json[@"clothes"] = clothes;
	[[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[folder stringByAppendingPathComponent:@"mod.json"] atomically:YES];
	NSMutableArray<NSString *> *what = [NSMutableArray array];
	for (NSArray *list : { vehicles, peds })
	{
		if (!list.count) continue;
		NSMutableArray *models = [NSMutableArray array];
		for (NSDictionary *v in list) [models addObject:v[@"model"]];
		[what addObject:[NSString stringWithFormat:@"%lu %@%@ (%@)", (unsigned long)list.count, list == vehicles ? @"vehicle" : @"character",
		                 list.count == 1 ? @"" : @"s", [models componentsJoinedByString:@", "]]];
	}
	if (clothes.count)
		[what addObject:[NSString stringWithFormat:@"clothes for %@ (wear them from the trainer's Clothes page)", [clothes componentsJoinedByString:@", "]]];
	if (id maps = info[@"maps"])	// make_mod_rpf.py map's details, ImportMapFiles' count
	{
		const int n = [maps isKindOfClass:NSDictionary.class] ? (int)[maps count] : [maps respondsToSelector:@selector(intValue)] ? [maps intValue] : 0;
		[what addObject:[NSString stringWithFormat:@"a map pack (%d map file%@)", n, n == 1 ? @"" : @"s"]];
	}
	if (info[@"level"])	// 2026-11-05 (game batch 134): the whole map the game boots into (the GTA VI page's Play)
		[what addObject:[NSString stringWithFormat:@"a level (%@): the map the game boots into", info[@"level"]]];
	NSString *line = what.count ? [NSString stringWithFormat:@"%@: %@", name, [what componentsJoinedByString:@", "]]
	                            : [NSString stringWithFormat:@"%@ (no vehicles or characters in it)", name];
	return note.length ? [line stringByAppendingFormat:@"; %@", note] : line;
}

// ------------------------------------------------ replacement packages (2026-10-27, game batch 93)
// An OpenIV package that changes the game's own files (Gore, R.E.R., DriveV: no dlc.rpf of its own) becomes one mods
// archive, mods/<name>.rpf, laid out as make_mod_rpf.py import-oiv lays it out: update.rpf's files where they are,
// common.rpf's under common/, x64?.rpf's under x64/, archives inside as archives inside, x64/textures/*.ytd where they
// are (the game reads those by path) and other loose resources in x64/mods/<name>_assets.rpf (overlaid by name), a
// mod.json at its root. Lists made for a newer game (handling.meta, vehicles.meta, carvariations) are kept to this
// game's cars as the tool keeps them (DriveV's 788 handling records overflow the game's pool: it quits at start). Left
// to make_mod_rpf.py on a computer: <xml>/<text> edits of the game's files, a download's lower-resolution variants;
// DXMT converts BC textures as they load.
struct XmlEl { std::string tag, text; std::vector<std::pair<std::string, std::string>> attrs; std::vector<XmlEl> kids; };
@interface MPLXmlTree : NSObject <NSXMLParserDelegate>
{
@public
	XmlEl root;
	std::vector<XmlEl *> open;	// the elements being read: a parent's kids only grow once its open child is closed
}
@end
@implementation MPLXmlTree
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qname
    attributes:(NSDictionary<NSString *, NSString *> *)attributes
{
	XmlEl &parent = open.empty() ? root : *open.back();
	parent.kids.emplace_back();
	XmlEl &e = parent.kids.back();
	e.tag = name.UTF8String;
	for (NSString *k in attributes) e.attrs.emplace_back(k.UTF8String, attributes[k].UTF8String);
	open.push_back(&e);
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)uri qualifiedName:(NSString *)qname
{
	if (!open.empty()) open.pop_back();
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)s
{
	if (!open.empty()) open.back()->text += s.UTF8String;
}
- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)d
{
	if (!open.empty()) open.back()->text.append((const char *)d.bytes, d.length);
}
@end
static bool XmlParse(NSData *data, XmlEl &out)
{
	if (!data.length) return false;
	MPLXmlTree *tree = [MPLXmlTree new];
	NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
	parser.delegate = tree;
	if (![parser parse] || tree->root.kids.empty()) return false;
	out = std::move(tree->root.kids[0]);
	return true;
}
static std::string Lower(std::string s)
{
	for (char &c : s) c = (char)tolower((unsigned char)c);
	return s;
}
static std::string Trim(const std::string &s)
{
	const size_t a = s.find_first_not_of(" \t\r\n"), b = s.find_last_not_of(" \t\r\n");
	return a == std::string::npos ? std::string() : s.substr(a, b - a + 1);
}
static std::string Join(const std::vector<std::string> &parts, const char *sep)
{
	std::string out;
	for (size_t i = 0; i < parts.size(); i++) out += (i ? sep : "") + parts[i];
	return out;
}
static std::vector<std::string> OivParts(const std::string &s)	// "\update\update.rpf" or "a/b": the names in it
{
	std::vector<std::string> out;
	std::string part;
	for (char c : Trim(s))
	{
		if (c != '\\' && c != '/') { part += c; continue; }
		if (!part.empty()) out.push_back(part);
		part.clear();
	}
	if (!part.empty()) out.push_back(part);
	return out;
}
static bool EndsWithI(const std::string &s, const char *end)	// 2026-11-04
{
	const size_t n = strlen(end);
	return s.size() >= n && !strcasecmp(s.c_str() + s.size() - n, end);
}
static const XmlEl *XmlChild(const XmlEl &e, const char *tag)
{
	for (const XmlEl &k : e.kids)
		if (!strcasecmp(k.tag.c_str(), tag)) return &k;
	return nullptr;
}
static std::string XmlAttr(const XmlEl &e, const char *name)
{
	for (const auto &a : e.attrs)
		if (!strcasecmp(a.first.c_str(), name)) return a.second;
	return std::string();
}
static std::string XmlText(const XmlEl &e, const char *tag)
{
	const XmlEl *k = XmlChild(e, tag);
	return k ? Trim(k->text) : std::string();
}
static void XmlWrite(const XmlEl &e, std::string &out, int depth)
{
	auto escape = [&](const std::string &s) {
		for (char c : s)
			switch (c)
			{
			case '&': out += "&amp;"; break;
			case '<': out += "&lt;"; break;
			case '>': out += "&gt;"; break;
			case '"': out += "&quot;"; break;
			default: out += c;
			}
	};
	out.append((size_t)depth * 2, ' ');
	out += '<' + e.tag;
	for (const auto &a : e.attrs)
	{
		out += ' ' + a.first + "=\"";
		escape(a.second);
		out += '"';
	}
	const std::string text = Trim(e.text);
	if (e.kids.empty() && text.empty()) { out += " />\n"; return; }
	out += '>';
	if (e.kids.empty())
	{
		escape(text);
		out += "</" + e.tag + ">\n";
		return;
	}
	out += '\n';
	for (const XmlEl &k : e.kids) XmlWrite(k, out, depth + 1);
	out.append((size_t)depth * 2, ' ');
	out += "</" + e.tag + ">\n";
}

// A mods archive as it's written: folders, files and resources (each in a file of its own until then), archives
// inside (a tree of their own, or a plain archive file copied as it is)
struct ModNode
{
	enum Kind { Dir, File, Res, Rpf } kind = Dir;
	std::string name;	// lower case, as the archive stores it
	std::string path;	// File, Res, an Rpf copied as it is: where the bytes are
	uint64_t offset = 0;	// 2026-10-27: where in that file (an entry of an archive read by RpfTree)
	uint64_t size = 0;
	uint32_t inflated = 0;	// a File stored deflated (as an archive keeps it): its size once inflated
	uint32_t sysFlags = 0, gfxFlags = 0;
	std::map<std::string, ModNode> kids;	// by name: the game binary-searches a folder's entries
};
static uint64_t Align512(uint64_t n) { return (n + 511) & ~(uint64_t)511; }
static uint64_t SegSize(uint32_t flags)	// datResourceInfo::Sizes::GetSize with the PC leaf size (make_mod_rpf.py seg_size)
{
	const uint64_t leaf = 8192ull << (flags & 0xF);
	uint64_t size = ((((flags >> 4) & 1) << 4) + (((flags >> 5) & 3) << 3) + (((flags >> 7) & 0xF) << 2) + (((flags >> 11) & 0x3F) << 1)
	                 + ((flags >> 17) & 0x7F)) * leaf;
	for (int bit = 24, div = 2; bit <= 27; bit++, div *= 2)
		if ((flags >> bit) & 1) size += leaf / div;
	return size;
}
static ModNode *ModFind(ModNode &root, const std::vector<std::string> &parts)	// game batch 96: the node at parts, else null
{
	ModNode *at = &root;
	for (const std::string &p : parts)
	{
		const auto it = at->kids.find(Lower(p));
		if (it == at->kids.end()) return nullptr;
		at = &it->second;
	}
	return at;
}
static void ModPut(ModNode &root, const std::vector<std::string> &parts, ModNode n)
{
	ModNode *at = &root;
	for (size_t i = 0; i + 1 < parts.size(); i++)
	{
		const std::string k = Lower(parts[i]);
		ModNode &child = at->kids[k];
		if (child.name.empty())
		{
			child.name = k;
			child.kind = k.size() > 4 && !k.compare(k.size() - 4, 4, ".rpf") ? ModNode::Rpf : ModNode::Dir;
		}
		at = &child;
	}
	n.name = Lower(parts.back());
	at->kids[n.name] = std::move(n);
}
// Copies a file's size bytes to out; a resource over 16 MB gets its size in its header's spare bytes (rage's packfile
// builder does that: the table's field has 24 bits)
static bool CopyInto(FILE *out, const std::string &path, uint64_t offset, uint64_t size, bool bigResource)
{
	FILE *in = fopen(path.c_str(), "rb");
	if (!in) return false;
	if (fseeko(in, (off_t)offset, SEEK_SET)) { fclose(in); return false; }
	std::vector<uint8_t> buf(1 << 20);
	uint64_t left = size;
	bool ok = true, first = true;
	while (ok && left)
	{
		const size_t n = fread(buf.data(), 1, (size_t)std::min<uint64_t>(left, buf.size()), in);
		if (!n) { ok = false; break; }
		if (first && bigResource && n >= 16)
		{
			buf[2] = (uint8_t)(size >> 24);
			buf[5] = (uint8_t)(size >> 16);
			buf[14] = (uint8_t)(size >> 8);
			buf[7] = (uint8_t)size;
		}
		first = false;
		ok = fwrite(buf.data(), 1, n, out) == n;
		left -= n;
	}
	fclose(in);
	return ok;
}
// Writes the archive whose root is dir at base, as make_mod_rpf.py write_archive does: entries breadth first (a
// folder's children together, sorted), the names after the table, data on 512-byte blocks with 16 spare bytes after
// each (the streamer reads past a resource's end); *length = its length
static bool RpfWrite(FILE *out, uint64_t base, const ModNode &dir, uint64_t *length)
{
	std::vector<const ModNode *> entries{&dir};
	std::vector<uint32_t> first{0}, count{0};
	for (size_t i = 0; i < entries.size(); i++)
	{
		if (i && entries[i]->kind != ModNode::Dir) continue;
		first[i] = (uint32_t)entries.size();
		count[i] = (uint32_t)entries[i]->kids.size();
		for (const auto &kv : entries[i]->kids)
		{
			entries.push_back(&kv.second);
			first.push_back(0);
			count.push_back(0);
		}
	}
	std::vector<uint32_t> nameAt(entries.size(), 0);
	uint32_t shift = 0;
	std::string names;
	for (;;)	// name offsets have 16 bits: in units of 1 << shift for a big heap
	{
		names.assign(1, '\0');
		for (size_t i = 1; i < entries.size(); i++)
		{
			while (names.size() % (1u << shift)) names += '\0';
			nameAt[i] = (uint32_t)names.size();
			names += entries[i]->name;
			names += '\0';
		}
		if (names.size() <= ((size_t)0xFFFF << shift) || shift == 7) break;
		shift++;
	}
	while (names.size() % 16) names += '\0';
	uint64_t pos = Align512(16 + 16 * (uint64_t)entries.size() + names.size());
	std::vector<uint8_t> toc(entries.size() * 16);
	for (size_t i = 0; i < entries.size(); i++)
	{
		const ModNode *e = entries[i];
		uint64_t lo = nameAt[i] >> shift;
		uint32_t a = 0, b = 0;
		if (!i || e->kind == ModNode::Dir)
		{
			lo |= (uint64_t)0x7FFFFF << 40;
			a = first[i];
			b = count[i];
		}
		else
		{
			uint64_t n = e->size;
			if (fseeko(out, (off_t)(base + pos), SEEK_SET)) return false;
			if (e->kind == ModNode::Rpf && e->path.empty())
			{
				if (!RpfWrite(out, base + pos, *e, &n)) return false;
			}
			else if (!CopyInto(out, e->path, e->offset, n, e->kind == ModNode::Res && n >= 0xFFFFFF))
				return false;
			lo |= (pos >> 9) << 40;
			if (e->kind == ModNode::Res)
			{
				lo |= std::min<uint64_t>(n, 0xFFFFFF) << 16 | 1ull << 63;
				a = e->sysFlags;
				b = e->gfxFlags;
			}
			else if (e->kind == ModNode::File && e->inflated)	// kept deflated: its stored size, then its size
			{
				lo |= std::min<uint64_t>(n, 0xFFFFFF) << 16;
				a = e->inflated;
			}
			else
				a = (uint32_t)n;	// a file, an archive inside: its length
			const uint64_t end = pos + n;
			pos = Align512(end);
			if (pos - end < 16) pos += 512;
		}
		memcpy(&toc[i * 16], &lo, 8);
		memcpy(&toc[i * 16 + 8], &a, 4);
		memcpy(&toc[i * 16 + 12], &b, 4);
	}
	const uint8_t zero = 0;
	const uint32_t header[4] = { kRPF7, (uint32_t)entries.size(), (uint32_t)names.size() | shift << 28, 0 };
	if (fseeko(out, (off_t)(base + pos - 1), SEEK_SET) || fwrite(&zero, 1, 1, out) != 1) return false;
	if (fseeko(out, (off_t)base, SEEK_SET) || fwrite(header, 4, 4, out) != 4 || fwrite(toc.data(), 1, toc.size(), out) != toc.size() ||
	    fwrite(names.data(), 1, names.size(), out) != names.size())
		return false;
	*length = pos;
	return true;
}
// A raw resource (RSC7 + its segments, as rpf_extract.py writes them) deflated, as archives keep resources
static bool DeflateResource(ModNode &n, NSString *work)
{
	NSData *raw = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:n.path.c_str()]];
	if (raw.length < 16) return false;
	z_stream z = {};
	if (deflateInit2(&z, 9, Z_DEFLATED, -15, 9, Z_DEFAULT_STRATEGY) != Z_OK) return false;
	std::vector<uint8_t> out(deflateBound(&z, raw.length - 16) + 16);
	memcpy(out.data(), raw.bytes, 16);
	z.next_in = (Bytef *)raw.bytes + 16;
	z.avail_in = (uInt)(raw.length - 16);
	z.next_out = out.data() + 16;
	z.avail_out = (uInt)(out.size() - 16);
	const int r = deflate(&z, Z_FINISH);
	const size_t length = 16 + z.total_out;
	deflateEnd(&z);
	NSString *dst = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	if (r != Z_STREAM_END || ![[NSData dataWithBytes:out.data() length:length] writeToFile:dst atomically:NO]) return false;
	n.path = dst.fileSystemRepresentation;
	n.size = length;
	return true;
}
// What a file unpacked from a package is: a resource (its flags), a plain archive (copied as it is), else a file;
// false for an archive encrypted for the PC
static bool ModFromFile(NSString *path, ModNode &n, NSString *work)
{
	n.path = path.fileSystemRepresentation;
	n.size = [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileSize] unsignedLongLongValue];
	n.kind = ModNode::File;
	uint32_t h[4] = {};
	FILE *f = fopen(n.path.c_str(), "rb");
	const size_t got = f ? fread(h, 1, 16, f) : 0;
	if (f) fclose(f);
	if (got == 16 && h[0] == 0x37435352)	// "RSC7"
	{
		n.kind = ModNode::Res;
		n.sysFlags = h[2];
		n.gfxFlags = h[3];
		if (n.size - 16 == SegSize(h[2]) + SegSize(h[3])) return DeflateResource(n, work);
	}
	else if (got == 16 && h[0] == kRPF7)
	{
		if (h[3] && h[3] != kOPEN) return false;
		n.kind = ModNode::Rpf;
	}
	return true;
}
static bool PackPresent(const std::string &pack)	// a DLC pack this game's data has
{
	NSString *name = [NSString stringWithUTF8String:Lower(pack).c_str()];
	for (NSString *d in @[@"update/x64/dlcpacks", @"x64/dlcpacks"])
		if ([NSFileManager.defaultManager fileExistsAtPath:[[[GameDir() stringByAppendingPathComponent:d] stringByAppendingPathComponent:name]
		                                                     stringByAppendingPathComponent:@"dlc.rpf"]])
			return true;
	return false;
}

struct OivImport
{
	FILE *zip = nullptr;
	std::map<std::string, const ZipEntry *> entries;	// by lower-case name, '/' between folders
	std::string content;	// the package's content folder in the zip: "content/", "install/content/"
	NSString *work = nil;	// where what's needed is unpacked
	ModNode root;
	std::map<std::string, bool> fromTU, said, missingPacks;
	std::vector<std::string> leftOut, changed;
	int files = 0, edits = 0;
	bool scriptsElsewhere = false;	// 2026-11-04: its scripts\ files went to the ScriptHook pack (ImportOivScripts)
	void Skip(const std::string &line)
	{
		if (said[line]) return;
		said[line] = true;
		leftOut.push_back(line);
	}
};
// Where a path below the game folder (archives inside named in it) lands in a mods archive: 0 the title update's,
// 1 a base archive's, 2 a DLC pack's (*pack), -1 left out (*why)
static int OivPlace(std::vector<std::string> parts, std::vector<std::string> &out, std::string *pack, std::string *why)
{
	std::vector<std::string> low;
	for (const std::string &p : parts) low.push_back(Lower(p));
	if (!low.empty() && low[0] == "mods")	// OpenIV's mods folder holds the same paths
	{
		parts.erase(parts.begin());
		low.erase(low.begin());
	}
	if (low.size() >= 2 && low[0] == "update" && (low[1] == "update.rpf" || low[1] == "update2.rpf"))
	{
		out.assign(parts.begin() + 2, parts.end());
		return 0;
	}
	if (!low.empty() && (low[0] == "common.rpf" || (low[0].size() == 8 && !low[0].compare(0, 3, "x64") && low[0][3] >= 'a' && low[0][3] <= 'w' &&
	                                                !low[0].compare(4, 4, ".rpf"))))
	{
		out.assign(1, low[0] == "common.rpf" ? "common" : "x64");
		out.insert(out.end(), parts.begin() + 1, parts.end());
		return 1;
	}
	const auto d = std::find(low.begin(), low.end(), "dlcpacks");
	const auto r = d == low.end() ? low.end() : std::find(d, low.end(), "dlc.rpf");
	if (r != low.end() && r - d >= 2)
	{
		*pack = parts[(size_t)(d - low.begin()) + 1];
		out.assign(parts.begin() + (r - low.begin()) + 1, parts.end());
		return 2;
	}
	const std::string &last = low.empty() ? std::string() : low.back();
	*why = Join(parts, "\\") + (last.size() > 4 && (!last.compare(last.size() - 4, 4, ".asi") || !last.compare(last.size() - 4, 4, ".dll")) ? ": a script mod's file (Script Hook V)"
	                            : low.size() >= 2 && low[0] == "x64" && low[1] == "audio" ? ": audio archives aren't read from the mods folder yet"
	                            : ": a file in the game folder, not in an archive the mods folder covers");
	return -1;
}
// ------------------------------------------------ language mods (game batch 96, as make_mod_rpf.py lang): PC translations
// replace the game's text, x64/data/lang/american_rel.rpf (whole, or some .gxt2), and are played in English. The game
// lays a mods archive's x64/data/lang/<language>_rel.rpf over its own text, and draws characters its fonts lack with
// the system's
static const char *kTextLanguages[] = { "american", "french", "german", "italian", "spanish", "portuguese", "polish", "russian",
                                        "korean", "chinese", "japanese", "mexican", "chinesesimp" };
static bool TextArchiveName(const std::string &low)	// "american_rel.rpf"
{
	if (low.size() <= 8 || low.compare(low.size() - 8, 8, "_rel.rpf")) return false;
	for (const char *l : kTextLanguages)
		if (low.substr(0, low.size() - 8) == l) return true;
	return false;
}
// The text the game reads from a mods archive: the main text's .gxt2 files and the title update's patch global
static bool TextPath(const std::vector<std::string> &low)
{
	if (low.size() == 5 && low[0] == "x64" && low[1] == "data" && low[2] == "lang")
		return TextArchiveName(low[3]) && low[4].size() > 5 && !low[4].compare(low[4].size() - 5, 5, ".gxt2");
	if (low.size() == 6 && low[0] == "x64" && low[1] == "patch" && low[2] == "data" && low[3] == "lang")
		return TextArchiveName(low[4]) && low[5] == "global.gxt2";
	return false;
}
static uint32_t Joaat(const std::string &s)	// rage's atStringHash: text labels' hashes
{
	uint32_t h = 0;
	for (unsigned char c : s)
	{
		if (c >= 'A' && c <= 'Z') c += 32;
		h += c;
		h += h << 10;
		h ^= h >> 6;
	}
	h += h << 3;
	h ^= h >> 11;
	return h + (h << 15);
}
// A .gxt2's strings by hash, false if it isn't one
static bool Gxt2Read(NSData *d, std::map<uint32_t, std::string> &out)
{
	const uint8_t *b = (const uint8_t *)d.bytes;
	const size_t n = d.length;
	if (n < 16 || memcmp(b, "2TXG", 4)) return false;
	uint32_t count;
	memcpy(&count, b + 4, 4);
	if (16 + (uint64_t)count * 8 > n) return false;
	for (uint32_t i = 0; i < count; i++)
	{
		uint32_t h, off;
		memcpy(&h, b + 8 + i * 8, 4);
		memcpy(&off, b + 12 + i * 8, 4);
		if (off >= n) return false;
		const uint8_t *end = (const uint8_t *)memchr(b + off, 0, n - off);
		if (!end) return false;
		out[h] = std::string((const char *)b + off, end - (b + off));
	}
	return true;
}
// A .gxt2 as the game's: entries sorted by hash (the game binary-searches them), a closing entry with the file's length
static NSData *Gxt2Write(const std::map<uint32_t, std::string> &strings)
{
	const uint32_t count = (uint32_t)strings.size(), head = 16 + count * 8;
	std::string body, out(head, '\0');
	memcpy(&out[0], "2TXG", 4);
	memcpy(&out[4], &count, 4);
	uint32_t i = 0;
	for (const auto &kv : strings)
	{
		const uint32_t off = head + (uint32_t)body.size();
		memcpy(&out[8 + i * 8], &kv.first, 4);
		memcpy(&out[12 + i * 8], &off, 4);
		body += kv.second;
		body += '\0';
		i++;
	}
	const uint32_t total = head + (uint32_t)body.size();
	memcpy(&out[8 + count * 8], "2TXG", 4);
	memcpy(&out[12 + count * 8], &total, 4);
	out += body;
	return [NSData dataWithBytes:out.data() length:out.size()];
}
// OpenIV's text form of a .gxt2 ("LABEL = text" or "0xHASH = text" lines)
static bool OxtRead(NSData *d, std::map<uint32_t, std::string> &out)
{
	std::string s((const char *)d.bytes, d.length);
	if (s.size() >= 3 && !memcmp(s.data(), "\xEF\xBB\xBF", 3)) s.erase(0, 3);
	size_t at = 0;
	while (at < s.size())
	{
		size_t end = s.find('\n', at);
		if (end == std::string::npos) end = s.size();
		std::string line = s.substr(at, end - at);
		at = end + 1;
		while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) line.pop_back();
		size_t k = 0;
		while (k < line.size() && (line[k] == ' ' || line[k] == '\t')) k++;
		const size_t eq = line.find(" = ", k);
		if (eq == std::string::npos || eq == k) continue;
		const std::string key = line.substr(k, eq - k);
		if (!key.compare(0, 2, "//") || key[0] == '#') continue;
		uint32_t h;
		if (key.size() > 2 && key.size() <= 10 && key[0] == '0' && (key[1] == 'x' || key[1] == 'X') &&
		    key.find_first_not_of("0123456789abcdefABCDEF", 2) == std::string::npos)
			h = (uint32_t)strtoul(key.c_str() + 2, nullptr, 16);
		else
			h = Joaat(key);
		out[h] = line.substr(eq + 3);
	}
	return !out.empty();
}
// OpenIV packages bring a copy of fontmap.xml (the font names per language), often an older game's: its lines go into
// the game's own file, whose newer fonts stay. Nil when that's the game's file as it is
static NSData *FontmapMerge(NSData *mine, NSData *theirs)
{
	auto lines = [](NSData *d) {
		std::vector<std::string> out;
		std::string s((const char *)d.bytes, d.length), line;
		for (char c : s)
		{
			if (c == '\n') { out.push_back(line); line.clear(); }
			else if (c != '\r') line += c;
		}
		if (!line.empty()) out.push_back(line);
		return out;
	};
	auto key = [](const std::string &l) {	// <efigs name="$Font2" ...: "efigs $font2"
		size_t a = l.find_first_not_of(" \t");
		if (a == std::string::npos || l[a] != '<') return std::string();
		const size_t b = l.find_first_of(" \t", a);
		const size_t n = l.find("name=\"", a), e = n == std::string::npos ? n : l.find('"', n + 6);
		if (b == std::string::npos || n == std::string::npos || e == std::string::npos) return std::string();
		return Lower(l.substr(a + 1, b - a - 1) + " " + l.substr(n + 6, e - n - 6));
	};
	auto norm = [](const std::string &l) {
		std::string out;
		bool space = false;
		for (char c : l)
		{
			if (c == ' ' || c == '\t') { space = !out.empty(); continue; }
			if (space) out += ' ';
			space = false;
			out += c;
		}
		return out;
	};
	std::vector<std::string> game = lines(theirs);
	std::map<std::string, size_t> index;
	for (size_t i = 0; i < game.size(); i++)
		if (!key(game[i]).empty()) index[key(game[i])] = i;
	bool changed = false;
	std::vector<std::string> added;
	for (const std::string &l : lines(mine))
	{
		const std::string k = key(l);
		if (k.empty()) continue;
		const auto it = index.find(k);
		if (it == index.end()) { added.push_back(l); changed = true; }
		else if (norm(game[it->second]) != norm(l)) { game[it->second] = l; changed = true; }
	}
	if (!changed) return nil;
	size_t end = game.size();
	for (size_t i = 0; i < game.size(); i++)
		if (game[i].find("</font_lib>") != std::string::npos) end = i;
	game.insert(game.begin() + end, added.begin(), added.end());
	std::string out;
	for (const std::string &l : game) out += l + "\r\n";
	return [NSData dataWithBytes:out.data() length:out.size()];
}

// A tree path the mods folder can't serve yet (audio and text archives, the title update's patches of DLC packs)
static bool OivBlocked(OivImport &imp, const std::vector<std::string> &out, const std::string &label)
{
	std::vector<std::string> low;
	for (const std::string &p : out) low.push_back(Lower(p));
	if (low.size() >= 2 && low[0] == "x64" && low[1] == "audio") { imp.Skip(label + ": audio archives aren't read from the mods folder yet"); return true; }
	if (((low.size() > 4 && low[0] == "x64" && low[1] == "data" && low[2] == "lang") ||
	     (low.size() > 5 && low[0] == "x64" && low[1] == "patch" && low[2] == "data" && low[3] == "lang")) && !TextPath(low))
	{
		imp.Skip(label + ": only the main text (<language>_rel.rpf's .gxt2 files) is read from the mods folder");
		return true;
	}
	if (low.size() > 2 && low[0] == "dlc_patch")
	{
		if (!PackPresent(low[1])) imp.missingPacks[low[1]] = true;
		else imp.Skip("dlc_patch\\" + out[1] + ": the title update's patch of a DLC pack isn't read from the mods folder yet");
		return true;
	}
	return false;
}
static void OivAdd(OivImport &imp, std::vector<std::string> out, int kind, const std::string &pack, const XmlEl &add, const std::string &label)
{
	if (kind == 2 && !PackPresent(pack)) { imp.Skip("the DLC pack " + pack + ": this game's data doesn't have it (online content)"); return; }
	std::string source = Lower(imp.content + Join(OivParts(XmlAttr(add, "source")), "/"));
	const auto it = imp.entries.find(source);
	if (it == imp.entries.end()) { imp.Skip(label + ": not in the package"); return; }
	NSString *tmp = [imp.work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	ModNode n;
	if (!ZipExtract(imp.zip, *it->second, tmp.fileSystemRepresentation)) { imp.Skip(label + ": couldn't be unpacked"); return; }
	if (!ModFromFile(tmp, n, imp.work)) { imp.Skip(label + ": an archive encrypted for the PC (make_mod_rpf.py on a computer)"); return; }
	if (kind == 2)	// a DLC pack's: its models and textures by name, wherever the game has them
	{
		if (n.kind != ModNode::Res) { imp.Skip(label + ": a file of the DLC pack " + pack + " (only its models and textures can be replaced)"); return; }
		out = {"x64", "mods", "dlc_" + Lower(pack), out.empty() ? label : out.back()};
		kind = 0;
	}
	if (out.empty() || OivBlocked(imp, out, label)) return;
	const std::string key = Lower(Join(out, "/"));
	if (kind == 1 && imp.fromTU[key]) return;	// the package also adds the title update's copy: the game reads that one
	if (kind == 0) imp.fromTU[key] = true;
	ModPut(imp.root, out, std::move(n));
	imp.files++;
}
static void OivRun(OivImport &imp, const XmlEl &el, const std::vector<std::string> *prefix, int kind, const std::string &pack)
{
	for (const XmlEl &c : el.kids)
	{
		const std::string tag = Lower(c.tag);
		if (tag == "defragmentation") continue;
		if (tag == "archive")
		{
			const std::vector<std::string> parts = OivParts(XmlAttr(c, "path"));
			std::vector<std::string> out;
			std::string p = pack, why;
			int k = kind;
			if (prefix)
			{
				out = *prefix;
				out.insert(out.end(), parts.begin(), parts.end());
			}
			else if ((k = OivPlace(parts, out, &p, &why)) < 0)
			{
				imp.Skip(why);
				continue;
			}
			OivRun(imp, c, &out, k, p);
			continue;
		}
		const std::vector<std::string> target = OivParts(tag == "xml" || tag == "text" ? XmlAttr(c, "path") : c.text);
		if (target.empty()) continue;
		const std::string label = Join(target, "\\");
		std::vector<std::string> out;
		std::string p = pack, why;
		int k = kind;
		if (prefix)
		{
			out = *prefix;
			out.insert(out.end(), target.begin(), target.end());
		}
		else	// directly in <content>: a path below the game folder
		{
			size_t rpf = 0;
			while (rpf < target.size() && !(target[rpf].size() > 4 && !Lower(target[rpf]).compare(target[rpf].size() - 4, 4, ".rpf"))) rpf++;
			if (tag == "add" && rpf + 1 == target.size())
			{
				if (Lower(label).find("dlcpacks") != std::string::npos && imp.scriptsElsewhere) continue;	// imported as its own mod already
				imp.Skip(label + (Lower(label).find("dlcpacks") != std::string::npos ? ": an add-on pack" : ": replaces a whole archive of the game (make_mod_rpf.py on a computer)"));
				continue;
			}
			// 2026-11-04: a script mod's package: its scripts\ files (and an update's deletes there) went to the ScriptHook
			// pack, its .asi plugins are Windows code (ImportOivScripts said so)
			if (imp.scriptsElsewhere && rpf >= target.size() && (Lower(target[0]) == "scripts" || EndsWithI(label, ".asi")))
				continue;
			if (rpf >= target.size())	// no archive in the path: a loose file of the game folder
			{
				OivPlace(target, out, &p, &why);
				imp.Skip(why);
				continue;
			}
			if ((k = OivPlace(std::vector<std::string>(target.begin(), target.begin() + (long)rpf + 1), out, &p, &why)) < 0)
			{
				imp.Skip(why);
				continue;
			}
			out.insert(out.end(), target.begin() + (long)rpf + 1, target.end());
		}
		if (tag == "add")
			OivAdd(imp, out, k, p, c, label);
		else if (tag == "xml" || tag == "text")
		{
			const std::string low = Lower(label);
			if (low.size() >= 11 && !low.compare(low.size() - 11, 11, "dlclist.xml")) { if (!imp.scriptsElsewhere) imp.Skip(label + ": adds a DLC pack to the game's list (an add-on pack)"); }
			// 2026-11-04: pool sizes raised for big mod setups (the GTA VI-Inspired HUD's): the mods folder's packs load without
			else if (low.size() >= 14 && !low.compare(low.size() - 14, 14, "gameconfig.xml")) imp.Skip(label + ": raises the game's pool sizes (not needed for these packs)");
			else imp.edits++;
		}
		else if (tag == "delete")
			imp.Skip(label + ": deleted by the package; a mod can only add or replace files");
		else
			imp.Skip("assembly.xml: <" + c.tag + "> isn't something the launcher knows");
	}
}

// The game's own files for the checks below, read once per import: update.rpf over common.rpf
struct GameFileCache
{
	bool read = false;
	FILE *tu = nullptr, *common = nullptr;
	std::map<std::string, RpfFile> tuFiles, commonFiles;
	~GameFileCache()
	{
		if (tu) fclose(tu);
		if (common) fclose(common);
	}
	NSData *Get(const std::string &path)	// a path laid out as update.rpf is
	{
		if (!read)
		{
			read = true;
			if ((tu = fopen([GameDir() stringByAppendingPathComponent:@"update/update.rpf"].fileSystemRepresentation, "rb")) && !RpfFiles(tu, tuFiles, nullptr)) tuFiles.clear();
			if ((common = fopen([GameDir() stringByAppendingPathComponent:@"common.rpf"].fileSystemRepresentation, "rb")) && !RpfFiles(common, commonFiles, nullptr)) commonFiles.clear();
		}
		auto it = tuFiles.find(path);
		if (it != tuFiles.end()) return RpfRead(tu, it->second);
		if (!path.compare(0, 7, "common/") && (it = commonFiles.find(path.substr(7))) != commonFiles.end()) return RpfRead(common, it->second);
		return nil;
	}
};
// Lists that name cars, in files made for a newer game, kept to this game's cars as make_mod_rpf.py trim_to_game keeps
// them: the mod's records for content this game lacks go (online DLC cars: they overflow its pools), the game's own
// records the mod's file lacks come back; new handling the mod's cars use stays, and cars whose .yft the mod brings
static bool OivTrim(OivImport &imp, std::string *problem)
{
	struct Target { std::string path; ModNode *node; const char *list, *key; };
	std::vector<Target> targets;
	std::map<std::string, bool> yfts;
	std::function<void(ModNode &, const std::string &, bool)> walk = [&](ModNode &n, const std::string &path, bool inRpf) {
		for (auto &kv : n.kids)
		{
			ModNode &c = kv.second;
			const std::string p = path.empty() ? kv.first : path + "/" + kv.first;
			if (c.kind == ModNode::Dir || c.kind == ModNode::Rpf) { walk(c, p, inRpf || c.kind == ModNode::Rpf); continue; }
			if (kv.first.size() > 4 && !kv.first.compare(kv.first.size() - 4, 4, ".yft")) yfts[kv.first.substr(0, kv.first.size() - 4)] = true;
			if (c.kind != ModNode::File || inRpf || !p.compare(0, 10, "dlc_patch/")) continue;
			if (kv.first == "handling.meta") targets.push_back({p, &c, "HandlingData", "handlingName"});
			else if (kv.first == "vehicles.meta") targets.push_back({p, &c, "InitDatas", "modelName"});
			else if (kv.first == "carvariations.ymt" || kv.first == "carvariations.meta") targets.push_back({p, &c, "variationData", "modelName"});
		}
	};
	walk(imp.root, "", false);
	if (targets.empty()) return true;
	std::stable_sort(targets.begin(), targets.end(), [](const Target &a, const Target &b) { return a.node->name == "vehicles.meta" && b.node->name != "vehicles.meta"; });
	GameFileCache game;
	XmlEl gameCars;
	if (!XmlParse(game.Get("common/data/levels/gta5/vehicles.meta"), gameCars))
	{
		*problem = "its lists of cars can't be checked: this game's data couldn't be read (start the game once, then import it again)";
		return false;
	}
	std::map<std::string, std::string> cars;	// model -> handling name, of the cars that will be in the game
	auto readCars = [&](const XmlEl &root) {
		cars.clear();
		if (const XmlEl *list = XmlChild(root, "InitDatas"))
			for (const XmlEl &it : list->kids) cars[Lower(XmlText(it, "modelName"))] = Lower(XmlText(it, "handlingId"));
	};
	readCars(gameCars);
	for (Target &t : targets)
	{
		XmlEl mod, own;
		if (!XmlParse([NSData dataWithContentsOfFile:[NSString stringWithUTF8String:t.node->path.c_str()]], mod)) continue;	// binary (PSO): as it is
		XmlEl *list = const_cast<XmlEl *>(XmlChild(mod, t.list));
		if (!list) continue;
		NSData *ownData = game.Get(t.path);
		std::map<std::string, const XmlEl *> ownItems;
		if (ownData.length >= 4 && memcmp(ownData.bytes, "PSIN", 4) && XmlParse(ownData, own))
			if (const XmlEl *ownList = XmlChild(own, t.list))
				for (const XmlEl &it : ownList->kids)
					if (!Lower(XmlText(it, t.key)).empty()) ownItems[Lower(XmlText(it, t.key))] = &it;
		const bool vehicles = t.node->name == "vehicles.meta", handling = t.node->name == "handling.meta";
		std::map<std::string, bool> used, seen;
		for (const auto &c : cars) used[c.second] = true;
		std::vector<XmlEl> kept;
		int dropped = 0, total = 0;
		for (XmlEl &it : list->kids)
		{
			const std::string k = Lower(XmlText(it, t.key));
			if (strcasecmp(it.tag.c_str(), "Item") || k.empty()) { kept.push_back(std::move(it)); continue; }
			total++;
			seen[k] = true;
			const bool keep = ownItems.count(k) || (vehicles ? yfts.count(k) : handling ? used.count(k) : cars.count(k));
			if (keep) kept.push_back(std::move(it));
			else dropped++;
		}
		int added = 0;
		for (const auto &o : ownItems)
			if (!seen.count(o.first)) { kept.push_back(*o.second); added++; }
		list->kids = std::move(kept);
		if (vehicles && t.path == "common/data/levels/gta5/vehicles.meta") readCars(mod);
		if (!dropped && !added) continue;
		std::string xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";
		XmlWrite(mod, xml, 0);
		NSString *dst = [imp.work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		if (![[NSData dataWithBytes:xml.data() length:xml.size()] writeToFile:dst atomically:NO]) continue;
		t.node->path = dst.fileSystemRepresentation;
		t.node->size = xml.size();
		imp.changed.push_back(t.path + ": kept to this game's content: " + std::to_string(total - dropped) + " of the mod's " + std::to_string(total) +
		                      " records" + (dropped ? " (" + std::to_string(dropped) + " for content this data doesn't have left out)" : "") +
		                      (added ? ", " + std::to_string(added) + " of the game's own added back" : ""));
	}
	return true;
}
// Resources in no archive inside go to x64/mods/<name>_assets.rpf (the game overlays them by name), except the ones in
// x64/textures/ (the game registers those by path, platform:/textures/<name>, and reads them through the mods folder)
static int OivLooseToAssets(ModNode &root, const std::string &name)
{
	ModNode assets;
	assets.kind = ModNode::Rpf;
	std::function<void(ModNode &, const std::string &)> walk = [&](ModNode &n, const std::string &path) {
		for (auto it = n.kids.begin(); it != n.kids.end();)
		{
			ModNode &c = it->second;
			const std::string p = path.empty() ? it->first : path + "/" + it->first;
			if (c.kind == ModNode::Dir)
			{
				walk(c, p);
				if (c.kids.empty()) { it = n.kids.erase(it); continue; }
			}
			else if (c.kind == ModNode::Res && p.compare(0, 13, "x64/textures/"))
			{
				assets.kids[it->first] = std::move(c);
				it = n.kids.erase(it);
				continue;
			}
			++it;
		}
	};
	walk(root, "");
	const int count = (int)assets.kids.size();
	if (count) ModPut(root, {"x64", "mods", name + "_assets.rpf"}, std::move(assets));
	return count;
}
static int RepackTree(ModNode &root, NSString *work, std::vector<std::string> &notes);	// 2026-11-05: below (the add-on packs')
// One replacement package (in the zip f; prefix: its folder there, "" when the zip is the .oiv) into mods/<name>.rpf.
// A line in done or problems; false when it holds nothing for the mods folder to take (the caller says why)
// 2026-11-07 (the VI HUD 2.8.0 over 2.7.3: both stayed in the mods folder, the MODS page listed two HUDs): a replacement
// mod's name without its version ("gta_vi-inspired_hud_2_7_3_gta_v_legacy" -> "gta_vi-inspired_hud_gta_v_legacy"): two or
// more groups of digits joined by '_', a 'v' before them too; a name with no such run comes back as it is
static NSString *VersionlessModName(NSString *name)
{
	static NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(^|_)v?[0-9]+(_[0-9]+)+(?=_|$)" options:0 error:nil];
	return [re stringByReplacingMatchesInString:name options:0 range:NSMakeRange(0, name.length) withTemplate:@""];
}
// Another version of the replacement mod `name` (on or off) as its path, else nil: the same name without its version,
// its mod.json a replacement's by the same author
static NSString *OtherVersionOfMod(NSString *name, NSString *author)
{
	NSString *stem = VersionlessModName(name);
	if ([stem isEqualToString:name]) return nil;	// no version in the name: nothing to tell versions apart by
	for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:ModsDir() error:nil] sortedArrayUsingSelector:@selector(compare:)])
	{
		if ([n hasPrefix:@"."] || ![n.pathExtension.lowercaseString isEqualToString:@"rpf"]) continue;
		NSString *base = ([n hasPrefix:@"_"] ? [n substringFromIndex:1] : n).stringByDeletingPathExtension;
		if ([base isEqualToString:name] || ![VersionlessModName(base) isEqualToString:stem]) continue;
		NSString *path = [ModsDir() stringByAppendingPathComponent:n];
		FILE *f = fopen(path.fileSystemRepresentation, "rb");
		if (!f) continue;
		std::map<std::string, RpfFile> files;
		id j = nil;
		if (RpfFiles(f, files, nullptr) && files.count("mod.json"))
			if (NSData *d = RpfRead(f, files["mod.json"]))
				j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
		fclose(f);
		if ([j isKindOfClass:NSDictionary.class] && [j[@"kind"] isEqual:@"replace"] && [j[@"author"] ?: @"" isEqual:author ?: @""])
			return path;
	}
	return nil;
}
static bool ImportReplacementOiv(FILE *f, const std::vector<ZipEntry> &zipEntries, const std::string &prefix, NSData *assembly, NSString *display,
                                 bool optional, NSMutableDictionary *download, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems,
                                 bool scriptsElsewhere = false)
{
	XmlEl package;
	const XmlEl *content = XmlParse(assembly, package) ? XmlChild(package, "content") : nullptr;
	if (!content) return false;
	OivImport imp;
	imp.zip = f;
	imp.scriptsElsewhere = scriptsElsewhere;
	imp.content = Lower(prefix + "content/");
	for (const ZipEntry &e : zipEntries)
	{
		std::string n = Lower(e.name);
		std::replace(n.begin(), n.end(), '\\', '/');
		imp.entries[n] = &e;
	}
	NSFileManager *fm = NSFileManager.defaultManager;
	imp.work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"oiv-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:imp.work withIntermediateDirectories:YES attributes:nil error:nil];
	OivRun(imp, *content, nullptr, 0, "");
	if (!imp.missingPacks.empty())
		imp.Skip("dlc_patch: patches of " + std::to_string(imp.missingPacks.size()) + " DLC packs this game's data doesn't have (online content)");
	const XmlEl *meta = XmlChild(package, "metadata");
	NSString *title = [NSString stringWithUTF8String:(meta ? XmlText(*meta, "name") : std::string()).c_str()] ?: @"";
	if (!title.length) title = display.lastPathComponent.stringByDeletingPathExtension;
	std::string why;
	bool ok = false;
	if (!imp.edits && !imp.files)
	{
		[fm removeItemAtPath:imp.work error:nil];
		return false;
	}
	if (imp.edits)
		[problems addObject:[NSString stringWithFormat:@"%@ edits the game's own files (%d edits): import it with make_mod_rpf.py import-oiv on a computer.", title, imp.edits]];
	else if (!OivTrim(imp, &why))
		[problems addObject:[NSString stringWithFormat:@"%@: %s.", title, why.c_str()]];
	else
		ok = true;
	if (!ok) { [fm removeItemAtPath:imp.work error:nil]; return true; }
	// game batch 96: a translation's copy of fontmap.xml (often an older game's) merged into the game's own, newer one
	if (ModNode *ui = ModFind(imp.root, {"common", "data", "ui"}))
	{
		const auto it = ui->kids.find("fontmap.xml");
		NSData *mine = it != ui->kids.end() && it->second.kind == ModNode::File && !it->second.offset
		             ? [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:it->second.path.c_str()]] : nil;
		GameFileCache game;
		NSData *theirs = mine ? game.Get("common/data/ui/fontmap.xml") : nil;
		if (theirs)
		{
			NSData *merged = FontmapMerge(mine, theirs);
			NSString *dst = [imp.work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
			if (!merged)
			{
				ui->kids.erase(it);
				imp.files--;
				imp.changed.push_back("common/data/ui/fontmap.xml: the same as the game's own, left out");
			}
			else if ([merged writeToFile:dst atomically:NO])
			{
				it->second.path = dst.fileSystemRepresentation;
				it->second.size = merged.length;
				imp.changed.push_back("common/data/ui/fontmap.xml: merged into the game's own (its newer fonts kept)");
			}
		}
	}
	NSString *name = SafeModName(title);
	if (optional && download[@"main"] && ![name hasPrefix:download[@"main"]])	// after the main package in the game's name order: it wins
	{
		name = [NSString stringWithFormat:@"%@_%@", download[@"main"], name];
		if (name.length > 48) name = [name substringToIndex:48];
		title = [NSString stringWithFormat:@"%@: %@", download[@"mainTitle"], title];
	}
	else if (!optional && !download[@"main"])
	{
		download[@"main"] = name;
		download[@"mainTitle"] = title;
	}
	// 2026-11-05 (the user's list: "Vehicle replacement mods support (not just add ons)"): a replaced car's texture
	// dictionaries repacked as an add-on car's are (community .ytd pages too big for the game: "Unable to make space")
	{
		std::vector<std::string> repacked;
		RepackTree(imp.root, imp.work, repacked);
		for (const std::string &l : repacked) imp.changed.push_back(l);
	}
	const int assets = OivLooseToAssets(imp.root, name.UTF8String);
	std::string heavy;	// the resource with the most graphics memory: PC texture packs are made for GPUs with GBs
	uint64_t heavyBytes = 0;
	std::function<void(const ModNode &, const std::string &)> scan = [&](const ModNode &n, const std::string &path) {
		for (const auto &kv : n.kids)
		{
			const std::string p = path.empty() ? kv.first : path + "/" + kv.first;
			if (kv.second.kind == ModNode::Res && SegSize(kv.second.gfxFlags) > heavyBytes) { heavyBytes = SegSize(kv.second.gfxFlags); heavy = p; }
			scan(kv.second, p);
		}
	};
	scan(imp.root, "");
	const bool tooBig = heavyBytes > (64ull << 20);	// Gore's 4K fxdecal.ytd: 248 MB, the Mac's streaming heap refused it
	if (tooBig)
		[problems addObject:[NSString stringWithFormat:@"%@ is switched off: %s needs %llu MB of graphics memory, too much to load. A smaller version can be "
		                     "made on a computer from the download's lower-resolution files (make_mod_rpf.py import-oiv --use).", title, heavy.c_str(),
		                     (unsigned long long)(heavyBytes >> 20)]];
	NSMutableArray *leftOut = [NSMutableArray array], *changed = [NSMutableArray array];
	for (const std::string &l : imp.leftOut) [leftOut addObject:[NSString stringWithUTF8String:l.c_str()] ?: @"?"];
	for (const std::string &l : imp.changed) [changed addObject:[NSString stringWithUTF8String:l.c_str()] ?: @"?"];
	const XmlEl *author = meta ? XmlChild(*meta, "author") : nullptr;
	NSDictionary *json = @{@"format": @1, @"kind": @"replace", @"name": name, @"title": title,
	                       @"author": [NSString stringWithUTF8String:(author ? XmlText(*author, "displayName") : std::string()).c_str()] ?: @"",
	                       @"description": [NSString stringWithUTF8String:(meta ? XmlText(*meta, "description") : std::string()).c_str()] ?: @"",
	                       @"source": display, @"files": @(imp.files), @"assets": @(assets), @"etc": @NO, @"leftOut": leftOut, @"changed": changed};
	NSString *jsonPath = [imp.work stringByAppendingPathComponent:@"mod.json"];
	[[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:jsonPath atomically:NO];
	ModNode modJson;
	ModFromFile(jsonPath, modJson, imp.work);
	ModPut(imp.root, {"mod.json"}, std::move(modJson));
	NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
	FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
	uint64_t length = 0;
	ok = out && RpfWrite(out, 0, imp.root, &length) && !ftruncate(fileno(out), (off_t)length);
	if (out) ok = !fclose(out) && ok;
	[fm removeItemAtPath:imp.work error:nil];
	NSString *on = [ModsDir() stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"rpf"]];
	NSString *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:on.lastPathComponent]];
	NSString *other = OtherVersionOfMod(name, json[@"author"]);	// 2026-11-07: an older (or newer) version of the same package
	const bool otherOff = other && [other.lastPathComponent hasPrefix:@"_"];
	NSString *dst = optional || tooBig || otherOff || [fm fileExistsAtPath:off] ? off : on;	// an update of a mod that's off stays off
	[fm removeItemAtPath:dst error:nil];
	NSError *err = nil;
	if (!ok || ![fm moveItemAtPath:tmp toPath:dst error:&err])
	{
		[fm removeItemAtPath:tmp error:nil];
		[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (%@)", title, err.localizedDescription ?: @"space?"]];
		return true;
	}
	[fm removeItemAtPath:dst == off ? on : off error:nil];	// one copy: the new one
	NSString *line = [NSString stringWithFormat:@"%@: replaces %d of the game's files%@", title, imp.files,
	                  tooBig ? @" (switched off)" : optional ? @" (an option: switched off)" : otherOff ? @" (switched off, as the version before was)" : @""];
	if (other && [fm removeItemAtPath:other error:nil])	// the MODS page lists it once: this version
		line = [line stringByAppendingFormat:@"; in place of %@", [other.lastPathComponent.stringByDeletingPathExtension stringByTrimmingCharactersInSet:
		                                                         [NSCharacterSet characterSetWithCharactersInString:@"_"]]];
	if (imp.leftOut.size())
		line = [line stringByAppendingFormat:@"; %lu part%@ left out (see mod.json)", (unsigned long)imp.leftOut.size(), imp.leftOut.size() == 1 ? @"" : @"s"];
	bool carLists = false, text = ModFind(imp.root, {"x64", "data", "lang"}) || ModFind(imp.root, {"x64", "patch", "data", "lang"});
	for (const std::string &c : imp.changed) carLists |= c.compare(0, 27, "common/data/ui/fontmap.xml:") != 0;
	if (carLists) line = [line stringByAppendingString:@"; its car lists kept to this game's cars"];
	if (text) line = [line stringByAppendingString:@"; with its text: a translation"];	// game batch 96
	[done addObject:line];
	return true;
}

// 2026-11-04 (the user: "get this https://github.com/Geckomacabre/GTA-VI-Inspired-HUD running as a mod"): an OpenIV
// package's ScriptHookV .NET scripts, its <add>s to the game's scripts\ folder, go to the ScriptHook pack's scripts folder
// (where ScriptHookV .NET loads them), its <delete>s there too (an update taking out what an older version left). .asi
// plugins are Windows code and stay out; ViMinimap.asi's work (its minimap drawn in the game's frame) is the add-on's own.
// The package's add-on packs and files inside the game's archives go in as usual (ImportModFile). Returns the files put
// in, -1 if it has scripts that couldn't go in (a problem line says why), 0 if it has none.
static int ImportOivScripts(FILE *f, const std::vector<ZipEntry> &zipEntries, NSData *assembly, NSString *display,
                            NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	XmlEl package;
	const XmlEl *content = XmlParse(assembly, package) ? XmlChild(package, "content") : nullptr;
	if (!content) return 0;
	std::vector<std::pair<std::string, std::string>> adds;	// the file in the zip (lower case), where it goes below scripts/
	std::vector<std::string> deletes, asis;
	for (const XmlEl &c : content->kids)
	{
		const std::string tag = Lower(c.tag);
		if (tag != "add" && tag != "delete") continue;
		const std::vector<std::string> target = OivParts(c.text);
		if (target.empty()) continue;
		if (tag == "add" && target.size() == 1 && EndsWithI(target[0], ".asi")) { asis.push_back(target[0]); continue; }
		if (target.size() < 2 || Lower(target[0]) != "scripts" || EndsWithI(target.back(), ".asi")) continue;
		bool safe = true;
		for (const std::string &part : target) safe &= !part.empty() && part != "." && part != "..";
		if (!safe) continue;
		const std::string rel = Join(std::vector<std::string>(target.begin() + 1, target.end()), "/");
		if (tag == "add") adds.push_back({Lower("content/" + Join(OivParts(XmlAttr(c, "source")), "/")), rel});
		else deletes.push_back(rel);
	}
	if (adds.empty()) return 0;
	const XmlEl *meta = XmlChild(package, "metadata");
	NSString *title = [NSString stringWithUTF8String:(meta ? XmlText(*meta, "name") : std::string()).c_str()] ?: @"";
	if (!title.length) title = display.lastPathComponent.stringByDeletingPathExtension;
	const bool gta6 = !s_gta6InstallRoot.empty();	// 2026-11-05: the GTA VI page's INSTALL: GTA VI's own ScriptHook pack (Gta6Install makes it first)
	NSString *pack = gta6 ? [@(s_gta6InstallRoot.c_str()) stringByAppendingPathComponent:@"scripthook"] : modhost_pack_folder();
	if (!pack)
	{
		[problems addObject:[NSString stringWithFormat:@"%@ is a ScriptHookV .NET mod: import the ScriptHook pack first (GTAV-ScriptHook-Pack.zip), "
		                     "then %@ again.", title, display.lastPathComponent]];
		return -1;
	}
	// the pack it needs: ScriptHookV .NET 3.7 with the System.Drawing and WPF stand-ins (the pack of 4 Nov 2026 on)
	NSDictionary *packJson = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[pack stringByAppendingPathComponent:@"mod.json"]] ?: [NSData data]
	                                                         options:0 error:nil];
	NSString *version = [packJson isKindOfClass:NSDictionary.class] && [packJson[@"version"] isKindOfClass:NSString.class] ? packJson[@"version"] : @"";
	const NSRange at = [version rangeOfString:@"port "];
	if (at.location == NSNotFound || [[version substringFromIndex:NSMaxRange(at)] compare:@"2026-11-04"] == NSOrderedAscending)
		[problems addObject:[NSString stringWithFormat:@"%@ needs a newer ScriptHook pack (ScriptHookV .NET 3.7, System.Drawing): import the new "
		                     "GTAV-ScriptHook-Pack.zip too.", title]];
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *scripts = [pack stringByAppendingPathComponent:@"scripts"];
	for (const std::string &d : deletes) [fm removeItemAtPath:[scripts stringByAppendingPathComponent:@(d.c_str())] error:nil];
	std::map<std::string, const ZipEntry *> byName;
	for (const ZipEntry &e : zipEntries)
	{
		std::string n = Lower(e.name);
		std::replace(n.begin(), n.end(), '\\', '/');
		byName[n] = &e;
	}
	int files = 0, failed = 0;
	for (const auto &a : adds)
	{
		const auto it = byName.find(a.first);
		if (it == byName.end()) { failed++; continue; }
		NSString *dst = [scripts stringByAppendingPathComponent:@(a.second.c_str())], *part = [dst stringByAppendingString:@".import-part"];
		[fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		if (!(files % 25)) ImportProgressStep([NSString stringWithFormat:@"%@ › scripts › %@", display, dst.lastPathComponent]);
		if (ZipExtract(f, *it->second, part.fileSystemRepresentation))
		{
			[fm removeItemAtPath:dst error:nil];
			if ([fm moveItemAtPath:part toPath:dst error:nil])
			{
				files++;
				if (gta6) [s_gta6ScriptFiles addObject:@(a.second.c_str())];
				continue;
			}
		}
		[fm removeItemAtPath:part error:nil];
		failed++;
	}
	NSString *line = gta6 ? [NSString stringWithFormat:@"%@: %d script files into GTA VI's own ScriptHook; they start with GTA VI", title, files]
	               : [NSString stringWithFormat:@"%@: %d script files into the ScriptHook pack (mods/%@/scripts); they start with the game", title, files,
	                  pack.lastPathComponent];
	if ([pack.lastPathComponent hasPrefix:@"_"]) line = [line stringByAppendingString:@" once the ScriptHook pack is switched on"];
	for (const std::string &asi : asis)
	{
		const std::string low = Lower(asi);
		if (low == "viminimap.asi" || low == "minimaphudpresent.asi") line = [line stringByAppendingFormat:@"; its %s isn't needed (the app draws that minimap)", asi.c_str()];
		else [problems addObject:[NSString stringWithFormat:@"%@: %s is a Script Hook V plugin for Windows (.asi), which can't run here.", title, asi.c_str()]];
	}
	[done addObject:line];
	if (failed)
		[problems addObject:[NSString stringWithFormat:@"%@: %d script files couldn't be unpacked (space?). Import it again.", title, failed]];
	return files ? files : -1;
}

// ------------------------------------------------ loose game files and maps (2026-10-27), as make_mod_rpf.py
// import-files and map make them: a download's loose files go where the game has files of their names, the mod's
// changes made on the game's own files when it brings the originals it was made from (a Backup folder); its .ymap
// files become an add-on map pack
static const char *kGameFileExts[] = { ".meta", ".ymt", ".dat", ".xml", ".ytd", ".yft", ".ydr", ".ydd", ".ycd", ".ymap", ".ytyp", ".gxt2", ".ipl", ".ide",
                                        ".yld" };	// 2026-10-30: clothes' cloth
static bool EndsWith(const std::string &s, const char *end) { const size_t n = strlen(end); return s.size() >= n && !s.compare(s.size() - n, n, end); }
static bool GameFileName(const std::string &low)
{
	for (const char *e : kGameFileExts)
		if (EndsWith(low, e)) return true;
	return false;
}
// 2026-11-08: a PSO file's blocks (its PMAP: each block's name hash and size), sorted; empty when it isn't one. A PSO file
// re-saved from the game's own (CodeWalker writes the blocks in another order) has the same blocks of the same sizes
static std::vector<std::pair<uint32_t, uint32_t>> PsoBlocks(NSData *d)
{
	std::vector<std::pair<uint32_t, uint32_t>> out;
	const uint8_t *p = (const uint8_t *)d.bytes;
	const size_t n = d.length;
	auto be32 = [&](size_t at) -> uint32_t { return at + 4 <= n ? (uint32_t)p[at] << 24 | (uint32_t)p[at + 1] << 16 | (uint32_t)p[at + 2] << 8 | p[at + 3] : 0; };
	for (size_t at = 0; at + 16 <= n;)
	{
		const uint32_t size = be32(at + 4);
		if (!memcmp(p + at, "PMAP", 4))
		{
			const uint32_t count = (uint32_t)p[at + 12] << 8 | p[at + 13];
			for (uint32_t i = 0; i < count && at + 32 + i * 16 <= n; i++)
				out.push_back({ be32(at + 16 + i * 16), be32(at + 28 + i * 16) });
			std::sort(out.begin(), out.end());
			return out;
		}
		if (size < 8) break;
		at += size;
	}
	return {};
}
static bool BaseFolder(const std::string &folder)	// a folder of the original files a mod was made from
{
	const std::string low = Lower(folder.substr(folder.find_last_of('/') == std::string::npos ? 0 : folder.find_last_of('/') + 1));
	for (const char *w : { "backup", "original", "vanilla", "uninstall" })
		if (low.find(w) != std::string::npos) return true;
	return false;
}
// The game's files by name: their paths laid out as update.rpf is (common/..., x64/...), from the archives' tables
static std::map<std::string, std::vector<std::string>> GameIndex()
{
	std::map<std::string, std::vector<std::string>> out;
	std::vector<std::pair<NSString *, std::string>> archives = { {@"update/update.rpf", ""}, {@"update/update2.rpf", ""}, {@"common.rpf", "common/"} };
	for (char c = 'a'; c <= 'w'; c++) archives.push_back({[NSString stringWithFormat:@"x64%c.rpf", c], "x64/"});
	for (const auto &a : archives)
	{
		FILE *f = fopen([GameDir() stringByAppendingPathComponent:a.first].fileSystemRepresentation, "rb");
		std::map<std::string, RpfFile> files;
		if (f && RpfFiles(f, files, nullptr, true))
			for (const auto &kv : files)
			{
				if (!EndsWith(kv.first, ".rpf")) out[kv.first.substr(kv.first.find_last_of('/') == std::string::npos ? 0 : kv.first.find_last_of('/') + 1)].push_back(a.second + kv.first);
				// 2026-10-30: the characters' clothes, in archives inside x64v.rpf (a clothing mod's files go there)
				else if (EndsWith(kv.first, "/streamedpeds_players.rpf") || EndsWith(kv.first, "/streamedpeds_mp.rpf") || EndsWith(kv.first, "/streamedpedprops.rpf"))
				{
					std::map<std::string, RpfFile> inner;
					if (RpfFiles(f, inner, nullptr, true, kv.second.offset))
						for (const auto &in : inner)
							out[in.first.substr(in.first.find_last_of('/') == std::string::npos ? 0 : in.first.find_last_of('/') + 1)].push_back(a.second + kv.first + "/" + in.first);
				}
			}
		if (f) fclose(f);
	}
	return out;
}
// 2026-10-30 (game batch 104, make_mod_rpf.py clothes): a character's clothes ("[Replace]" downloads: uppr_002_u.ydd,
// uppr_diff_002_a_uni.ytd, p_head_005.ydd ...). Michael, Franklin, Trevor and the Online characters all have files of
// those names: the one the file's folder (or the download's name) names gets it
static bool ClothFileName(const std::string &low)
{
	if (!EndsWith(low, ".ydd") && !EndsWith(low, ".ytd") && !EndsWith(low, ".yld")) return false;
	for (const char *slot : { "head_", "berd_", "hair_", "uppr_", "lowr_", "hand_", "feet_", "teef_", "accs_", "task_", "decl_", "jbib_", "p_" })
		if (!low.compare(0, strlen(slot), slot)) return true;
	return false;
}
// The ped a folder's or download's name means (Michael -> player_zero), else ""; the female Online character before the
// male ("female" holds "male")
static std::string CharacterIn(const std::string &text)
{
	std::string t = " ";
	for (char c : Lower(text)) t += isalnum((unsigned char)c) ? c : ' ';
	t += " ";
	static const struct { const char *ped; std::initializer_list<const char *> words; } kWho[] = {
		{ "mp_f_freemode_01", { "mp f freemode 01", "mp female", "female mp", "freemode female", "online female", "mpfemale" } },
		{ "mp_m_freemode_01", { "mp m freemode 01", "mp male", "male mp", "freemode male", "online male", "mpmale" } },
		{ "player_zero", { "player zero", "michael" } }, { "player_one", { "player one", "franklin" } }, { "player_two", { "player two", "trevor" } } };
	for (const auto &w : kWho)
		for (const char *word : w.words)
		{
			size_t at = t.find(word);
			while (at != std::string::npos && (t[at - 1] != ' ' || t[at + strlen(word)] != ' ')) at = t.find(word, at + 1);
			if (at != std::string::npos) return w.ped;
		}
	return "";
}
// Where a loose file goes (make_mod_rpf.py place_by_name): the game's file of its name whose folders match the most of
// the file's own, the main copies before DLC patches; empty if the game has none, or the file's folders aren't there.
// ped (2026-10-30): only that character's file (its folder or its props' <ped>_p)
static std::vector<std::string> PlaceByName(const std::map<std::string, std::vector<std::string>> &index, const std::string &rel, const std::string &ped = "")
{
	std::vector<std::string> parts = OivParts(Lower(rel)), best;
	const auto it = index.find(parts.back());
	if (it == index.end()) return best;
	int bestScore = -1;
	for (const std::string &p : it->second)
	{
		std::vector<std::string> q = OivParts(p);
		if (!ped.empty() && (q.size() < 2 || (q[q.size() - 2] != ped && q[q.size() - 2] != ped + "_p"))) continue;
		int match = 0;
		while (match < (int)std::min(q.size(), parts.size()) && q[q.size() - 1 - match] == parts[parts.size() - 1 - match]) match++;
		const bool patch = std::find(q.begin(), q.end(), "dlc_patch") != q.end(), stripped = std::find(q.begin(), q.end(), "stripped") != q.end();
		const int score = match * 1000 + (patch ? 0 : 500) + (stripped && std::find(parts.begin(), parts.end(), "stripped") == parts.end() ? 0 : 250) - (int)q.size();
		if (score > bestScore) { bestScore = score; best = q; }
	}
	if (!ped.empty()) return best;	// a character's file: its download's folders are named after the character, not the game's
	for (size_t i = 0; i + 1 < parts.size(); i++)	// mpg9ec/handling.meta: a folder of something the game lacks
		if (std::find(best.begin(), best.end(), parts[i]) == best.end()) return {};
	return best;
}
// An XML tree's leaves by path; an <Item> is named by its key child (PoolName, Name, ...) or its place
static void XmlLeaves(XmlEl &e, const std::string &path, const std::string &key, std::map<std::string, XmlEl *> &out)
{
	const std::string p = path + "/" + key;
	bool kids = false;
	std::map<std::string, int> seen;
	for (XmlEl &k : e.kids)
	{
		kids = true;
		std::string kkey;
		if (k.tag == "Item")
			for (const char *n : { "PoolName", "Name", "name", "modelName", "handlingName", "Build" })
				if (!XmlText(k, n).empty())
				{
					kkey = "Item[" + std::string(n) + "=" + Lower(XmlText(k, n)) + (!strcmp(n, "Build") ? "/" + Lower(XmlText(k, "Platforms")) : "") + "]";
					break;
				}
		if (kkey.empty()) kkey = k.tag + "[" + std::to_string(seen[k.tag]++) + "]";
		XmlLeaves(k, p, kkey, out);
	}
	if (!kids) out[p] = &e;
}
// 2026-11-05 (the user's list: "Vehicle replacement mods support"): a car download's handling.meta, vehicles.meta,
// carvariations.meta or carcols.meta with no original beside it is usually only its car's entries: they go into the
// game's own list by name (handlingName, modelName, kitName, a light's id), replacing that car's and adding new ones, and
// the other cars keep theirs. nil when it isn't such a list
static NSData *MetaItemMerge(NSData *own, NSData *mod, int *made)
{
	XmlEl g, m;
	if (!XmlParse(own, g) || !XmlParse(mod, m) || strcasecmp(g.tag.c_str(), m.tag.c_str())) return nil;
	auto key = [](const XmlEl &item) -> std::string {
		for (const char *tag : { "handlingName", "modelName", "kitName" })
			if (const XmlEl *k = XmlChild(item, tag)) return std::string(tag) + ":" + Lower(Trim(k->text));
		if (const XmlEl *id = XmlChild(item, "id")) return "id:" + XmlAttr(*id, "value");
		return std::string();
	};
	int n = 0;
	for (const XmlEl &list : m.kids)
	{
		if (list.kids.empty()) continue;
		XmlEl *ownList = nullptr;
		for (XmlEl &o : g.kids)
			if (!strcasecmp(o.tag.c_str(), list.tag.c_str())) { ownList = &o; break; }
		if (!ownList) continue;
		for (const XmlEl &item : list.kids)
		{
			const std::string k = strcasecmp(item.tag.c_str(), "Item") ? std::string() : key(item);
			if (k.empty()) continue;
			bool replaced = false;
			for (XmlEl &o : ownList->kids)
				if (!strcasecmp(o.tag.c_str(), "Item") && key(o) == k) { o = item; replaced = true; break; }
			if (!replaced) ownList->kids.push_back(item);
			n++;
		}
	}
	if (!n) return nil;
	std::string out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";
	XmlWrite(g, out, 0);
	if (made) *made = n;
	return [NSData dataWithBytes:out.data() length:out.size()];
}
// The mod's changes (leaves that differ from the base it was made from) made on the game's own file; gameconfig: only
// its population settings (sizes made for another version would shrink what this one needs, or grow memory)
static NSData *XmlRebase(NSData *base, NSData *mod, NSData *own, bool gameconfig, int *made, std::vector<std::string> *refused)
{
	XmlEl b, m, g;
	if (!XmlParse(base, b) || !XmlParse(mod, m) || !XmlParse(own, g)) return nil;
	std::map<std::string, XmlEl *> bl, ml, gl;
	XmlLeaves(b, "", b.tag, bl);
	XmlLeaves(m, "", m.tag, ml);
	XmlLeaves(g, "", g.tag, gl);
	auto attrs = [](const XmlEl *e) { return std::map<std::string, std::string>(e->attrs.begin(), e->attrs.end()); };
	for (const auto &kv : ml)
	{
		const auto old = bl.find(kv.first);
		if (old != bl.end() && attrs(old->second) == attrs(kv.second) && Trim(old->second->text) == Trim(kv.second->text)) continue;
		const auto target = gl.find(kv.first);
		if (target == gl.end()) continue;
		if (gameconfig && kv.first.find("/ConfigPopulation[") == std::string::npos)
		{
			if (attrs(target->second) != attrs(kv.second)) refused->push_back(kv.second->tag + " " + XmlAttr(*kv.second, "value"));
			continue;
		}
		target->second->attrs = kv.second->attrs;
		target->second->text = kv.second->text;
		(*made)++;
	}
	std::string xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";
	XmlWrite(g, xml, 0);
	return [NSData dataWithBytes:xml.data() length:xml.size()];
}
// popcycle.dat: the mod's density numbers (where they differ from its base) on the game's own schedules, whose model
// groups (from "peds" on) stay the game's
static NSData *PopcycleRebase(NSData *base, NSData *mod, NSData *own, int *made)
{
	auto lines = [](NSData *d) {
		std::vector<std::string> out;
		std::string s((const char *)d.bytes, d.length), line;
		for (char c : s)
		{
			if (c == '\n') { out.push_back(line); line.clear(); }
			else if (c != '\r') line += c;
		}
		out.push_back(line);
		return out;
	};
	auto schedules = [](const std::vector<std::string> &l) {
		std::map<std::string, std::vector<size_t>> out;
		for (size_t i = 0; i + 1 < l.size(); i++)
			if (Trim(l[i]) == "POP_SCHEDULE:")
			{
				std::vector<size_t> &rows = out[Lower(Trim(l[i + 1]))];
				for (i += 2; i < l.size() && Trim(l[i]) != "END_POP_SCHEDULE"; i++)
					if (!Trim(l[i]).empty() && Trim(l[i]).compare(0, 2, "//")) rows.push_back(i);
			}
		return out;
	};
	auto numbers = [](const std::string &line) {	// (start, end) of the numbers before "peds"
		std::vector<std::pair<size_t, size_t>> out;
		const size_t end = std::min(line.find("peds"), line.size());
		for (size_t i = 0; i < end;)
		{
			if (isdigit((unsigned char)line[i]) || (line[i] == '-' && i + 1 < end && isdigit((unsigned char)line[i + 1])))
			{
				size_t j = i + 1;
				while (j < end && (isdigit((unsigned char)line[j]) || line[j] == '.')) j++;
				out.push_back({i, j});
				i = j;
			}
			else i++;
		}
		return out;
	};
	std::vector<std::string> bl = lines(base), ml = lines(mod), gl = lines(own);
	auto bs = schedules(bl), ms = schedules(ml), gs = schedules(gl);
	for (const auto &kv : ms)
	{
		const auto b = bs.find(kv.first), g = gs.find(kv.first);
		if (b == bs.end() || g == gs.end()) continue;
		for (size_t k = 0; k < kv.second.size() && k < b->second.size() && k < g->second.size(); k++)
		{
			const std::string &bline = bl[b->second[k]], &mline = ml[kv.second[k]];
			std::string &gline = gl[g->second[k]];
			const auto bn = numbers(bline), mn = numbers(mline), gn = numbers(gline);
			if (bn.size() != mn.size() || gn.size() != mn.size()) continue;
			for (size_t c = mn.size(); c-- > 0;)
			{
				const std::string bv = bline.substr(bn[c].first, bn[c].second - bn[c].first), mv = mline.substr(mn[c].first, mn[c].second - mn[c].first);
				if (mv != bv && mv != gline.substr(gn[c].first, gn[c].second - gn[c].first))
				{
					gline.replace(gn[c].first, gn[c].second - gn[c].first, mv);
					(*made)++;
				}
			}
		}
	}
	const bool crlf = own.length && memchr(own.bytes, '\r', own.length);
	std::string out;
	for (size_t i = 0; i < gl.size(); i++) out += gl[i] + (i + 1 < gl.size() ? (crlf ? "\r\n" : "\n") : "");
	return [NSData dataWithBytes:out.data() length:out.size()];
}
// A zip's file as data (the size it says, at most 32 MB), else nil
static NSData *ZipData(FILE *f, const ZipEntry &e, NSString *work)
{
	if (e.usize > (32u << 20)) return nil;
	NSString *tmp = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	NSData *d = ZipExtract(f, e, tmp.fileSystemRepresentation) ? [NSData dataWithContentsOfFile:tmp] : nil;
	[NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
	return d;
}
// A download of loose game files: one mods archive per folder of them (variants: switched off when several). A line in
// done or problems; false when the zip has none
static const std::unordered_set<std::string> &GameAssetNames();	// below
// 2026-11-05: switchedOff: imported switched off (a download's Replace version next to the add-on pack it brought)
static bool ImportLooseFiles(FILE *f, const std::vector<ZipEntry> &entries, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems,
                             bool switchedOff = false)
{
	std::map<std::string, std::vector<const ZipEntry *>> folders;	// folder -> its game files (an OpenIV package's left out)
	std::vector<std::string> packages;
	for (const ZipEntry &e : entries)
	{
		std::string n = e.name;
		std::replace(n.begin(), n.end(), '\\', '/');
		const size_t slash = n.find_last_of('/');
		const std::string folder = slash == std::string::npos ? "" : n.substr(0, slash), low = Lower(n);
		if (EndsWith(low, "/assembly.xml") || low == "assembly.xml") packages.push_back(folder);
		else if (GameFileName(low) && !EndsWith(low, ".ymap") && low.compare(0, 9, "__macosx/")) folders[folder].push_back(&e);
	}
	std::map<std::string, std::vector<std::pair<std::string, const ZipEntry *>>> sets;	// set folder -> (relative path, entry)
	for (const auto &kv : folders)	// sorted: a folder before its subfolders
	{
		bool inPackage = false;
		for (const std::string &p : packages) inPackage |= kv.first == p || kv.first.compare(0, p.size() + 1, p + "/") == 0 || p.empty();
		if (inPackage) continue;
		std::string owner;
		if (!BaseFolder(kv.first))
			for (const auto &s : sets)
				if ((kv.first == s.first || kv.first.compare(0, s.first.size() + 1, s.first + "/") == 0 || s.first.empty()) && s.first.size() >= owner.size())
					owner = s.first;	// a base folder's subfolders are the base's (Backup/stripped)
		const std::string set = owner.empty() && !sets.count("") ? kv.first : owner;
		for (const ZipEntry *e : kv.second)
		{
			std::string n = e->name;
			std::replace(n.begin(), n.end(), '\\', '/');
			sets[set].push_back({set.empty() ? n : n.substr(set.size() + 1), e});
		}
	}
	std::vector<std::string> variants, bases;
	for (const auto &kv : sets) (BaseFolder(kv.first) ? bases : variants).push_back(kv.first);
	if (variants.empty()) return false;
	const auto index = GameIndex();
	if (index.empty())
	{
		[problems addObject:[NSString stringWithFormat:@"%@: this game's data couldn't be read (start the game once, then import it again).", display]];
		return true;
	}
	NSString *title = display.lastPathComponent.stringByDeletingPathExtension;
	NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{6}-" options:0 error:nil];	// gta5-mods.com's
	title = [prefix stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0, title.length) withTemplate:@""];
	NSArray *words = [SafeModName(title) componentsSeparatedByString:@"_"];
	NSString *shortName = [[words subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)2, words.count))] componentsJoinedByString:@"_"];
	NSFileManager *fm = NSFileManager.defaultManager;
	GameFileCache game;
	int imported = 0;
	for (const std::string &v : variants)
	{
		std::string base;	// its originals: a base folder inside it, else one in no variant's folder
		for (const std::string &b : bases)
			if (b.compare(0, v.size() + 1, v + "/") == 0) base = b;
		if (base.empty())
			for (const std::string &b : bases)
			{
				bool inVariant = false;
				for (const std::string &o : variants) inVariant |= b.compare(0, o.size() + 1, o + "/") == 0;
				if (!inVariant) { base = b; break; }
			}
		NSString *label = variants.size() > 1 ? [NSString stringWithUTF8String:v.substr(v.find_last_of('/') == std::string::npos ? 0 : v.find_last_of('/') + 1).c_str()] : nil;
		NSString *vtitle = label ? [NSString stringWithFormat:@"%@: %@", title, label] : title;
		NSString *vname = label ? SafeModName([NSString stringWithFormat:@"%@_%@", shortName, label]) : SafeModName(title);
		OivImport imp;
		imp.work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"loose-" stringByAppendingString:NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:imp.work withIntermediateDirectories:YES attributes:nil error:nil];
		for (const auto &file : sets[v])
		{
			std::string ped;	// 2026-10-30: a character's clothes go to the character its folders (or the download) name
			const std::vector<std::string> fileParts = OivParts(Lower(v.empty() ? file.first : v + "/" + file.first));
			if (ClothFileName(fileParts.back()))
			{
				for (size_t i = fileParts.size() - 1; i-- > 0 && ped.empty();) ped = CharacterIn(fileParts[i]);
				if (ped.empty()) ped = CharacterIn(display.lastPathComponent.UTF8String ?: "");
				if (ped.empty())
				{
					std::set<std::string> owners;
					const auto named = index.find(fileParts.back());
					if (named != index.end())
						for (const std::string &p : named->second)
						{
							const std::vector<std::string> q = OivParts(p);
							if (q.size() >= 2) owners.insert(q[q.size() - 2]);
						}
					if (owners.size() > 1)
					{
						imp.Skip(file.first + ": several characters have a file of this name; name its folder after the character (Michael, Franklin, Trevor, MP Male, MP Female)");
						continue;
					}
				}
			}
			std::vector<std::string> where = PlaceByName(index, file.first, ped);
			bool byName = false;
			// 2026-11-08 (the Jason Duval mod's player_zero.ymt): a character's metadata (.ymt) in the models' archives; the game
			// also has copies in its patch packs (patchday4ng's is the one that loads, and the index doesn't walk those): the
			// mod's assets, by name, which load over them all
			if (!where.empty() && ped.empty() && EndsWith(fileParts.back(), ".ymt"))
			{
				const auto named = index.find(fileParts.back());
				bool streamed = named != index.end();
				for (size_t i = 0; streamed && i < named->second.size(); i++)
					streamed = named->second[i].find("/cdimages/") != std::string::npos;
				if (streamed)
				{
					where = { "x64", fileParts.back() };
					byName = true;
				}
			}
			if (where.empty() && ped.empty())
			{
				// 2026-11-01: a model or texture the game has in an archive inside one (a weapon's, in
				// x64e.rpf/models/cdimages/weapons.rpf, which the index doesn't walk): the mod's assets archive, which the
				// game overlays by name (OivLooseToAssets; weapon model downloads are loose .ydr/.ytd files)
				const std::string leaf = fileParts.back();
				const size_t dot = leaf.find_last_of('.');
				static const std::set<std::string> kResources = { "ydr", "ydd", "yft", "ytd", "ycd", "ybn", "ypt", "yed", "yld" };
				if (dot != std::string::npos && kResources.count(leaf.substr(dot + 1)) && GameAssetNames().count(leaf.substr(0, dot)))
				{
					where = { "x64", leaf };
					byName = true;
				}
			}
			if (where.empty())
			{
				imp.Skip(file.first + (ped.empty() ? ": the game has no file of that name here"
				                                    : ": that character hasn't got an item of this number to replace (only an add-on pack adds items)"));
				continue;
			}
			NSData *data = ZipData(f, *file.second, imp.work);
			if (!data) { imp.Skip(file.first + ": couldn't be unpacked"); continue; }
			const std::string at = Join(where, "/"), low = Lower(file.first);
			NSData *own = game.Get(at);
			// 2026-11-08 (the Jason Duval mod's peds.ymt: every character's settings, with Michael's changed): a PSO file made
			// from another version of the game's own has other records, and would take this game's newer ones away. Only one
			// with the game's own blocks (some values changed) goes in
			if (own && data.length > 16 && !memcmp(data.bytes, "PSIN", 4))
			{
				const auto mine = PsoBlocks(data), theirs = PsoBlocks(own);
				if (mine.empty() || mine != theirs)
				{
					imp.Skip(file.first + ": made from another version of the game's own (its records differ), so the game's stays");
					continue;
				}
			}
			NSData *orig = nil;
			if (!base.empty())
				for (const auto &bf : sets[base])
					if (Lower(bf.first) == low || (!orig && Lower(bf.first.substr(bf.first.find_last_of('/') == std::string::npos ? 0 : bf.first.find_last_of('/') + 1)) == Lower(where.back())))
						orig = ZipData(f, *bf.second, imp.work);
			if (orig && [orig isEqualToData:data]) continue;	// the mod doesn't change this one
			int made = 0;
			std::vector<std::string> refused;
			const bool gameconfig = EndsWith(low, "gameconfig.xml");
			if (orig && own && EndsWith(low, "popcycle.dat")) data = PopcycleRebase(orig, data, own, &made);
			else if ((orig || gameconfig) && own && (EndsWith(low, ".xml") || EndsWith(low, ".meta")))
				data = XmlRebase(orig ?: own, data, own, gameconfig, &made, &refused) ?: data;
			else if (own && (EndsWith(low, "handling.meta") || EndsWith(low, "vehicles.meta") || EndsWith(low, "carvariations.meta") ||
			                 EndsWith(low, "carcols.meta")))	// 2026-11-05: a car's entries, not the whole list (MetaItemMerge)
				data = MetaItemMerge(own, data, &made) ?: data;
			else if (gameconfig) { imp.Skip(file.first + ": the game's own couldn't be read to make its changes on it"); continue; }
			if (!refused.empty()) imp.Skip(file.first + ": sizes left as the game's (" + Join(refused, ", ") + ")");
			NSString *tmp = [imp.work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
			[data writeToFile:tmp atomically:NO];
			ModNode n;
			ModFromFile(tmp, n, imp.work);
			ModPut(imp.root, where, std::move(n));
			imp.files++;
			imp.changed.push_back(file.first + " -> " + (byName ? std::string("the mod's assets (by name)") : at) +
			                      (made ? ": " + std::to_string(made) + " changes made on the game's own" : ""));
		}
		std::string why;
		if (!imp.files && !imp.leftOut.empty()) why = "none of its files could be placed (" + imp.leftOut.front() + (imp.leftOut.size() > 1 ? ", and " + std::to_string(imp.leftOut.size() - 1) + " more)" : ")");
		if (!imp.files || !OivTrim(imp, &why))
		{
			if (!why.empty()) [problems addObject:[NSString stringWithFormat:@"%@: %s.", vtitle, why.c_str()]];
			[fm removeItemAtPath:imp.work error:nil];
			continue;
		}
		// 2026-11-05 (the user's list: "Vehicle replacement mods support (not just add ons)"): the cars it replaces, by
		// name (a model of the game's with a _hi model beside it: a vehicle), and its texture dictionaries repacked as an
		// add-on car's are (community .ytd pages too big for the game: "Unable to make space")
		std::set<std::string> cars;
		for (const auto &file : sets[v])
		{
			std::string leaf = Lower(file.first.substr(file.first.find_last_of('/') == std::string::npos ? 0 : file.first.find_last_of('/') + 1));
			if (!EndsWith(leaf, ".yft") || EndsWith(leaf, "_hi.yft")) continue;
			leaf.resize(leaf.size() - 4);
			if (GameAssetNames().count(leaf + "_hi")) cars.insert(leaf);
		}
		{
			std::vector<std::string> repacked;
			RepackTree(imp.root, imp.work, repacked);
			for (const std::string &l : repacked) imp.changed.push_back(l);
		}
		OivLooseToAssets(imp.root, vname.UTF8String);
		NSMutableArray *leftOut = [NSMutableArray array], *changed = [NSMutableArray array];
		for (const std::string &l : imp.leftOut) [leftOut addObject:[NSString stringWithUTF8String:l.c_str()] ?: @"?"];
		for (const std::string &l : imp.changed) [changed addObject:[NSString stringWithUTF8String:l.c_str()] ?: @"?"];
		NSMutableArray *carNames = [NSMutableArray array];
		for (const std::string &c : cars) [carNames addObject:[NSString stringWithUTF8String:c.c_str()] ?: @"?"];
		NSDictionary *json = @{@"format": @1, @"kind": @"replace", @"name": vname, @"title": vtitle, @"source": display, @"files": @(imp.files),
		                       @"variant": [NSString stringWithUTF8String:v.c_str()] ?: @"", @"etc": @NO, @"leftOut": leftOut, @"changed": changed,
		                       @"replacesVehicles": carNames};
		NSString *jsonPath = [imp.work stringByAppendingPathComponent:@"mod.json"];
		[[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:jsonPath atomically:NO];
		ModNode modJson;
		ModFromFile(jsonPath, modJson, imp.work);
		ModPut(imp.root, {"mod.json"}, std::move(modJson));
		NSString *on = [ModsDir() stringByAppendingPathComponent:[vname stringByAppendingPathExtension:@"rpf"]];
		NSString *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:on.lastPathComponent]];
		NSString *dst = switchedOff || variants.size() > 1 || [fm fileExistsAtPath:off] ? off : on, *tmp = [dst stringByAppendingString:@".part"];
		FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
		uint64_t length = 0;
		bool ok = out && RpfWrite(out, 0, imp.root, &length) && !ftruncate(fileno(out), (off_t)length);
		if (out) ok = !fclose(out) && ok;
		[fm removeItemAtPath:imp.work error:nil];
		[fm removeItemAtPath:dst error:nil];
		if (!ok || ![fm moveItemAtPath:tmp toPath:dst error:nil])
		{
			[fm removeItemAtPath:tmp error:nil];
			[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (space?)", vtitle]];
			continue;
		}
		[fm removeItemAtPath:dst == off ? on : off error:nil];
		imported++;
		NSString *what = carNames.count ? [NSString stringWithFormat:@"replaces the game's %@ (%d files)", [carNames componentsJoinedByString:@", "], imp.files]
		                                : [NSString stringWithFormat:@"replaces %d of the game's files", imp.files];
		[done addObject:[NSString stringWithFormat:@"%@: %@%@", vtitle, what, switchedOff ? @" (switched off)" : variants.size() > 1 ? @" (one of its variants: switched off)" : @""]];
	}
	if (variants.size() > 1 && imported) [done addObject:@"Switch on the one variant you want in the list."];
	return true;
}
static const char *kMapSetup2 = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<SSetupData>\n  <deviceName>%s</deviceName>\n  <datFile>content.xml</datFile>\n"
	"  <timeStamp>27/10/2026 12:00:00</timeStamp>\n  <nameHash>%s</nameHash>\n  <contentChangeSets />\n  <contentChangeSetGroups>\n    <Item>\n"
	"      <NameHash>GROUP_STARTUP</NameHash>\n      <ContentChangeSets>\n        <Item>%s_AUTOGEN</Item>\n      </ContentChangeSets>\n    </Item>\n"
	"  </contentChangeSetGroups>\n  <startupScript />\n  <scriptCallstackSize value=\"0\" />\n  <type>EXTRACONTENT_COMPAT_PACK</type>\n  <order value=\"30\" />\n"
	"  <minorOrder value=\"0\" />\n  <isLevelPack value=\"false\" />\n  <dependencyPackHash />\n  <requiredVersion />\n  <subPackCount value=\"0\" />\n</SSetupData>\n";
// A download's .ymap files (with any .ytyp/.ydr/.ytd of their own models) as an add-on map pack, enabled at startup as
// PC add-on maps are (make_mod_rpf.py map); false when it has none
static bool ImportMapFiles(FILE *f, const std::vector<ZipEntry> &entries, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	std::vector<const ZipEntry *> files;
	int maps = 0;
	for (const ZipEntry &e : entries)
	{
		const std::string low = Lower(e.name);
		if (!low.compare(0, 9, "__macosx/")) continue;
		for (const char *ext : { ".ymap", ".ytyp", ".ydr", ".ydd", ".ytd", ".ybn", ".yft" })
			if (EndsWith(low, ext)) { files.push_back(&e); maps += !strcmp(ext, ".ymap"); break; }
	}
	if (!maps) return false;
	NSString *title = display.lastPathComponent.stringByDeletingPathExtension;
	NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{6}-" options:0 error:nil];
	title = [prefix stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0, title.length) withTemplate:@""];
	NSString *name = [[SafeModName(title) stringByReplacingOccurrencesOfString:@"-" withString:@"_"] substringToIndex:MIN((NSUInteger)24, SafeModName(title).length)];
	const std::string pname = name.UTF8String, device = "dlc_" + pname;
	NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"map-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
	ModNode root, inner;
	inner.kind = ModNode::Rpf;
	std::string itypes, enable;
	for (const ZipEntry *e : files)
	{
		NSString *tmp = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		ModNode n;
		std::string base = Lower(e->name);
		std::replace(base.begin(), base.end(), '\\', '/');
		base = base.substr(base.find_last_of('/') == std::string::npos ? 0 : base.find_last_of('/') + 1);
		if (!ZipExtract(f, *e, tmp.fileSystemRepresentation) || !ModFromFile(tmp, n, work)) continue;
		n.name = base;
		inner.kids[base] = std::move(n);
		if (EndsWith(base, ".ytyp"))
		{
			itypes += "\n    <Item>\n      <filename>" + device + ":/%PLATFORM%/levels/gta5/" + pname + ".rpf/" + base + "</filename>\n      <fileType>DLC_ITYP_REQUEST</fileType>\n"
			          "      <overlay value=\"false\" />\n      <disabled value=\"true\" />\n      <persistent value=\"true\" />\n    </Item>";
			enable += "\n        <Item>" + device + ":/%PLATFORM%/levels/gta5/" + pname + ".rpf/" + base + "</Item>";
		}
	}
	const std::string rpf = device + ":/%PLATFORM%/levels/gta5/" + pname + ".rpf";
	const std::string content = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<CDataFileMgr__ContentsOfDataFileXml>\n  <disabledFiles />\n  <includedXmlFiles />\n"
		"  <includedDataFiles />\n  <dataFiles>\n    <Item>\n      <filename>" + rpf + "</filename>\n      <fileType>RPF_FILE</fileType>\n"
		"      <overlay value=\"false\" />\n      <disabled value=\"true\" />\n      <persistent value=\"true\" />\n    </Item>" + itypes + "\n  </dataFiles>\n"
		"  <contentChangeSets>\n    <Item>\n      <changeSetName>" + pname + "_AUTOGEN</changeSetName>\n      <mapChangeSetData />\n      <filesToInvalidate />\n"
		"      <filesToDisable />\n      <filesToEnable>\n        <Item>" + rpf + "</Item>" + enable + "\n      </filesToEnable>\n      <txdToLoad />\n"
		"      <txdToUnload />\n      <residentResources />\n      <unregisterResources />\n    </Item>\n  </contentChangeSets>\n  <patchFiles />\n"
		"</CDataFileMgr__ContentsOfDataFileXml>\n";
	char setup[2048];
	snprintf(setup, sizeof(setup), kMapSetup2, device.c_str(), pname.c_str(), pname.c_str());
	for (const auto &x : std::vector<std::pair<const char *, std::string>>{{"setup2.xml", setup}, {"content.xml", content}})
	{
		NSString *tmp = [work stringByAppendingPathComponent:@(x.first)];
		[[NSData dataWithBytes:x.second.data() length:x.second.size()] writeToFile:tmp atomically:NO];
		ModNode n;
		ModFromFile(tmp, n, work);
		ModPut(root, {x.first}, std::move(n));
	}
	ModPut(root, {"x64", "levels", "gta5", pname + ".rpf"}, std::move(inner));
	NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
	FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
	uint64_t length = 0;
	bool ok = out && RpfWrite(out, 0, root, &length) && !ftruncate(fileno(out), (off_t)length);
	if (out) ok = !fclose(out) && ok;
	[fm removeItemAtPath:work error:nil];
	NSString *problem = nil;
	if (!ok)
	{
		[fm removeItemAtPath:tmp error:nil];
		[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (space?)", title]];
		return true;
	}
	if (InstallPack(tmp, name, @{@"pack": @YES, @"device": @(device.c_str()), @"nameHash": name, @"vehicles": @[], @"maps": @(maps)}, display, &problem))
		[done addObject:[NSString stringWithFormat:@"%@: a map pack (%d map file%@)", title, maps, maps == 1 ? @"" : @"s"]];
	if (problem) [problems addObject:problem];
	return true;
}

// ------------------------------------------------ downloads as players get them (2026-10-27), as make_mod_rpf.py car / ped
// The first real community cars and characters (a BMW M4 pack, a Mercedes-AMG CLE 53, The Reaper, Black Knight) all
// failed as they came: texture dictionaries asking for 84-138 MB in 16 and 32 MB pages (the game's own: pages of 4 MB at
// most, 36 MB a dictionary), full of uncompressed 32-bit textures and 4K ones with one level, which the game can't make
// room for ("Unable to make space"); a character named as a file the game has (reaper: an online car's, in
// patchday13ng) got that file's skeleton and stopped the game; packs made for GTA V Enhanced can't load; a texture
// parent from an online pack (vehicles_race_generic) made the game turn the car down. PreparePack does to every add-on
// pack IMPORT MOD installs what the tool does on a computer, and ImportModFile unpacks .rar and .7z downloads.
static bool GamePedName(const std::string &low);	// below, with the add-on characters
namespace compat_etc {	// modtex.cpp: the phone's ETC2/EAC encoders (DXMT's), as tools/etcconv/etcconv.cpp uses them
size_t EncodeBgraTexture(const uint8_t *src, uint32_t pitch, uint8_t *dst, uint32_t width, uint32_t height, uint32_t mips,
                         uint32_t skip, bool alpha, bool opaque);
size_t EncodeBcTexture(const uint8_t *src, int kind, uint8_t *dst, uint32_t width, uint32_t height, uint32_t mips, uint32_t skip,
                       bool alpha);
}

// Every non-folder node of a tree (archives inside included, not those copied as they are), with its path
static void ForEachNode(ModNode &dir, const std::string &prefix, const std::function<void(ModNode &, const std::string &)> &fn)
{
	for (auto &kv : dir.kids)
	{
		const std::string p = prefix.empty() ? kv.first : prefix + "/" + kv.first;
		if (kv.second.kind == ModNode::Dir || (kv.second.kind == ModNode::Rpf && kv.second.path.empty()))
			ForEachNode(kv.second, p, fn);
		else
			fn(kv.second, p);
	}
}
static bool NodeBytes(const ModNode &n, std::vector<uint8_t> &out)	// as stored: a resource's RSC7 header and segments
{
	FILE *f = fopen(n.path.c_str(), "rb");
	if (!f) return false;
	out.resize((size_t)n.size);
	const bool ok = !fseeko(f, (off_t)n.offset, SEEK_SET) && fread(out.data(), 1, out.size(), f) == out.size();
	fclose(f);
	return ok;
}
static bool InflateRaw(const uint8_t *src, size_t n, std::vector<uint8_t> &out, size_t expect)
{
	out.resize(expect);
	z_stream z = {};
	if (inflateInit2(&z, -15) != Z_OK) return false;
	z.next_in = (Bytef *)src;
	z.avail_in = (uInt)n;
	z.next_out = out.data();
	z.avail_out = (uInt)expect;
	const int r = inflate(&z, Z_FINISH);
	const uLong got = z.total_out;
	inflateEnd(&z);
	return r == Z_STREAM_END && got == expect;
}
static bool NodeText(const ModNode &n, std::string &out)	// a file's contents
{
	std::vector<uint8_t> raw, plain;
	if (!NodeBytes(n, raw)) return false;
	if (n.inflated && !InflateRaw(raw.data(), raw.size(), plain, n.inflated)) return false;
	const std::vector<uint8_t> &d = n.inflated ? plain : raw;
	out.assign(d.begin(), d.end());
	return true;
}
static bool NodeFromBytes(ModNode &n, const void *data, size_t size, NSString *work)	// n now holds these bytes
{
	NSString *dst = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	if (![[NSData dataWithBytesNoCopy:(void *)data length:size freeWhenDone:NO] writeToFile:dst atomically:NO]) return false;
	n.path = dst.fileSystemRepresentation;
	n.offset = 0;
	n.size = size;
	n.inflated = 0;
	return true;
}
// An archive as nodes pointing into its file: resources and files keep their stored bytes (deflated files stay so),
// archives inside become Rpf nodes of their own (an unreadable one is copied as it is); false when it isn't a plain RPF7
// (*encrypted: encrypted for the PC)
static bool RpfTree(FILE *f, const std::string &file, uint64_t base, ModNode &dir, bool *encrypted, int depth = 0)
{
	uint32_t h[4];
	if (fseeko(f, (off_t)base, SEEK_SET) || fread(h, 4, 4, f) != 4 || h[0] != kRPF7) return false;
	if (h[3] && h[3] != kOPEN) { if (encrypted) *encrypted = true; return false; }
	const uint32_t count = h[1], heapSize = h[2] & 0xFFFFFFF, shift = (h[2] >> 28) & 7;
	if (!count || count > 500000 || heapSize > (64u << 20)) return false;
	std::vector<uint8_t> toc((size_t)count * 16 + heapSize + 1, 0);
	if (fread(toc.data(), 1, (size_t)count * 16 + heapSize, f) != (size_t)count * 16 + heapSize) return false;
	const char *heap = (const char *)toc.data() + (size_t)count * 16;
	std::vector<ModNode *> nodes(count, nullptr);
	nodes[0] = &dir;
	for (uint32_t i = 0; i < count; i++)
	{
		uint64_t lo;
		uint32_t a, b;
		memcpy(&lo, &toc[i * 16], 8);
		memcpy(&a, &toc[i * 16 + 8], 4);
		memcpy(&b, &toc[i * 16 + 12], 4);
		if (((lo >> 40) & 0x7FFFFF) != 0x7FFFFF || !nodes[i]) continue;
		for (uint32_t c = a; c < a + b && c < count; c++)	// a folder: its entries a..a+b-1, after it
		{
			uint64_t clo;
			uint32_t ca, cb;
			memcpy(&clo, &toc[c * 16], 8);
			memcpy(&ca, &toc[c * 16 + 8], 4);
			memcpy(&cb, &toc[c * 16 + 12], 4);
			const size_t at = (size_t)(clo & 0xFFFF) << shift;
			if (at >= heapSize || c <= i) return false;
			const std::string name = Lower(std::string(heap + at, strnlen(heap + at, heapSize - at)));
			ModNode &n = nodes[i]->kids[name];
			n.name = name;
			const uint32_t off = (clo >> 40) & 0x7FFFFF, stored = (clo >> 16) & 0xFFFFFF;
			if (off == 0x7FFFFF)
			{
				n.kind = ModNode::Dir;
				nodes[c] = &n;
				continue;
			}
			n.path = file;
			n.offset = base + ((uint64_t)off << 9);
			if (clo >> 63)	// a resource: its stored bytes and the table's flags
			{
				n.kind = ModNode::Res;
				n.sysFlags = ca;
				n.gfxFlags = cb;
				n.size = stored;
				if (stored == 0xFFFFFF)	// over 16 MB: the size hides in the header's spare bytes
				{
					uint8_t rh[16];
					if (fseeko(f, (off_t)n.offset, SEEK_SET) || fread(rh, 1, 16, f) != 16) return false;
					n.size = (uint64_t)rh[7] | (uint64_t)rh[14] << 8 | (uint64_t)rh[5] << 16 | (uint64_t)rh[2] << 24;
				}
			}
			else if (name.size() > 4 && !name.compare(name.size() - 4, 4, ".rpf") && !stored && depth < 4)
			{
				n.kind = ModNode::Rpf;
				n.size = ca;
				ModNode inner;
				if (RpfTree(f, file, n.offset, inner, encrypted, depth + 1))
				{
					n.kids = std::move(inner.kids);
					n.path.clear();
				}
			}
			else
			{
				n.kind = ModNode::File;
				n.size = stored ? stored : ca;
				n.inflated = stored ? ca : 0;
			}
		}
	}
	return true;
}

// The resource versions this game reads (its own archives); GTA V Enhanced's packs have others (.yft 171, .ytd 5)
static std::string ForeignResource(const std::string &name, uint32_t sysFlags, uint32_t gfxFlags)
{
	static const std::map<std::string, uint32_t> versions = { {"ybn", 43}, {"ycd", 46}, {"ydd", 165}, {"ydr", 165}, {"yed", 25}, {"yft", 162},
		{"yld", 8}, {"ymap", 2}, {"ymt", 2}, {"ynd", 1}, {"ynv", 2}, {"ypt", 68}, {"ytd", 13}, {"ytyp", 2}, {"yvr", 1}, {"ywr", 1} };
	const size_t dot = name.find_last_of('.');
	const auto it = dot == std::string::npos ? versions.end() : versions.find(name.substr(dot + 1));
	const uint32_t version = (sysFlags >> 28) << 4 | gfxFlags >> 28;	// the flags' top bits, as in the RSC7 header
	if (it == versions.end() || version == it->second) return std::string();
	char line[200];
	snprintf(line, sizeof(line), "%s is version %u (this game reads %u)", name.c_str(), version, it->second);
	return line;
}

// Names (lower case, no extension) of every resource in an archive and the archives inside it, from their tables
static void ResourceNames(FILE *f, uint64_t base, std::unordered_set<std::string> &out, int depth = 0)
{
	uint32_t h[4];
	if (depth > 4 || fseeko(f, (off_t)base, SEEK_SET) || fread(h, 4, 4, f) != 4 || h[0] != kRPF7 || (h[3] && h[3] != kOPEN)) return;
	const uint32_t count = h[1], heapSize = h[2] & 0xFFFFFFF, shift = (h[2] >> 28) & 7;
	if (!count || count > 500000 || heapSize > (64u << 20)) return;
	std::vector<uint8_t> toc((size_t)count * 16 + heapSize + 1, 0);
	if (fread(toc.data(), 1, (size_t)count * 16 + heapSize, f) != (size_t)count * 16 + heapSize) return;
	const char *heap = (const char *)toc.data() + (size_t)count * 16;
	for (uint32_t i = 0; i < count; i++)
	{
		uint64_t lo;
		memcpy(&lo, &toc[i * 16], 8);
		const uint32_t off = (lo >> 40) & 0x7FFFFF;
		const size_t at = (size_t)(lo & 0xFFFF) << shift;
		if (off == 0x7FFFFF || at >= heapSize) continue;
		const std::string name = Lower(std::string(heap + at, strnlen(heap + at, heapSize - at)));
		if (lo >> 63)
			out.insert(name.substr(0, name.find_last_of('.')));
		else if (EndsWith(name, ".rpf") && !((lo >> 16) & 0xFFFFFF))
			ResourceNames(f, base + ((uint64_t)off << 9), out, depth + 1);
	}
}
// The names of every resource in the game's archives (update.rpf, update2.rpf, x64a..w.rpf, the DLC packs). The
// streaming system finds a model's files by these names, so an add-on can't take one. Read once (seconds), kept in
// Library/Caches while the archives are the same (make_mod_rpf.py game_asset_names)
static const std::unordered_set<std::string> &GameAssetNames()
{
	static std::unordered_set<std::string> s_names;
	static std::string s_key;
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableArray<NSString *> *archives = [NSMutableArray arrayWithObjects:@"update/update.rpf", @"update/update2.rpf", nil];
	for (char c = 'a'; c <= 'w'; c++) [archives addObject:[NSString stringWithFormat:@"x64%c.rpf", c]];
	for (NSString *d in @[@"update/x64/dlcpacks", @"x64/dlcpacks"])
		for (NSString *p in [[fm contentsOfDirectoryAtPath:[GameDir() stringByAppendingPathComponent:d] error:nil] sortedArrayUsingSelector:@selector(compare:)])
			[archives addObject:[NSString stringWithFormat:@"%@/%@/dlc.rpf", d, p]];
	std::string key = "names1";
	for (NSString *a in archives)
		if (NSDictionary *at = [fm attributesOfItemAtPath:[GameDir() stringByAppendingPathComponent:a] error:nil])
			key += std::string(" ") + a.UTF8String + ":" + std::to_string([at[NSFileSize] unsignedLongLongValue]) + ":" +
			       std::to_string((long long)[at[NSFileModificationDate] timeIntervalSince1970]);
	if (key == s_key) return s_names;
	s_names.clear();
	s_key = key;
	NSString *cache = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
	                   stringByAppendingPathComponent:@"macport_asset_names.txt"];
	NSArray<NSString *> *lines = [[NSString stringWithContentsOfFile:cache encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"];
	if (lines.count > 1 && [lines[0] isEqualToString:[NSString stringWithUTF8String:key.c_str()]])
	{
		for (NSUInteger i = 1; i < lines.count; i++)
			if (lines[i].length) s_names.insert(lines[i].UTF8String);
		return s_names;
	}
	for (NSString *a in archives)
		if (FILE *f = fopen([GameDir() stringByAppendingPathComponent:a].fileSystemRepresentation, "rb"))
		{
			ResourceNames(f, 0, s_names);
			fclose(f);
		}
	if (!s_names.empty())
	{
		std::string text = key;
		for (const std::string &n : s_names) text += "\n" + n;
		[[NSFileManager defaultManager] createDirectoryAtPath:cache.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		[[NSData dataWithBytes:text.data() length:text.size()] writeToFile:cache atomically:YES];
	}
	return s_names;
}
// A model name no file of the game has (an add-on's files would lose to the game's)
static bool FreeModelName(const std::string &n)
{
	const auto &assets = GameAssetNames();
	return !GamePedName(n) && !assets.count(n) && !assets.count(n + "_p") && !assets.count(n + "+hi");
}

// A texture parent (vehicles.meta's txdRelationships) that neither the game nor the pack has, an online pack's, becomes
// vehshare, the shared vehicle textures the game's cars have (the Mercedes-AMG CLE 53's vehicles_race_generic)
static bool FixTxdParents(ModNode &root, NSString *work, std::vector<std::string> &notes)
{
	const auto &assets = GameAssetNames();
	if (assets.empty()) return false;
	std::set<std::string> own;
	std::vector<std::pair<ModNode *, std::string>> metas;
	ForEachNode(root, "", [&](ModNode &n, const std::string &) {
		std::string text;
		if (n.kind == ModNode::Res && EndsWith(n.name, ".ytd")) own.insert(n.name.substr(0, n.name.size() - 4));
		else if (n.kind == ModNode::File && EndsWith(n.name, ".meta") && n.size < (16u << 20) && NodeText(n, text) &&
		         text.find("<txdRelationships") != std::string::npos)
			metas.push_back({&n, text});
	});
	for (const auto &m : metas)	// children named there are texture dictionaries too
		for (size_t at = m.second.find("<child>"); at != std::string::npos; at = m.second.find("<child>", at + 7))
			own.insert(Lower(Trim(m.second.substr(at + 7, m.second.find('<', at + 7) - at - 7))));
	bool changed = false;
	for (auto &m : metas)
	{
		const std::string &text = m.second;
		std::string out;
		size_t pos = 0;
		for (size_t at = text.find("<parent>"); at != std::string::npos; at = text.find("<parent>", at + 8))
		{
			const size_t s = at + 8, e = text.find('<', s);
			if (e == std::string::npos) break;
			const std::string name = Lower(Trim(text.substr(s, e - s)));
			if (name.empty() || assets.count(name) || own.count(name)) continue;
			out += text.substr(pos, s - pos) + "vehshare";
			pos = e;
			notes.push_back(name + " (a texture parent this game lacks) became vehshare");
		}
		if (!pos) continue;
		out += text.substr(pos);
		changed |= NodeFromBytes(*m.first, out.data(), out.size(), work);
	}
	return changed;
}

// Characters of a pack (its peds.meta) named as a file the game has get a name of their own, files and all (the
// pack's name, else <name>_ped), as make_mod_rpf.py ped names loose ones
static bool RenamePackPeds(ModNode &root, const std::string &packName, NSString *work, std::vector<std::string> &notes)
{
	std::vector<std::pair<ModNode *, std::string>> metas;
	std::set<std::string> files;	// the pack's resource names, without extension
	ForEachNode(root, "", [&](ModNode &n, const std::string &p) {
		std::string text;
		if (n.kind == ModNode::Res) files.insert(n.name.substr(0, n.name.find_last_of('.')));
		if (n.kind == ModNode::File && EndsWith(n.name, ".meta") && n.size < (16u << 20) && NodeText(n, text) &&
		    text.find("CPedModelInfo__InitDataList") != std::string::npos)
			metas.push_back({&n, text});
	});
	std::map<std::string, std::string> renames;	// old -> new
	std::set<std::string> used;
	for (const auto &m : metas)
		for (size_t at = m.second.find("<Name>"); at != std::string::npos; at = m.second.find("<Name>", at + 6))
		{
			const std::string name = Lower(Trim(m.second.substr(at + 6, m.second.find('<', at + 6) - at - 6)));
			if (name.empty() || renames.count(name) || !files.count(name) || FreeModelName(name) || GamePedName(name)) continue;
			std::string to;
			for (int i = 0; i < 99 && to.empty(); i++)
			{
				const std::string c = !i ? packName : i == 1 ? name + "_ped" : name + "_ped" + std::to_string(i);
				if (!c.empty() && c != name && !used.count(c) && !files.count(c) && FreeModelName(c)) to = c;
			}
			if (to.empty()) continue;
			renames[name] = to;
			used.insert(to);
			notes.push_back(name + " named " + to + " (the game has files of that name)");
		}
	if (renames.empty()) return false;
	std::function<void(ModNode &)> rename = [&](ModNode &dir) {	// <name>.ydd, <name>_p.ytd, a streamed ped's <name>/
		std::vector<std::pair<std::string, std::string>> moves;
		for (auto &kv : dir.kids)
		{
			if (kv.second.kind == ModNode::Dir || (kv.second.kind == ModNode::Rpf && kv.second.path.empty())) rename(kv.second);
			for (const auto &r : renames)
				for (const std::string &tail : { std::string("."), std::string("_p."), std::string() })
				{
					const std::string from = r.first + tail;
					if ((tail.empty() ? kv.first == r.first && kv.second.kind == ModNode::Dir : !kv.first.compare(0, from.size(), from)) &&
					    std::find_if(moves.begin(), moves.end(), [&](const std::pair<std::string, std::string> &m) { return m.first == kv.first; }) == moves.end())
						moves.push_back({kv.first, r.second + kv.first.substr(r.first.size())});
				}
		}
		for (const auto &m : moves)
		{
			ModNode n = std::move(dir.kids[m.first]);
			dir.kids.erase(m.first);
			n.name = m.second;
			dir.kids[m.second] = std::move(n);
		}
	};
	rename(root);
	for (auto &m : metas)	// <Name>old</Name> and <PropsName>old_p</PropsName>
	{
		std::string out = m.second;
		for (const char *tag : { "Name", "PropsName" })
		{
			const std::string open = std::string("<") + tag + ">";
			for (size_t at = out.find(open); at != std::string::npos; at = out.find(open, at + open.size()))
			{
				const size_t s = at + open.size(), e = out.find('<', s);
				if (e == std::string::npos) break;
				std::string v = Lower(Trim(out.substr(s, e - s))), props;
				if (!strcmp(tag, "PropsName") && EndsWith(v, "_p")) props = "_p", v.resize(v.size() - 2);
				const auto r = renames.find(v);
				if (r != renames.end()) out.replace(s, e - s, r->second + props);
			}
		}
		NodeFromBytes(*m.first, out.data(), out.size(), work);
	}
	return true;
}

// ---- texture dictionaries (make_mod_rpf.py repack_textures)
static const uint64_t kMaxPage = 4u << 20;	// the largest physical page of the game's own resources
static std::vector<uint64_t> SegmentPages(uint32_t flags)	// in the order the game lays them out (GenerateMap)
{
	const uint64_t n = 8192ull << (flags & 0xF);
	std::vector<uint64_t> pages;
	const uint32_t counts[5] = { (flags >> 4) & 1, (flags >> 5) & 3, (flags >> 7) & 0xF, (flags >> 11) & 0x3F, (flags >> 17) & 0x7F };
	for (int c = 0; c < 5; c++) pages.insert(pages.end(), counts[c], n << (4 - c));
	for (int k = 1; k <= 4; k++)
		if ((flags >> (23 + k)) & 1) pages.push_back(n >> k);
	return pages;
}
static uint64_t MipChain(uint32_t w, uint32_t h, uint32_t mips, uint32_t block)
{
	uint64_t total = 0;
	for (uint32_t m = 0; m < mips; m++)
	{
		const uint32_t mw = std::max(1u, w >> m), mh = std::max(1u, h >> m);
		total += (uint64_t)((mw + 3) / 4) * block * ((mh + 3) / 4);
	}
	return total;
}
static uint32_t BcBlock(const uint8_t *f)	// a BC format's (or the phone's marked one's) block bytes, else 0
{
	for (const char *s : { "DXT1", "ATI1", "EDX1", "EAT1" })
		if (!memcmp(f, s, 4)) return 8;
	for (const char *s : { "DXT2", "DXT3", "DXT4", "DXT5", "ATI2", "BC6 ", "BC7 ", "EDX3", "EDX5", "EAT2", "EBC7" })
		if (!memcmp(f, s, 4)) return 16;
	return 0;
}
// Pages for blocks of these sizes (each at most kMaxPage): pages of N, the smallest power of two from 8 KB << shift that
// holds the largest block, filled largest block first; the last page's blocks move to the tail pages (N/2 .. N/16, one
// each) when they fit there. Offsets: where each block goes
static void PackBlocks(const std::vector<uint64_t> &sizes, uint32_t &shift, uint32_t &count, std::vector<int> &tails,
                       std::vector<uint64_t> &offsets)
{
	const uint64_t big = *std::max_element(sizes.begin(), sizes.end()), align = 256;
	while ((8192ull << shift) < big) shift++;
	const uint64_t n = 8192ull << shift;
	std::vector<size_t> order(sizes.size());
	for (size_t i = 0; i < order.size(); i++) order[i] = i;
	std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) { return sizes[a] > sizes[b]; });
	struct Place { size_t page = SIZE_MAX; uint64_t at = 0; };
	auto fill = [&](std::vector<uint64_t> caps, bool grow, const std::vector<size_t> &blocks, std::vector<Place> &where,
	                std::vector<uint64_t> &used) -> bool {
		used.assign(caps.size(), 0);
		where.assign(sizes.size(), Place());
		for (size_t i : blocks)
		{
			size_t p = 0;
			for (; p < caps.size(); p++)
				if ((used[p] + align - 1) / align * align + sizes[i] <= caps[p]) break;
			if (p == caps.size())
			{
				if (!grow) return false;
				caps.push_back(n);
				used.push_back(0);
			}
			where[i].page = p;
			where[i].at = (used[p] + align - 1) / align * align;
			used[p] = where[i].at + sizes[i];
		}
		return true;
	};
	std::vector<Place> where, moved;
	std::vector<uint64_t> used, tused;
	fill({}, true, order, where, used);
	count = (uint32_t)used.size();
	std::vector<int> ks;
	std::vector<uint64_t> tcaps;
	for (int k = 1; k <= 4 && k <= (int)shift; k++) ks.push_back(k), tcaps.push_back(n >> k);	// a tail N >> k needs shift >= k
	std::vector<size_t> last;
	for (size_t i : order)
		if (where[i].page == count - 1) last.push_back(i);
	const bool toTails = count > 1 && !ks.empty() && fill(tcaps, false, last, moved, tused);
	offsets.assign(sizes.size(), 0);
	tails.clear();
	if (toTails)
	{
		count--;
		uint64_t at = (uint64_t)count * n;
		for (size_t t = 0; t < ks.size(); t++)
		{
			if (!tused[t]) continue;
			tails.push_back(ks[t]);
			for (size_t i : last)
				if (moved[i].page == t) offsets[i] = at + moved[i].at;
			at += n >> ks[t];
		}
	}
	for (size_t i = 0; i < sizes.size(); i++)
		if (!toTails || where[i].page != count) offsets[i] = where[i].page * n + where[i].at;
}
struct RepackStats { int dictionaries = 0, encoded = 0, halved = 0; uint64_t before = 0, after = 0; };
// A texture dictionary (.ytd) whose pages are larger than the game's (over kMaxPage, or twice what its textures need)
// or that has uncompressed textures, rewritten: those become the phone's ETC2/EAC (EDX5 with alpha, else EDX1), a texture
// too large for a page loses its largest mips (decoded and halved when it has none smaller), and the textures are packed
// into pages of at most kMaxPage; the page map moves to a new virtual page when its slots run out. False when it needn't
// or can't be: the game's own (zstd), a pointer into the physical segment that isn't a texture's pixels, cube or array
// textures, overlapping pixels, other formats
static bool RepackTextures(ModNode &n, NSString *work, RepackStats &st)
{
	const std::vector<uint64_t> pages = SegmentPages(n.gfxFlags);
	const uint64_t vs = SegSize(n.sysFlags), ps = SegSize(n.gfxFlags);
	std::vector<uint8_t> raw, body;
	if (pages.empty() || vs < 0x40 || vs + ps > (1ull << 30) || !NodeBytes(n, raw) || raw.size() < 20) return false;
	if (U32(&raw[16]) == 0xFD2FB528 || !InflateRaw(raw.data() + 16, raw.size() - 16, body, (size_t)(vs + ps))) return false;
	raw.clear();
	uint8_t *v = body.data();
	struct Tex { uint64_t obj, data, size; uint32_t w, h, mips, stride, number; uint8_t fmt[4]; };
	std::vector<Tex> tex;
	uint64_t list;
	uint16_t count;
	memcpy(&list, v + 0x30, 8);	// pgDictionary: m_Entries
	memcpy(&count, v + 0x38, 2);
	if (!count || list < 0x50000000 || list - 0x50000000 + 8ull * count > vs) return false;
	for (uint32_t i = 0; i < count; i++)
	{
		uint64_t q, data;
		memcpy(&q, v + (list - 0x50000000) + 8 * i, 8);
		if (q < 0x50000000 || q - 0x50000000 + 0x78 > vs) return false;
		Tex t = {};
		t.obj = q - 0x50000000;
		const uint8_t *o = v + t.obj;	// grcTexturePC
		uint16_t w, h, depth, stride;
		memcpy(&w, o + 0x50, 2), memcpy(&h, o + 0x52, 2), memcpy(&depth, o + 0x54, 2), memcpy(&stride, o + 0x56, 2);
		memcpy(t.fmt, o + 0x58, 4), memcpy(&t.number, o + 0x58, 4), memcpy(&data, o + 0x70, 8);
		t.w = w, t.h = h, t.stride = stride, t.mips = o[0x5D];
		if (!w || !h || depth != 1 || !t.mips || t.mips > 16 || o[0x5C] || o[0x33] || data < 0x60000000) return false;
		t.data = data - 0x60000000;
		if (const uint32_t block = BcBlock(t.fmt)) t.size = MipChain(w, h, t.mips, block);
		else if ((t.number == 21 || t.number == 22) && stride == w * 4u)	// D3DFMT A8R8G8B8 / X8R8G8B8
			for (uint32_t m = 0; m < t.mips; m++) t.size += (uint64_t)std::max(1u, t.w >> m) * 4 * std::max(1u, t.h >> m);
		else
			return false;
		if (t.data + std::min<uint64_t>(t.size, (uint64_t)stride * h) > ps) return false;
		tex.push_back(t);
	}
	std::set<uint64_t> known = { 0 };	// vtables aren't pointers: exporters write any value there
	for (const Tex &t : tex) known.insert(t.obj), known.insert(t.obj + 0x70);
	for (uint64_t at = 0; at + 8 <= vs; at += 8)
	{
		uint64_t q;
		memcpy(&q, v + at, 8);
		if (q >= 0x60000000 && q < 0x60000000 + ps && !known.count(at)) return false;
	}
	std::map<uint64_t, std::vector<size_t>> blocks;	// pixels -> the textures on them
	for (size_t i = 0; i < tex.size(); i++) blocks[tex[i].data].push_back(i);
	uint64_t end = 0, need = 0;
	bool bgra = false;
	for (const auto &kv : blocks)
	{
		const Tex &t = tex[kv.second[0]];
		for (size_t i : kv.second)
			if (tex[i].w != t.w || tex[i].h != t.h || tex[i].mips != t.mips || tex[i].number != t.number) return false;
		if (kv.first < end) return false;
		end = kv.first + t.size;
		need += t.size;
		bgra |= t.number == 21 || t.number == 22;
	}
	if (!bgra && *std::max_element(pages.begin(), pages.end()) <= kMaxPage && SegSize(n.gfxFlags) <= 2 * need + (1u << 20)) return false;
	auto fit = [](uint32_t w, uint32_t h, uint32_t mips, uint32_t block) {	// halvings for the mips to fit a page
		uint32_t skip = 0;
		while (MipChain(std::max(1u, w >> skip), std::max(1u, h >> skip), std::max(1, (int)mips - (int)skip), block) > kMaxPage) skip++;
		return skip;
	};
	struct Out { std::vector<uint8_t> pixels; std::vector<size_t> textures; bool change = false; uint32_t w = 0, h = 0, mips = 0, stride = 0; char fmt[4]; };
	std::vector<Out> outs;
	int encoded = 0, halved = 0;
	for (const auto &kv : blocks)
	{
		const Tex &t = tex[kv.second[0]];
		const uint8_t *src = body.data() + vs + kv.first;
		const uint32_t block = BcBlock(t.fmt);
		const int kind = !memcmp(t.fmt, "DXT1", 4) ? 1 : !memcmp(t.fmt, "DXT3", 4) ? 2 : !memcmp(t.fmt, "DXT5", 4) ? 3 : !memcmp(t.fmt, "BC7 ", 4) ? 7 : 0;
		Out o;
		o.textures = kv.second;
		uint32_t skip = 0;
		if (t.number == 21 || t.number == 22)	// uncompressed: the phone's ETC2/EAC
		{
			bool alpha = false;
			for (uint64_t p = 3; t.number == 21 && p < (uint64_t)t.stride * t.h && !alpha; p += 4) alpha = src[p] != 255;
			skip = fit(t.w, t.h, t.mips, alpha ? 16 : 8);
			o.w = std::max(1u, t.w >> skip), o.h = std::max(1u, t.h >> skip), o.mips = std::max(1, (int)t.mips - (int)skip);
			o.pixels.resize(MipChain(o.w, o.h, o.mips, alpha ? 16 : 8));
			if (compat_etc::EncodeBgraTexture(src, t.stride, o.pixels.data(), t.w, t.h, o.mips, skip, alpha, t.number == 22) != o.pixels.size()) return false;
			o.change = true, o.stride = alpha ? o.w : o.w / 2;
			memcpy(o.fmt, alpha ? "EDX5" : "EDX1", 4);
			encoded += (int)kv.second.size();
		}
		else if ((skip = fit(t.w, t.h, t.mips, block)) < t.mips)	// as it is, or without the top mips it has smaller ones of
		{
			uint64_t cut = 0;
			for (uint32_t m = 0; m < skip; m++) cut += MipChain(std::max(1u, t.w >> m), std::max(1u, t.h >> m), 1, block);
			o.w = std::max(1u, t.w >> skip), o.h = std::max(1u, t.h >> skip), o.mips = t.mips - skip;
			o.pixels.assign(src + cut, src + t.size);
			o.change = skip > 0, o.stride = o.w * (block == 8 ? 4 : 8) / 8;
			memcpy(o.fmt, t.fmt, 4);
		}
		else if (kind)	// too large and no smaller mips of its own (4072 x 4024 with one level): decoded and halved
		{
			const bool alpha = kind != 1;
			skip = fit(t.w, t.h, t.mips, alpha ? 16 : 8);
			o.w = std::max(1u, t.w >> skip), o.h = std::max(1u, t.h >> skip), o.mips = std::max(1, (int)t.mips - (int)skip);
			o.pixels.resize(MipChain(o.w, o.h, o.mips, alpha ? 16 : 8));
			if (compat_etc::EncodeBcTexture(src, kind, o.pixels.data(), t.w, t.h, o.mips, skip, alpha) != o.pixels.size()) return false;
			o.change = true, o.stride = alpha ? o.w : o.w / 2;
			memcpy(o.fmt, alpha ? "EDX5" : "EDX1", 4);
		}
		else
			return false;
		if (o.pixels.empty() || o.pixels.size() > kMaxPage) return false;
		if (skip) halved += (int)kv.second.size();
		outs.push_back(std::move(o));
	}
	std::vector<uint64_t> sizes, placed;
	for (const Out &o : outs) sizes.push_back(o.pixels.size());
	uint32_t shift = 0, pageCount = 0;
	std::vector<int> tails;
	PackBlocks(sizes, shift, pageCount, tails, placed);
	while (pageCount > 127)	// the flags hold at most 127 pages of N
	{
		if ((8192ull << (shift + 1)) > kMaxPage) return false;
		shift++;
		PackBlocks(sizes, shift, pageCount, tails, placed);
	}
	const uint64_t pn = 8192ull << shift;
	uint64_t total = pageCount * pn;
	for (int k : tails) total += pn >> k;
	std::vector<uint8_t> phys(total, 0);
	for (size_t b = 0; b < outs.size(); b++)
	{
		memcpy(phys.data() + placed[b], outs[b].pixels.data(), outs[b].pixels.size());
		for (size_t i : outs[b].textures)
		{
			uint8_t *o = v + tex[i].obj;
			const uint64_t data = 0x60000000 + placed[b];
			memcpy(o + 0x70, &data, 8);
			if (!outs[b].change) continue;	// m_Width, m_Height, m_nMipStride, m_nFormat, m_nMipCount
			const uint16_t w = (uint16_t)outs[b].w, h = (uint16_t)outs[b].h, stride = (uint16_t)outs[b].stride;
			memcpy(o + 0x50, &w, 2), memcpy(o + 0x52, &h, 2), memcpy(o + 0x56, &stride, 2), memcpy(o + 0x58, outs[b].fmt, 4);
			o[0x5D] = (uint8_t)outs[b].mips;
		}
	}
	uint32_t gfx = (n.gfxFlags & 0xF0000000) | shift | pageCount << 17;
	for (int k : tails) gfx |= 1u << (23 + k);
	// the page map (pgBase::m_FirstNode -> pgBasePageMap: next, virtual count, physical count, root chunk, subtype, pad,
	// then a slot per page the game fills as it loads the resource) needs a slot for every page
	uint64_t first;
	memcpy(&first, v + 8, 8);
	const uint64_t pm = first - 0x50000000;
	const size_t vpages = SegmentPages(n.sysFlags).size(), newPages = SegmentPages(gfx).size();
	if (first < 0x50000000 || pm + 16 > vs || v[pm + 8] != vpages || v[pm + 9] != pages.size() || v[pm + 11]) return false;
	uint64_t room = pm + 16 + 8 * (vpages + pages.size()), limit = vs;
	for (uint64_t at = 0; at + 8 <= vs; at += 8)	// up to the next thing something points at
	{
		uint64_t q;
		memcpy(&q, v + at, 8);
		if (q >= 0x50000000 + room && q < 0x50000000 + limit) limit = q - 0x50000000;
	}
	while (room < limit && !v[room]) room++;
	uint32_t sys = n.sysFlags;
	std::vector<uint8_t> virt(v, v + vs);
	if (pm + 16 + 8 * (vpages + newPages) <= room - room % 8)
		virt[pm + 9] = (uint8_t)newPages;
	else if (!((n.sysFlags >> 24) & 0xF) && ((n.sysFlags >> 17) & 0x7F) < 127)	// a virtual page more holds a new one
	{
		sys = n.sysFlags + (1u << 17);
		std::vector<uint8_t> page(8192ull << (n.sysFlags & 0xF), 0);
		memcpy(page.data(), v + pm, 8);
		page[8] = (uint8_t)(vpages + 1), page[9] = (uint8_t)newPages, page[10] = v[pm + 10];
		const uint64_t at = 0x50000000 + vs;
		memcpy(virt.data() + 8, &at, 8);
		virt.insert(virt.end(), page.begin(), page.end());
	}
	else
		return false;
	body.clear();
	body.shrink_to_fit();
	const uint32_t version = (sys >> 28) << 4 | gfx >> 28;
	std::vector<uint8_t> out(16);
	memcpy(out.data(), "RSC7", 4), memcpy(&out[4], &version, 4), memcpy(&out[8], &sys, 4), memcpy(&out[12], &gfx, 4);
	z_stream z = {};
	if (deflateInit2(&z, 6, Z_DEFLATED, -15, 9, Z_DEFAULT_STRATEGY) != Z_OK) return false;
	out.resize(16 + deflateBound(&z, virt.size() + phys.size()));
	z.next_out = out.data() + 16;
	z.avail_out = (uInt)(out.size() - 16);
	z.next_in = virt.data();
	z.avail_in = (uInt)virt.size();
	int r = deflate(&z, Z_NO_FLUSH);
	z.next_in = phys.data();
	z.avail_in = (uInt)phys.size();
	if (r == Z_OK) r = deflate(&z, Z_FINISH);
	out.resize(16 + z.total_out);
	deflateEnd(&z);
	if (r != Z_STREAM_END || !NodeFromBytes(n, out.data(), out.size(), work)) return false;
	st.before += SegSize(n.gfxFlags);
	st.after += SegSize(gfx);
	n.sysFlags = sys;
	n.gfxFlags = gfx;
	st.dictionaries++;
	st.encoded += encoded;
	st.halved += halved;
	return true;
}
static int RepackTree(ModNode &root, NSString *work, std::vector<std::string> &notes)
{
	RepackStats st;
	ForEachNode(root, "", [&](ModNode &n, const std::string &) {
		if (n.kind == ModNode::Res && EndsWith(n.name, ".ytd")) RepackTextures(n, work, st);
	});
	if (st.dictionaries)
	{
		char line[200];
		snprintf(line, sizeof(line), "textures %llu -> %llu MB%s%s", (unsigned long long)(st.before >> 20), (unsigned long long)(st.after >> 20),
		         st.encoded ? (", " + std::to_string(st.encoded) + " uncompressed made the phone's").c_str() : "",
		         st.halved ? (", " + std::to_string(st.halved) + " halved").c_str() : "");
		notes.push_back(line);
	}
	return st.dictionaries;
}

// What IMPORT MOD does to an add-on pack (a dlc.rpf at path) before it goes into mods, as make_mod_rpf.py car: a pack
// made for another version of the game is refused, texture parents the game lacks become vehshare, characters named as
// a file the game has get names of their own, texture dictionaries are repacked. *note: what changed; false (with
// *problem) when it can't go in
static bool PreparePack(NSString *path, NSString *display, NSString *packName, NSString **note, NSString **problem)
{
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	ModNode root;
	if (!f || !RpfTree(f, path.fileSystemRepresentation, 0, root, nullptr))
	{
		if (f) fclose(f);
		return true;	// ArchiveInfo already said what it is
	}
	std::string foreign;
	ForEachNode(root, "", [&](ModNode &n, const std::string &) {
		if (n.kind == ModNode::Res && foreign.empty()) foreign = ForeignResource(n.name, n.sysFlags, n.gfxFlags);
	});
	if (!foreign.empty())
	{
		fclose(f);
		*problem = [NSString stringWithFormat:@"%@ is made for another version of the game (GTA V Enhanced?): %s. Left out: downloads made for both have a Legacy version, which works.",
		            display, foreign.c_str()];
		return false;
	}
	NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"pack-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	[NSFileManager.defaultManager createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
	std::vector<std::string> notes;
	bool changed = FixTxdParents(root, work, notes);
	changed |= RenamePackPeds(root, packName.UTF8String, work, notes);
	changed |= RepackTree(root, work, notes) > 0;
	bool ok = true;
	if (changed)
	{
		NSString *tmp = [path stringByAppendingString:@".prep"];
		FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
		uint64_t length = 0;
		ok = out && RpfWrite(out, 0, root, &length) && !ftruncate(fileno(out), (off_t)length);
		if (out) ok = !fclose(out) && ok;
		fclose(f);
		f = nullptr;
		ok = ok && rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
		if (!ok)
		{
			unlink(tmp.fileSystemRepresentation);
			*problem = [NSString stringWithFormat:@"%@: couldn't be rewritten (space?)", display];
		}
	}
	if (f) fclose(f);
	[NSFileManager.defaultManager removeItemAtPath:work error:nil];
	*note = notes.empty() ? nil : [NSString stringWithUTF8String:Join(notes, "; ").c_str()];
	return ok;
}

// ---- .rar and .7z: iOS's own libarchive (the SDK has the library, not its header: the calls are declared here) unpacks
// a download into a plain zip that ImportModFile reads as it reads any
extern "C" {
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_all(struct archive *);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_support_format_7zip(struct archive *);
int archive_read_support_filter_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
const char *archive_error_string(struct archive *);
int archive_read_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
int64_t archive_filter_bytes(struct archive *, int);
}
static NSString *ArchiveToZip(NSString *path, NSString *display, NSString **problem)
{
	struct archive *a = archive_read_new();
	// 2026-10-31: read as what it starts with: with every format on, libarchive took Beta Map Restoration's .rar (which
	// ends with an OIV stored as it is) for that zip and gave 4 of its 22 files
	uint32_t magic = 0;
	if (FILE *m = fopen(path.fileSystemRepresentation, "rb")) { fread(&magic, 4, 1, m); fclose(m); }
	if (magic == 0x21726152)	// "Rar!"
	{
		archive_read_support_format_rar5(a);
		archive_read_support_format_rar(a);
	}
	else if (magic == 0xAFBC7A37)	// "7z\xBC\xAF"
		archive_read_support_format_7zip(a);
	else
		archive_read_support_format_all(a);
	archive_read_support_filter_all(a);
	if (archive_read_open_filename(a, path.fileSystemRepresentation, 1 << 16) != 0)
	{
		*problem = [NSString stringWithFormat:@"%@ couldn't be opened: %s", display, archive_error_string(a) ?: "?"];
		archive_read_free(a);
		return nil;
	}
	NSString *zip = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"zip"]];
	FILE *out = fopen(zip.fileSystemRepresentation, "wb+");
	struct Central { std::string name; uint32_t crc; uint64_t size, local; };
	std::vector<Central> central;
	std::vector<uint8_t> buf(1 << 20);
	auto put16 = [&](uint16_t v) { fwrite(&v, 2, 1, out); };
	auto put32 = [&](uint32_t v) { fwrite(&v, 4, 1, out); };
	bool ok = out != nullptr;
	int r = 0;
	int64_t consumed = 0;	// 2026-10-28: of the archive, for IMPORT MOD's bar
	struct archive_entry *e = nullptr;
	while (ok && ((r = archive_read_next_header(a, &e)) == 0 || r == -20))	// ARCHIVE_OK, ARCHIVE_WARN
	{
		if ((archive_entry_filetype(e) & 0170000) != 0100000) continue;	// files only
		if (archive_entry_is_encrypted(e))
		{
			*problem = [NSString stringWithFormat:@"%@ is protected by a password.", display];
			ok = false;
			break;
		}
		std::string name = archive_entry_pathname(e) ?: "";
		std::replace(name.begin(), name.end(), '\\', '/');
		if (name.empty() || name[0] == '/' || name.find("../") != std::string::npos || name.size() > 0xFFFF) continue;
		Central c = { name, 0, 0, (uint64_t)ftello(out) };
		put32(0x04034b50), put16(20), put16(0x0800), put16(0), put16(0), put16(0x21), put32(0), put32(0), put32(0);	// UTF-8 name, stored
		put16((uint16_t)name.size()), put16(0);
		fwrite(name.data(), 1, name.size(), out);
		ssize_t n;
		uLong crc = crc32(0, Z_NULL, 0);
		while ((n = archive_read_data(a, buf.data(), buf.size())) > 0)
		{
			crc = crc32(crc, buf.data(), (uInt)n);
			ok = fwrite(buf.data(), 1, (size_t)n, out) == (size_t)n;
			c.size += (uint64_t)n;
			const int64_t now = archive_filter_bytes(a, -1);	// the archive's bytes read: its raw input
			if (now > consumed) { ImportProgressRead((uint64_t)(now - consumed)); consumed = now; }
			if (!ok) break;
		}
		if (n < 0 || c.size >= 0xFFFFFFFFull || (uint64_t)ftello(out) >= 0xFFFFFFFFull)
		{
			*problem = n < 0 ? [NSString stringWithFormat:@"%@: %s", display, archive_error_string(a) ?: "couldn't be unpacked"]
			                 : [NSString stringWithFormat:@"%@ is too large to unpack here (over 4 GB).", display];
			ok = false;
			break;
		}
		c.crc = (uint32_t)crc;
		const off_t end = ftello(out);
		fseeko(out, (off_t)(c.local + 14), SEEK_SET);
		put32(c.crc), put32((uint32_t)c.size), put32((uint32_t)c.size);
		fseeko(out, end, SEEK_SET);
		central.push_back(c);
	}
	if (ok && r != 1)	// ARCHIVE_EOF
	{
		*problem = [NSString stringWithFormat:@"%@: %s", display, archive_error_string(a) ?: "couldn't be unpacked"];
		ok = false;
	}
	if (ok)
	{
		const uint64_t at = (uint64_t)ftello(out);
		for (const Central &c : central)
		{
			put32(0x02014b50), put16(20), put16(20), put16(0x0800), put16(0), put16(0), put16(0x21);
			put32(c.crc), put32((uint32_t)c.size), put32((uint32_t)c.size), put16((uint16_t)c.name.size()), put16(0), put16(0);
			put16(0), put16(0), put32(0), put32((uint32_t)c.local);
			fwrite(c.name.data(), 1, c.name.size(), out);
		}
		const uint64_t size = (uint64_t)ftello(out) - at;
		put32(0x06054b50), put16(0), put16(0), put16((uint16_t)std::min<size_t>(central.size(), 0xFFFF)), put16((uint16_t)std::min<size_t>(central.size(), 0xFFFF));
		put32((uint32_t)size), put32((uint32_t)at), put16(0);
		ok = central.size() < 0xFFFF;
	}
	if (out) ok = !fclose(out) && ok;
	archive_read_free(a);
	if (!ok)
	{
		unlink(zip.fileSystemRepresentation);
		if (!*problem) *problem = [NSString stringWithFormat:@"%@ couldn't be unpacked.", display];
		return nil;
	}
	return zip;
}

// ------------------------------------------------ add-on characters (2026-10-27, game batch 95), as make_mod_rpf.py ped
// makes them from a download's loose files: each <name>.yft with its <name>.ymt (a car's .yft has none), with
// <name>.ydd/.ytd, the props <name>_p.ydd/.ytd and a streamed ped's <name>/ parts, goes into mods/<name>/dlc.rpf:
// x64/models/cdimages/<name>.rpf and common/data/peds.meta, with the download's entry for each ped, else the game's own
// hipster's with the common walk (the tool's PED_ITEM; {NAME}, {PROPS}, {STREAMED} filled in). Male, female.
static const char *const kPedItem[2] = { R"(    <Item>
      <Name>{NAME}</Name>
      <PropsName>{PROPS}</PropsName>
      <ClipDictionaryName>move_m@generic</ClipDictionaryName>
      <BlendShapeFileName>null</BlendShapeFileName>
      <ExpressionSetName>expr_set_ambient_male</ExpressionSetName>
      <ExpressionDictionaryName>null</ExpressionDictionaryName>
      <ExpressionName>null</ExpressionName>
      <Pedtype>CIVMALE</Pedtype>
      <MovementClipSet>move_m@generic</MovementClipSet>
      <MovementClipSets />
      <StrafeClipSet>move_ped_strafing</StrafeClipSet>
      <MovementToStrafeClipSet>move_ped_to_strafe</MovementToStrafeClipSet>
      <InjuredStrafeClipSet>move_strafe_injured</InjuredStrafeClipSet>
      <FullBodyDamageClipSet>dam_ko</FullBodyDamageClipSet>
      <AdditiveDamageClipSet>dam_ad</AdditiveDamageClipSet>
      <DefaultGestureClipSet>ANIM_GROUP_GESTURE_M_GENERIC</DefaultGestureClipSet>
      <FacialClipsetGroupName>facial_clipset_group_gen_male</FacialClipsetGroupName>
      <DefaultVisemeClipSet>ANIM_GROUP_VISEMES_M_LO</DefaultVisemeClipSet>
      <SidestepClipSet>CLIP_SET_ID_INVALID</SidestepClipSet>
      <PoseMatcherName>Male</PoseMatcherName>
      <PoseMatcherProneName>Male_prone</PoseMatcherProneName>
      <GetupSetHash>NMBS_SLOW_GETUPS</GetupSetHash>
      <CreatureMetadataName>null</CreatureMetadataName>
      <DecisionMakerName>DEFAULT</DecisionMakerName>
      <MotionTaskDataSetName>STANDARD_PED</MotionTaskDataSetName>
      <DefaultTaskDataSetName>STANDARD_PED</DefaultTaskDataSetName>
      <PedCapsuleName>STANDARD_MALE</PedCapsuleName>
      <PedLayoutName />
      <PedComponentSetName />
      <PedComponentClothName />
      <PedIKSettingsName />
      <TaskDataName />
      <IsStreamedGfx value="{STREAMED}" />
      <AmbulanceShouldRespondTo value="true" />
      <CanRideBikeWithNoHelmet value="false" />
      <CanSpawnInCar value="true" />
      <IsHeadBlendPed value="false" />
      <bOnlyBulkyItemVariations value="false" />
      <RelationshipGroup>CIVMALE</RelationshipGroup>
      <NavCapabilitiesName>STANDARD_PED</NavCapabilitiesName>
      <PerceptionInfo>DEFAULT_PERCEPTION</PerceptionInfo>
      <DefaultBrawlingStyle>BS_AI</DefaultBrawlingStyle>
      <DefaultUnarmedWeapon>WEAPON_UNARMED</DefaultUnarmedWeapon>
      <Personality>YoungAverageWeakMan</Personality>
      <CombatInfo>DEFAULT</CombatInfo>
      <VfxInfoName>VFXPEDINFO_HUMAN_GENERIC</VfxInfoName>
      <AmbientClipsForFlee>FLEE</AmbientClipsForFlee>
      <Radio1>RADIO_GENRE_DANCE</Radio1>
      <Radio2>RADIO_GENRE_PUNK</Radio2>
      <FUpOffset value="0.000000" />
      <RUpOffset value="0.000000" />
      <FFrontOffset value="0.000000" />
      <RFrontOffset value="0.147000" />
      <MinActivationImpulse value="20.000000" />
      <Stubble value="0.000000" />
      <HDDist value="3.000000" />
      <TargetingThreatModifier value="1.000000" />
      <KilledPerceptionRangeModifer value="-1.000000" />
      <Sexiness>SF_JEER_AT_HOT_PED</Sexiness>
      <Age value="0" />
      <MaxPassengersInCar value="0" />
      <ExternallyDrivenDOFs />
      <PedVoiceGroup>MALE_HIPSTERVINEWOOD_R2PVG</PedVoiceGroup>
      <AnimalAudioObject />
      <AbilityType>SAT_NONE</AbilityType>
      <ThermalBehaviour>TB_WARM</ThermalBehaviour>
      <SuperlodType>SLOD_HUMAN</SuperlodType>
      <ScenarioPopStreamingSlot>SCENARIO_POP_STREAMING_NORMAL</ScenarioPopStreamingSlot>
      <DefaultSpawningPreference>DSP_NORMAL</DefaultSpawningPreference>
      <DefaultRemoveRangeMultiplier value="1.000000" />
      <AllowCloseSpawning value="false" />
    </Item>
)", R"(    <Item>
      <Name>{NAME}</Name>
      <PropsName>{PROPS}</PropsName>
      <ClipDictionaryName>move_f@generic</ClipDictionaryName>
      <BlendShapeFileName>null</BlendShapeFileName>
      <ExpressionSetName>expr_set_ambient_female</ExpressionSetName>
      <ExpressionDictionaryName>null</ExpressionDictionaryName>
      <ExpressionName>null</ExpressionName>
      <Pedtype>CIVFEMALE</Pedtype>
      <MovementClipSet>move_f@generic</MovementClipSet>
      <MovementClipSets />
      <StrafeClipSet>move_ped_strafing</StrafeClipSet>
      <MovementToStrafeClipSet>move_ped_to_strafe</MovementToStrafeClipSet>
      <InjuredStrafeClipSet>move_strafe_injured</InjuredStrafeClipSet>
      <FullBodyDamageClipSet>dam_ko</FullBodyDamageClipSet>
      <AdditiveDamageClipSet>dam_ad</AdditiveDamageClipSet>
      <DefaultGestureClipSet>ANIM_GROUP_GESTURE_F_GENERIC</DefaultGestureClipSet>
      <FacialClipsetGroupName>facial_clipset_group_gen_female</FacialClipsetGroupName>
      <DefaultVisemeClipSet>ANIM_GROUP_VISEMES_F_LO</DefaultVisemeClipSet>
      <SidestepClipSet>CLIP_SET_ID_INVALID</SidestepClipSet>
      <PoseMatcherName>Male</PoseMatcherName>
      <PoseMatcherProneName>Male_prone</PoseMatcherProneName>
      <GetupSetHash>NMBS_SLOW_GETUPS</GetupSetHash>
      <CreatureMetadataName>ambientped_upperwrinkles</CreatureMetadataName>
      <DecisionMakerName>DEFAULT</DecisionMakerName>
      <MotionTaskDataSetName>STANDARD_PED</MotionTaskDataSetName>
      <DefaultTaskDataSetName>STANDARD_PED</DefaultTaskDataSetName>
      <PedCapsuleName>STANDARD_FEMALE</PedCapsuleName>
      <PedLayoutName />
      <PedComponentSetName />
      <PedComponentClothName />
      <PedIKSettingsName />
      <TaskDataName />
      <IsStreamedGfx value="{STREAMED}" />
      <AmbulanceShouldRespondTo value="true" />
      <CanRideBikeWithNoHelmet value="false" />
      <CanSpawnInCar value="true" />
      <IsHeadBlendPed value="false" />
      <bOnlyBulkyItemVariations value="false" />
      <RelationshipGroup>CIVFEMALE</RelationshipGroup>
      <NavCapabilitiesName>STANDARD_PED</NavCapabilitiesName>
      <PerceptionInfo>DEFAULT_PERCEPTION</PerceptionInfo>
      <DefaultBrawlingStyle>BS_AI</DefaultBrawlingStyle>
      <DefaultUnarmedWeapon>WEAPON_UNARMED</DefaultUnarmedWeapon>
      <Personality>YoungAverageWeakWoman</Personality>
      <CombatInfo>DEFAULT</CombatInfo>
      <VfxInfoName>VFXPEDINFO_HUMAN_GENERIC</VfxInfoName>
      <AmbientClipsForFlee>FLEE</AmbientClipsForFlee>
      <Radio1>RADIO_GENRE_SURF</Radio1>
      <Radio2>RADIO_GENRE_DANCE</Radio2>
      <FUpOffset value="0.000000" />
      <RUpOffset value="0.000000" />
      <FFrontOffset value="0.000000" />
      <RFrontOffset value="0.147000" />
      <MinActivationImpulse value="20.000000" />
      <Stubble value="0.000000" />
      <HDDist value="3.000000" />
      <TargetingThreatModifier value="1.000000" />
      <KilledPerceptionRangeModifer value="-1.000000" />
      <Sexiness>SF_HOT_PERSON</Sexiness>
      <Age value="0" />
      <MaxPassengersInCar value="0" />
      <ExternallyDrivenDOFs />
      <PedVoiceGroup>FEMALE_HIPSTER_R2PVG</PedVoiceGroup>
      <AnimalAudioObject />
      <AbilityType>SAT_NONE</AbilityType>
      <ThermalBehaviour>TB_WARM</ThermalBehaviour>
      <SuperlodType>SLOD_HUMAN</SuperlodType>
      <ScenarioPopStreamingSlot>SCENARIO_POP_STREAMING_NORMAL</ScenarioPopStreamingSlot>
      <DefaultSpawningPreference>DSP_NORMAL</DefaultSpawningPreference>
      <DefaultRemoveRangeMultiplier value="1.000000" />
      <AllowCloseSpawning value="false" />
    </Item>
)" };
static const char *kPedContent = R"(<?xml version="1.0" encoding="UTF-8"?>
<CDataFileMgr__ContentsOfDataFileXml>
  <disabledFiles />
  <includedXmlFiles />
  <includedDataFiles />
  <dataFiles>
    <Item>
      <filename>{DEVICE}:/%PLATFORM%/models/cdimages/{NAME}.rpf</filename>
      <fileType>RPF_FILE</fileType>
      <overlay value="false" />
      <disabled value="true" />
      <persistent value="true" />
    </Item>
    <Item>
      <filename>{DEVICE}:/common/data/peds.meta</filename>
      <fileType>PED_METADATA_FILE</fileType>
      <overlay value="false" />
      <disabled value="true" />
      <persistent value="false" />
    </Item>
  </dataFiles>
  <contentChangeSets>
    <Item>
      <changeSetName>{NAME}_AUTOGEN</changeSetName>
      <mapChangeSetData />
      <filesToInvalidate />
      <filesToDisable />
      <filesToEnable>
        <Item>{DEVICE}:/%PLATFORM%/models/cdimages/{NAME}.rpf</Item>
        <Item>{DEVICE}:/common/data/peds.meta</Item>
      </filesToEnable>
      <txdToLoad />
      <txdToUnload />
      <residentResources />
      <unregisterResources />
    </Item>
  </contentChangeSets>
  <patchFiles />
</CDataFileMgr__ContentsOfDataFileXml>
)";
static std::string Replace(std::string s, const std::string &from, const std::string &to)
{
	for (size_t at = s.find(from); at != std::string::npos; at = s.find(from, at + to.size()))
		s.replace(at, from.size(), to);
	return s;
}
// Whether the game has a character of this name (a word of its peds.ymt, update.rpf): a download that has one replaces
// that character, which IMPORT MOD doesn't do (an add-on can't take the name)
static bool GamePedName(const std::string &low)
{
	static std::string s_text;
	if (s_text.empty())
	{
		FILE *f = fopen([GameDir() stringByAppendingPathComponent:@"update/update.rpf"].fileSystemRepresentation, "rb");
		std::map<std::string, RpfFile> files;
		const auto it = f && RpfFiles(f, files, nullptr) ? files.find("x64/data/peds.ymt") : files.end();
		NSData *d = it != files.end() ? RpfRead(f, it->second) : nil;
		if (f) fclose(f);
		s_text = (d ? Lower(std::string((const char *)d.bytes, d.length)) : std::string()) + " ";
	}
	auto word = [&](size_t i) { const char c = s_text[i]; return isalnum((unsigned char)c) || c == '_'; };
	for (size_t at = s_text.find(low); at != std::string::npos; at = s_text.find(low, at + 1))
		if ((at == 0 || !word(at - 1)) && (at + low.size() >= s_text.size() || !word(at + low.size())))
			return true;
	return false;
}
// The peds.meta entry a download brings for the ped `low` (in a peds.meta, or a snippet in a .meta/.xml/.txt), named
// `as` (its props as_p), as XML text; empty if it brings none
static std::string DownloadPedEntry(FILE *f, const std::vector<ZipEntry> &entries, const std::string &low, const std::string &as, NSString *work)
{
	for (const ZipEntry &e : entries)
	{
		const std::string name = Lower(e.name);
		if ((!EndsWith(name, ".meta") && !EndsWith(name, ".xml") && !EndsWith(name, ".txt")) || e.usize > (4u << 20)) continue;
		NSString *tmp = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		NSData *d = ZipExtract(f, e, tmp.fileSystemRepresentation) ? [NSData dataWithContentsOfFile:tmp] : nil;
		std::string text = d ? std::string((const char *)d.bytes, d.length) : std::string();
		if (Lower(text).find(low) == std::string::npos) continue;
		if (!text.compare(0, 3, "\xEF\xBB\xBF")) text.erase(0, 3);
		const size_t decl = text.find("<?xml");
		if (decl != std::string::npos && text.find("?>", decl) != std::string::npos) text.erase(decl, text.find("?>", decl) + 2 - decl);
		const std::string wrapped = "<root>" + text + "</root>";
		XmlEl root;
		if (!XmlParse([NSData dataWithBytes:wrapped.data() length:wrapped.size()], root)) continue;
		std::function<XmlEl *(XmlEl &)> find = [&](XmlEl &el) -> XmlEl * {
			if (!strcasecmp(el.tag.c_str(), "Item") && Lower(XmlText(el, "Name")) == low && XmlChild(el, "Pedtype")) return &el;
			for (XmlEl &k : el.kids)
				if (XmlEl *x = find(k)) return x;
			return nullptr;
		};
		if (XmlEl *item = find(root))
		{
			for (XmlEl &k : item->kids)
				if (!strcasecmp(k.tag.c_str(), "Name")) k.text = as;
				else if (!strcasecmp(k.tag.c_str(), "PropsName") && Lower(Trim(k.text)) == low + "_p") k.text = as + "_p";
			std::string out;
			XmlWrite(*item, out, 2);
			return out;
		}
	}
	return std::string();
}
// A download's loose ped files as an add-on pack (a line in done or problems); false when it has none. 2026-10-27, as
// make_mod_rpf.py ped: one character in several folders ("with shield", "without shield") gives one character each, the
// first under its own name, the others with the folder's after it; a name the game's files have becomes the pack's
// (else <name>_ped); files made for another version of the game are refused; texture dictionaries are repacked
static bool ImportPedFiles(FILE *f, const std::vector<ZipEntry> &entries, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	std::map<std::string, const ZipEntry *> byPath;	// lower case, '/'
	for (const ZipEntry &e : entries)
	{
		std::string low = Lower(e.name);
		std::replace(low.begin(), low.end(), '\\', '/');
		if (low.compare(0, 9, "__macosx/") && !EndsWith(low, "/")) byPath[low] = &e;
	}
	struct Ped { std::string folder; std::vector<std::pair<std::string, const ZipEntry *>> files; };	// files: where in its archive
	std::map<std::string, std::vector<Ped>> peds;	// a name: each folder that has it
	for (const auto &kv : byPath)
	{
		if (!EndsWith(kv.first, ".yft")) continue;
		const std::string base = kv.first.substr(0, kv.first.size() - 4);	// folder/stem
		if (!byPath.count(base + ".ymt")) continue;
		const size_t slash = base.find_last_of('/');
		const std::string folder = slash == std::string::npos ? "" : base.substr(0, slash + 1), stem = base.substr(folder.size());
		Ped ped = { folder, {} };
		for (const char *ext : { ".ydd", ".yft", ".ymt", ".ytd", "_p.ydd", "_p.ytd" })
			if (byPath.count(base + ext)) ped.files.push_back({ stem + ext, byPath[base + ext] });
		for (const auto &part : byPath)	// a streamed ped's parts: folder/stem/...
			if (!part.first.compare(0, base.size() + 1, base + "/") && (EndsWith(part.first, ".ydd") || EndsWith(part.first, ".ytd") || EndsWith(part.first, ".yld")))
				ped.files.push_back({ stem + "/" + part.first.substr(part.first.find_last_of('/') + 1), part.second });
		peds[stem].push_back(ped);
	}
	if (peds.empty()) return false;
	NSString *title = display.lastPathComponent.stringByDeletingPathExtension;
	NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{6}-" options:0 error:nil];
	title = [prefix stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0, title.length) withTemplate:@""];
	std::vector<std::string> taken;
	for (const auto &kv : peds)
		if (GamePedName(kv.first)) taken.push_back(kv.first);
	if (!taken.empty())
	{
		[problems addObject:[NSString stringWithFormat:@"%@: %s %s the game's own. IMPORT MOD adds characters with names of their own; this replaces the game's.",
		                     title, Join(taken, ", ").c_str(), taken.size() == 1 ? "is" : "are"]];
		return true;
	}
	NSString *name = [[SafeModName(title) stringByReplacingOccurrencesOfString:@"-" withString:@"_"] substringToIndex:MIN((NSUInteger)24, SafeModName(title).length)];
	const std::string pname = name.UTF8String, device = "dlc_" + pname;
	// Add-On and Replace versions of one character: the ones with "add" in their folder; else each folder is a version
	struct Version { std::string stem, model; const Ped *ped; };
	std::vector<Version> versions;
	std::vector<std::string> notes;
	std::set<std::string> used;
	auto free = [&](const std::string &n) { return !n.empty() && !used.count(n) && FreeModelName(n); };
	for (const auto &kv : peds)
	{
		std::vector<const Ped *> folders;
		for (const Ped &p : kv.second)
			if (p.folder.find("add") != std::string::npos) folders.push_back(&p);
		if (folders.empty() || folders.size() == kv.second.size())
		{
			folders.clear();
			for (const Ped &p : kv.second) folders.push_back(&p);
		}
		// 2026-11-08 (Lucia Caminos: legacy/ and enhanced/ copies of one character, and the Enhanced one's resources refused
		// the whole download): one made for both versions of the game is its Legacy copy, the one this game reads
		{
			std::vector<const Ped *> legacy;
			bool enhanced = false;
			for (const Ped *p : folders)
			{
				const std::string lf = Lower(p->folder);
				if (lf.find("legacy") != std::string::npos) legacy.push_back(p);
				else if (lf.find("enhanced") != std::string::npos || lf.find("gen9") != std::string::npos) enhanced = true;
			}
			if (!legacy.empty() && enhanced)
			{
				notes.push_back(kv.first + ": its Legacy copy (the Enhanced one is for the other version of the game)");
				folders = legacy;
			}
		}
		std::string common = folders[0]->folder;	// their common folder: what's after it names each version
		for (const Ped *p : folders)
			while (!common.empty() && p->folder.compare(0, common.size(), common))
			{
				common.pop_back();
				const size_t slash = common.find_last_of('/');
				common.resize(slash == std::string::npos ? 0 : slash + 1);
			}
		std::string base = kv.first;
		for (int i = 0; !free(base) && i < 99; i++)
			base = !i ? pname : i == 1 ? kv.first + "_ped" : kv.first + "_ped" + std::to_string(i);
		if (base != kv.first) notes.push_back(kv.first + " named " + base + " (the game has files of that name)");
		for (size_t i = 0; i < folders.size(); i++)
		{
			std::string label = folders[i]->folder.substr(common.size());
			while (!label.empty() && label.back() == '/') label.pop_back();
			label = [[SafeModName(@(label.c_str())) stringByReplacingOccurrencesOfString:@"-" withString:@"_"] UTF8String];
			std::string model = !i ? base : (base + "_" + label).substr(0, 32);
			while (!model.empty() && model.back() == '_') model.pop_back();
			for (int k = (int)i + 1; !free(model) && k < 99; k++) model = base + "_" + std::to_string(k);
			used.insert(model);
			versions.push_back({ kv.first, model, folders[i] });
		}
	}
	NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"ped-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
	NSRegularExpression *female = [NSRegularExpression regularExpressionWithPattern:@"(^|_)f(_|$)|female|woman|girl" options:NSRegularExpressionCaseInsensitive error:nil];
	ModNode root;
	std::string items, foreign;
	NSMutableArray *list = [NSMutableArray array];
	for (const Version &ver : versions)
	{
		const std::string &stem = ver.stem;
		bool props = false, streamed = false;
		for (const auto &file : ver.ped->files)	// <stem>.ydd, <stem>_p.ytd, <stem>/... as <model>...
		{
			NSString *tmp = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
			ModNode n;
			if (!ZipExtract(f, *file.second, tmp.fileSystemRepresentation) || !ModFromFile(tmp, n, work)) continue;
			if (n.kind == ModNode::Res && foreign.empty()) foreign = ForeignResource(file.first, n.sysFlags, n.gfxFlags);
			std::vector<std::string> parts = { "x64", "models", "cdimages", pname + ".rpf" };
			for (const std::string &s : OivParts(ver.model + file.first.substr(stem.size()))) parts.push_back(s);
			ModPut(root, parts, std::move(n));
			props |= file.first == stem + "_p.ydd";
			streamed |= file.first.find('/') != std::string::npos;
		}
		std::string entry = DownloadPedEntry(f, entries, stem, ver.model, work);
		if (entry.empty())
		{
			NSString *s = @(stem.c_str());
			const bool woman = [female firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] != nil;
			entry = Replace(Replace(Replace(kPedItem[woman ? 1 : 0], "{NAME}", ver.model), "{PROPS}", props ? ver.model + "_p" : "null"), "{STREAMED}", streamed ? "true" : "false");
		}
		items += entry;
		const size_t type = entry.find("<Pedtype>");
		const std::string pedtype = type == std::string::npos ? "" : Trim(entry.substr(type + 9, entry.find('<', type + 9) - type - 9));
		[list addObject:@{@"model": @(ver.model.c_str()), @"type": @(pedtype.c_str())}];
	}
	if (!foreign.empty())
	{
		[fm removeItemAtPath:work error:nil];
		[problems addObject:[NSString stringWithFormat:@"%@ is made for another version of the game (GTA V Enhanced?): %s. A download made for both has a Legacy version: import that.",
		                     title, foreign.c_str()]];
		return true;
	}
	RepackTree(root, work, notes);
	const std::string meta = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<CPedModelInfo__InitDataList>\n  <residentTxd />\n  <residentAnims />\n  <InitDatas>\n"
		+ items + "  </InitDatas>\n  <txdRelationships />\n  <multiTxdRelationships />\n</CPedModelInfo__InitDataList>\n";
	char setup[2048];
	snprintf(setup, sizeof(setup), kMapSetup2, device.c_str(), pname.c_str(), pname.c_str());
	for (const auto &x : std::vector<std::pair<std::vector<std::string>, std::string>>{
	         {{"setup2.xml"}, setup}, {{"content.xml"}, Replace(Replace(kPedContent, "{DEVICE}", device), "{NAME}", pname)}, {{"common", "data", "peds.meta"}, meta}})
	{
		NSString *tmp = [work stringByAppendingPathComponent:@(x.first.back().c_str())];
		[[NSData dataWithBytes:x.second.data() length:x.second.size()] writeToFile:tmp atomically:NO];
		ModNode n;
		ModFromFile(tmp, n, work);
		ModPut(root, x.first, std::move(n));
	}
	NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
	FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
	uint64_t length = 0;
	bool ok = out && RpfWrite(out, 0, root, &length) && !ftruncate(fileno(out), (off_t)length);
	if (out) ok = !fclose(out) && ok;
	[fm removeItemAtPath:work error:nil];
	NSString *problem = nil;
	if (!ok)
	{
		[fm removeItemAtPath:tmp error:nil];
		[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (space?)", title]];
		return true;
	}
	NSString *note = notes.empty() ? @"" : [NSString stringWithUTF8String:Join(notes, "; ").c_str()];
	if (NSString *line = InstallPack(tmp, name, @{@"pack": @YES, @"device": @(device.c_str()), @"nameHash": name, @"vehicles": @[], @"peds": list,
	                                              @"prepared": @YES, @"note": note}, display, &problem))
		[done addObject:line];
	if (problem) [problems addObject:problem];
	return true;
}

// Where a replacement archive named name goes: over its switched-off copy (_name.rpf) when there's one, so that an
// update stays on or off as it was (2026-10-27; it used to land next to it, twice in MODS)
static NSString *ArchiveDestination(NSString *name)
{
	NSString *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:name]];
	return [NSFileManager.defaultManager fileExistsAtPath:off] ? off : [ModsDir() stringByAppendingPathComponent:name];
}
// A language mod's files as a mods archive, mods/<name>.rpf: x64/data/lang/<language>_rel.rpf/<stem>.gxt2 and a mod.json
static bool WriteLanguageMod(const std::map<std::string, NSData *> &stems, const std::string &language, NSString *title, NSString *display,
                             NSArray *notes, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"lang-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
	ModNode root;
	size_t labels = 0;
	for (const auto &kv : stems)
	{
		NSString *path = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		std::map<uint32_t, std::string> strings;
		Gxt2Read(kv.second, strings);
		labels += strings.size();
		if (![Gxt2Write(strings) writeToFile:path atomically:NO]) continue;	// written sorted, whatever made it
		ModNode n;
		ModFromFile(path, n, work);
		ModPut(root, {"x64", "data", "lang", language + "_rel.rpf", kv.first}, std::move(n));
	}
	NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{6}-" options:0 error:nil];	// gta5-mods.com's file prefix
	title = [prefix stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0, title.length) withTemplate:@""];
	NSString *name = SafeModName(title);
	NSDictionary *json = @{@"format": @1, @"kind": @"language", @"name": name, @"title": title, @"language": @(language.c_str()),
	                       @"source": display, @"files": @(stems.size()), @"labels": @(labels), @"leftOut": notes ?: @[]};
	NSString *jsonPath = [work stringByAppendingPathComponent:@"mod.json"];
	[[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:jsonPath atomically:NO];
	ModNode modJson;
	ModFromFile(jsonPath, modJson, work);
	ModPut(root, {"mod.json"}, std::move(modJson));
	NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
	FILE *out = fopen(tmp.fileSystemRepresentation, "wb+");
	uint64_t length = 0;
	bool ok = out && RpfWrite(out, 0, root, &length) && !ftruncate(fileno(out), (off_t)length);
	if (out) ok = !fclose(out) && ok;
	[fm removeItemAtPath:work error:nil];
	NSString *dst = ArchiveDestination([name stringByAppendingPathExtension:@"rpf"]);
	[fm removeItemAtPath:dst error:nil];
	if (!ok || ![fm moveItemAtPath:tmp toPath:dst error:nil])
	{
		[fm removeItemAtPath:tmp error:nil];
		[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (space?)", title]];
		return true;
	}
	[done addObject:[NSString stringWithFormat:@"%@: a translation (%s text, %lu file%@, %lu lines)", title, language.c_str(),
	                 (unsigned long)stems.size(), stems.size() == 1 ? @"" : @"s", (unsigned long)labels]];
	return true;
}
// A text archive's .gxt2 files (a translation's american_rel.rpf: its own, or OpenIV's with the files it didn't change
// still encrypted for the PC: those are the game's own text, which the game has anyway)
static bool TextArchiveStems(NSString *path, std::map<std::string, NSData *> &stems, NSMutableArray *notes)
{
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	std::map<std::string, RpfFile> files;
	bool encryptedArchive = false;
	const bool ok = f && RpfFiles(f, files, &encryptedArchive);
	int encrypted = 0, other = 0;
	if (ok)
		for (const auto &kv : files)
		{
			if (kv.first.size() <= 5 || kv.first.compare(kv.first.size() - 5, 5, ".gxt2") || kv.first.find('/') != std::string::npos) { other++; continue; }
			if (kv.second.encrypted) { encrypted++; continue; }
			NSData *d = RpfRead(f, kv.second);
			std::map<uint32_t, std::string> strings;
			if (d && Gxt2Read(d, strings)) stems[kv.first] = d;
			else other++;
		}
	if (f) fclose(f);
	if (encrypted) [notes addObject:[NSString stringWithFormat:@"%d files still encrypted for the PC: the game's own text, which it uses", encrypted]];
	if (other) [notes addObject:[NSString stringWithFormat:@"%d files that aren't text, left out", other]];
	return ok;
}
// A download of a translation: OpenIV's .oxt text, .gxt2 files or a <language>_rel.rpf (not a backup of the originals
// some bring). False when the zip has none
static bool ImportLanguageFiles(FILE *f, const std::vector<ZipEntry> &entries, NSString *display, NSMutableArray<NSString *> *done,
                                NSMutableArray<NSString *> *problems)
{
	NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"langzip-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	[NSFileManager.defaultManager createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
	std::map<std::string, NSData *> stems;
	NSMutableArray *notes = [NSMutableArray array];
	std::string language = "american";
	bool archive = false;
	for (const ZipEntry &e : entries)	// a text archive first: loose files of the same stems win over it
	{
		const std::string low = Lower(e.name);
		const size_t slash = low.find_last_of('/');
		const std::string file = slash == std::string::npos ? low : low.substr(slash + 1);
		if (!TextArchiveName(file) || archive || !low.compare(0, 9, "__macosx/") || (slash != std::string::npos && BaseFolder(low.substr(0, slash)))) continue;
		NSString *tmp = [work stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		if (ZipExtract(f, e, tmp.fileSystemRepresentation) && TextArchiveStems(tmp, stems, notes))
		{
			archive = true;
			language = file.substr(0, file.size() - 8);
		}
		[NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
	}
	for (const ZipEntry &e : entries)
	{
		const std::string low = Lower(e.name);
		const size_t slash = low.find_last_of('/');
		const std::string file = slash == std::string::npos ? low : low.substr(slash + 1);
		const bool oxt = EndsWith(file, ".oxt"), gxt2 = EndsWith(file, ".gxt2");
		if ((!oxt && !gxt2) || !low.compare(0, 9, "__macosx/") || (slash != std::string::npos && BaseFolder(low.substr(0, slash)))) continue;
		NSData *d = ZipData(f, e, work);
		std::map<uint32_t, std::string> strings;
		if (!d || !(oxt ? OxtRead(d, strings) : Gxt2Read(d, strings))) continue;
		stems[(oxt ? file.substr(0, file.size() - 4) : file.substr(0, file.size() - 5)) + ".gxt2"] = Gxt2Write(strings);
	}
	[NSFileManager.defaultManager removeItemAtPath:work error:nil];
	if (stems.empty()) return false;
	return WriteLanguageMod(stems, language, display.lastPathComponent.stringByDeletingPathExtension, display, notes, done, problems);
}
// The title in the mod.json at the root of a mods archive make_mod_rpf.py or a mods release made ("" when it has none),
// else nil: the only .rpf files the launcher takes from inside a download (2026-10-27: a release's all-in-one zip)
static NSString *ModsArchiveTitle(NSString *path)
{
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	if (!f) return nil;
	std::map<std::string, RpfFile> files;
	NSString *title = nil;
	if (RpfFiles(f, files, nullptr) && !files.count("setup2.xml") && files.count("mod.json"))
	{
		NSData *d = RpfRead(f, files["mod.json"]);
		id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
		title = [j isKindOfClass:NSDictionary.class] && [j[@"title"] isKindOfClass:NSString.class] ? j[@"title"] : @"";
	}
	fclose(f);
	return title;
}

// One picked file: a dlc.rpf, a replacement .rpf, a .zip/.oiv with dlc.rpf files in it, or an OpenIV package that
// changes the game's files (or, one level down, the .oiv/.zip a download wraps; optional: one of its optional ones).
// Adds a line to done or problems
// ------------------------------------------------ map placements (2026-10-30, game batch 104), as make_mod_rpf.py
// placements: a map made with Map Editor (<Map>) or Menyoo (<SpoonerPlacements>), the .xml a Script Hook V script loads
// on the PC, as mods/<name>/placements.xml and its mod.json; the game puts its props, people and cars in the world near
// the player (macport_placements.cpp)
static NSDictionary *PlacementCounts(NSData *d)
{
	NSString *x = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] : nil;
	if (!x) return nil;
	auto count = [](NSString *in, NSString *what) { return (int)[in componentsSeparatedByString:what].count - 1; };
	if ([x rangeOfString:@"<SpoonerPlacements"].location != NSNotFound)
	{
		const int people = count(x, @"<Type>1</Type>"), vehicles = count(x, @"<Type>2</Type>");
		return @{@"props": @(MAX(0, count(x, @"<Placement>") - people - vehicles)), @"people": @(people), @"vehicles": @(vehicles), @"hidden": @0};
	}
	const NSRange map = [x rangeOfString:@"<Map"], objects = [x rangeOfString:@"<Objects"];
	if (map.location == NSNotFound || objects.location == NSNotFound) return nil;
	const NSRange removed = [x rangeOfString:@"<RemoveFromWorld"];
	NSString *placed = removed.location == NSNotFound ? x : [x substringToIndex:removed.location];
	NSString *gone = removed.location == NSNotFound ? @"" : [x substringFromIndex:removed.location];
	const NSRange end = [gone rangeOfString:@"</RemoveFromWorld>"];
	if (end.location != NSNotFound) gone = [gone substringToIndex:end.location];
	return @{@"props": @(count(placed, @"<Type>Prop</Type>")), @"people": @(count(placed, @"<Type>Ped</Type>")),
	         @"vehicles": @(count(placed, @"<Type>Vehicle</Type>")), @"hidden": @(count(gone, @"<MapObject>") + count(gone, @"<MapObject "))};	// <MapObject Id="72">
}
static void WritePlacements(const std::vector<NSData *> &maps, NSString *title, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems,
                            NSString *folderName = nil)	// a release's folder name (its zip's), else the title's
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *name = SafeModName(folderName.length ? folderName : title);
	NSString *folder = [ModsDir() stringByAppendingPathComponent:name], *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:name]];
	if (![fm fileExistsAtPath:folder] && [fm fileExistsAtPath:off]) folder = off;	// switched off: stays off, updated
	[fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
	NSMutableDictionary *total = [@{@"props": @0, @"people": @0, @"vehicles": @0, @"hidden": @0} mutableCopy];
	NSMutableArray *files = [NSMutableArray array];
	for (size_t i = 0; i < maps.size(); i++)
	{
		NSString *file = i ? [NSString stringWithFormat:@"placements_%zu.xml", i + 1] : @"placements.xml";
		if (![maps[i] writeToFile:[folder stringByAppendingPathComponent:file] atomically:YES])
		{
			[problems addObject:[NSString stringWithFormat:@"%@: couldn't be written (space?)", display]];
			return;
		}
		[files addObject:file];
		NSDictionary *c = PlacementCounts(maps[i]);
		for (NSString *k in total.allKeys) total[k] = @([total[k] intValue] + [c[k] intValue]);
	}
	NSDictionary *json = @{@"format": @1, @"kind": @"placements", @"name": name, @"title": title, @"source": display.lastPathComponent ?: @"",
	                       @"files": files, @"placements": total};
	[[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[folder stringByAppendingPathComponent:@"mod.json"] atomically:YES];
	[done addObject:[NSString stringWithFormat:@"%@: a map's placements (%@ props, %@ people, %@ vehicles, %@ of the map's objects taken away): they show around you in the world",
	                 title, total[@"props"], total[@"people"], total[@"vehicles"], total[@"hidden"]]];
}
// A zip's Map Editor / Menyoo maps: the ones nearest its top (a download's "Other Versions" folders are variants)
static bool ImportPlacementFiles(FILE *f, const std::vector<ZipEntry> &entries, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	struct Found { size_t depth; std::string name; NSData *data; };
	std::vector<Found> maps;
	NSString *work = NSTemporaryDirectory();
	for (const ZipEntry &e : entries)
	{
		const std::string low = Lower(e.name);
		if (!EndsWith(low, ".xml") || !low.compare(0, 9, "__macosx/") || EndsWith(low, "assembly.xml")) continue;
		NSData *d = ZipData(f, e, work);
		if (d && PlacementCounts(d)) maps.push_back({ (size_t)std::count(low.begin(), low.end(), '/'), e.name, d });
	}
	if (maps.empty()) return false;
	size_t top = SIZE_MAX;
	for (const auto &m : maps) top = std::min(top, m.depth);
	std::vector<NSData *> keep;
	std::string folder;
	for (const auto &m : maps)
		if (m.depth == top)
		{
			if (keep.empty()) folder = m.name.substr(0, m.name.find_last_of('/') == std::string::npos ? 0 : m.name.find_last_of('/') + 1);
			keep.push_back(m.data);
		}
	NSString *title = display.lastPathComponent.stringByDeletingPathExtension;
	NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-f]{6}-" options:0 error:nil];	// gta5-mods.com's
	title = [prefix stringByReplacingMatchesInString:title options:0 range:NSMakeRange(0, title.length) withTemplate:@""];
	for (const ZipEntry &e : entries)	// a release's mod.json beside it: its title
		if (Lower(e.name) == Lower(folder + "mod.json"))
		{
			NSData *d = ZipData(f, e, work);
			id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
			if ([j isKindOfClass:NSDictionary.class] && [j[@"title"] isKindOfClass:NSString.class] && [j[@"title"] length]) title = j[@"title"];
		}
	NSString *folderName = folder.size() > 1 ? [NSString stringWithUTF8String:folder.substr(0, folder.size() - 1).c_str()].lastPathComponent : nil;
	WritePlacements(keep, title, display, done, problems, folderName);
	return true;
}
// 2026-11-03: the ScriptHook pack (game batch 123, modhost.mm: the add-on in the app loads only with it), a zip with its
// mod.json (kind "scripthook") at the top: its files into its folder in mods, an older pack's if there is one (switched
// on or off: the player's own files there, settings and script mods, stay unless the pack has the same file), mod.json
// last, so an import cut short isn't a pack. The add-on loads at once if it can (the game reads it when a session starts).
static void InstallScriptHookPack(FILE *f, const std::vector<ZipEntry> &entries, NSDictionary *json, NSString *display,
                                  NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	const bool native = [json[@"kind"] isEqual:@"native"];	// 2026-11-03 (game batch 128): mods/<its name>, kept on or off as it was
	if (native && !s_gta6InstallRoot.empty())	// 2026-11-05: the game reads those from GTA V's mods only
	{
		[problems addObject:[NSString stringWithFormat:@"%@ switches on a feature of the game's own: GTA VI doesn't take those yet. IMPORT MOD it on the MODS page "
		                     "(it's then on in GTA V and GTA VI).", display.lastPathComponent]];
		return;
	}
	const bool gta6 = !s_gta6InstallRoot.empty();	// 2026-11-05 (game batch 133b): GTA VI's own pack, GTA VI/Installed/scripthook
	NSString *dir = native ? nil : gta6 ? [@(s_gta6InstallRoot.c_str()) stringByAppendingPathComponent:@"scripthook"] : modhost_pack_folder();
	if (native)
	{
		NSString *base = SafeModName([json[@"name"] isKindOfClass:NSString.class] ? json[@"name"] : [json[@"feature"] isKindOfClass:NSString.class] ? json[@"feature"] : @"native");
		NSString *off = [ModsDir() stringByAppendingPathComponent:[@"_" stringByAppendingString:base]];
		dir = [fm fileExistsAtPath:off] ? off : [ModsDir() stringByAppendingPathComponent:base];
	}
	if (!dir)
		dir = [ModsDir() stringByAppendingPathComponent:SafeModName([json[@"name"] isKindOfClass:NSString.class] ? json[@"name"] : @"scripthook")];
	[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	int files = 0, failed = 0;
	const ZipEntry *meta = nullptr;
	for (const ZipEntry &e : entries)
	{
		const std::string &n = e.name;
		if (n.empty() || n.back() == '/' || !n.compare(0, 9, "__MACOSX/")) continue;
		if (n == "mod.json") { meta = &e; continue; }
		// 2026-11-07 (the user's list: "do we need menyoo? just scripthook pack for those needed"): GTA VI loads no Menyoo
		// (the add-on's own rule there), so its data stays out of GTA VI's pack (18 MB)
		if (gta6 && !n.compare(0, 12, "menyooStuff/")) continue;
		bool safe = n[0] != '/' && n.find('\\') == std::string::npos;	// nothing outside the folder
		for (size_t at = 0; safe && at <= n.size();)
		{
			const size_t slash = std::min(n.find('/', at), n.size());
			const std::string part = n.substr(at, slash - at);
			safe = !part.empty() && part != "." && part != "..";
			at = slash + 1;
		}
		NSString *rel = safe ? @(n.c_str()) : nil;
		if (!rel) { failed++; continue; }
		NSString *dst = [dir stringByAppendingPathComponent:rel], *part = [dst stringByAppendingString:@".import-part"];
		[fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		ImportProgressStep([NSString stringWithFormat:@"%@ › %@", display, rel.lastPathComponent]);
		if (ZipExtract(f, e, part.fileSystemRepresentation))
		{
			[fm removeItemAtPath:dst error:nil];
			if ([fm moveItemAtPath:part toPath:dst error:nil]) files++;
			else failed++;
		}
		else
		{
			[fm removeItemAtPath:part error:nil];
			failed++;
		}
	}
	if (!meta || failed || !ZipExtract(f, *meta, [dir stringByAppendingPathComponent:@"mod.json"].fileSystemRepresentation))
	{
		[problems addObject:[NSString stringWithFormat:@"%@: %d of its files couldn't be unpacked (space?), so it isn't switched on. Import it again.", display, failed]];
		if (meta) [fm removeItemAtPath:[dir stringByAppendingPathComponent:@"mod.json"] error:nil];
		return;
	}
	NSString *title = [json[@"title"] isKindOfClass:NSString.class] ? json[@"title"] : native ? @"Mod" : @"ScriptHook";
	NSString *name = dir.lastPathComponent;
	if (gta6)	// (the pack's title names Menyoo, which GTA VI goes without)
		[done addObject:[NSString stringWithFormat:@"%@: %d files, GTA VI's own ScriptHook (no Menyoo in GTA VI)",
		                 [title stringByReplacingOccurrencesOfString:@"Menyoo, " withString:@""], files]];
	else if ([name hasPrefix:@"_"] || [name hasPrefix:@"."])
		[done addObject:[NSString stringWithFormat:@"%@: %d files, into mods/%@, which is switched off: switch it on to use it.", title, files, name]];
	else if (native)	// the game's own feature: on at once, even in a game that's running
	{
		// (compat_ModNative reads the folder again when its date moves: it may have looked before mod.json was there)
		[fm setAttributes:@{ NSFileModificationDate: NSDate.date } ofItemAtPath:ModsDir() error:nil];
		[done addObject:[NSString stringWithFormat:@"%@ (mods/%@): %@", title, name,
		                 [json[@"usage"] isKindOfClass:NSString.class] ? json[@"usage"] : @"on in the game now."]];
	}
	else if (compat_ModAddon())
#if TARGET_OS_IPHONE
		[done addObject:[NSString stringWithFormat:@"%@: %d files (mods/%@). In the game: trainer › Add-ons.", title, files, name]];
#else
		[done addObject:[NSString stringWithFormat:@"%@: %d files (mods/%@). In the game, F8 opens Menyoo.", title, files, name]];
#endif
	else
		[done addObject:[NSString stringWithFormat:@"%@: %d files (mods/%@). It loads the next time the app starts.", title, files, name]];
}
static void ImportModFile(NSString *path, NSString *display, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems, int depth = 0,
                          bool optional = false, NSMutableDictionary *download = nil)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:ModsDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *ext = display.pathExtension.lowercaseString;
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	uint32_t magic = 0;
	if (!f || fread(&magic, 4, 1, f) != 1) { if (f) fclose(f); [problems addObject:[NSString stringWithFormat:@"%@: couldn't be read.", display]]; return; }
	NSString *problem = nil;
	if ([ext isEqualToString:@"xml"])	// 2026-10-30 (game batch 104): a Map Editor or Menyoo map
	{
		fclose(f);
		NSData *d = [NSData dataWithContentsOfFile:path];
		if (PlacementCounts(d)) WritePlacements({ d }, display.lastPathComponent.stringByDeletingPathExtension, display, done, problems);
		else [problems addObject:[NSString stringWithFormat:@"%@ isn't a map the mods folder takes (a Map Editor or Menyoo .xml).", display]];
		return;
	}
	if (magic == kRPF7 && TextArchiveName(Lower(display.lastPathComponent.UTF8String ?: "")))	// game batch 96: a translation's text archive
	{
		fclose(f);
		std::map<std::string, NSData *> stems;
		NSMutableArray *notes = [NSMutableArray array];
		const std::string file = Lower(display.lastPathComponent.UTF8String);
		if (!TextArchiveStems(path, stems, notes))
			[problems addObject:[NSString stringWithFormat:@"%@ is encrypted for the PC. Convert it on a computer: make_mod_rpf.py lang.", display]];
		else if (stems.empty())
			[problems addObject:[NSString stringWithFormat:@"%@ has no text of its own (only the game's).", display]];
		else
		{
			NSString *parent = display.stringByDeletingLastPathComponent.lastPathComponent;
			WriteLanguageMod(stems, file.substr(0, file.size() - 8), parent.length && !GenericFolder(parent) ? parent : display.lastPathComponent.stringByDeletingPathExtension,
			                 display, notes, done, problems);
		}
		return;
	}
	if (magic == kRPF7)
	{
		fclose(f);
		NSDictionary *info = ArchiveInfo(path);
		if ([info[@"encrypted"] boolValue])
			[problems addObject:[NSString stringWithFormat:@"%@ is encrypted for the PC. Convert it on a computer: make_mod_rpf.py car.", display]];
		else if ([info[@"pack"] boolValue])
		{
			NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
			NSString *parent = display.stringByDeletingLastPathComponent.lastPathComponent;
			NSString *suggested = ![display.lastPathComponent.lowercaseString isEqualToString:@"dlc.rpf"] ? display.lastPathComponent.stringByDeletingPathExtension
			                    : GenericFolder(parent) ? @"" : parent;
			if ([fm copyItemAtPath:path toPath:tmp error:nil])
			{
				NSString *line = InstallPack(tmp, suggested, info, display.lastPathComponent, &problem);
				if (line) [done addObject:line];
			}
			else [problems addObject:[NSString stringWithFormat:@"%@: couldn't be copied (space?)", display]];
		}
		else if (info)	// a replacement archive (make_mod_rpf.py build): mods/<name>.rpf
		{
			NSString *dst = ArchiveDestination([SafeModName(display.lastPathComponent.stringByDeletingPathExtension) stringByAppendingString:@".rpf"]);
			[fm removeItemAtPath:dst error:nil];
			if ([fm copyItemAtPath:path toPath:dst error:nil]) [done addObject:[NSString stringWithFormat:@"%@: a replacement archive", dst.lastPathComponent]];
			else [problems addObject:[NSString stringWithFormat:@"%@: couldn't be copied (space?)", display]];
		}
		else [problems addObject:[NSString stringWithFormat:@"%@ isn't an archive the game can read.", display]];
		if (problem) [problems addObject:problem];
		return;
	}
	if (magic == 0x21726152 || magic == 0xAFBC7A37)	// 2026-10-27: "Rar!", "7z\xBC\xAF": unpacked into a zip, read as one
	{
		fclose(f);
		NSString *zip;
		{
			ImportPartScope unpacking([[fm attributesOfItemAtPath:path error:nil] fileSize], 0.5);	// the bar: half while it becomes a zip,
			zip = ArchiveToZip(path, display, &problem);
		}
		if (zip)
		{
			ImportPartScope reading([[fm attributesOfItemAtPath:zip error:nil] fileSize], 1);		// half while that's read
			ImportModFile(zip, display, done, problems, depth, optional, download);
		}
		else [problems addObject:problem];
		if (zip) [fm removeItemAtPath:zip error:nil];
		return;
	}
	if (magic != 0x04034b50)
	{
		fclose(f);
		[problems addObject:[NSString stringWithFormat:@"%@ isn't a mod (a dlc.rpf, .zip, .rar, .7z or .oiv).", display]];
		return;
	}
	std::vector<ZipEntry> entries;
	if (!ZipEntries(f, entries)) { fclose(f); [problems addObject:[NSString stringWithFormat:@"%@: a zip that couldn't be read.", display]]; return; }
	NSString *assembly = nil;	// an OIV's: which dlcpacks folder each dlc.rpf in content/ goes to
	NSData *assemblyData = nil;
	auto unpackAssembly = [&](const ZipEntry &e) -> NSData * {
		NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		NSData *d = e.usize < (4u << 20) && ZipExtract(f, e, tmp.fileSystemRepresentation) ? [NSData dataWithContentsOfFile:tmp] : nil;
		[fm removeItemAtPath:tmp error:nil];
		return d;
	};
	for (const ZipEntry &e : entries)
		if (!strcasecmp(e.name.c_str(), "assembly.xml") && (assemblyData = unpackAssembly(e)))
			assembly = [[NSString alloc] initWithData:assemblyData encoding:NSUTF8StringEncoding];
	for (const ZipEntry &e : entries)	// 2026-11-03: the ScriptHook pack (its mod.json at the top says so)
		if (!strcmp(e.name.c_str(), "mod.json"))
		{
			NSData *d = unpackAssembly(e);
			id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
			if ([j isKindOfClass:NSDictionary.class] && ([j[@"kind"] isEqual:@"scripthook"] || [j[@"kind"] isEqual:@"native"]))
			{
				InstallScriptHookPack(f, entries, j, display, done, problems);	// 2026-11-03: and a native mod (game batch 128)
				fclose(f);
				return;
			}
		}
	int found = 0, packs = 0, pack = 0;	// packs, pack: the notice's "2 of 15"
	for (const ZipEntry &e : entries)
	{
		NSString *entry = [NSString stringWithUTF8String:e.name.c_str()] ?: @"";
		packs += [entry.lastPathComponent.lowercaseString isEqualToString:@"dlc.rpf"] && ![entry hasPrefix:@"__MACOSX/"];
	}
	for (const ZipEntry &e : entries)
	{
		NSString *entry = [NSString stringWithUTF8String:e.name.c_str()] ?: @"";
		if (![entry.lastPathComponent.lowercaseString isEqualToString:@"dlc.rpf"] || [entry hasPrefix:@"__MACOSX/"]) continue;
		found++;
		NSString *folder = entry.stringByDeletingLastPathComponent.lastPathComponent;
		NSString *step = [NSString stringWithFormat:@"%@ › %@", display, folder.length ? folder : entry];
		ImportProgressStep(packs > 1 ? [step stringByAppendingFormat:@" (%d of %d)", ++pack, packs] : step);
		NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
		if (!ZipExtract(f, e, tmp.fileSystemRepresentation))
		{
			[problems addObject:[NSString stringWithFormat:@"%@: %@ couldn't be unpacked (%@).", display, entry,
			                     (e.flags & 1) ? @"password" : (e.method != 0 && e.method != 8) ? @"a compression the app doesn't read" : @"space?"]];
			continue;
		}
		NSDictionary *info = ArchiveInfo(tmp);
		if (![info[@"pack"] boolValue])
		{
			[fm removeItemAtPath:tmp error:nil];
			[problems addObject:[info[@"encrypted"] boolValue]
			    ? [NSString stringWithFormat:@"%@: %@ is encrypted for the PC. Convert it on a computer: make_mod_rpf.py car.", display, entry]
			    : [NSString stringWithFormat:@"%@: %@ isn't an add-on pack (no setup2.xml).", display, entry]];
			continue;
		}
		NSString *suggested = GenericFolder(entry.stringByDeletingLastPathComponent.lastPathComponent) ? @"" : entry.stringByDeletingLastPathComponent.lastPathComponent;
		if (assembly && [entry.lowercaseString hasPrefix:@"content/"])	// <add source="X">...\dlcpacks\NAME\dlc.rpf</add>
		{
			NSString *src = [NSRegularExpression escapedPatternForString:[[entry substringFromIndex:8] stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]];
			NSString *pattern = [NSString stringWithFormat:@"source=\"%@\"[^>]*>[^<]*dlcpacks\\\\([^\\\\<]+)\\\\dlc\\.rpf", src];
			NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
			NSTextCheckingResult *m = [re firstMatchInString:assembly options:0 range:NSMakeRange(0, assembly.length)];
			if (m) suggested = [assembly substringWithRange:[m rangeAtIndex:1]];
		}
		// 2026-10-27: a mods release's pack (tools/make_mods_release.py) has make_mod_rpf.py's mod.json next to its dlc.rpf:
		// its title and a map pack's maps are kept
		NSString *json = [entry.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"mod.json"];
		for (const ZipEntry &j : entries)
			if (!strcasecmp(j.name.c_str(), json.UTF8String) && j.usize < (1u << 20))
				if (NSData *d = unpackAssembly(j))
				{
					NSDictionary *mod = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
					if (![mod isKindOfClass:NSDictionary.class]) continue;
					NSMutableDictionary *merged = [info mutableCopy];
					for (NSString *k in @[@"title", @"maps", @"level", @"startup", @"altLevels", @"gameconfig"])	// 2026-11-05: a level pack's too
						if (mod[k]) merged[k] = mod[k];
					info = merged;
				}
		NSMutableDictionary *withEntry = [info mutableCopy];	// 2026-10-27: PreparePack's lines name the pack in the download
		withEntry[@"entry"] = [NSString stringWithFormat:@"%@ › %@", display, entry];
		NSString *line = InstallPack(tmp, suggested.length ? suggested : (GenericFolder(display.stringByDeletingPathExtension) ? @"" : display.stringByDeletingPathExtension),
		                             withEntry, display, &problem);
		if (line) [done addObject:line];
		if (problem) { [problems addObject:problem]; problem = nil; }
	}
	for (const ZipEntry &e : entries)	// 2026-10-27: mods archives made for this game (a mods release's all-in-one zip)
	{
		NSString *entry = [NSString stringWithUTF8String:e.name.c_str()] ?: @"";
		NSString *file = entry.lastPathComponent.lowercaseString;
		if (![file hasSuffix:@".rpf"] || [file isEqualToString:@"dlc.rpf"] || [entry hasPrefix:@"__MACOSX/"]) continue;
		ImportProgressStep([NSString stringWithFormat:@"%@ › %@", display, entry.lastPathComponent]);
		NSString *tmp = [ModsDir() stringByAppendingPathComponent:[NSString stringWithFormat:@".import-%@.rpf", NSUUID.UUID.UUIDString]];
		NSString *title = ZipExtract(f, e, tmp.fileSystemRepresentation) ? ModsArchiveTitle(tmp) : nil;
		NSString *dst = ArchiveDestination([SafeModName(file.stringByDeletingPathExtension) stringByAppendingString:@".rpf"]);
		if (title)
		{
			[fm removeItemAtPath:dst error:nil];
			if ([fm moveItemAtPath:tmp toPath:dst error:nil])
			{
				found++;
				[done addObject:title.length ? [NSString stringWithFormat:@"%@: a replacement archive (%@)", title, dst.lastPathComponent]
				                             : [NSString stringWithFormat:@"%@: a replacement archive", dst.lastPathComponent]];
				continue;
			}
			[problems addObject:[NSString stringWithFormat:@"%@: %@ couldn't be installed (space?)", display, entry]];
		}
		[fm removeItemAtPath:tmp error:nil];
	}
	for (const ZipEntry &e : entries)	// 2026-11-04: a native mod's folder in a bundle (Community Mod Pack 5's speedometer)
	{
		NSString *entry = [NSString stringWithUTF8String:e.name.c_str()] ?: @"";
		if (![entry.lastPathComponent isEqualToString:@"mod.json"] || entry.pathComponents.count != 2 || [entry hasPrefix:@"__MACOSX/"] || e.usize >= (1u << 20)) continue;
		NSData *d = unpackAssembly(e);
		id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
		if (![j isKindOfClass:NSDictionary.class] || ![j[@"kind"] isEqual:@"native"]) continue;
		const std::string prefix = std::string(entry.stringByDeletingLastPathComponent.UTF8String) + "/";
		std::vector<ZipEntry> own;	// its folder's files, named from there
		for (const ZipEntry &x : entries)
			if (x.name.size() > prefix.size() && !x.name.compare(0, prefix.size(), prefix))
			{
				own.push_back(x);
				own.back().name = x.name.substr(prefix.size());
			}
		InstallScriptHookPack(f, own, j, display, done, problems);
		found++;
	}
	// 2026-11-05 (the user's list: "Vehicle replacement mods support (not just add ons)"): a car download with an add-on
	// pack and a Replace version (a folder named so, with the car's .yft/.ytd under the game's names) brings both; the
	// replacement comes switched off, as only one of the two is meant to be on
	if (found && depth == 0 && !assemblyData)
	{
		std::vector<ZipEntry> replace;
		for (const ZipEntry &e : entries)
		{
			std::string low = Lower(e.name);
			std::replace(low.begin(), low.end(), '\\', '/');
			const size_t slash = low.find_last_of('/');
			if (slash != std::string::npos && low.compare(0, 9, "__macosx/") && low.substr(0, slash).find("replace") != std::string::npos &&
			    !EndsWith(low, ".rpf"))
				replace.push_back(e);
		}
		if (!replace.empty())
		{
			NSMutableArray *quiet = [NSMutableArray array];	// what of it doesn't place isn't worth a line next to the add-on
			const NSUInteger before = done.count;
			ImportLooseFiles(f, replace, display, done, quiet, true);
			if (done.count > before)
				[done addObject:@"Both versions are in the list: the add-on is on, the replacement off. To have it replace the game's car "
				                 @"instead, switch the add-on off and the replacement on."];
		}
		// 2026-11-08 (the Jason Duval mod: its pack in "Part 1", player_zero.ymt and peds.ymt for the game's own archives in
		// "Part 2"): a character's metadata (.ymt) of the game's own beside a pack comes too, as a replacement that's on (the
		// pack's clothes are numbered by it); what of it doesn't place isn't worth a line next to the pack
		std::vector<ZipEntry> ymts;
		for (const ZipEntry &e : entries)
		{
			std::string low = Lower(e.name);
			std::replace(low.begin(), low.end(), '\\', '/');
			if (EndsWith(low, ".ymt") && low.compare(0, 9, "__macosx/") && low.find("replace") == std::string::npos &&
			    low.find("optional") == std::string::npos && low.find("dlc.rpf") == std::string::npos)
				ymts.push_back(e);
		}
		if (!ymts.empty())
		{
			NSMutableArray *quiet = [NSMutableArray array];
			ImportLooseFiles(f, ymts, display, done, quiet);
		}
	}
	// 2026-11-04: a ScriptHookV .NET mod's OpenIV package (the GTA VI-Inspired HUD): its scripts into the ScriptHook pack;
	// its files inside the game's archives (a start screen in update.rpf) as a replacement mod below, its add-on packs above
	bool oivScripts = false;
	if (assemblyData)
	{
		const int n = ImportOivScripts(f, entries, assemblyData, display, done, problems);
		if (n) found++;
		oivScripts = n > 0;
	}
	if (!download) download = [NSMutableDictionary dictionary];	// a download's main package, which its optional ones follow
	if (!found && depth == 0)	// a download that wraps the package: its .oiv / .zip files (not uninstallers), the main ones first
	{
		std::vector<const ZipEntry *> inner;
		for (const ZipEntry &e : entries)
		{
			NSString *entry = [NSString stringWithUTF8String:e.name.c_str()] ?: @"";
			NSString *ext2 = entry.pathExtension.lowercaseString;
			if (([ext2 isEqualToString:@"oiv"] || [ext2 isEqualToString:@"zip"]) && ![entry hasPrefix:@"__MACOSX/"] && ![entry.lowercaseString containsString:@"uninstall"])
				inner.push_back(&e);
		}
		std::stable_sort(inner.begin(), inner.end(), [](const ZipEntry *a, const ZipEntry *b) {
			return Lower(a->name).find("optional") == std::string::npos && Lower(b->name).find("optional") != std::string::npos;
		});
		uint64_t left = 0;	// the bar: what's left of this download's part goes to its packages by size
		for (const ZipEntry *e : inner) left += e->csize;
		for (const ZipEntry *e : inner)
		{
			NSString *entry = [NSString stringWithUTF8String:e->name.c_str()] ?: @"";
			found++;
			ImportPartScope part(0, left ? (double)e->csize / (double)left : 1);
			left -= e->csize;
			ImportProgressStep([NSString stringWithFormat:@"%@ › %@", display, entry.lastPathComponent]);
			NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:entry.pathExtension.lowercaseString]];
			bool unpacked;
			{
				ImportPartScope unpacking(e->csize, 0.5);	// half of its part while it's unpacked,
				unpacked = ZipExtract(f, *e, tmp.fileSystemRepresentation);
			}
			if (unpacked)
			{
				ImportPartScope reading(e->usize, 1);		// half while it's read
				ImportModFile(tmp, [NSString stringWithFormat:@"%@ › %@", display, entry.lastPathComponent], done, problems, depth + 1,
				              [entry.lowercaseString containsString:@"optional"], download);
			}
			else
				[problems addObject:[NSString stringWithFormat:@"%@: %@ couldn't be unpacked.", display, entry]];
			[fm removeItemAtPath:tmp error:nil];
		}
	}
	bool builds = false;	// an OIV that makes a new dlcpacks/<name>/dlc.rpf, setup2.xml and all, from loose files (OpenIV does
	if ([assembly.lowercaseString containsString:@">setup2.xml<"])	// that on the PC); not one that edits an online pack
	{
		NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<archive[^>]*>" options:NSRegularExpressionCaseInsensitive error:nil];
		for (NSTextCheckingResult *m in [re matchesInString:assembly options:0 range:NSMakeRange(0, assembly.length)])
		{
			NSString *tag = [assembly substringWithRange:m.range].lowercaseString;
			builds |= [tag containsString:@"dlcpacks"] && [tag containsString:@"dlc.rpf"] && [tag containsString:@"createifnotexist=\"true\""];
		}
	}
	// 2026-10-27 (game batch 93): a package that changes the game's own files becomes one mods archive; in a download
	// with no .oiv, the package folders in it (DriveV's Install/assembly.xml)
	if ((!found || oivScripts) && !builds && assemblyData)
		found += ImportReplacementOiv(f, entries, "", assemblyData, display, optional, download, done, problems, oivScripts);
	if (!found && depth == 0)
		for (const ZipEntry &e : entries)
		{
			const std::string low = Lower(e.name);
			if (low.size() <= 13 || low.compare(low.size() - 13, 13, "/assembly.xml") || low.find("uninstall") != std::string::npos || !low.compare(0, 9, "__macosx/"))
				continue;
			NSData *d = unpackAssembly(e);
			found += d && ImportReplacementOiv(f, entries, e.name.substr(0, e.name.size() - 12), d, display,
			                                   low.find("optional") != std::string::npos, download, done, problems);
		}
	if (!found && depth == 0)	// game batch 96: a translation (.oxt, .gxt2, a <language>_rel.rpf)
		found += ImportLanguageFiles(f, entries, display, done, problems);
	if (!found && depth == 0)	// 2026-10-27: add-on characters' loose files (game batch 95)
		found += ImportPedFiles(f, entries, display, done, problems);
	if (depth == 0)	// 2026-10-30: a Map Editor or Menyoo map (game batch 104), alone or in a bundle; before its .xml looks like a game file
		found += ImportPlacementFiles(f, entries, display, done, problems);
	if (!found && depth == 0)	// 2026-10-27: a map's .ymap files, loose game files (Realistic Pedestrians and Traffic)
	{
		found += ImportMapFiles(f, entries, display, done, problems);
		found += ImportLooseFiles(f, entries, display, done, problems);
	}
	bool scripts = false;	// Script Hook V plugins (.asi) and .NET scripts (.dll)
	for (const ZipEntry &e : entries)
	{
		const size_t n = e.name.size();
		scripts |= n > 4 && (!strcasecmp(e.name.c_str() + n - 4, ".asi") || !strcasecmp(e.name.c_str() + n - 4, ".dll"));
	}
	fclose(f);
	if (found) return;
	[problems addObject:builds ? [NSString stringWithFormat:@"%@ builds its pack from loose files. Convert it on a computer: make_mod_rpf.py car.", display]
	                  : scripts ? [NSString stringWithFormat:@"%@ is a script mod (Script Hook V, .asi / .dll): import it with IMPORT SCRIPT, on the ScriptHook pack's page.", display]
	                  : [NSString stringWithFormat:@"%@ has nothing the mods folder takes (no dlc.rpf, no OpenIV package).", display]];
}
// IMPORT MOD's work on the picked files (names: as the picker named them), on a thread of its own: the notice's bar
// follows it (ImportProgressNow). ImportProgressStart before that thread starts: the bar's first look, not the last import's.
static void ImportProgressStart(NSArray<NSString *> *names)
{
	s_importAt = 0;
	s_importTotal = 0;
	s_importFile = 1;
	s_importFiles = (int)names.count;
	ImportProgressStep(names.firstObject);
}
static void ImportModFiles(NSArray<NSString *> *paths, NSArray<NSString *> *names, NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	std::vector<uint64_t> sizes;
	uint64_t total = 0, before = 0;
	for (NSString *p in paths)
	{
		sizes.push_back([[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil] fileSize]);
		total += sizes.back();
	}
	s_importAt = 0;
	s_importTotal = total;
	s_importFiles = (int)paths.count;
	for (NSUInteger i = 0; i < paths.count; i++)
		@autoreleasepool
		{
			s_importFile = (int)i + 1;
			ImportProgressStep(names[i]);
			const double n = paths.count;	// each file's share of the bar: by size
			s_importParts.assign(1, {total ? before / (double)total : i / n, total ? sizes[i] / (double)total : 1 / n, sizes[i], 0});
			ImportModFile(paths[i], names[i], done, problems);
			ImportProgressTo(s_importParts[0].from + s_importParts[0].span);
			s_importParts.clear();
			before += sizes[i];
		}
}
// What an import cut short left in the mods folder (2026-10-28: the app quit or was closed meanwhile): its .import-*
// pieces, which the game and the list skip; ten minutes old at least, so never what an import is writing now
static void RemoveImportLeftovers()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	for (NSString *n in [fm contentsOfDirectoryAtPath:ModsDir() error:nil])
	{
		if (![n hasPrefix:@".import-"]) continue;
		NSString *p = [ModsDir() stringByAppendingPathComponent:n];
		NSDate *changed = [fm attributesOfItemAtPath:p error:nil].fileModificationDate;
		if (changed && changed.timeIntervalSinceNow < -600) [fm removeItemAtPath:p error:nil];
	}
}

// The mods folder: replacement archives (name.rpf) and add-on packs (name/dlc.rpf, with mod.json's title and vehicles)
static NSArray<NSDictionary *> *InstalledMods()
{
	NSMutableArray *out = [NSMutableArray array];
	NSFileManager *fm = NSFileManager.defaultManager;
	for (NSString *n in [[fm contentsOfDirectoryAtPath:ModsDir() error:nil] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)])
	{
		if ([n hasPrefix:@".import-"]) continue;
		NSString *p = [ModsDir() stringByAppendingPathComponent:n];
		const bool on = ![n hasPrefix:@"_"] && ![n hasPrefix:@"."];
		BOOL dir = NO;
		[fm fileExistsAtPath:p isDirectory:&dir];
		if (dir)
		{
			NSString *rpf = [p stringByAppendingPathComponent:@"dlc.rpf"];
			NSDictionary *a = [fm attributesOfItemAtPath:rpf error:nil];
			NSString *xml = [p stringByAppendingPathComponent:@"placements.xml"];
			NSDictionary *pj = a ? nil : ReadModJson(p);
			if ([pj[@"kind"] isEqual:@"scripthook"])	// 2026-11-03: the ScriptHook pack (game batch 123, modhost.mm)
			{
				unsigned long long bytes = 0;
				NSDirectoryEnumerator *en = [fm enumeratorAtPath:p];
				for (NSString *f in en) if ([en.fileAttributes.fileType isEqual:NSFileTypeRegular]) bytes += en.fileAttributes.fileSize;
				[out addObject:@{@"name": n, @"kind": @"scripthook", @"bytes": @(bytes), @"on": @(on),
				                 @"title": [pj[@"title"] length] ? pj[@"title"] : @"ScriptHook", @"json": pj}];
				continue;
			}
			if ([pj[@"kind"] isEqual:@"native"])	// 2026-11-03: a feature of the game's own a mod switches on (game batch 128: the speedometer)
			{
				unsigned long long bytes = 0;
				NSDirectoryEnumerator *en = [fm enumeratorAtPath:p];
				for (NSString *f in en) if ([en.fileAttributes.fileType isEqual:NSFileTypeRegular]) bytes += en.fileAttributes.fileSize;
				[out addObject:@{@"name": n, @"kind": @"native", @"bytes": @(bytes), @"on": @(on),
				                 @"title": [pj[@"title"] length] ? pj[@"title"] : (on ? n : [n substringFromIndex:1]), @"json": pj}];
				continue;
			}
			if (!a && [fm fileExistsAtPath:xml])	// 2026-10-30: a map's placements (game batch 104)
			{
				NSDictionary *j = ReadModJson(p) ?: @{};
				[out addObject:@{@"name": n, @"kind": @"placements", @"bytes": [fm attributesOfItemAtPath:xml error:nil][NSFileSize] ?: @0, @"on": @(on),
				                 @"title": [j[@"title"] length] ? j[@"title"] : (on ? n : [n substringFromIndex:1]),
				                 @"placements": [j[@"placements"] isKindOfClass:NSDictionary.class] ? j[@"placements"] : @{}, @"json": j}];
				continue;
			}
			if (!a) continue;
			NSDictionary *j = ReadModJson(p) ?: ArchiveInfo(rpf) ?: @{};
			id maps = j[@"maps"];	// a map pack's: make_mod_rpf.py map's per-.ymap details, IMPORT MOD's count
			const bool levelPack = [j[@"kind"] isEqual:@"level"];	// 2026-11-05 (game batch 134): make_universal_rpf_test_pack.py's
			[out addObject:@{@"name": n, @"kind": levelPack ? @"level" : @"addon", @"bytes": a[NSFileSize] ?: @0, @"on": @(on),
			                 @"title": [j[@"title"] length] ? j[@"title"] : (on ? n : [n substringFromIndex:1]), @"vehicles": j[@"vehicles"] ?: @[],
			                 @"peds": j[@"peds"] ?: @[], @"device": j[@"device"] ?: @"", @"etc": j[@"etc"] ?: @NO, @"clothes": j[@"clothes"] ?: @[],
			                 @"level": [j[@"level"] length] ? j[@"level"] : @"",
			                 @"maps": @([maps isKindOfClass:NSDictionary.class] ? (int)[maps count] : [maps respondsToSelector:@selector(intValue)] ? [maps intValue] : 0),
			                 @"json": j}];
			continue;
		}
		if (![n.pathExtension.lowercaseString isEqualToString:@"rpf"]) continue;
		NSDictionary *a = [fm attributesOfItemAtPath:p error:nil];
		NSDictionary *j = nil;	// 2026-10-27: the mod.json import-oiv (the tool's or IMPORT MOD's) puts at its root
		if (FILE *f = fopen(p.fileSystemRepresentation, "rb"))
		{
			std::map<std::string, RpfFile> files;
			const auto it = RpfFiles(f, files, nullptr) ? files.find("mod.json") : files.end();
			NSData *d = it != files.end() ? RpfRead(f, it->second) : nil;
			id o = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
			j = [o isKindOfClass:NSDictionary.class] ? o : nil;
			fclose(f);
		}
		[out addObject:@{@"name": n, @"kind": @"replace", @"bytes": a[NSFileSize] ?: @0, @"on": @(on), @"files": j[@"files"] ?: @0,
		                 @"language": [j[@"kind"] isEqual:@"language"] && [j[@"language"] isKindOfClass:NSString.class] ? j[@"language"] : @"",
		                 @"title": [j[@"title"] length] ? j[@"title"] : (on ? n : [n substringFromIndex:1]).stringByDeletingPathExtension, @"json": j ?: @{}}];
	}
	[out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"title"] localizedCaseInsensitiveCompare:b[@"title"]]; }];
	return out;	// by title: a switch doesn't move its row
}
// 2026-11-03: an add-on Mods button that is a switch ("AUTO HEAT: ON" / "AUTO HEAT: OFF"): its name, nil for a button
static NSString *AddonSwitchTitle(NSString *label)
{
	for (NSString *end in @[@": ON", @": OFF"])
		if ([label hasSuffix:end] && label.length > end.length) return [label substringToIndex:label.length - end.length];
	return nil;
}
// A mod of InstalledMods() in a line, as the MODS tab's row shows it: its size and what it holds
static NSString *ModSummary(NSDictionary *mod)
{
	const bool addon = [mod[@"kind"] isEqualToString:@"addon"], on = [mod[@"on"] boolValue];
	const int maps = [mod[@"maps"] intValue];
	NSMutableArray *models = [NSMutableArray array], *people = [NSMutableArray array];	// its cars, its characters (game batch 95)
	for (NSDictionary *v in mod[@"vehicles"]) if ([v isKindOfClass:NSDictionary.class] && v[@"model"]) [models addObject:v[@"model"]];
	for (NSDictionary *p in mod[@"peds"]) if ([p isKindOfClass:NSDictionary.class] && p[@"model"]) [people addObject:p[@"model"]];
	NSString *language = mod[@"language"];	// game batch 96: a translation
	NSArray *clothes = [mod[@"clothes"] isKindOfClass:NSArray.class] ? mod[@"clothes"] : @[];	// 2026-10-30: a pack of clothes
	NSDictionary *placed = [mod[@"placements"] isKindOfClass:NSDictionary.class] ? mod[@"placements"] : nil;	// 2026-10-30
	const unsigned long long bytes = [mod[@"bytes"] unsignedLongLongValue];
	NSString *size = bytes < (1 << 20) ? [NSString stringWithFormat:@"%llu KB", (bytes + 1023) >> 10] : ByteText(bytes);
	const int files = [mod[@"files"] intValue];
	NSString *what = files ? [NSString stringWithFormat:@"replaces %d of the game's files", files] : @"loads over update.rpf";
	NSDictionary *modJson = [mod[@"json"] isKindOfClass:NSDictionary.class] ? mod[@"json"] : @{};
	NSArray *cars = [modJson[@"replacesVehicles"] isKindOfClass:NSArray.class] ? modJson[@"replacesVehicles"] : @[];	// 2026-11-05
	if (cars.count) what = [NSString stringWithFormat:@"replaces the game's %@", [cars componentsJoinedByString:@", "]];
	if (language.length)
		what = [NSString stringWithFormat:@"translation of the %@ text: %d file%@", [language isEqualToString:@"american"] ? @"English" : language.capitalizedString,
		        files, files == 1 ? @"" : @"s"];
	if (addon)
		what = maps ? [NSString stringWithFormat:@"map pack: %d map file%@", maps, maps == 1 ? @"" : @"s"]
		     : models.count ? [NSString stringWithFormat:@"add-on: %@", [[models arrayByAddingObjectsFromArray:people] componentsJoinedByString:@", "]]
		     : people.count ? [NSString stringWithFormat:@"character%@: %@", people.count == 1 ? @"" : @"s", [people componentsJoinedByString:@", "]]
		     : clothes.count ? [NSString stringWithFormat:@"clothes for %@", [clothes componentsJoinedByString:@", "]]
		     : @"add-on pack";
	if ([mod[@"kind"] isEqualToString:@"level"])	// 2026-11-05 (game batch 134): the map the game boots into (its level)
		what = [NSString stringWithFormat:@"level: the game boots into the %@ map", [mod[@"level"] length] ? mod[@"level"] : mod[@"name"]];
	if (placed)
		what = [NSString stringWithFormat:@"map placements: %@ props, %@ people, %@ vehicles", placed[@"props"] ?: @0, placed[@"people"] ?: @0, placed[@"vehicles"] ?: @0];
	if ([mod[@"kind"] isEqualToString:@"native"])	// 2026-11-03 (game batch 128): the game's own, on or off at once
	{
		NSDictionary *j = [mod[@"json"] isKindOfClass:NSDictionary.class] ? mod[@"json"] : @{};
		what = [j[@"summary"] isKindOfClass:NSString.class] ? j[@"summary"] : @"built into the game";
	}
	if ([mod[@"kind"] isEqualToString:@"scripthook"])	// 2026-11-03: switched on or off, it applies at the next start
	{
		NSDictionary *j = [mod[@"json"] isKindOfClass:NSDictionary.class] ? mod[@"json"] : @{};
		what = [j[@"summary"] isKindOfClass:NSString.class] ? j[@"summary"] : @"ScriptHook: plugins (Menyoo), .NET script mods, MetalShade";
		const bool loaded = modhost_loaded();
		if (on != loaded) return [NSString stringWithFormat:@"%@ · %@", size, on ? @"on at the next start of the app" : @"off at the next start of the app"];
	}
	return [NSString stringWithFormat:@"%@ · %@", size, on ? what : @"off: the game skips it"];
}
// 2026-10-30: all there is to say about it, for the message a tap on its row opens (testers: "Some descriptions in the
// Mods tab are too long and get cut off"): the row's line, the download's own description and author (an OIV's), what
// it adds, what the import left out or changed and why
static NSString *ModDetails(NSDictionary *mod)
{
	NSDictionary *j = [mod[@"json"] isKindOfClass:NSDictionary.class] ? mod[@"json"] : @{};
	NSMutableArray<NSString *> *out = [NSMutableArray arrayWithObject:ModSummary(mod)];
	auto text = [&](NSString *key) -> NSString * { return [j[key] isKindOfClass:NSString.class] && [j[key] length] ? j[key] : nil; };
	auto list = [&](id items, NSString *field) {	// a list of strings, or of dictionaries' field
		NSMutableArray<NSString *> *l = [NSMutableArray array];
		if ([items isKindOfClass:NSArray.class])
			for (id i in items)
			{
				if ([i isKindOfClass:NSString.class]) [l addObject:i];
				else if (field && [i isKindOfClass:NSDictionary.class] && [i[field] isKindOfClass:NSString.class]) [l addObject:i[field]];
			}
		return l;
	};
	if (NSString *d = text(@"description")) [out addObject:d];
	NSString *author = text(@"author"), *version = text(@"version");
	if (author && version) [out addObject:[NSString stringWithFormat:@"By %@ · version %@", author, version]];
	else if (author) [out addObject:[NSString stringWithFormat:@"By %@", author]];
	else if (version) [out addObject:[NSString stringWithFormat:@"Version %@", version]];
	NSArray<NSString *> *cars = list(j[@"vehicles"], @"model"), *people = list(j[@"peds"], @"model"), *clothes = list(j[@"clothes"], nil);
	if (cars.count) [out addObject:[NSString stringWithFormat:@"Vehicles (%lu), to spawn by these names: %@", (unsigned long)cars.count, [cars componentsJoinedByString:@", "]]];
	if (people.count) [out addObject:[NSString stringWithFormat:@"Characters (%lu), in the trainer's Skins: %@", (unsigned long)people.count, [people componentsJoinedByString:@", "]]];
	if (clothes.count) [out addObject:[NSString stringWithFormat:@"Clothes for %@: the trainer's Player › Clothes", [clothes componentsJoinedByString:@", "]]];
	NSArray<NSString *> *changed = list(j[@"changed"], nil), *leftOut = list(j[@"leftOut"], nil), *warnings = list(j[@"warnings"], nil);
	auto bullets = [&](NSString *title, NSArray<NSString *> *items) {	// a title on its line, then a line an item
		[out addObject:[NSString stringWithFormat:@"%@\n• %@", title, [items componentsJoinedByString:@"\n• "]]];
	};
	if (changed.count) bullets(@"Changed to fit this game:", changed);
	if (leftOut.count) bullets(@"Left out:", leftOut);
	if (warnings.count) bullets(@"Notes:", warnings);
	if ([mod[@"kind"] isEqualToString:@"native"] && [j[@"settings"] isKindOfClass:NSDictionary.class] && [j[@"settings"] count])
	{	// 2026-11-03 (game batch 128): what can be set, and where (the game reads it again within 2 s)
		NSMutableArray<NSString *> *set = [NSMutableArray array];
		NSDictionary *settings = j[@"settings"];
		for (id k in [settings.allKeys sortedArrayUsingSelector:@selector(compare:)])
			[set addObject:[NSString stringWithFormat:@"%@: %@", k, [settings[k] isKindOfClass:NSNumber.class] && !strcmp([settings[k] objCType], @encode(char)) ?
			                ([settings[k] boolValue] ? @"on" : @"off") : settings[k]]];
		bullets([NSString stringWithFormat:@"Settings (mods/%@/mod.json; the game takes a change within seconds):", mod[@"name"]], set);
	}
	if (NSString *source = text(@"source")) [out addObject:[NSString stringWithFormat:@"Imported from %@", source]];
	[out addObject:[NSString stringWithFormat:@"In the mods folder as %@", mod[@"name"]]];
	return [out componentsJoinedByString:@"\n"];
}
// ---------------------------------------------------------------- Grand Theft Auto VI (2026-11-05, game batches 133, 133b)
// The launcher's third game (the user: "add a new section in the launcher, named Grand Theft Auto VI ... the installation of
// the mod pack wont be by mod import in gta 5, but rather by its own directory inside of gta v installation folder"; then "gta
// vi will use its own scripthook and those vihud scripts wont show up in the gta 5 scripts or mods at all", its own Settings and
// Data, no MODS). GTA V's game with a modpack the player brings, apart from GTA V's:
// - <data>/GTA VI: the mod downloads as they are (Files › GTA V › GTAV › GTA VI). INSTALL (Gta6Install) makes GTA VI/Installed:
//   mods/ (add-on packs, archives over update.rpf), scripthook/ (its own ScriptHook pack: GTA V's copied without its scripts, or
//   a pack zip from the folder; scripthook/scripts: the .oiv packages' scripts), installed.json; and takes the same mod out of
//   GTA V's mods (an earlier IMPORT MOD).
// - Its Settings and Data: Documents/Rockstar Games/GTA VI (settings.xml, profile, saves) and GTA VI/commandline.txt (game batch
//   133b reads those while GTA VI is played), seeded from GTA V's the first time; the launcher edits them while it shows GTA VI
//   (s_launcherGta6).
// - Play sets MACPORT_GTA6 = Installed: the game reads its mods/ alone (ExtraContent.cpp, batch 133b), the add-on its pack
//   (modhost.mm). GTA V's Play leaves it out.
static NSString *Gta6Dir() { return [GameDir() stringByAppendingPathComponent:@"GTA VI"]; }
static NSString *Gta6Root() { return [Gta6Dir() stringByAppendingPathComponent:@"Installed"]; }
static NSString *Gta6Pack() { return [Gta6Root() stringByAppendingPathComponent:@"scripthook"]; }
static NSString *Gta6Scripts() { return [Gta6Pack() stringByAppendingPathComponent:@"scripts"]; }
static NSString *Gta6RecordPath() { return [Gta6Root() stringByAppendingPathComponent:@"installed.json"]; }
static bool Gta6IsDownload(NSString *name)	// a kind INSTALL takes: IMPORT MOD's, and a .NET script mod's .dll as it is
{
	static NSSet<NSString *> *kinds = [NSSet setWithArray:@[@"oiv", @"zip", @"rar", @"7z", @"rpf", @"xml", @"dll"]];
	return [kinds containsObject:name.pathExtension.lowercaseString];
}
// The folder's downloads by name (name, path, bytes, date); its folders and other files, which INSTALL leaves, in `others`
static NSArray<NSDictionary *> *Gta6Downloads(NSMutableArray<NSString *> *others = nil)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableArray *out = [NSMutableArray array];
	for (NSString *n in [[fm contentsOfDirectoryAtPath:Gta6Dir() error:nil] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
	{
		if ([n hasPrefix:@"."] || [n isEqualToString:@"Installed"] || [n isEqualToString:@"commandline.txt"] || [n isEqualToString:@"map.xml"]) continue;	// its launch options; map.xml: the map's switch (batch 144)
		NSString *p = [Gta6Dir() stringByAppendingPathComponent:n];
		NSDictionary *a = [fm attributesOfItemAtPath:p error:nil];
		if (![a.fileType isEqual:NSFileTypeRegular] || !Gta6IsDownload(n)) { [others addObject:n]; continue; }
		[out addObject:@{@"name": n, @"path": p, @"bytes": @(a.fileSize), @"date": @((long long)a.fileModificationDate.timeIntervalSince1970)}];
	}
	return out;
}
static NSDictionary *Gta6Record()	// INSTALL's: when, which downloads, the scripts .oiv packages put in; nil: not installed
{
	NSData *d = [NSData dataWithContentsOfFile:Gta6RecordPath()];
	id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	return [j isKindOfClass:NSDictionary.class] ? j : nil;
}
// The downloads INSTALL would take are the ones it took (by name, size and date); a download it consumed (the map's
// zip, removed once its pack installed, game batch 134) counts as taken too
static bool Gta6RecordHas(NSArray *list, NSDictionary *d)
{
	for (id i in list)
	{
		NSDictionary *h = [i isKindOfClass:NSDictionary.class] ? i : @{};
		if ([d[@"name"] isEqual:h[@"name"]] && [d[@"bytes"] longLongValue] == [h[@"bytes"] longLongValue] &&
		    [d[@"date"] longLongValue] == [h[@"date"] longLongValue])
			return true;
	}
	return false;
}
static bool Gta6UpToDate(NSArray<NSDictionary *> *downloads, NSDictionary *record)
{
	NSArray *had = [record[@"downloads"] isKindOfClass:NSArray.class] ? record[@"downloads"] : nil;
	NSArray *used = [record[@"consumed"] isKindOfClass:NSArray.class] ? record[@"consumed"] : @[];	// 2026-11-05
	if (!had) return false;
	for (NSDictionary *d in downloads)
		if (![d isKindOfClass:NSDictionary.class] || !(Gta6RecordHas(had, d) || Gta6RecordHas(used, d)))
			return false;
	return true;
}
static NSSet<NSString *> *Gta6FilesUnder(NSString *dir)	// the regular files below dir, as paths from it
{
	NSMutableSet *out = [NSMutableSet set];
	NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtPath:dir];
	for (NSString *f in en)
		if ([en.fileAttributes.fileType isEqual:NSFileTypeRegular]) [out addObject:f];
	return out;
}
static bool Gta6SettingsFile(NSString *rel)
{
	NSString *e = rel.pathExtension.lowercaseString;
	return [e isEqualToString:@"ini"] || [e isEqualToString:@"settings"] || [e isEqualToString:@"cfg"];
}
static bool Gta6CodeFile(NSString *rel)	// never carried over: a download taken out of the folder must not come back
{
	NSString *e = rel.pathExtension.lowercaseString;
	return [@[@"dll", @"asi", @"exe", @"cs", @"vb", @"pdb"] containsObject:e] || [e isEqualToString:@"porting"] || [e isEqualToString:@"import-part"];
}
static NSString *Gta6ReadText(NSString *path);	// below
static bool Gta6WriteText(NSString *path, NSString *text);
// 2026-11-07 (the VI HUD 2.8.0 over 2.7.3: an update kept the player's whole 2.7.3 ViExtras.ini, so 2.8.0's new settings and
// new defaults, honor to 1000 among them, never came): a settings file's settings in order, their section and key as written
// (section "" before the first header: MiniMap.settings has none), the value, the line
struct Gta6IniEntry { NSString *section, *key, *value; NSUInteger line; };
static std::vector<Gta6IniEntry> Gta6IniEntries(NSArray<NSString *> *lines)
{
	std::vector<Gta6IniEntry> out;
	NSString *in = @"";
	for (NSUInteger i = 0; i < lines.count; i++)
	{
		NSString *t = [lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if ([t hasPrefix:@"["] && [t hasSuffix:@"]"]) { in = [t substringWithRange:NSMakeRange(1, t.length - 2)]; continue; }
		const NSRange eq = [t rangeOfString:@"="];
		if (eq.location == NSNotFound || !eq.location || [t hasPrefix:@";"] || [t hasPrefix:@"#"]) continue;
		out.push_back({in, [[t substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet],
		               [[t substringFromIndex:NSMaxRange(eq)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], i});
	}
	return out;
}
static NSString *Gta6IniKey(NSString *section, NSString *key) { return [NSString stringWithFormat:@"%@\n%@", section.lowercaseString, key.lowercaseString]; }
static NSDictionary<NSString *, NSString *> *Gta6IniValues(NSString *text)	// by Gta6IniKey, the first of each (as the mods read them)
{
	NSMutableDictionary *out = [NSMutableDictionary dictionary];
	if (text)
		for (const Gta6IniEntry &e : Gta6IniEntries([text componentsSeparatedByString:@"\n"]))
			if (!out[Gta6IniKey(e.section, e.key)]) out[Gta6IniKey(e.section, e.key)] = e.value;
	return out;
}
static bool Gta6SameValue(NSString *a, NSString *b) { return a && b && [a caseInsensitiveCompare:b] == NSOrderedSame; }
// This install's settings file (theirs: the download's own, with its comments, new settings and new defaults) with the player's
// values from the install before (mine), where they're the player's: a value counts as the player's unless it's the default the
// version before came with (before, by Gta6IniKey; a setting it doesn't name counts as the player's). Settings only the player's
// file has go at the end of their section, a new one at the end if this file hasn't got it. *taken: the player's values put in;
// *renewed: the version before's defaults that took this version's.
static NSString *Gta6MergeSettings(NSString *mine, NSString *theirs, NSDictionary<NSString *, NSString *> *before, int *taken, int *renewed)
{
	NSMutableArray<NSString *> *lines = [[theirs componentsSeparatedByString:@"\n"] mutableCopy];
	NSString *cr = [theirs containsString:@"\r\n"] ? @"\r" : @"";
	NSDictionary<NSString *, NSString *> *my = Gta6IniValues(mine);
	NSMutableSet<NSString *> *known = [NSMutableSet set];
	for (const Gta6IniEntry &e : Gta6IniEntries(lines))
	{
		NSString *k = Gta6IniKey(e.section, e.key);
		if ([known containsObject:k]) continue;
		[known addObject:k];
		NSString *v = my[k];
		if (!v || Gta6SameValue(v, e.value)) continue;
		if (Gta6SameValue(v, before[k])) { (*renewed)++; continue; }	// the version before's default: this version's
		NSString *raw = lines[e.line];
		NSUInteger at = NSMaxRange([raw rangeOfString:@"="]);
		while (at < raw.length && ([raw characterAtIndex:at] == ' ' || [raw characterAtIndex:at] == '\t')) at++;
		lines[e.line] = [NSString stringWithFormat:@"%@%@%@", [raw substringToIndex:at], v, [raw hasSuffix:@"\r"] ? @"\r" : @""];
		(*taken)++;
	}
	for (const Gta6IniEntry &e : Gta6IniEntries([mine componentsSeparatedByString:@"\n"]))
	{
		NSString *k = Gta6IniKey(e.section, e.key);
		if ([known containsObject:k]) continue;
		[known addObject:k];
		NSInteger header = e.section.length ? -1 : 0, last = -1;	// the section's header line and last setting line in theirs
		NSString *in = @"";
		for (NSUInteger i = 0; i < lines.count; i++)
		{
			NSString *t = [lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
			if ([t hasPrefix:@"["] && [t hasSuffix:@"]"])
			{
				in = [t substringWithRange:NSMakeRange(1, t.length - 2)];
				if (header < 0 && Gta6SameValue(in, e.section)) header = (NSInteger)i + 1;
				continue;
			}
			if (Gta6SameValue(in, e.section) && [t containsString:@"="] && ![t hasPrefix:@";"] && ![t hasPrefix:@"#"]) last = (NSInteger)i + 1;
		}
		NSString *line = [NSString stringWithFormat:@"%@ = %@%@", e.key, e.value, cr];
		if (last >= 0 || header >= 0)
			[lines insertObject:line atIndex:(NSUInteger)(last >= 0 ? last : header)];
		else	// a section this version hasn't got: at the end (before the last line break)
		{
			NSUInteger end = lines.count && ![lines.lastObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ? lines.count - 1 : lines.count;
			[lines insertObjects:@[cr, [NSString stringWithFormat:@"[%@]%@", e.section, cr], line] atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(end, 3)]];
		}
		(*taken)++;
	}
	return [lines componentsJoinedByString:@"\n"];
}
// The player's own files since, from `from` (the install before; or, the first time, GTA V's scripts folder, where an earlier
// IMPORT MOD put the same mod) into `to` (this install's scripts): settings files (.ini, .settings, .cfg) merged into the
// download's (Gta6MergeSettings: the player's values, this version's new settings and defaults; the version before's defaults
// from `defaults`, the install before's copies of its download's files at the same paths, else from the modpack's
// settingsBefore by file name), and what the mods made since (saves, logs) where this install has nothing, never code. From
// GTA V's only what's this install's own: its settings files' paths, and inside its folders. Returns the paths taken.
static NSSet<NSString *> *Gta6KeepPlayerFiles(NSString *from, NSString *to, bool fromGtaV, NSString *defaults = nil,
                                              NSDictionary<NSString *, NSDictionary *> *settingsBefore = nil, int *taken = nullptr, int *renewed = nullptr)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableDictionary<NSString *, NSString *> *mine = [NSMutableDictionary dictionary];	// by lower case: the path as written
	NSMutableSet<NSString *> *folders = [NSMutableSet set];
	for (NSString *f in Gta6FilesUnder(to))
	{
		mine[f.lowercaseString] = f;
		if (f.pathComponents.count > 1) [folders addObject:[f.pathComponents[0] lowercaseString]];
	}
	NSMutableSet<NSString *> *kept = [NSMutableSet set];
	int nTaken = 0, nRenewed = 0;
	for (NSString *f in Gta6FilesUnder(from))
	{
		NSString *same = mine[f.lowercaseString];
		const bool inFolder = f.pathComponents.count > 1 && [folders containsObject:[f.pathComponents[0] lowercaseString]];
		NSString *dst = nil;
		if (same && Gta6SettingsFile(f))
		{
			NSString *my = Gta6ReadText([from stringByAppendingPathComponent:f]), *theirs = Gta6ReadText([to stringByAppendingPathComponent:same]);
			if (my && theirs)
			{
				NSDictionary *before = defaults ? Gta6IniValues(Gta6ReadText([defaults stringByAppendingPathComponent:f])) : nil;
				if (!before.count) before = settingsBefore[f.lastPathComponent.lowercaseString];
				if (Gta6WriteText([to stringByAppendingPathComponent:same], Gta6MergeSettings(my, theirs, before, &nTaken, &nRenewed)))
					[kept addObject:same];
				continue;
			}
			dst = same;	// not readable as text: the player's as it is
		}
		else if (!same && !Gta6CodeFile(f) && (inFolder || (!fromGtaV && f.pathComponents.count == 1))) dst = f;
		if (!dst) continue;
		NSString *target = [to stringByAppendingPathComponent:dst];
		[fm createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		[fm removeItemAtPath:target error:nil];
		if ([fm copyItemAtPath:[from stringByAppendingPathComponent:f] toPath:target error:nil]) [kept addObject:dst];
	}
	if (taken) *taken += nTaken;
	if (renewed) *renewed += nRenewed;
	return kept;
}

// A mod's settings file, its bytes as they are (Latin-1 keeps each byte; most are ASCII), written back the same way
static NSString *Gta6ReadText(NSString *path)
{
	NSData *d = [NSData dataWithContentsOfFile:path];
	return d ? [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] : nil;
}
static bool Gta6WriteText(NSString *path, NSString *text)
{
	NSData *d = [text dataUsingEncoding:NSISOLatin1StringEncoding];
	return d && [d writeToFile:path atomically:YES];
}
// key's value in [section] (any section of that name; nil: a file without sections, as MiniMap.settings); nil if none
static NSString *Gta6IniGet(NSString *path, NSString *section, NSString *key)
{
	NSString *in = @"";
	for (NSString *raw in [Gta6ReadText(path) componentsSeparatedByString:@"\n"])
	{
		NSString *t = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if ([t hasPrefix:@"["] && [t hasSuffix:@"]"]) { in = [t substringWithRange:NSMakeRange(1, t.length - 2)]; continue; }
		if (section && [in caseInsensitiveCompare:section] != NSOrderedSame) continue;
		const NSRange eq = [t rangeOfString:@"="];
		if (eq.location == NSNotFound || [t hasPrefix:@";"] || [t hasPrefix:@"#"]) continue;
		NSString *k = [[t substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if ([k caseInsensitiveCompare:key] == NSOrderedSame)
			return [[t substringFromIndex:NSMaxRange(eq)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	}
	return nil;
}
// Sets it where it is (every line of it in such sections), else adds it to the first such section (or a new one at the end);
// the file's spacing round '=' and its line ends kept. True if the file changed.
static bool Gta6IniSet(NSString *path, NSString *section, NSString *key, NSString *value)
{
	NSString *text = Gta6ReadText(path);
	if (!text) return false;
	NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
	NSString *in = @"", *cr = [text containsString:@"\r\n"] ? @"\r" : @"";
	NSInteger header = -1;
	bool found = false, changed = false;
	for (NSUInteger i = 0; i < lines.count; i++)
	{
		NSString *raw = lines[i];
		NSString *t = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if ([t hasPrefix:@"["] && [t hasSuffix:@"]"])
		{
			in = [t substringWithRange:NSMakeRange(1, t.length - 2)];
			if (section && header < 0 && [in caseInsensitiveCompare:section] == NSOrderedSame) header = (NSInteger)i;
			continue;
		}
		if (section && [in caseInsensitiveCompare:section] != NSOrderedSame) continue;
		const NSRange eq = [raw rangeOfString:@"="];
		if (eq.location == NSNotFound || [t hasPrefix:@";"] || [t hasPrefix:@"#"]) continue;
		if ([[[raw substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] caseInsensitiveCompare:key] != NSOrderedSame)
			continue;
		found = true;
		NSString *now = [[raw substringFromIndex:NSMaxRange(eq)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if ([now isEqualToString:value]) continue;
		NSString *before = [raw substringToIndex:NSMaxRange(eq)];	// "Key =" as the file writes it
		lines[i] = [NSString stringWithFormat:@"%@%@%@%@", before, [before hasSuffix:@" ="] ? @" " : @"", value, [raw hasSuffix:@"\r"] ? @"\r" : @""];
		changed = true;
	}
	if (!found)
	{
		NSString *line = [NSString stringWithFormat:@"%@%@%@%@", key, section ? @" = " : @"=", value, cr];
		if (section && header >= 0) [lines insertObject:line atIndex:(NSUInteger)header + 1];
		else
		{
			if (section) [lines addObject:[NSString stringWithFormat:@"[%@]%@", section, cr]];
			[lines addObject:line];
		}
		changed = true;
	}
	return changed && Gta6WriteText(path, [lines componentsJoinedByString:@"\n"]);
}

// ---- the map (2026-11-05, game batch 134): a level pack among GTA VI's mods (tools/make_universal_rpf_test_pack.py) ----
// A level pack is a dlc.rpf that mounts a whole map and boots the game into it: -level (its level, from the
// altLevels.xml beside the dlc.rpf; game batch 134's leveldata.cpp takes -altLevelsXml with the file), -startupscript
// (the level's own main script: restarts, weather, the end of the loading screen) and -altGameConfig (the pack's
// gameconfig.xml with the map's bigger pools, also beside the dlc.rpf). All stock options; the launcher only writes
// them into GTA VI/commandline.txt, under its marker, and takes them out when there's no level pack switched on.
static NSString *Gta6LevelPackFolder(bool onlyOn)
{
	NSString *mods = [Gta6Root() stringByAppendingPathComponent:@"mods"];
	for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:mods error:nil] sortedArrayUsingSelector:@selector(compare:)])
	{
		if ([n hasPrefix:@"."]) continue;
		if (onlyOn && [n hasPrefix:@"_"]) continue;
		NSString *folder = [mods stringByAppendingPathComponent:n];
		if ([ReadModJson(folder)[@"kind"] isEqual:@"level"] &&
		    [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"dlc.rpf"]])
			return folder;
	}
	return nil;
}
static void Gta6UpdateLaunchOptions()
{
	NSString *path = [Gta6Dir() stringByAppendingPathComponent:@"commandline.txt"];
	if (![NSFileManager.defaultManager fileExistsAtPath:Gta6Root()])
		return;	// nothing installed: Gta6SeedSettings brings the file the first time
	NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
	// The map's options are one line under the launcher's marker, written as rage reads them: -name=value, or -name
	// with the value apart in quotes (sysParam quits on -name="..."; a path with a space has to be its own token).
	// The whole line goes and comes back, so a value never leaves half of itself behind.
	NSString *folder = Gta6LevelPackFolder(true);
	NSMutableArray *lines = [NSMutableArray array];
	for (NSString *raw in [text componentsSeparatedByString:@"\n"])
	{
		bool drop = false, anyOption = false, orphanValue = false;
		for (NSString *t in [raw componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
		{
			if (!t.length) continue;
			NSString *low = t.lowercaseString;	// a line holding one of the map's options (the launcher's own, or by hand)
			for (NSString *o in @[@"-level", @"-altlevelsxml", @"-altgameconfig", @"-startupscript"])
				if ([low isEqualToString:o] || [low hasPrefix:[o stringByAppendingString:@"="]]) { drop = true; break; }
			if ([t hasPrefix:@"-"]) anyOption = true;
			if ([t hasSuffix:@"\""]) orphanValue = true;
			if (drop) break;
		}
		// also what the old writer's token-by-token take-out left of its quoted paths: a line of value halves, with
		// no option in it (a comment has # or ; first, a real line an option)
		if (!drop && orphanValue && !anyOption && ![raw hasPrefix:@"#"] && ![raw hasPrefix:@";"]) drop = true;
		if (!drop) [lines addObject:raw];
	}
	if (folder)
	{
		NSDictionary *j = ReadModJson(folder) ?: @{};
		NSString *level = [j[@"level"] length] ? j[@"level"] : folder.lastPathComponent;
		NSString *startup = [j[@"startup"] length] ? j[@"startup"] : [level stringByAppendingString:@"_main"];
		// paths as the game sees them, from its working folder (the data folder), in quotes: GTA VI has a space
		NSString *rel = [@"GTA VI/Installed/mods/" stringByAppendingPathComponent:folder.lastPathComponent];
		NSFileManager *fm = NSFileManager.defaultManager;
		// the pack's altLevels.xml and gameconfig.xml beside the dlc.rpf, out of the archive when missing: without
		// the level list -level lands on the stock list's entry of that name, whose files the game doesn't have (2026-11-05:
		// the first packs kept the mixed case inside the archive, so the install never took the level list out)
		for (NSArray *pair in @[@[@"altLevels.xml", @"altLevels.xml"], @[@"gameconfig.xml", @"gameconfig.xml"]])
		{
			if ([fm fileExistsAtPath:[folder stringByAppendingPathComponent:pair[0]]]) continue;
			NSString *rpf = [folder stringByAppendingPathComponent:@"dlc.rpf"];
			if (FILE *f = fopen(rpf.fileSystemRepresentation, "rb"))
			{
				std::map<std::string, RpfFile> files;
				if (RpfFiles(f, files, nullptr))
					if (const RpfFile *e = RpfFind(files, pair[1]))
						if (NSData *d = RpfRead(f, *e))
							[d writeToFile:[folder stringByAppendingPathComponent:pair[0]] atomically:YES];
				fclose(f);
			}
		}
		NSMutableArray *opts = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"-level=%@", level]];
		if ([fm fileExistsAtPath:[folder stringByAppendingPathComponent:@"altLevels.xml"]])
			[opts addObject:[NSString stringWithFormat:@"-altLevelsXml \"%@/altLevels.xml\"", rel]];
		if ([fm fileExistsAtPath:[folder stringByAppendingPathComponent:@"gameconfig.xml"]])
			[opts addObject:[NSString stringWithFormat:@"-altGameConfig \"%@/gameconfig.xml\"", rel]];
		[opts addObject:[NSString stringWithFormat:@"-startupscript=%@", startup]];
		NSUInteger at = [lines indexOfObject:kCmdMarker];
		if (at == NSNotFound)
		{
			if (lines.count && [(NSString *)lines.lastObject length]) [lines addObject:@""];
			[lines addObject:kCmdMarker];
			at = lines.count - 1;
		}
		[lines insertObject:[opts componentsJoinedByString:@" "] atIndex:at + 1];
	}
	NSString *now = [lines componentsJoinedByString:@"\n"];
	if (![now isEqualToString:text] && WriteText(path, now))
		fprintf(stderr, "[launcher] GTA VI: launch options %s%s\n", folder ? "for the map written (" : "without a map taken out",
		        folder ? [[folder.lastPathComponent stringByAppendingString:@")"] UTF8String] : "");
}
// 2026-11-06 (game batch 141; inside game batch 134's map code, so a release has neither): the user, after playing 140:
// "no gta florida map for now, change it back to gta 5 map but keep the freemode/"online" stuff". GTA VI's beta plays on
// GTA V's map: a level pack switched on in GTA VI's install is switched off once, the mods' way (a "_" before its folder's
// name: no -level options, nothing mounted, kept on the phone). The marker in GTA VI's folder leaves it alone after that,
// so renamed back it's on again.
// 2026-11-07 (game batch 144, in game batch 134's map code): the map's switch, GTA VI/map.xml. The user: "add a config
// (xml or something, where i can just enable true/false for the use of the imported map) if it is located in the mods
// folder". One line in a file the player reaches in Files (in GTA VI, where the map's zip goes), instead of renaming the
// pack's folder by hand:
//   <map useImportedMap="true"/>   the level pack in Installed/mods plays as the map (its folder named back in, options on)
//   <map useImportedMap="false"/>  GTA V's map: the pack's folder named out (mods/_<name>, the mods' own off), options off
// The pack stays installed either way (a re-INSTALL over it replaces its dlc.rpf: the ETC- and zstd-converted pack
// of 2026-11-06 installs as the PC-format one did). No file, or one that doesn't parse: the folder's name decides,
// as before. Seeded by Gta6SeedSettings so it's there to edit; applied when GTA VI is played and after INSTALL, before
// the launch options are written.
// 2026-11-07: these are the universal map loader now (Gta6MapConfigPath / Gta6MapConfig / Gta6SeedMapConfig /
// Gta6ApplyMapConfig / Gta6MapOffOnce renamed to UniversalMapLoader*): it takes any RPF pack that gets imported, not a
// GTA VI one only.
static NSString *UniversalMapLoaderConfigPath() { return [Gta6Dir() stringByAppendingPathComponent:@"map.xml"]; }
static NSNumber *UniversalMapLoaderConfig()	// useImportedMap; nil: no map.xml, or nothing that parses in it
{
	XmlEl root;
	if (!XmlParse([NSData dataWithContentsOfFile:UniversalMapLoaderConfigPath()], root))
		return nil;
	for (const auto &a : root.attrs)
	{
		if (strcasecmp(a.first.c_str(), "useImportedMap")) continue;
		const std::string v = Lower(Trim(a.second));
		if (!v.empty() && (v == "true" || v == "1" || v == "yes")) return @YES;
		if (!v.empty() && (v == "false" || v == "0" || v == "no")) return @NO;
	}
	return nil;
}
static bool UniversalMapLoaderSeedConfig()	// the file with the map on, the first time (counted by no settings message: it's not GTA V's)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	if ([fm fileExistsAtPath:UniversalMapLoaderConfigPath()])
		return false;
	static NSString *const kMapXml =
		@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		"<!-- Grand Theft Auto VI's map, from the imported map pack in Installed/mods. true: GTA VI plays on it;\n"
		"     false: on GTA V's map, the pack stays installed. The game takes a change at its next start. -->\n"
		"<map useImportedMap=\"true\" />\n";
	if (!Gta6WriteText(UniversalMapLoaderConfigPath(), kMapXml))
		return false;
	fprintf(stderr, "[launcher] GTA VI: map.xml written (useImportedMap true)\n");
	return true;
}
static void UniversalMapLoaderApplyConfig()	// the pack's folder named to what map.xml says (as UniversalMapLoaderOffOnce did by hand)
{
	NSNumber *on = UniversalMapLoaderConfig();
	if (!on) return;	// no say: the folder's name decides
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *mods = [Gta6Root() stringByAppendingPathComponent:@"mods"];
	for (NSString *n in [[fm contentsOfDirectoryAtPath:mods error:nil] sortedArrayUsingSelector:@selector(compare:)])
	{
		if ([n hasPrefix:@"."]) continue;
		NSString *folder = [mods stringByAppendingPathComponent:n];
		if (![ReadModJson(folder)[@"kind"] isEqual:@"level"] ||
		    ![fm fileExistsAtPath:[folder stringByAppendingPathComponent:@"dlc.rpf"]])
			continue;
		NSString *to = nil;	// the name it takes: with the '_' out (on) or in (off)
		if ([on boolValue] && [n hasPrefix:@"_"] && n.length > 1)
			to = [folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:[n substringFromIndex:1]];
		else if (![on boolValue] && ![n hasPrefix:@"_"])
			to = [folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@"_" stringByAppendingString:n]];
		if (!to || [fm fileExistsAtPath:to])
			continue;	// already as map.xml says, or the other name is taken: leave it
		NSError *err = nil;
		if ([fm moveItemAtPath:folder toPath:to error:&err])
			fprintf(stderr, "[launcher] GTA VI: map.xml useImportedMap %s: the %s map's folder is %s now\n",
			        [on boolValue] ? "true" : "false", n.UTF8String, to.lastPathComponent.UTF8String);
		else
			fprintf(stderr, "[launcher] GTA VI: map.xml useImportedMap %s: the %s map couldn't be moved: %s\n",
			        [on boolValue] ? "true" : "false", n.UTF8String, err.localizedDescription.UTF8String);
	}
}

static void UniversalMapLoaderOffOnce()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *marker = [Gta6Dir() stringByAppendingPathComponent:@".macport-beta-gta5-map"];
	if ([fm fileExistsAtPath:UniversalMapLoaderConfigPath()]) return;	// batch 144: map.xml owns the choice, not this one-time off
	if ([fm fileExistsAtPath:marker] || ![fm fileExistsAtPath:Gta6Root()])
		return;
	while (NSString *folder = Gta6LevelPackFolder(true))
	{
		NSString *off = [folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@"_" stringByAppendingString:folder.lastPathComponent]];
		NSError *err = nil;
		if ([fm fileExistsAtPath:off] || ![fm moveItemAtPath:folder toPath:off error:&err])
		{
			fprintf(stderr, "[launcher] GTA VI: the %s map couldn't be switched off: %s\n", folder.lastPathComponent.UTF8String,
			        err ? err.localizedDescription.UTF8String : "a switched-off copy is there already");
			return;	// no marker: the next Play tries again
		}
		fprintf(stderr, "[launcher] GTA VI: the %s map switched off (mods/%s): the beta plays on GTA V's map\n", folder.lastPathComponent.UTF8String,
		        off.lastPathComponent.UTF8String);
	}
	[[NSData data] writeToFile:marker atomically:YES];
}

// The GTA VI page's Settings: switches for what costs the most on a phone or what players asked about, in the installed
// mod's own files (the GTA VI-Inspired HUD's GTA6Hud.ini and MiniMap.settings), read when GTA VI starts
static NSArray<NSDictionary *> *Gta6Options()
{
	return @[
		@{@"title": @"Minimap 3D buildings", @"symbol": @"building.2.fill", @"file": @"MiniMap.settings", @"keys": @[@"Buildings3D"], @"on": @"1", @"off": @"0",
		  @"detail": @"The city in 3D on the minimap, its most expensive part. Off, the map keeps up far better."},
		@{@"title": @"Minimap lane lines and haze", @"symbol": @"road.lanes", @"file": @"MiniMap.settings", @"keys": @[@"Lanes", @"Haze"], @"on": @"1", @"off": @"0",
		  @"detail": @"Lines on the roads and the map paling toward the horizon: the next biggest cost."},
		@{@"title": @"RDR2-style movement", @"symbol": @"figure.walk", @"file": @"GTA6Hud.ini", @"section": @"RdrMovement", @"keys": @[@"Enabled"], @"on": @"True", @"off": @"False",
		  @"detail": @"Turning and stopping with weight, as in Red Dead Redemption 2: the character keeps going a moment after you let go."},
		@{@"title": @"Weapon wheel vignette", @"symbol": @"circle.dashed", @"file": @"GTA6Hud.ini", @"section": @"Wheel", @"keys": @[@"VignetteEnabled"], @"on": @"True", @"off": @"False",
		  @"detail": @"The dark edge round the weapon wheel. On a wide phone screen it stops at a 16:9 band."},
		@{@"title": @"Xbox button prompts", @"symbol": @"gamecontroller.fill", @"file": @"GTA6Hud.ini", @"section": @"Controller", @"keys": @[@"Style"], @"on": @"Xbox", @"off": @"PlayStation",
		  @"detail": @"The HUD's prompts as the touch buttons and Xbox pads show them (A, B, LT, RT). Off: PlayStation's."},
	];
}
static int Gta6OptionState(NSDictionary *o)	// 1 on, 0 off, -1 not installed (or the mod has no such setting)
{
	NSString *v = Gta6IniGet([Gta6Scripts() stringByAppendingPathComponent:o[@"file"]], o[@"section"], [o[@"keys"] firstObject]);
	return !v ? -1 : [v caseInsensitiveCompare:o[@"on"]] == NSOrderedSame ? 1 : 0;
}
static void Gta6OptionSet(NSDictionary *o, bool on)
{
	for (NSString *k in o[@"keys"])
		Gta6IniSet([Gta6Scripts() stringByAppendingPathComponent:o[@"file"]], o[@"section"], k, on ? o[@"on"] : o[@"off"]);
}

// A touch device's tuning, where this install's settings files are the download's own (as the user's phone has it,
// 2026-11-04/05): the minimap without 3D buildings, lane lines and haze, and closer; no RDR2-style movement; no vignette round
// the weapon wheel; Xbox prompts, as the touch buttons show them
static NSString *Gta6Tune(NSString *scripts, NSSet<NSString *> *kept)
{
#if TARGET_OS_IPHONE
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *hud = [scripts stringByAppendingPathComponent:@"GTA6Hud.ini"], *map = [scripts stringByAppendingPathComponent:@"MiniMap.settings"];
	int n = 0;
	if (![kept containsObject:@"MiniMap.settings"] && [fm fileExistsAtPath:map])
		for (NSArray *kv in @[@[@"Buildings3D", @"0"], @[@"Lanes", @"0"], @[@"Haze", @"0"], @[@"Zoom", @"10"]]) n += Gta6IniSet(map, nil, kv[0], kv[1]);
	if (![kept containsObject:@"GTA6Hud.ini"] && [fm fileExistsAtPath:hud])
		for (NSArray *skv in @[@[@"Wheel", @"VignetteEnabled", @"False"], @[@"RdrMovement", @"Enabled", @"False"], @[@"Controller", @"Style", @"Xbox"]])
			n += Gta6IniSet(hud, skv[0], skv[1], skv[2]);
	return n ? [NSString stringWithFormat:@"Set up for a touch screen: %d settings (a lighter minimap, no RDR2-style movement, Xbox prompts; the page's Settings card)", n] : nil;
#else
	(void)scripts; (void)kept;
	return nil;
#endif
}

// GTA VI's own ScriptHook pack from GTA V's: everything but GTA V's scripts, its logs and its state (errors, the scripts it
// switched off): the runtime, its settings, Menyoo's data. A pack zip among GTA VI's downloads goes over it (InstallScriptHookPack).
static int Gta6CopyPack(NSString *from, NSString *to)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	int n = 0;
	for (NSString *rel in Gta6FilesUnder(from))
	{
		NSString *last = rel.lastPathComponent.lowercaseString;
		if ([rel.pathComponents.firstObject isEqualToString:@"scripts"] || [rel.pathComponents.firstObject isEqualToString:@"menyooStuff"] ||
		    [last hasSuffix:@".log"] ||	// 2026-11-07: no Menyoo in GTA VI
		    [@[@"errors.txt", @"disabled-scripts.txt", @"last-moments.txt"] containsObject:last])
			continue;
		NSString *dst = [to stringByAppendingPathComponent:rel];
		[fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		[fm removeItemAtPath:dst error:nil];
		n += [fm copyItemAtPath:[from stringByAppendingPathComponent:rel] toPath:dst error:nil];
	}
	return n;
}
// GTA VI's own Settings and Data the first time: GTA V's settings.xml, profile and launcher settings, and its launch options, as a
// start (the game's own defaults would be too much for a phone); its saves start empty (its Data page copies GTA V's on request)
static int Gta6SeedSettings()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *userV = [DocsDir() stringByAppendingPathComponent:@"Rockstar Games/GTA V"], *user6 = [DocsDir() stringByAppendingPathComponent:@"Rockstar Games/GTA VI"];
	[fm createDirectoryAtPath:user6 withIntermediateDirectories:YES attributes:nil error:nil];
	[fm createDirectoryAtPath:Gta6Dir() withIntermediateDirectories:YES attributes:nil error:nil];
	int n = 0;
	for (NSString *f in @[@"settings.xml", @"pc_settings.bin", @"macport.ini"])
	{
		NSString *dst = [user6 stringByAppendingPathComponent:f];
		if (![fm fileExistsAtPath:dst] && [fm copyItemAtPath:[userV stringByAppendingPathComponent:f] toPath:dst error:nil]) n++;
	}
	NSString *cmd6 = [Gta6Dir() stringByAppendingPathComponent:@"commandline.txt"];
	if (![fm fileExistsAtPath:cmd6] && [fm copyItemAtPath:[GameDir() stringByAppendingPathComponent:@"commandline.txt"] toPath:cmd6 error:nil]) n++;
	UniversalMapLoaderSeedConfig();	// 2026-11-07 (game batch 144): the map's switch, there to edit (not counted: not from GTA V)
	return n;
}

static void Gta6CleanGtaV(NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems);	// below
// A GTA VI modpack (2026-11-06, the user: "the installation files for gta vi release - make it a lot simpler - one zip that has the
// hud mod, the scripthook and everything it needs"): a .zip with gta6-modpack.json at its root and the downloads themselves beside it
// (the VI HUD's .oiv, GTAV-ScriptHook-Pack.zip for iPhone and iPad, GTAV-ScriptHook-Pack-Mac.zip for the Mac, any other download kind).
// INSTALL takes it as those downloads, unpacked into `work` (GTA VI/.modpack-<uuid>, gone after the install): this platform's
// ScriptHook pack only, files at its root only (a README, the manifest: left). Other zips pass as they are.
static bool Gta6IsModpack(NSString *path)
{
	FILE *f = fopen(path.fileSystemRepresentation, "rb");
	if (!f) return false;
	std::vector<ZipEntry> entries;
	bool modpack = false;
	if (ZipEntries(f, entries))
		for (const ZipEntry &e : entries) modpack |= !strcasecmp(e.name.c_str(), "gta6-modpack.json");
	fclose(f);
	return modpack;
}
// settingsBefore (2026-11-07): the manifest's "settingsBefore", {file name: {section: {key: value}}}, the defaults the version
// before came with where this one's differ (make_gta6_modpack.py --before), as file name (lower case) -> Gta6IniKey -> value: an
// update from an install that kept no copy of its download's settings files tells the player's values by them
static NSArray<NSDictionary *> *Gta6ExpandModpacks(NSArray<NSDictionary *> *downloads, NSString *work, NSMutableArray<NSString *> *done,
                                                   NSMutableArray<NSString *> *problems, NSMutableDictionary *settingsBefore = nil)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	for (NSDictionary *d in downloads)
	{
		if (![[d[@"name"] pathExtension].lowercaseString isEqualToString:@"zip"] || !Gta6IsModpack(d[@"path"])) { [out addObject:d]; continue; }
		FILE *f = fopen([d[@"path"] fileSystemRepresentation], "rb");
		std::vector<ZipEntry> entries;
		if (!f || !ZipEntries(f, entries)) { if (f) fclose(f); [problems addObject:[NSString stringWithFormat:@"%@: couldn't be read", d[@"name"]]]; continue; }
		NSString *dir = [work stringByAppendingPathComponent:[d[@"name"] stringByDeletingPathExtension]];
		[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		int n = 0;
		for (const ZipEntry &e : entries)
		{
			if (!settingsBefore || strcasecmp(e.name.c_str(), "gta6-modpack.json")) continue;
			NSData *jd = ZipData(f, e, dir);
			id j = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
			id files = [j isKindOfClass:NSDictionary.class] ? j[@"settingsBefore"] : nil;
			if ([files isKindOfClass:NSDictionary.class])
				for (NSString *file in files)
				{
					NSMutableDictionary *values = [NSMutableDictionary dictionary];
					id sections = files[file];
					if ([sections isKindOfClass:NSDictionary.class])
						for (NSString *section in sections)
							if ([sections[section] isKindOfClass:NSDictionary.class])
								for (NSString *key in sections[section])
									if ([sections[section][key] isKindOfClass:NSString.class]) values[Gta6IniKey(section, key)] = sections[section][key];
					if (values.count) settingsBefore[file.lowercaseString] = values;
				}
		}
		for (const ZipEntry &e : entries)
		{
			NSString *name = [NSString stringWithUTF8String:e.name.c_str()];
			if (!name.length || [name containsString:@"/"] || [name containsString:@"\\"] || [name hasPrefix:@"."] || !Gta6IsDownload(name)) continue;
			NSString *low = name.lowercaseString;
			const bool pack = [low containsString:@"scripthook-pack"], macPack = pack && [low hasSuffix:@"-mac.zip"];
#if TARGET_OS_IPHONE
			if (macPack) continue;	// the Mac's
#else
			if (pack && !macPack) continue;	// the iPhone's
#endif
			NSString *dst = [dir stringByAppendingPathComponent:name];
			if (!ZipExtract(f, e, dst.fileSystemRepresentation))
			{
				[problems addObject:[NSString stringWithFormat:@"%@: %@ couldn't be unpacked (space?)", d[@"name"], name]];
				continue;
			}
			NSDictionary *a = [fm attributesOfItemAtPath:dst error:nil];
			[out addObject:@{@"name": name, @"path": dst, @"bytes": @(a.fileSize), @"date": d[@"date"] ?: @0}];
			n++;
		}
		fclose(f);
		[done addObject:[NSString stringWithFormat:@"%@: the GTA VI modpack, %d download%@ in it", d[@"name"], n, n == 1 ? @"" : @"s"]];
	}
	return out;
}
// INSTALL (on a worker thread): a fresh GTA VI/Installed from the folder's downloads, the IMPORT MOD machinery putting each in
// (ModsDir() and the .oiv scripts' pack are GTA VI's on this thread), on GTA VI's own ScriptHook pack (Gta6CopyPack first). The
// install before is set aside meanwhile; the player's own files in it come along (Gta6KeepPlayerFiles), and it goes when this one
// is done (or comes back if nothing went in). The first time, the scripts' settings and saves come from GTA V's scripts folder when
// an earlier IMPORT MOD put the same mod there (the player's tuning stays), else a touch device gets its tuning (Gta6Tune); then
// that copy leaves GTA V (Gta6CleanGtaV), and GTA VI's own Settings start from GTA V's (Gta6SeedSettings).
static void Gta6Install(NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSArray<NSDictionary *> *downloads = Gta6Downloads();
	if (!downloads.count)
	{
		[problems addObject:@"The GTA VI folder has no mod downloads yet: put GTA-VI-Modpack.zip (or the mod downloads as they are) there, then Install."];
		return;
	}
	NSString *root = Gta6Root(), *old = nil;
	if ([fm fileExistsAtPath:root])
	{
		old = [Gta6Dir() stringByAppendingPathComponent:[@".Installed-before-" stringByAppendingString:NSUUID.UUID.UUIDString]];
		if (![fm moveItemAtPath:root toPath:old error:nil])
		{
			[problems addObject:@"The GTA VI installed before couldn't be set aside (open in another app?): nothing changed."];
			return;
		}
	}
	NSString *pack = [root stringByAppendingPathComponent:@"scripthook"], *scripts = [pack stringByAppendingPathComponent:@"scripts"];
	[fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"mods"] withIntermediateDirectories:YES attributes:nil error:nil];
	[fm createDirectoryAtPath:scripts withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *packV = modhost_gtav_pack_folder();
	if (packV)
		[done addObject:[NSString stringWithFormat:@"GTA VI's own ScriptHook: %d files from GTA V's pack (its runtime and settings, not its scripts)",
		                 Gta6CopyPack(packV, pack)]];
	s_gta6ScriptFiles = [NSMutableArray array];
	NSString *unpacked = [Gta6Dir() stringByAppendingPathComponent:[@".modpack-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	NSMutableDictionary *settingsBefore = [NSMutableDictionary dictionary];	// 2026-11-07: the defaults of the version before (a modpack's)
	NSArray<NSDictionary *> *items = Gta6ExpandModpacks(downloads, unpacked, done, problems, settingsBefore);	// 2026-11-06: a modpack's downloads
	NSMutableArray<NSString *> *paths = [NSMutableArray array], *names = [NSMutableArray array];
	for (NSDictionary *d in items)
	{
		if ([[d[@"name"] pathExtension].lowercaseString isEqualToString:@"dll"])	// a .NET script mod as it is
		{
			if ([fm copyItemAtPath:d[@"path"] toPath:[scripts stringByAppendingPathComponent:d[@"name"]] error:nil])
			{
				[done addObject:[NSString stringWithFormat:@"%@: a script, into GTA VI's own ScriptHook", d[@"name"]]];
				[s_gta6ScriptFiles addObject:d[@"name"]];
			}
			else [problems addObject:[NSString stringWithFormat:@"%@: couldn't be copied (space?)", d[@"name"]]];
			continue;
		}
		[paths addObject:d[@"path"]];
		[names addObject:d[@"name"]];
	}
	// 2026-11-06: a ScriptHook pack among the downloads first, so that the .oiv mods find GTA VI's own pack in place (with no pack
	// in GTA V to copy, an .oiv before it in the folder's order said it "needs a newer ScriptHook pack")
	for (NSUInteger i = 1; i < names.count; i++)
		if ([names[i].lowercaseString containsString:@"scripthook-pack"])
		{
			NSString *n = names[i], *pth = paths[i];
			[names removeObjectAtIndex:i];
			[paths removeObjectAtIndex:i];
			[names insertObject:n atIndex:0];
			[paths insertObject:pth atIndex:0];
		}
	s_gta6InstallRoot = root.fileSystemRepresentation;
	ImportModFiles(paths, names, done, problems);
	s_gta6InstallRoot.clear();
	[fm removeItemAtPath:unpacked error:nil];	// a modpack's unpacked downloads: in now
	if (!done.count && old)	// nothing went in: the install before, back as it was
	{
		[fm removeItemAtPath:root error:nil];
		[fm moveItemAtPath:old toPath:root error:nil];
		[problems addObject:@"Nothing could be installed, so GTA VI is as it was before."];
		s_gta6ScriptFiles = nil;
		return;
	}
	// 2026-11-05 (game batch 134): a level pack's zip is consumed once it has installed (below), so a later Install can't
	// take it from the folder again: the map itself comes along from the install before (moved, not copied: 3.9 GB)
	if (old)
	{
		NSString *from = [old stringByAppendingPathComponent:@"mods"];
		for (NSString *n in [[fm contentsOfDirectoryAtPath:from error:nil] sortedArrayUsingSelector:@selector(compare:)])
		{
			NSString *p = [from stringByAppendingPathComponent:n];
			if (![ReadModJson(p)[@"kind"] isEqual:@"level"]) continue;
			NSString *to = [[root stringByAppendingPathComponent:@"mods"] stringByAppendingPathComponent:n];
			if ([fm fileExistsAtPath:to]) continue;	// this install's own of the same name
			if ([fm moveItemAtPath:p toPath:to error:nil])
				[done addObject:[NSString stringWithFormat:@"%@: the map, from the install before (its download is gone)", n]];
		}
	}
	// A level pack's zip is the map itself (3.9 GB): once the pack has installed, the folder's copy goes, so the phone
	// keeps one; installed.json notes it as consumed, so up-to-date still holds
	NSMutableArray *consumed = [NSMutableArray array];
	if (Gta6LevelPackFolder(false))
		for (NSDictionary *d in downloads)
		{
			if ([[d[@"name"] pathExtension].lowercaseString isEqualToString:@"dll"]) continue;
			NSString *what = nil;
			if (FILE *zf = fopen([d[@"path"] fileSystemRepresentation], "rb"))
			{
				std::vector<ZipEntry> entries;
				if (ZipEntries(zf, entries))
					for (const ZipEntry &e : entries)
					{
						const std::string &n = e.name;
						if (n.size() < 10 || n.compare(n.size() - 9, 9, "/mod.json")) continue;
						NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
						if (!ZipExtract(zf, e, tmp.fileSystemRepresentation)) break;
						NSData *jd = [NSData dataWithContentsOfFile:tmp];
						[fm removeItemAtPath:tmp error:nil];
						id j = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
						if ([j isKindOfClass:NSDictionary.class] && [j[@"kind"] isEqual:@"level"])
							what = [j[@"level"] length] ? j[@"level"] : @(n.substr(0, n.size() - 10).c_str());
						break;
					}
				fclose(zf);
			}
			NSString *packFolder = Gta6LevelPackFolder(false);
			if (!what || !packFolder || ![packFolder.lastPathComponent isEqualToString:what]) continue;
			if ([fm removeItemAtPath:d[@"path"] error:nil])
			{
				[consumed addObject:@{@"name": d[@"name"], @"bytes": d[@"bytes"], @"date": d[@"date"]}];
				[done addObject:[NSString stringWithFormat:@"%@: the map's zip removed from the folder (the installed pack is the map; keep no second copy)", d[@"name"]]];
			}
		}
	if (![fm fileExistsAtPath:[pack stringByAppendingPathComponent:@"mod.json"]])
		[problems addObject:@"GTA VI has no ScriptHook, so its scripts won't run: put GTAV-ScriptHook-Pack.zip in the GTA VI folder, then Install again."];
	// 2026-11-07: this install's settings files as its downloads brought them, beside the pack (never taken for a player's file),
	// so that the next update tells the player's own values from this version's defaults (Gta6KeepPlayerFiles)
	NSString *defaults = [root stringByAppendingPathComponent:@".macport-defaults"];
	for (NSString *f in Gta6FilesUnder(pack))
		if (Gta6SettingsFile(f))
		{
			NSString *dst = [defaults stringByAppendingPathComponent:f];
			[fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
			[fm copyItemAtPath:[pack stringByAppendingPathComponent:f] toPath:dst error:nil];
		}
	// the player's own since: from the install before (batch 133 kept its scripts in Installed/scripts), else from GTA V's scripts
	NSMutableSet<NSString *> *kept = [NSMutableSet set];
	int taken = 0, renewed = 0;
	if (old)
	{
		NSString *oldDefaults = [old stringByAppendingPathComponent:@".macport-defaults"];
		[kept unionSet:Gta6KeepPlayerFiles([old stringByAppendingPathComponent:@"scripthook"], pack, false,
		                                   [fm fileExistsAtPath:oldDefaults] ? oldDefaults : nil, settingsBefore, &taken, &renewed)];
		if ([fm fileExistsAtPath:[old stringByAppendingPathComponent:@"scripts"]])
			[kept unionSet:Gta6KeepPlayerFiles([old stringByAppendingPathComponent:@"scripts"], scripts, false, nil, settingsBefore, &taken, &renewed)];
	}
	else if (packV)
		[kept unionSet:Gta6KeepPlayerFiles([packV stringByAppendingPathComponent:@"scripts"], scripts, true, nil, settingsBefore, &taken, &renewed)];
	if (kept.count)
		[done addObject:[NSString stringWithFormat:@"Kept %lu of your own files (settings, saves) from %@%@", (unsigned long)kept.count,
		                 old ? @"the install before" : @"GTA V's scripts folder (an earlier import of the same mod)",
		                 taken || renewed ? [NSString stringWithFormat:@"; settings: %d of yours kept, %d old defaults took this version's", taken, renewed] : @""]];
	if (!old)
		if (NSString *tuned = Gta6Tune(scripts, kept)) [done addObject:tuned];
	NSMutableArray *list = [NSMutableArray array];
	for (NSDictionary *d in downloads) [list addObject:@{@"name": d[@"name"], @"bytes": d[@"bytes"], @"date": d[@"date"]}];
	NSMutableDictionary *record = [@{@"date": @((long long)NSDate.date.timeIntervalSince1970), @"downloads": list, @"scripts": s_gta6ScriptFiles ?: @[],
	                                 @"done": [done copy], @"problems": [problems copy]} mutableCopy];
	if (consumed.count) record[@"consumed"] = [consumed copy];	// 2026-11-05: the map's zip, removed after installing
	[[NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingPrettyPrinted error:nil] writeToFile:Gta6RecordPath() atomically:YES];
	s_gta6ScriptFiles = nil;
	Gta6CleanGtaV(done, problems);	// GTA V without it (needs the record's scripts)
	if (const int n = Gta6SeedSettings())
		[done addObject:[NSString stringWithFormat:@"GTA VI's own settings start from GTA V's (%d files): its Settings page changes them for GTA VI alone", n]];
	UniversalMapLoaderApplyConfig();	// 2026-11-07 (game batch 144): a fresh install lands as map.xml says
	Gta6UpdateLaunchOptions();	// 2026-11-05 (game batch 134): the map's options, once its pack is in (after the seed, which brings the file)
	if (old) [fm removeItemAtPath:old error:nil];
	fprintf(stderr, "[launcher] GTA VI installed: %lu downloads, %lu lines, %lu problems\n", (unsigned long)downloads.count, (unsigned long)done.count,
	        (unsigned long)problems.count);
}

// What GTA V's mods folder still has of what GTA VI installed (an earlier IMPORT MOD of the same mod): packs and archives of
// the same names (on or off), and the script files the .oiv packages put in, at the same paths in the ScriptHook pack. GTA
// VI's own load instead while it's played; Clean GTA V takes these out, so GTA V starts without them. `paths`: their paths.
// Libraries that mods bring along and the ScriptHook pack ships itself (LemonUI, NativeUI): never the mod's own in GTA V's scripts,
// so GTA VI's install leaves them there (2026-11-06: the VI HUD's scripts\LemonUI.SHVDN3.dll took GTA V's pack's own with it,
// and GTA V's mods that use LemonUI would have lost it)
static bool Gta6SharedLibrary(NSString *rel)
{
	static NSSet<NSString *> *shared = [NSSet setWithArray:@[@"lemonui.shvdn2.dll", @"lemonui.shvdn3.dll", @"lemonui.dll", @"nativeui.dll"]];
	return rel.pathComponents.count == 1 && [shared containsObject:rel.lowercaseString];
}
static NSArray<NSString *> *Gta6InGtaV(NSMutableArray<NSString *> *paths = nil)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableArray *what = [NSMutableArray array];
	NSString *modsV = [GameDir() stringByAppendingPathComponent:@"mods"];
	for (NSString *n in [[fm contentsOfDirectoryAtPath:[Gta6Root() stringByAppendingPathComponent:@"mods"] error:nil] sortedArrayUsingSelector:@selector(compare:)])
	{
		if ([n hasPrefix:@"."] || [n hasPrefix:@"_"]) continue;
		for (NSString *v in @[n, [@"_" stringByAppendingString:n]])
			if ([fm fileExistsAtPath:[modsV stringByAppendingPathComponent:v]])
			{
				[what addObject:[@"mods/" stringByAppendingString:v]];
				[paths addObject:[modsV stringByAppendingPathComponent:v]];
			}
	}
	NSString *pack = modhost_gtav_pack_folder();
	id scripts = Gta6Record()[@"scripts"];
	int files = 0;
	if (pack && [scripts isKindOfClass:NSArray.class])
		for (NSString *rel in scripts)
		{
			if (![rel isKindOfClass:NSString.class] || !rel.length || [rel.pathComponents containsObject:@".."] || Gta6SharedLibrary(rel)) continue;
			NSString *p = [[pack stringByAppendingPathComponent:@"scripts"] stringByAppendingPathComponent:rel];
			if (![fm fileExistsAtPath:p]) continue;
			files++;
			[paths addObject:p];
		}
	if (files) [what addObject:[NSString stringWithFormat:@"%d script files in the ScriptHook pack", files]];
	return what;
}
// Clean GTA V: those taken out, and the mod's script folders once all that's left in them is in GTA VI's as well (its saves,
// carried over at INSTALL); anything else of the player's in them stays
static void Gta6CleanGtaV(NSMutableArray<NSString *> *done, NSMutableArray<NSString *> *problems)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSMutableArray<NSString *> *paths = [NSMutableArray array];
	Gta6InGtaV(paths);
	NSString *pack = modhost_gtav_pack_folder(), *scriptsV = pack ? [pack stringByAppendingPathComponent:@"scripts"] : nil;
	int removed = 0;
	NSMutableSet<NSString *> *folders = [NSMutableSet set];
	for (NSString *p in paths)
	{
		if ([fm removeItemAtPath:p error:nil]) removed++;
		else [problems addObject:[NSString stringWithFormat:@"%@ couldn't be taken out", p.lastPathComponent]];
		if (scriptsV && [p hasPrefix:[scriptsV stringByAppendingString:@"/"]])
		{
			NSString *rel = [p substringFromIndex:scriptsV.length + 1];
			if (rel.pathComponents.count > 1) [folders addObject:rel.pathComponents[0]];
		}
	}
	for (NSString *f in folders)
	{
		NSString *dir = [scriptsV stringByAppendingPathComponent:f];
		bool all = true;
		for (NSString *rel in Gta6FilesUnder(dir))
			if (![fm fileExistsAtPath:[[Gta6Scripts() stringByAppendingPathComponent:f] stringByAppendingPathComponent:rel]]) { all = false; break; }
		if (all && [fm removeItemAtPath:dir error:nil]) removed++;
	}
	// what the mod's scripts wrote next to themselves in GTA V's folder (GTA6Hud.perf.log, ViExtras.prev.log, ...): files named after
	// one of its own .dll files there, never a .dll: to GTA VI's scripts, or gone when GTA VI has its own
	NSMutableSet<NSString *> *stems = [NSMutableSet set];
	for (NSString *rel in [Gta6Record()[@"scripts"] isKindOfClass:NSArray.class] ? Gta6Record()[@"scripts"] : @[])
		if ([rel isKindOfClass:NSString.class] && rel.pathComponents.count == 1 && [rel.pathExtension.lowercaseString isEqualToString:@"dll"] && !Gta6SharedLibrary(rel))
			[stems addObject:[rel.stringByDeletingPathExtension.lowercaseString stringByAppendingString:@"."]];
	for (NSString *n in scriptsV ? [fm contentsOfDirectoryAtPath:scriptsV error:nil] : @[])
	{
		NSString *low = n.lowercaseString;
		bool mine = false;
		for (NSString *stem in stems) mine |= [low hasPrefix:stem];
		BOOL dir = NO;
		NSString *p = [scriptsV stringByAppendingPathComponent:n];
		if (!mine || [low hasSuffix:@".dll"] || ![fm fileExistsAtPath:p isDirectory:&dir] || dir) continue;
		NSString *to = [Gta6Scripts() stringByAppendingPathComponent:n];
		if ([fm fileExistsAtPath:to] ? [fm removeItemAtPath:p error:nil] : [fm moveItemAtPath:p toPath:to error:nil]) removed++;
	}
	if (!removed) return;
	[done addObject:[NSString stringWithFormat:@"Taken out of GTA V's mods and scripts: %d files and folders of the same mod (GTA VI has its own now)", removed]];
	fprintf(stderr, "[launcher] GTA VI: %d of its files taken out of GTA V's mods\n", removed);
}

// GTA VI's start (2026-11-06, the user: "since the gta 6 map is not there, make it play a 100% save file"; COPY GTA V SAVES and
// GTA VI's saves list went the same day): GTA VI plays GTA V's world, so it starts on a save with the whole story done. The
// user's "(Autosave) The Last One (100.0%)" (a PC save, slot 15; ios/launcher/launcher-gta6-save.sav in the app) goes into GTA
// VI's own saves (Rockstar Games/GTA VI/Default, game batch 133b) as SGTA50015, the newest: the game's autoload loads it. Once:
// a marker beside it says so, and the player's saves from there on load as usual; with no save there it comes again. The
// first time, saves GTA VI already had (a new game's) go aside to Rockstar Games/GTA VI/Replaced saves/<when>.
static NSString *Gta6SavesDir() { return [DocsDir() stringByAppendingPathComponent:@"Rockstar Games/GTA VI/Default"]; }
static NSString *LauncherFile(NSString *name)	// a file of ios/launcher in the app (the Mac's: in launcher/ beside the executable too)
{
	NSString *path = [NSBundle.mainBundle pathForResource:name ofType:nil];
#if !TARGET_OS_IPHONE
	NSString *exeDir = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
	for (NSString *dir in @[@"launcher", @"../Resources/launcher"])
	{
		NSString *p = [[exeDir stringByAppendingPathComponent:dir] stringByAppendingPathComponent:name];
		if (!path && [NSFileManager.defaultManager fileExistsAtPath:p]) path = p;
	}
#endif
	return path;
}
static bool Gta6StartSave(bool force, NSString **problem)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *src = LauncherFile(@"launcher-gta6-save.sav"), *dir = Gta6SavesDir(), *marker = [dir stringByAppendingPathComponent:@".macport-start-save"];
	if (!src) { if (problem) *problem = @"This app has no start save in it."; return false; }
	NSArray<NSString *> *saves = [[fm contentsOfDirectoryAtPath:dir error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'SGTA5'"]];
	if (!force && saves.count && [fm fileExistsAtPath:marker]) return false;	// the player's own from here on
	[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	if (saves.count)
	{
		NSDateFormatter *df = [NSDateFormatter new];
		df.dateFormat = @"yyyy-MM-dd HH.mm.ss";
		NSString *keep = [[[dir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Replaced saves"] stringByAppendingPathComponent:[df stringFromDate:NSDate.date]];
		[fm createDirectoryAtPath:keep withIntermediateDirectories:YES attributes:nil error:nil];
		for (NSString *f in saves) [fm moveItemAtPath:[dir stringByAppendingPathComponent:f] toPath:[keep stringByAppendingPathComponent:f] error:nil];
	}
	NSString *dst = [dir stringByAppendingPathComponent:@"SGTA50015"];
	NSError *err = nil;
	[fm removeItemAtPath:dst error:nil];	// a move that failed above
	if (![fm copyItemAtPath:src toPath:dst error:&err])
	{
		if (problem) *problem = err.localizedDescription ?: @"It couldn't be copied (space?).";
		return false;
	}
	[fm setAttributes:@{NSFileModificationDate: NSDate.date} ofItemAtPath:dst error:nil];	// the newest: the autoload's pick
	[NSData.data writeToFile:marker atomically:YES];
	fprintf(stderr, "[launcher] GTA VI: starts on the 100%% save (%lu file%s of its own saves put aside)\n", (unsigned long)saves.count, saves.count == 1 ? "" : "s");
	return true;
}

// For the page: the folder's downloads (and what INSTALL leaves), what's installed, whether it's the folder's, the ScriptHook
// pack ("on", "off", "none": GTA VI's scripts need it on), and what GTA V still has of it
static NSDictionary *Gta6Status()
{
	NSMutableArray<NSString *> *others = [NSMutableArray array];
	NSArray<NSDictionary *> *downloads = Gta6Downloads(others);
	NSDictionary *record = Gta6Record();
	const bool installed = record && [NSFileManager.defaultManager fileExistsAtPath:Gta6Root()];
	int packs = 0, archives = 0, scripts = 0;
	NSString *map = @"";
	if (installed)
	{
		s_gta6InstallRoot = Gta6Root().fileSystemRepresentation;	// GTA VI's InstalledMods(), on this thread
		NSArray<NSDictionary *> *mods = InstalledMods();
		s_gta6InstallRoot.clear();
		for (NSDictionary *m in mods)
		{
			if ([m[@"kind"] isEqual:@"addon"]) packs++;
			else if ([m[@"kind"] isEqual:@"replace"]) archives++;
			else if ([m[@"kind"] isEqual:@"level"] && !map.length) map = [m[@"level"] length] ? m[@"level"] : m[@"name"];	// 2026-11-05
		}
		for (NSString *f in Gta6FilesUnder(Gta6Scripts()))
			scripts += [f.pathExtension.lowercaseString isEqualToString:@"dll"];
	}
	const bool hook = [NSFileManager.defaultManager fileExistsAtPath:[Gta6Pack() stringByAppendingPathComponent:@"mod.json"]];
	return @{@"downloads": downloads, @"others": others, @"record": record ?: @{}, @"installed": @(installed),
	         @"upToDate": @(installed && Gta6UpToDate(downloads, record)), @"packs": @(packs), @"archives": @(archives), @"scripts": @(scripts),
	         @"map": map, @"hook": installed && !hook ? @"none" : @"on", @"gtaV": installed ? Gta6InGtaV() : @[]};
}
// What's installed, in a line (under Play, and the Install card's first line)
static NSString *Gta6Summary(NSDictionary *st)
{
	if (![st[@"installed"] boolValue])
		return [st[@"downloads"] count] ? [NSString stringWithFormat:@"Not installed: %lu download%@ in the GTA VI folder", (unsigned long)[st[@"downloads"] count],
		                                   [st[@"downloads"] count] == 1 ? @"" : @"s"]
		                                : @"Not installed";
	NSMutableArray *parts = [NSMutableArray array];
	const int packs = [st[@"packs"] intValue], archives = [st[@"archives"] intValue], scripts = [st[@"scripts"] intValue];
	if ([st[@"map"] length]) [parts addObject:[NSString stringWithFormat:@"the map: %@ (the level the game boots into)", st[@"map"]]];	// 2026-11-05
	if (packs) [parts addObject:[NSString stringWithFormat:@"%d pack%@", packs, packs == 1 ? @"" : @"s"]];
	if (archives) [parts addObject:[NSString stringWithFormat:@"%d archive%@", archives, archives == 1 ? @"" : @"s"]];
	if (scripts) [parts addObject:[NSString stringWithFormat:@"%d script%@", scripts, scripts == 1 ? @"" : @"s"]];
	NSDate *when = [NSDate dateWithTimeIntervalSince1970:[st[@"record"][@"date"] doubleValue]];
	NSString *date = [NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
	return [NSString stringWithFormat:@"Installed %@%@%@%@", date, parts.count ? @" · " : @"", [parts componentsJoinedByString:@", "],
	        [st[@"upToDate"] boolValue] ? @"" : @" · the folder changed: install again"];
}
// Settings › GTA VI (2026-11-06; until then the GTA VI page's Install / Update and HUD Settings cards and the box under them):
// what's installed and what the last install said. The folder is the button at the top (Gta6FolderDetail: its hint)
static NSString *Gta6InstallDetail(NSDictionary *st)
{
	NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:Gta6Summary(st)];
	NSArray *problems = [st[@"record"][@"problems"] isKindOfClass:NSArray.class] ? st[@"record"][@"problems"] : @[];
	if ([st[@"installed"] boolValue] && problems.count) [parts addObject:[@"The last install said: " stringByAppendingString:[problems componentsJoinedByString:@" "]]];
	if ([st[@"gtaV"] count]) [parts addObject:[NSString stringWithFormat:@"GTA V's mods have it again (%@): Install Again takes it out", [st[@"gtaV"] componentsJoinedByString:@", "]]];
	if ([st[@"hook"] isEqualToString:@"none"]) [parts addObject:@"its scripts need a ScriptHook of their own: GTAV-ScriptHook-Pack.zip in the GTA VI folder, then Install Again"];
	return [parts componentsJoinedByString:@" · "];
}
static NSString *Gta6FolderDetail(NSDictionary *st)
{
	NSArray *had = [st[@"record"][@"downloads"] isKindOfClass:NSArray.class] ? st[@"record"][@"downloads"] : @[];
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (NSDictionary *d in st[@"downloads"])
	{
		NSString *state = @"new";
		for (NSDictionary *h in had)
			if ([h isKindOfClass:NSDictionary.class] && [h[@"name"] isEqual:d[@"name"]])
				state = [h[@"bytes"] longLongValue] == [d[@"bytes"] longLongValue] && [h[@"date"] longLongValue] == [d[@"date"] longLongValue] ? @"installed" : @"changed";
		[names addObject:[NSString stringWithFormat:@"%@ (%@)", d[@"name"], state]];
	}
#if TARGET_OS_IPHONE
	NSString *where = [NSString stringWithFormat:@"Files › On My %@ › GTA V › GTAV › GTA VI", DeviceWord()];
#else
	NSString *where = @"GTA VI in the game's data folder";
#endif
	return [NSString stringWithFormat:@"%@: the mod downloads as they are (.oiv, .zip, .rar, .7z, .rpf, .dll). %@", where,
	        [names count] ? [names componentsJoinedByString:@", "] : @"None yet."];
}
static NSString *const kGta6RemoveDetail = @"Deletes what Install put in GTA VI › Installed, with its mods' settings and saves. The downloads stay: Install brings it back.";
// Settings' categories the shown game hides: GTA Online's while GTA VI is shown (2026-11-05), GTA VI's while it isn't (2026-11-06)
static bool Gta6HidesCategory(NSString *title)
{
	return s_launcherGta6 ? [title isEqualToString:@"GTA Online"] : [title isEqualToString:@"GTA VI"];
}
// The GTA VI page's Play installs first (2026-11-06: no Install card any more): nothing installed yet, or a new or changed
// download in the folder (UPDATE). A download deleted after its install changes nothing.
static bool Gta6WantsInstall(NSDictionary *st) { return ![st[@"installed"] boolValue] || ![st[@"upToDate"] boolValue]; }
// 2026-11-06 (game batch 141): GTA VI's two characters switch with the character wheel's button (macport_gta6.cpp). The
// GTA VI-Inspired HUD's own switch (its ViSwitch: Michael, Franklin and Trevor, and Lucia and Jason only with their own
// models) held that button and showed the story's three, so it's off in GTA VI's copy of the HUD ([Swap] Enabled = False),
// and the app's MacportGta6Cards script goes into GTA VI's scripts: it shows the game's Jason and Lucia in the HUD's row
// of cards (ViExtras' Switcher draws them).
static void Gta6BetaPrepare()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *scripts = Gta6Scripts();
	if (![fm fileExistsAtPath:scripts])
		return;
	NSString *hud = [scripts stringByAppendingPathComponent:@"GTA6Hud.ini"];
	if ([fm fileExistsAtPath:hud] && Gta6IniSet(hud, @"Swap", @"Enabled", @"False"))
		fprintf(stderr, "[launcher] GTA VI: the HUD's own character switch off (GTA6Hud.ini [Swap]): Jason and Lucia are the game's\n");
	NSString *src = LauncherFile(@"MacportGta6Cards.dll"), *dst = [scripts stringByAppendingPathComponent:@"MacportGta6Cards.dll"];
	if (src && ![fm contentsEqualAtPath:src andPath:dst])
	{
		[fm removeItemAtPath:dst error:nil];
		fprintf(stderr, "[launcher] GTA VI: its character cards script %s\n", [fm copyItemAtPath:src toPath:dst error:nil] ? "put in" : "NOT put in");
	}
}

// 2026-11-06 (game batch 141): the user, after playing 140: "delete the miami map you made". The South Beach map pack
// (tools/realmap, made that day) went onto the phone three ways: GTA V's mods/south_beach, GTA VI's download
// south_beach.zip and GTA VI's install of it. Each goes once, and only if it's that pack (its mod.json: name south_beach,
// source openstreetmap.org as tools/realmap wrote it, or, as GTA VI's INSTALL rewrites it with the download's name for
// source, its title and archive device kept); the marker in the data folder keeps a later map of the same name safe. A
// Mac's go to the Bin.
static bool IsSouthBeachPack(id j)
{
	if (![j isKindOfClass:NSDictionary.class] || ![j[@"name"] isEqual:@"south_beach"]) return false;
	return [j[@"source"] isEqual:@"openstreetmap.org"]
	    || ([j[@"title"] isEqual:@"South Beach, Miami"] && [j[@"device"] isEqual:@"dlc_south_beach"]);
}
static bool RemoveSouthBeachItem(NSString *path)
{
#if TARGET_OS_IPHONE
	return [NSFileManager.defaultManager removeItemAtPath:path error:nil];
#else
	return [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:nil error:nil];
#endif
}
static void RemoveSouthBeachOnce()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *marker = [GameDir() stringByAppendingPathComponent:@".macport-south-beach-removed"];
	if ([fm fileExistsAtPath:marker])
		return;
	NSMutableArray<NSString *> *gone = [NSMutableArray array];
	NSString *modsV = [GameDir() stringByAppendingPathComponent:@"mods"], *mods6 = [Gta6Root() stringByAppendingPathComponent:@"mods"];
	for (NSString *mods in @[modsV, mods6])
		for (NSString *n in @[@"south_beach", @"_south_beach"])
		{
			NSString *folder = [mods stringByAppendingPathComponent:n];
			if ([fm fileExistsAtPath:folder] && IsSouthBeachPack(ReadModJson(folder)) && RemoveSouthBeachItem(folder))
				[gone addObject:[NSString stringWithFormat:@"%@/%@", mods == modsV ? @"mods" : @"GTA VI/Installed/mods", n]];
		}
	NSString *zip = [Gta6Dir() stringByAppendingPathComponent:@"south_beach.zip"];
	bool ours = false;
	if (FILE *zf = fopen(zip.fileSystemRepresentation, "rb"))
	{
		std::vector<ZipEntry> entries;
		if (ZipEntries(zf, entries))
			for (const ZipEntry &e : entries)
			{
				if (e.name != "south_beach/mod.json") continue;
				NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
				if (ZipExtract(zf, e, tmp.fileSystemRepresentation))
				{
					NSData *jd = [NSData dataWithContentsOfFile:tmp];
					ours = IsSouthBeachPack(jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil);
				}
				[fm removeItemAtPath:tmp error:nil];
				break;
			}
		fclose(zf);
	}
	if (ours && RemoveSouthBeachItem(zip))
		[gone addObject:@"GTA VI/south_beach.zip"];
	if (gone.count)
		fprintf(stderr, "[launcher] the South Beach map removed: %s\n", [gone componentsJoinedByString:@", "].UTF8String);
	[[NSData data] writeToFile:marker atomically:YES];
}

// Play's choice of game for the start that follows (ExtraContent.cpp, IosGta6.cs, placements.mm read it then)
static void Gta6SetLaunch(bool gta6)
{
	RemoveSouthBeachOnce();	// 2026-11-06 (game batch 141)
	if (gta6) setenv("MACPORT_GTA6", Gta6Root().fileSystemRepresentation, 1);
	else unsetenv("MACPORT_GTA6");
	if (gta6) modhost_repack();	// the add-on, loaded with GTA V's pack while the launcher showed, takes GTA VI's own
	if (gta6) Gta6BetaPrepare();	// 2026-11-06 (game batch 141): Jason and Lucia in the HUD's cards
	if (gta6) Gta6StartSave(false, nil);	// 2026-11-06: the 100% save, the first time (and whenever GTA VI has no save)
	if (gta6) UniversalMapLoaderApplyConfig();	// 2026-11-07 (game batch 144): map.xml's word first (no file: UniversalMapLoaderOffOnce below)
	if (gta6) UniversalMapLoaderOffOnce();	// 2026-11-06 (game batch 141, in game batch 134's map code): GTA V's map for the beta
	if (gta6) Gta6UpdateLaunchOptions();	// 2026-11-05 (game batch 134): the map's options as they should be (installed, deleted, replaced)
}
static bool Gta6Running()	// the game was started as GTA VI (resume mode: it's still going)
{
	const char *e = getenv("MACPORT_GTA6");
	return e && e[0] && strcmp(e, "0");
}

// ---------------------------------------------------------------- GTA Online (2026-10-29, game batch 99)
// The sidebar's second game: the sandbox (no story, the Online character, the trainer) alone, hosting a session or
// joining one (online.mm: the mode the game starts in, the character file, nearby sessions, invites).
#include "online.h"
#include "p2p.h"	// batch 103: session codes
extern "C" int compat_OnlineMode(void);
extern "C" int compat_OnlineLoadCharacter(MacportOnlineChar *out);
enum { kOnlineFreeRoam = 1, kOnlineHost = 2, kOnlineJoin = 3 };	// compat_SetOnlineMode's

static NSString *OnlineCharacterName()	// nil: no character yet (the creator comes first)
{
	MacportOnlineChar c;
	return compat_OnlineLoadCharacter(&c) && c.valid && c.name[0] ? @(c.name) : nil;
}
// batch 159 (the user: "lets do the not done parts": the launcher's switch): Rockstar's GTA Online, its own scripts on local
// stand-ins (compat_SetOnlineFreemode: the game goes straight into it, with its own character, creator and tutorial),
// instead of the sandbox. Kept in the app's preferences; the three cards still pick alone / host / join.
// Batch 162 (the user, 21 Nov: "replace the previous gta online edition with this official one altogether"): Rockstar's own
// GTA Online is the launcher's only GTA Online; the switch is hidden (the sandbox lives on under GTA VI only).
static NSString *const kRealOnlineKey = @"onlineRealScripts";
static BOOL RealOnlineOn() { return YES; }
static void SetRealOnlineOn(BOOL on) { [NSUserDefaults.standardUserDefaults setBool:on forKey:kRealOnlineKey]; }
static NSString *RealOnlineTitle() { return @"Rockstar's own GTA Online"; }
static NSString *RealOnlineNote(NSInteger mode, NSString *device)
{
	if (mode == kOnlineJoin)
		return @"Pick their session below, or enter the code their trainer's GTA Online page shows.";
	return [NSString stringWithFormat:@"Rockstar's own GTA Online on this %@, nothing from Rockstar's servers: its character creator, "
	        "free roam with GTA Online's HUD, phone and Interaction Menu, and its Jobs from the pause menu (Online › Jobs › Play Job). "
	        "Your character is saved on this %@. Friends join your session with your code (the trainer's GTA Online page).",
	        device, device];
}
// The packs everyone in a session should have alike: the mods folder's add-on packs that are on (cars, characters,
// maps, the online packs), as "count:crc" of their names; replacement archives only change a player's own game
static NSString *OnlineModsSignature()
{
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (NSDictionary *m in InstalledMods())
		if ([m[@"kind"] isEqual:@"addon"] && [m[@"on"] boolValue]) [names addObject:[m[@"name"] lowercaseString]];
	[names sortUsingSelector:@selector(compare:)];
	uint32_t crc = 0;
	for (NSString *n in names)
		for (const char *p = n.UTF8String; *p; p++) crc = crc * 31 + (uint8_t)*p;
	return [NSString stringWithFormat:@"%lu:%08x", (unsigned long)names.count, crc];
}
static NSString *OnlineModsNote(const OnlineNearby &n)
{
	NSString *mine = OnlineModsSignature(), *theirs = @(n.mods.c_str());
	if (!theirs.length || [mine isEqualToString:theirs] || ([mine hasPrefix:@"0:"] && [theirs hasPrefix:@"0:"])) return @"Same mods";
	return [NSString stringWithFormat:@"Different mods (theirs: %@ packs, yours: %@): some cars or clothes show as stock",
	        [theirs componentsSeparatedByString:@":"].firstObject, [mine componentsSeparatedByString:@":"].firstObject];
}

// A community server (2026-10-31, the user: "a self hosted online server solution for those who have a spare pc to run it
// on"; tools/online_server): Settings › GTA Online sets it (Online/profile.json, online.mm), the GTA Online page's Join
// list shows its public sessions after this network's
// Text from p2p.cpp and the server (UTF-8: "·", "…", players' names). 2026-11-09: whole characters, never another encoding
// (a long Chinese server name, cut inside a character, fell through to Latin-1 and showed as "å¬çæ¡¡...")
static NSString *U8(const std::string &s)
{
	const std::string whole = p2p_whole_utf8(s);
	return [[NSString alloc] initWithBytes:whole.data() length:whole.size() encoding:NSUTF8StringEncoding] ?: @"";
}
static NSString *ServerRowDetail()
{
	const P2pServerView v = p2p_server_view();
	if (v.spec.empty())
		return @"None: sessions are found through the BitTorrent DHT. A server your group runs on a spare PC makes joining instant, connects any two networks and lists sessions.";
	NSString *detail = [NSString stringWithFormat:@"%@%@: %@", U8(v.spec), v.name.empty() ? @"" : [NSString stringWithFormat:@" (%@)", U8(v.name)], U8(v.status)];
	// 2026-11-03: the id its operator lists, kicks and bans by (a player asking to be let back in gives it)
	return v.playerId.empty() ? detail : [detail stringByAppendingFormat:@" Your ID there: %@.", U8(v.playerId)];
}
// 2026-11-12 (a server operator: "an optional join password for servers ... set and changed from the server console"):
// Settings › GTA Online's Server Password row, shown with a community server set
static NSString *ServerPasswordRowDetail()
{
	const P2pServerView v = p2p_server_view();
	if (v.needsPassword)
		return [U8(v.status) stringByAppendingString:@" Without it the server isn't used (sessions are found through the DHT)."];
	return online_server_password().empty() ? @"None. Only if the server's owner gave you one: a server with a join password turns games without it away."
	                                        : @"Set: the server checks it at each connection. It never leaves your device: the game signs its hello with it.";
}
static NSString *ListedRowDetail()
{
	return online_server().empty() ? @"With a community server: your hosted sessions show in its list (your name, code, players) for anyone using it."
	                               : @"Your hosted sessions show in the server's list (your name, code, players) for anyone using it. Off: friends still join with your code.";
}
// 2026-11-01 (the user's list: "voice chat/text chat"): Settings › GTA Online's Voice Chat Microphone row
#include "voice_audio.h"
extern "C" void compat_AudioCategoryRefresh(void);
static NSString *MicRowDetail()
{
	// 2026-11-03 (game batch 124): how is Talk Mode's, below
	return compat_VoiceMicOn() ? @"On: you can talk in sessions, as Talk Mode says (the Talk button, N on a keyboard, a controller's touchpad, Share or Home). Nothing is recorded."
	                           : @"Off: you hear the other players, they don't hear you. On: voice chat in sessions (iOS asks to allow the microphone). Nothing is recorded.";
}
// 2026-11-03 (game batch 124; the user: "Switch between push to voice chat and a toggle in the launcher settings in GTA
// Online section and not 2 buttons in the game"): Settings › GTA Online's Talk Mode row, a dropdown as Language's
static NSString *TalkModeTitle(int mode) { return mode == VOICE_TALK_TOGGLE ? @"Toggle" : @"Push to Talk"; }
static NSString *TalkModeDetail(int mode)
{
	return mode == VOICE_TALK_TOGGLE ? @"Tap Talk (N on a keyboard; on a controller the touchpad, Share or Home) to start talking, tap it again to stop. It stops by itself when the session ends."
	                                 : @"Hold Talk (N on a keyboard; on a controller the touchpad, Share or Home) while you speak: nothing goes out when you let go.";
}
// 2026-11-03 (game batch 124; the user: "Proximity based voice chat"): Settings › GTA Online's Voice Range row
static NSString *VoiceRangeTitle(int metres) { return metres <= 0 ? @"Everyone" : [NSString stringWithFormat:@"%d m", metres]; }
static NSString *VoiceRangeDetail(int metres)
{
	return metres <= 0 ? @"You hear every player in the session at full volume, wherever they are."
	                   : [NSString stringWithFormat:@"You hear players near you: full volume up close, fading out by %d m, silent further away.", metres];
}
static NSString *const kTalkModeMenuNote = @"How Talk sends your voice";
static NSString *const kVoiceRangeMenuNote = @"How far away you hear the others";
// 2026-11-01 (the user's list: "password for server sessions"): Settings › GTA Online's Session Password row
static NSString *PasswordRowDetail()
{
	return online_password().empty() ? @"None: anyone with your session code can join. Set one, and players type it when they join (Enter Code, or a locked session in the list)."
	                                 : @"On: players type it to join your sessions; a wrong one is turned away. It never leaves your device: a join carries a proof made from it.";
}
static NSString *RunServerHelp()
{
	return @"On a spare PC with Python 3 (python.org for Windows; Macs and Linux have it): the GTAV Online Server folder that comes with the release. "
	       @"Windows: double-click Start Server.bat. Mac: Start Server.command. Linux or a Raspberry Pi: ./start-server.sh. It shows the address to give players. "
	       @"For players on other networks, forward UDP port 7788 on that PC's router to it (or run it on a VPS). Then everyone sets it under Community Server.";
}
// 2026-11-03 (the user: "Hardcode discord server link into launcher as it was before, but try to make it non-editable
// (seen some users tampering with the ipa and managed to change the artwork in the launcher)"): the sidebar's Discord
// link again (removed 2026-10-26 with the GitHub one), above the sidebar button. Nothing in the bundle to swap (the
// icon is an SF Symbol) and no string in the binary to find or edit: the address is kept XORed with a running key,
// read through volatile so the compiler can't fold it back into a literal, and built when needed; a checksum of the
// result must match or there's no link at all, so a patched copy points nowhere rather than somewhere else.
static NSString *CommunityLink()
{
	static const volatile uint8_t kLink[] = { 0 };	// no address set: tools/make_scrambled_link.py <address> gives the bytes and the check
	char link[sizeof kLink + 1];
	uint8_t key = 0x5A;
	uint32_t sum = 2166136261u;	// FNV-1a
	for (size_t i = 0; i < sizeof kLink; i++)
	{
		key = (uint8_t)(key * 31 + 7);
		link[i] = (char)(kLink[i] ^ key);
		sum = (sum ^ (uint8_t)link[i]) * 16777619u;
	}
	link[sizeof kLink] = 0;
	return sum == 0u ? @(link) : nil;
}
// 2026-11-08 (the user: "a github link for the-account user link in the launcher above discord link (use github official icon) -
// the scams are running mostly in china"): the same as CommunityLink, kept out of the binary as plain text.
// 2026-11-10 (the user: "the github button in the launcher will point to that repo"): the project's own page,
// https://example.com/project-page (the repository the user made; the account's page before), also the link of the
// first-start reminder (MPLFreeNote). Another address: tools/make_scrambled_link.py <address> gives the bytes and the check.
static NSString *GithubLink()
{
	static const volatile uint8_t kLink[] = { 0 };	// no address set: tools/make_scrambled_link.py <address> gives the bytes and the check
	char link[sizeof kLink + 1];
	uint8_t key = 0x5A;
	uint32_t sum = 2166136261u;	// FNV-1a
	for (size_t i = 0; i < sizeof kLink; i++)
	{
		key = (uint8_t)(key * 31 + 7);
		link[i] = (char)(kLink[i] ^ key);
		sum = (sum ^ (uint8_t)link[i]) * 16777619u;
	}
	link[sizeof kLink] = 0;
	return sum == 0u ? @(link) : nil;
}
// 2026-11-03 (the user: "implement a discord icon for the icon and not some placeholder icon for the link", then "use
// discord icon in downloads folder"): Discord's mark (discord_mark.h, in the binary as the link is) at pt points, in
// color: its shape filled, as an SF Symbol would be
#if TARGET_OS_IPHONE
static UIImage *GithubMark(CGFloat pt, UIColor *color)	// 2026-11-08: GitHub's own mark, the same way
{
	UIImage *mark = [UIImage imageWithData:[NSData dataWithBytesNoCopy:(void *)kGithubMarkPng length:sizeof kGithubMarkPng freeWhenDone:NO]];
	if (!mark) return nil;
	UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(pt, pt)];
	return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		[mark drawInRect:CGRectMake(0, 0, pt, pt)];
		[color setFill];
		UIRectFillUsingBlendMode(CGRectMake(0, 0, pt, pt), kCGBlendModeSourceIn);
	}];
}
static UIImage *DiscordMark(CGFloat pt, UIColor *color)
{
	UIImage *mark = [UIImage imageWithData:[NSData dataWithBytesNoCopy:(void *)kDiscordMarkWebp length:sizeof kDiscordMarkWebp freeWhenDone:NO]];
	if (!mark) return nil;
	UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(pt, pt)];
	return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		[mark drawInRect:CGRectMake(0, 0, pt, pt)];
		[color setFill];
		UIRectFillUsingBlendMode(CGRectMake(0, 0, pt, pt), kCGBlendModeSourceIn);
	}];
}
#else
static NSImage *GithubMark(CGFloat pt, NSColor *color)	// 2026-11-08
{
	NSImage *mark = [[NSImage alloc] initWithData:[NSData dataWithBytesNoCopy:(void *)kGithubMarkPng length:sizeof kGithubMarkPng freeWhenDone:NO]];
	if (!mark) return nil;
	return [NSImage imageWithSize:NSMakeSize(pt, pt) flipped:NO drawingHandler:^BOOL(NSRect rect) {
		[mark drawInRect:rect];
		[color setFill];
		NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn);
		return YES;
	}];
}
static NSImage *DiscordMark(CGFloat pt, NSColor *color)
{
	NSImage *mark = [[NSImage alloc] initWithData:[NSData dataWithBytesNoCopy:(void *)kDiscordMarkWebp length:sizeof kDiscordMarkWebp freeWhenDone:NO]];
	if (!mark) return nil;
	return [NSImage imageWithSize:NSMakeSize(pt, pt) flipped:NO drawingHandler:^BOOL(NSRect rect) {
		[mark drawInRect:rect];
		[color setFill];
		NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn);
		return YES;
	}];
}
#endif

// ---------------------------------------------------------------- the first-start reminder (2026-11-10)
// The user, from a Chinese player: a "free forever" reminder with the project's page, "so it'll remind them the first time they open
// the launcher". MPLFreeNote (iOS below, the Mac's in launcher_mac.mm) is a card over the launcher the first time it shows: the sealed
// title and note (compat_FnPart: in the language the loading screen's note shows in, never translated: l10n.mm leaves any text with
// sealed words in it as it is), the project's page (GithubLink) under the sealed words before it, OPEN PAGE and OK. Only OK, OPEN PAGE,
// Esc or a controller's A / B / X close it, not a tap beside it; it's then not shown again (kFreeNoteSeen, the app's defaults). A copy
// whose link was patched shows no page line and no OPEN PAGE. MACPORT_FREE_NOTE=1 shows it anyway (tests, the harness).
static NSString *const kFreeNoteSeen = @"freeNoteSeen";
static bool FreeNoteForced(void)
{
	const char *env = getenv("MACPORT_FREE_NOTE");
	return env && atoi(env) == 1;
}
static bool FreeNoteDue(void)
{
	if (FreeNoteForced()) return true;
	return ![NSUserDefaults.standardUserDefaults boolForKey:kFreeNoteSeen] && compat_FnPart(0).length && compat_FnPart(1).length;
}
static void FreeNoteSeen(void) { [NSUserDefaults.standardUserDefaults setBool:YES forKey:kFreeNoteSeen]; }
// The page's line: the sealed words before the link, then the address without its scheme, in one text, so a translation file can't
// swap the address shown either (l10n.mm leaves a text with sealed words in it as it is)
static NSString *FreeNoteAddress(NSString *link)
{
	NSString *s = link ?: @"";
	const NSRange scheme = [s rangeOfString:@"://"];
	if (scheme.location != NSNotFound) s = [s substringFromIndex:NSMaxRange(scheme)];
	while ([s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
	return s;
}

#if TARGET_OS_IPHONE
@interface MPLFreeNote : UIView <MPPadTarget>
+ (MPLFreeNote *)showIn:(UIView *)host;
@end
@implementation MPLFreeNote
{
	UIView *_card;
	UILabel *_title, *_note, *_page;
	UIImageView *_mark;
	UIButton *_open, *_ok;
	NSString *_link;
}
+ (MPLFreeNote *)showIn:(UIView *)host
{
	MPLFreeNote *m = [[MPLFreeNote alloc] initWithFrame:host.bounds];
	m.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	m.alpha = 0;
	[host addSubview:m];
	[m layoutIfNeeded];
	[UIView animateWithDuration:0.25 animations:^{ m.alpha = 1; }];
	MPPadPush(m);
	UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, m->_title);
	return m;
}
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.backgroundColor = Hex(0x000000, 0.7);
	self.accessibilityViewIsModal = YES;
	_link = GithubLink();
	_card = [UIView new];
	_card.backgroundColor = Hex(0x1C1C1C);
	_card.layer.shadowColor = UIColor.blackColor.CGColor;
	_card.layer.shadowOpacity = 0.6;
	_card.layer.shadowRadius = 16;
	_title = Label(Font(18, UIFontWeightBold), UIColor.whiteColor);
	_title.numberOfLines = 0;
	_title.text = compat_FnPart(1);
	_title.accessibilityTraits = UIAccessibilityTraitHeader;
	_note = Label(Font(14, UIFontWeightRegular), Hex(0xD8D8D8));
	_note.numberOfLines = 0;
	_note.text = compat_FnPart(0);
	for (UIView *v in @[_title, _note]) [_card addSubview:v];
	if (_link)
	{
		_mark = [[UIImageView alloc] initWithImage:GithubMark(24, UIColor.whiteColor)];
		_page = Label(Font(12, UIFontWeightRegular), Hex(kGrey));
		_page.numberOfLines = 0;
		NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:[compat_FnPart(2) stringByAppendingString:@"\n"]
			attributes:@{NSFontAttributeName: Font(12, UIFontWeightRegular), NSForegroundColorAttributeName: Hex(kGrey)}];
		[a appendAttributedString:[[NSAttributedString alloc] initWithString:FreeNoteAddress(_link)
			attributes:@{NSFontAttributeName: Font(14, UIFontWeightSemibold), NSForegroundColorAttributeName: Hex(kYellow)}]];
		_page.attributedText = a;
		_page.accessibilityTraits = UIAccessibilityTraitLink;
		_page.userInteractionEnabled = YES;
		[_page addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openPage)]];
		_open = MessageButton(@"OPEN PAGE", NO, self, @selector(openPage));
		for (UIView *v in @[_mark, _page, _open]) [_card addSubview:v];
	}
	_ok = MessageButton(@"OK", YES, self, @selector(close));
	[_card addSubview:_ok];
	[self addSubview:_card];
	return self;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGRect b = self.bounds;
	const UIEdgeInsets safe = self.safeAreaInsets;
	const CGFloat w = fmin(520, b.size.width - safe.left - safe.right - 32), pad = 22, inner = w - pad * 2;
	const CGFloat titleH = ceil([_title sizeThatFits:CGSizeMake(inner, CGFLOAT_MAX)].height);
	const CGFloat noteH = ceil([_note sizeThatFits:CGSizeMake(inner, CGFLOAT_MAX)].height);
	CGFloat y = pad;
	_title.frame = CGRectMake(pad, y, inner, titleH);
	y += titleH + 10;
	_note.frame = CGRectMake(pad, y, inner, noteH);
	y += noteH;
	if (_page)
	{
		const CGFloat pageH = fmax(28, ceil([_page sizeThatFits:CGSizeMake(inner - 36, CGFLOAT_MAX)].height));
		y += 16;
		_mark.frame = CGRectMake(pad, y + round((pageH - 24) / 2), 24, 24);
		_page.frame = CGRectMake(pad + 36, y, inner - 36, pageH);
		y += pageH;
	}
	y += 20;
	_ok.frame = CGRectMake(w - pad - 96, y, 96, 34);
	_open.frame = CGRectMake(w - pad - 96 - 10 - 120, y, 120, 34);
	y += 34 + pad;
	_card.frame = CGRectMake(round(safe.left + (b.size.width - safe.left - safe.right - w) / 2), round((b.size.height - y) / 2), w, y);
}
- (void)openPage
{
	if (_link) [UIApplication.sharedApplication openURL:[NSURL URLWithString:_link] options:@{} completionHandler:nil];
	[self close];
}
- (void)close
{
	if (!self.superview) return;
	FreeNoteSeen();
	MPPadPop(self);
	[UIView animateWithDuration:0.2 animations:^{ self.alpha = 0; } completion:^(BOOL) { [self removeFromSuperview]; }];
}
- (BOOL)accessibilityPerformEscape { [self close]; return YES; }
- (void)padPressed:(MPPadButton)button	// A or B: OK; X: OPEN PAGE
{
	if (button == MPPadA || button == MPPadB) [self close];
	else if (button == MPPadX && _link) [self openPage];
}
@end
#endif

// What a player typed: an address, address:port, [IPv6]:port; a pasted link's scheme and slashes go
static std::string ServerSpecFrom(NSString *typed)
{
	NSString *s = [typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
	const NSRange scheme = [s rangeOfString:@"://"];
	if (scheme.location != NSNotFound) s = [s substringFromIndex:NSMaxRange(scheme)];
	while ([s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
	return s.UTF8String ?: "";
}
static NSString *ServerJoinNote()	// the Join list's line on the server, "" with none
{
	if (online_server().empty()) return @"";
	const P2pServerView v = p2p_server_view();
	return [NSString stringWithFormat:@"\nServer %@: %@", v.name.empty() ? U8(v.spec) : [NSString stringWithFormat:@"“%@”", U8(v.name)], U8(v.status)];
}
// The server's public sessions as Join rows, after this network's (where: the server's name)
static void AddServerSessions(std::vector<OnlineNearby> &found)
{
	if (online_server().empty()) return;
	const P2pServerView v = p2p_server_view();
	NSString *build = NSBundle.mainBundle.infoDictionary[@"MacportBuildDate"];
	const std::string mine = [build isKindOfClass:NSString.class] ? build.UTF8String : "dev";
	for (const P2pListed &l : p2p_server_sessions())
	{
		OnlineNearby n;
		n.service = "server:" + l.code;
		n.host = l.name;
		n.invite = p2p_server_target(l.code);
		n.mods = l.mods;
		n.players = l.players;
		n.where = v.name.empty() ? v.spec : v.name;
		n.otherBuild = l.build != mine && l.build != "dev" && mine != "dev";
		n.locked = l.note == kOnlineLockedNote;	// 2026-11-01
		found.push_back(n);
	}
}
static NSString *NearbyDetail(const OnlineNearby &n)	// a Join row's second line
{
	NSString *players = [NSString stringWithFormat:@"%@%d player%@", n.locked ? @"🔒 Password · " : @"", n.players, n.players == 1 ? @"" : @"s"];
	if (n.where.empty()) return [NSString stringWithFormat:@"%@ · %@", players, OnlineModsNote(n)];
	return [NSString stringWithFormat:@"%@ · on %@ · %@", players, U8(n.where),
	        n.otherBuild ? @"another update: both need the same one" : OnlineModsNote(n)];
}

// The kinds of mods the mods folder takes that work in the game (2026-10-27: the tab lists only those; the kinds that
// were never built or tested and the Script Hook V / Windows-only ones are gone, as is GET, which had no catalogue)
static NSArray<NSDictionary *> *ModCatalog()
{
	return @[
		@{@"name": @"Add-on cars", @"category": @"Vehicles", @"symbol": @"car.fill", @"size": @"5-250 MB",
		  @"detail": @"\"Add-On\" car downloads as they come (the Legacy version): IMPORT MOD, then the trainer's Add-on cars."},
		@{@"name": @"Add-on characters", @"category": @"Characters", @"symbol": @"person.crop.circle.badge.plus", @"size": @"2-60 MB",
		  @"detail": @"\"Add-On Ped\" downloads as they come: IMPORT MOD, then the trainer's Skins."},
		@{@"name": @"Clothes", @"category": @"Characters", @"symbol": @"tshirt.fill", @"size": @"1-100 MB",	// 2026-10-30 (game batch 104)
		  @"detail": @"For Michael, Franklin, Trevor or your Online character. \"Replace\" downloads (in a folder named after the character): "
		             "IMPORT MOD, the item they replace looks new. Add-on packs: IMPORT MOD, then the trainer's Clothes page."},
		@{@"name": @"Weapon models", @"category": @"Weapons", @"symbol": @"scope", @"size": @"1-50 MB",	// 2026-11-01: back, checked
		  @"detail": @"Replacement guns: the download's .ydr, _hi.ydr and .ytd files (or its .oiv): IMPORT MOD; they show in first and "
		             "third person. Ones made only for GTA V Enhanced can't load: take the download's Legacy version."},
		@{@"name": @"Add-on maps (.ymap)", @"category": @"World", @"symbol": @"map.fill", @"size": @"< 5 MB",
		  @"detail": @"Forests, buildings and props placed in the world: IMPORT MOD a .zip of the .ymap files."},
		@{@"name": @"Map Editor and Menyoo maps (.xml)", @"category": @"World", @"symbol": @"mappin.and.ellipse", @"size": @"< 1 MB",	// 2026-10-30
		  @"detail": @"Props, people and parked cars placed with Map Editor or Menyoo: IMPORT MOD the .xml (or a .zip with it); they show around you."},
		@{@"name": @"Traffic and population", @"category": @"World", @"symbol": @"person.3.fill", @"size": @"< 1 MB",
		  @"detail": @"More or fewer people and cars: IMPORT MOD the download's .zip; with several variants, switch one on."},
		@{@"name": @"Gore and handling packs (.oiv)", @"category": @"Gameplay", @"symbol": @"shippingbox.fill", @"size": @"1-60 MB",
		  @"detail": @"OpenIV packages that change the game's files (blood and gore, car handling): IMPORT MOD the .oiv or its .zip."},
		@{@"name": @"Translations", @"category": @"Language", @"symbol": @"character.bubble.fill", @"size": @"1-30 MB",
		  @"detail": @"The game's text in another language (.oxt, .gxt2, american_rel.rpf or an .oiv), played in English: IMPORT MOD the download. "
		             "Letters the game's fonts lack come from the system's."},
	];
}

// 2026-11-02 (the user's list: "filtering through mods section in launcher (tags)"): what a mod is, as the MODS tab's tags
// name it: an installed one's from what it holds (InstalledMods: cars, characters, clothes, maps, a language, a GTA Online
// update's pack, off), a catalogue card's from its category; in the order the tags row shows them
static NSArray<NSString *> *const kModTagOrder = @[@"Vehicles", @"Characters", @"Clothes", @"World", @"Weapons", @"Gameplay", @"Language",
                                                   @"GTA Online", @"Replacements", @"Off"];
static NSArray<NSString *> *ModTags(NSDictionary *mod, bool catalogue)
{
	if (catalogue) return @[mod[@"category"] ?: @"Gameplay"];
	NSMutableArray<NSString *> *tags = [NSMutableArray array];
	NSString *kind = mod[@"kind"], *name = [mod[@"name"] lowercaseString];
	if ([kind isEqualToString:@"addon"])
	{
		if ([mod[@"vehicles"] count]) [tags addObject:@"Vehicles"];
		if ([mod[@"peds"] count]) [tags addObject:@"Characters"];
		if ([mod[@"clothes"] count]) [tags addObject:@"Clothes"];
		if ([mod[@"maps"] intValue] > 0) [tags addObject:@"World"];
		NSString *bare = [name hasPrefix:@"_"] ? [name substringFromIndex:1] : name;	// (an off one's name starts with _)
		if ([bare hasPrefix:@"mp"]) [tags addObject:@"GTA Online"];	// the mods releases' packs of the updates (mpheist, ...)
	}
	else if ([kind isEqualToString:@"placements"])
		[tags addObject:@"World"];
	else if ([kind isEqualToString:@"scripthook"])	// 2026-11-03: the ScriptHook pack
		[tags addObject:@"Gameplay"];
	else if ([kind isEqualToString:@"native"])	// 2026-11-03: its mod.json's tags of these, else Gameplay
	{
		NSDictionary *j = [mod[@"json"] isKindOfClass:NSDictionary.class] ? mod[@"json"] : @{};
		for (id tag in [j[@"tags"] isKindOfClass:NSArray.class] ? j[@"tags"] : @[])
			if ([kModTagOrder containsObject:tag] && ![tag isEqual:@"Off"]) [tags addObject:tag];
		if (!tags.count) [tags addObject:@"Gameplay"];
	}
	else if ([mod[@"language"] length])
		[tags addObject:@"Language"];
	else
		[tags addObject:@"Replacements"];
	if (![mod[@"on"] boolValue]) [tags addObject:@"Off"];
	return tags;
}

// ---------------------------------------------------------------- saves (2026-10-22)
// The game's save slots (savegame_defines.h): 15 manual ones, SGTA50000..SGTA50014, and the autosave, SGTA50015, each
// with the game's own .bak copy, in Rockstar Games/GTA V/Default (the profile folder without Social Club). A PC save
// (Steam, Epic, Rockstar's launcher, the Mac) is the same file: a 4-byte header, the save's title in UTF-16 from byte 4
// ("Complications (3.2%) - 10/20/26 22:03:24", 128 characters at most), the game's encrypted data from byte 0x104.
static const int kSaveSlots = 16, kAutosaveSlot = 15;
static NSString *SaveDir() { return [UserDir() stringByAppendingPathComponent:@"Default"]; }
static NSString *SlotFile(int slot) { return [NSString stringWithFormat:@"SGTA5%04d", slot]; }
static NSString *SlotName(int slot) { return slot == kAutosaveSlot ? @"Autosave" : [NSString stringWithFormat:@"Slot %d", slot + 1]; }
// A title's two halves as the game's Load Game menu shows them: "Complications (3.2%)" and the date it wrote
// ("10/20/26 22:03:24"); a title without " - " stays whole
static NSArray<NSString *> *TitleParts(NSString *title)
{
	const NSRange r = [title rangeOfString:@" - " options:NSBackwardsSearch];
	if (r.location == NSNotFound || !r.location) return @[title, @""];
	return @[[title substringToIndex:r.location], [title substringFromIndex:NSMaxRange(r)]];
}
static NSString *TitleIn(const uint8_t *b, NSUInteger length)	// the title in a save's first bytes, or nil
{
	if (length < 0x104 || b[0] || b[1]) return nil;
	NSUInteger n = 0;
	for (; n < 128; n++)
	{
		const unichar c = (unichar)(b[4 + 2 * n] | b[5 + 2 * n] << 8);
		if (!c) break;
		if (c < 0x20) return nil;
	}
	if (n < 2 || n == 128) return nil;
	return [[NSString alloc] initWithBytes:b + 4 length:n * 2 encoding:NSUTF16LittleEndianStringEncoding];
}
static NSString *SaveTitle(NSData *d)	// nil unless d is a whole save (PC saves are about 520 KB)
{
	if (d.length < 64 * 1024 || d.length > 16 * 1024 * 1024) return nil;
	return TitleIn((const uint8_t *)d.bytes, d.length);
}
// What each slot holds: its title and date, or NSNull for an empty one
static NSArray *SaveSlots()
{
	NSMutableArray *slots = [NSMutableArray array];
	for (int i = 0; i < kSaveSlots; i++)
	{
		NSString *path = [SaveDir() stringByAppendingPathComponent:SlotFile(i)];
		NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
		NSData *head = [h readDataOfLength:0x104];
		[h closeFile];
		NSString *title = head ? TitleIn((const uint8_t *)head.bytes, head.length) : nil;
		NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
		[slots addObject:title ? @{@"title": title, @"date": date ?: NSDate.distantPast} : (id)NSNull.null];
	}
	return slots;
}
// Puts a save into a slot. What the slot held moves (with its .bak) to Rockstar Games/GTA V/Replaced saves/<stamp>
// first, so nothing is lost. Returns nil, or what went wrong.
static NSString *ImportSave(NSData *data, int slot, NSString *stamp)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSError *error = nil;
	if (![fm createDirectoryAtPath:SaveDir() withIntermediateDirectories:YES attributes:nil error:&error]) return error.localizedDescription;
	NSString *keep = [[UserDir() stringByAppendingPathComponent:@"Replaced saves"] stringByAppendingPathComponent:stamp];
	for (NSString *name in @[SlotFile(slot), [SlotFile(slot) stringByAppendingString:@".bak"]])
	{
		NSString *path = [SaveDir() stringByAppendingPathComponent:name];
		if (![fm fileExistsAtPath:path]) continue;
		if (![fm createDirectoryAtPath:keep withIntermediateDirectories:YES attributes:nil error:&error]
		    || ![fm moveItemAtPath:path toPath:[keep stringByAppendingPathComponent:name] error:&error])
			return error.localizedDescription;
	}
	if (![data writeToFile:[SaveDir() stringByAppendingPathComponent:SlotFile(slot)] options:NSDataWritingAtomic error:&error])
		return error.localizedDescription;
	fprintf(stderr, "[launcher] save imported into %s (%lu bytes)\n", SlotFile(slot).UTF8String, (unsigned long)data.length);
	return nil;
}
// The slot a file's own name says (SGTA50003 -> 3), or -1
static int SlotFromName(NSString *name)
{
	int slot = -1;
	char tail;
	if (sscanf(name.uppercaseString.UTF8String, "SGTA5%4d%c", &slot, &tail) != 1 || slot < 0 || slot >= kSaveSlots) return -1;
	return slot;
}

#if TARGET_OS_IPHONE
static void ApplyVerticalShape(bool session);	// below, with the entry points

@interface MPLauncherViewController : UIViewController <UIScrollViewDelegate, UIDocumentPickerDelegate, MPPadTarget, UIGestureRecognizerDelegate>
- (instancetype)initWithPlay:(void (^)(void))onPlay host:(UIViewController *)host;
@property (nonatomic, copy) void (^onQuit)(void);	// the launcher after Exit Game: the game waits behind it (resume mode)
@end

enum { kPickSaves, kPickMusic, kPickSettings, kPickMods, kPickGta6 };

@implementation MPLauncherViewController
{
	void (^_onPlay)(void);
	__weak UIViewController *_host;
	MPLauncherConfig *_config;
	MPLauncherConfig *_configV, *_config6;	// 2026-11-05: GTA V's and GTA VI's own (game batch 133b); _config is the shown game's
	NSInteger _gameShown;	// the sidebar's pick, which the tabs, the avatar and the accent follow: 0 GTA V, 1 GTA Online, 2 GTA VI
	NSInteger _tab, _category;
	BOOL _launching, _sidebarOpen;
	CGSize _heroSize;

	UIImageView *_hero;
	UIView *_heroDim, *_sidebar, *_gameBar;
	UIImageView *_rstar, *_gameIcon, *_avatar;
	UILabel *_gameTitle;
	UIButton *_sidebarButton;
	UIButton *_discordButton;	// 2026-11-03: the community's Discord (CommunityLink), above the sidebar button
	UILabel *_discordTitle;
	UIButton *_githubButton;	// 2026-11-08: GitHub (GithubLink), above Discord
	UILabel *_githubTitle;
	NSArray<UIButton *> *_tabs;

	UIView *_games, *_data, *_settings, *_mods;
	UIImageView *_logo;
	MPLPlayButton *_play;
	UIButton *_bench, *_next;
	UIScrollView *_tileScroll;
	NSArray<MPLTile *> *_tiles;

	NSArray<UIButton *> *_categoryButtons;
	UILabel *_settingsHeader, *_panelTitle, *_panelDetail;
	UIButton *_undo, *_shareSettings;	// _shareSettings: Import / Export on the graphics pages (2026-10-25)
	UIButton *_languageFolder;			// ... in its place on Language: the languages folder (2026-11-02)
	UIButton *_gta6Folder;				// ... and on GTA VI: its folder (2026-11-08)
	NSInteger _pickPurpose;				// what the document picker is for: kPickSaves, kPickMusic, kPickSettings, kPickMods
	UIScrollView *_rows;
	UIView *_rowsContent;

	UILabel *_dataTitle, *_dataSubtitle;
	UIButton *_files, *_importSave, *_savesBack;
	UIScrollView *_cards;
	UIView *_cardsContent;
	NSDictionary *_scan;	// ready, archives, bytes, patches
	BOOL _showSaves;		// DATA lists the save slots instead of the cards (the SAVES card's tap)

	UILabel *_modsTitle, *_modsSubtitle;
	UIButton *_modsFolder, *_importMod;
	NSMutableArray<UIButton *> *_addonButtons;	// 2026-11-03: the ScriptHook add-on's (modhost.h), on the ScriptHook page
	UIView *_shLine;		// 2026-11-03: the ScriptHook pack's line over the tags (its switch, bin, and the way to its page)
	UIButton *_modsBack;	// the ScriptHook page's way back
	BOOL _showScriptHook;	// MODS shows the ScriptHook page (its scripts, IMPORT SCRIPT, AUTO HEAT) instead of the mods
	UIScrollView *_modsScroll;
	UIView *_modsContent;
	UIScrollView *_modsTags;	// 2026-11-02: the tags over the list (ModTags), the one picked in _modsTag (nil: all)
	NSString *_modsTag;

	MPLToast *_toast;
	MPLMessage *__weak _message;	// 2026-10-29: a notice's whole message, while it's open
	BOOL _importing;		// IMPORT MOD at work (2026-10-28): the notice shows how far, IMPORT MOD and Play wait
	BOOL _quietScan;	// made again for a language pick (2026-10-31): the scan's notice was the first launcher's
	NSTimer *_importTimer;	// ... and reads how far ten times a second
	MPPadFocus *_pad;	// a game controller's focus ring (padfocus.h)

	// GTA Online (2026-10-29): the sidebar's second game
	UIView *_online;
	UIImageView *_onlineIcon, *_onlineLogo;
	UILabel *_onlineTitle, *_onlineWho, *_onlineNote, *_joinTitle, *_joinStatus;
	MPLPlayButton *_onlinePlay;
	UIButton *_onlineEdit, *_pasteInvite, *_enterCode;
	UIButton *_realOnline;	// batch 159: Rockstar's GTA Online (its own scripts) instead of the sandbox
	NSArray<MPLModeCard *> *_modeCards;
	NSInteger _onlineMode;
	UIView *_joinBox;
	UIScrollView *_nearbyScroll;	// 2026-11-03: the rows, scrolled when they're more than the box has room for
	BOOL _nearbyFlash;
	NSMutableArray<UIButton *> *_nearbyRows;
	std::vector<OnlineNearby> _nearbyShown;
	std::string _joinInvite;
	NSString *_joinLabel;
	NSTimer *_nearbyTimer;
	NSInteger _heroKind;	// the page picture drawn: 0 GTA V's, 1 GTA Online's, 2 GTA VI's
	UILabel *__weak _serverDetail;	// 2026-10-31: Settings › GTA Online's server row, kept current every second
	NSTimer *_serverTimer;

	// Grand Theft Auto VI (2026-11-05, game batch 133): the sidebar's third game; its page as GAMES since 2026-11-06 (the
	// presets on its own pictures, a BETA line under Play; its install, folder, start save and HUD switches: Settings › GTA VI)
	UIView *_gta6;
	UIImageView *_gta6Icon, *_gta6Logo;
	UILabel *_gta6Title;
	UIView *_gta6Beta;
	MPLPlayButton *_gta6Play;
	UIScrollView *_gta6TileScroll;
	NSArray<MPLTile *> *_gta6Tiles;
	UIButton *_gta6Next;
	NSDictionary *_gta6Status;
	BOOL _gta6Launch;	// this Play starts GTA VI (MACPORT_GTA6)
}

- (instancetype)initWithPlay:(void (^)(void))onPlay host:(UIViewController *)host
{
	if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
	_onPlay = [onPlay copy];
	_host = host;
	_config = _configV = [MPLauncherConfig new];
	return self;
}

- (UIButton *)textButton:(NSString *)text font:(UIFont *)font color:(UIColor *)color kern:(CGFloat)kern action:(SEL)action
{
	UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
	[b setAttributedTitle:Spaced(text, font, color, kern) forState:UIControlStateNormal];
	[b setAttributedTitle:Spaced(text, font, [color colorWithAlphaComponent:0.6], kern) forState:UIControlStateHighlighted];
	if (action) [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
	return b;
}

- (void)viewDidLoad
{
	[super viewDidLoad];
	UIView *v = self.view;
	v.backgroundColor = UIColor.blackColor;

	_hero = [UIImageView new];
	_hero.contentMode = UIViewContentModeScaleAspectFill;
	_hero.clipsToBounds = YES;
	_heroDim = [UIView new];
	_heroDim.backgroundColor = UIColor.blackColor;
	_heroDim.alpha = 0;
	[v addSubview:_hero];
	[v addSubview:_heroDim];

	// pages
	_games = [UIView new];
	_data = [UIView new];
	_settings = [UIView new];
	_mods = [UIView new];
	_online = [UIView new];
	_gta6 = [UIView new];
	for (UIView *p in @[_games, _data, _settings, _mods, _online, _gta6]) [v addSubview:p];
	[self buildGames];
	[self buildData];
	[self buildSettings];
	[self buildMods];
	[self buildOnline];
	[self buildGta6];

	// sidebar over the pages (it opens over them)
	_sidebar = [UIView new];
	_sidebar.backgroundColor = UIColor.blackColor;
	_sidebar.clipsToBounds = YES;
	_rstar = [[UIImageView alloc] initWithImage:RockstarMark(30)];
	_rstar.isAccessibilityElement = YES;
	_rstar.accessibilityLabel = @"Launcher";
	_gameIcon = [[UIImageView alloc] initWithImage:GameIcon()];
	_gameIcon.contentMode = UIViewContentModeScaleAspectFill;
	_gameIcon.layer.cornerRadius = 7;
	_gameIcon.clipsToBounds = YES;
	_gameBar = [UIView new];
	_gameBar.backgroundColor = Hex(kYellow);
	_gameTitle = Label(Font(13, UIFontWeightSemibold), UIColor.whiteColor);
	_gameTitle.text = @"Grand Theft Auto V";
	_gameTitle.alpha = 0;
	_sidebarButton = [UIButton buttonWithType:UIButtonTypeCustom];
	[_sidebarButton setImage:Symbol(@"sidebar.left", 16, UIImageSymbolWeightRegular, Hex(0xA0A0A0)) forState:UIControlStateNormal];
	_sidebarButton.accessibilityLabel = @"Sidebar";
	[_sidebarButton addTarget:self action:@selector(toggleSidebar) forControlEvents:UIControlEventTouchUpInside];
	// 2026-10-29: made as the app icon above is (tools/make_online_art.swift), so the two logos are the same size
	_onlineIcon = [[UIImageView alloc] initWithImage:BundleImage(@"launcher-online-icon.png") ?: GameIcon()];
	_onlineIcon.contentMode = UIViewContentModeScaleAspectFill;
	_onlineIcon.layer.cornerRadius = 7;
	_onlineIcon.clipsToBounds = YES;
	_onlineIcon.isAccessibilityElement = YES;
	_onlineIcon.accessibilityLabel = @"Grand Theft Auto Online";
	_onlineTitle = Label(Font(13, UIFontWeightSemibold), UIColor.whiteColor);
	_onlineTitle.text = @"Grand Theft Auto Online";	// 2026-11-08
	_onlineTitle.alpha = 0;
	// NEOCITY RP tab (replaces GTA VI 3rd sidebar slot)
	_gta6Icon = [[UIImageView alloc] initWithImage:NeoCitySidebarIcon()];
	_gta6Icon.contentMode = UIViewContentModeScaleAspectFill;
	_gta6Icon.layer.cornerRadius = 7;
	_gta6Icon.clipsToBounds = YES;
	_gta6Icon.isAccessibilityElement = YES;
	_gta6Icon.accessibilityLabel = @"NEOCITY RP";
	_gta6Title = Label(Font(13, UIFontWeightSemibold), UIColor.whiteColor);
	_gta6Title.text = @"NEOCITY RP";
	_gta6Title.alpha = 0;
	_discordButton = [UIButton buttonWithType:UIButtonTypeCustom];
	[_discordButton setImage:DiscordMark(20, Hex(0xA0A0A0)) ?: Symbol(@"bubble.left.and.bubble.right.fill", 16, UIImageSymbolWeightRegular, Hex(0xA0A0A0))
	                forState:UIControlStateNormal];
	_discordButton.accessibilityLabel = @"Discord";
	_discordButton.hidden = !CommunityLink();
	[_discordButton addTarget:self action:@selector(openDiscord) forControlEvents:UIControlEventTouchUpInside];
	_discordTitle = Label(Font(13, UIFontWeightSemibold), UIColor.whiteColor);
	_discordTitle.text = @"Discord";
	_discordTitle.alpha = 0;
	_discordTitle.hidden = _discordButton.hidden;
	_githubButton = [UIButton buttonWithType:UIButtonTypeCustom];	// 2026-11-08
	[_githubButton setImage:GithubMark(20, Hex(0xA0A0A0)) forState:UIControlStateNormal];
	_githubButton.accessibilityLabel = @"GitHub";
	_githubButton.hidden = !GithubLink();
	[_githubButton addTarget:self action:@selector(openGithub) forControlEvents:UIControlEventTouchUpInside];
	_githubTitle = Label(Font(13, UIFontWeightSemibold), UIColor.whiteColor);
	_githubTitle.text = @"GitHub";
	_githubTitle.alpha = 0;
	_githubTitle.hidden = _githubButton.hidden;
	for (UIView *s in @[_rstar, _gameIcon, _onlineIcon, _gta6Icon, _gameBar, _gameTitle, _onlineTitle, _gta6Title, _githubButton, _githubTitle, _discordButton, _discordTitle, _sidebarButton]) [_sidebar addSubview:s];
	[v addSubview:_sidebar];
	UITapGestureRecognizer *gameTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showGames)];
	_gameIcon.userInteractionEnabled = YES;
	[_gameIcon addGestureRecognizer:gameTap];
	_onlineIcon.userInteractionEnabled = YES;
	[_onlineIcon addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showOnline)]];
	_gta6Icon.userInteractionEnabled = YES;
	[_gta6Icon addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showGta6)]];
	__weak MPLauncherViewController *padSelf = self;
	MPPadSetAction(_gameIcon, ^{ [padSelf showGames]; });	// a controller's A (padfocus.h)
	MPPadSetAction(_onlineIcon, ^{ [padSelf showOnline]; });
	MPPadSetAction(_gta6Icon, ^{ [padSelf showGta6]; });

	// tabs and the profile picture
	NSMutableArray *tabs = [NSMutableArray array];
	for (NSNumber *n in @[@(kTabGames), @(kTabMods), @(kTabData), @(kTabSettings)])
	{
		UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
		b.tag = n.integerValue;
		b.accessibilityLabel = TabTitle(b.tag).capitalizedString;
		[b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
		[tabs addObject:b];
		[v addSubview:b];
	}
	_tabs = tabs;
	_avatar = [[UIImageView alloc] initWithImage:GameIcon()];
	_avatar.contentMode = UIViewContentModeScaleAspectFill;
	_avatar.clipsToBounds = YES;
	_avatar.layer.borderColor = Hex(0xFFFFFF, 0.8).CGColor;
	_avatar.layer.borderWidth = 1;
	_avatar.userInteractionEnabled = YES;
	[_avatar addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showData)]];
	MPPadSetAction(_avatar, ^{ [padSelf showData]; });
	[v addSubview:_avatar];

	_toast = [MPLToast new];
	__weak MPLauncherViewController *weakSelf = self;
	_toast.onOpen = ^(NSString *title, NSString *body) {	// 2026-10-29: the whole message
		MPLauncherViewController *me = weakSelf;
		if (me) me->_message = [MPLMessage showTitle:title body:body in:me.view];
	};
	[v addSubview:_toast];

	[self selectTab:kTabGta6 animated:NO];
	[self refreshPresets];
	[self scan];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadTouchSettings) name:@"MacportTouchLayoutChanged" object:nil];
}

- (BOOL)prefersStatusBarHidden { return YES; }

// ------------------------------------------------ a game controller (2026-10-24, padfocus.mm): the d-pad or the left
// stick moves a ring between the page's controls (left / right step a setting), A presses, B goes back, LB / RB change
// tabs, LT / RT the settings' categories, Menu plays (or continues). The ring shows from the first press.
- (void)viewDidAppear:(BOOL)animated
{
	[super viewDidAppear:animated];
	if (!_pad) _pad = [[MPPadFocus alloc] initWithRoot:self.view];
	if (!_launching) MPPadPush(self);
	static bool s_freeNoteLooked;	// 2026-11-10: the first-start reminder, looked at once a run (MPLFreeNote)
	if (!_launching && !s_freeNoteLooked)
	{
		s_freeNoteLooked = true;
		if (FreeNoteDue()) [MPLFreeNote showIn:self.view];
	}
}
- (UIView *)padPage
{
	return _tab == kTabGames ? _games : _tab == kTabData ? _data : _tab == kTabSettings ? _settings : _tab == kTabOnline ? _online : _tab == kTabGta6 ? _gta6 : _mods;
}
- (void)padFocusPreferred
{
	NSArray<UIView *> *all = [_pad candidates];
	UIView *want = nil;
	if (_tab == kTabGames && [all containsObject:_play]) want = _play;
	else if (_tab == kTabGta6 && [all containsObject:_gta6Play]) want = _gta6Play;
	else if (_tab == kTabSettings && _category < (NSInteger)_categoryButtons.count && [all containsObject:_categoryButtons[_category]])
		want = _categoryButtons[_category];
	else	// the page's first stop in reading order
	{
		UIView *page = [self padPage];
		CGRect at = CGRectNull;
		for (UIView *v in all)
		{
			if (![v isDescendantOfView:page]) continue;
			const CGRect r = [v convertRect:v.bounds toView:self.view];
			if (!want || CGRectGetMinY(r) < CGRectGetMinY(at) - 8 ||
			    (fabs(CGRectGetMinY(r) - CGRectGetMinY(at)) <= 8 && CGRectGetMinX(r) < CGRectGetMinX(at)))
			{
				want = v;
				at = r;
			}
		}
	}
	for (UIButton *t in _tabs)	// nothing to press on the page: its tab
		if (!want && t.tag == _tab) want = t;
	[_pad focus:want];
}
- (void)padSelectTab:(NSInteger)step
{
	NSInteger i = 0;
	for (NSUInteger k = 0; k < _tabs.count; k++)
		if (_tabs[k].tag == _tab || (_tabs[k].tag == kTabGames && _tab == kTabGta6)) i = (NSInteger)k;
	do i = (i + step + (NSInteger)_tabs.count) % (NSInteger)_tabs.count;
	while (_tabs[i].hidden);	// 2026-11-05: GTA VI has no MODS
	[self selectTab:_tabs[i].tag animated:YES];
	[self.view layoutIfNeeded];
	[self padFocusPreferred];
}
- (void)padBack
{
	UIView *f = _pad.focused;
	if (_tab == kTabData && _showSaves)
	{
		[self hideSaves];
		[self padFocusPreferred];
	}
	else if (_tab == kTabMods && _showScriptHook)
	{
		[self hideScriptHook];
		[self padFocusPreferred];
	}
	else if (_sidebarOpen) [self toggleSidebar];
	else if (_tab == kTabSettings && f && [f isDescendantOfView:_rows]) [self padFocusPreferred];	// to the categories
	else if (_tab != kTabGames && _tab != kTabGta6)
	{
		[self selectTab:kTabGames animated:YES];	// GTA VI's page while it's shown (selectTab)
		[self.view layoutIfNeeded];
		[self padFocusPreferred];
	}
	else [_toast hide];
}
- (void)padPressed:(MPPadButton)button
{
	if (_launching || !_pad) return;
	UIView *f = _pad.focused;
	if (f && ![[_pad candidates] containsObject:f]) f = nil;	// its page went away
	if (!f && (button <= MPPadRight || button == MPPadA))		// the first press shows the ring
	{
		[self padFocusPreferred];
		return;
	}
	switch (button)
	{
	case MPPadLeft:
	case MPPadRight:
		if ([f isKindOfClass:MPLStepper.class])
			[(MPLStepper *)f step:button == MPPadRight ? 1 : -1];
		else
			[_pad moveBy:CGPointMake(button == MPPadRight ? 1 : -1, 0)];
		break;
	case MPPadUp:
	case MPPadDown:
		[_pad moveBy:CGPointMake(0, button == MPPadDown ? 1 : -1)];
		break;
	case MPPadA:
		[_pad activate];
		break;
	case MPPadB:
		[self padBack];
		break;
	case MPPadLB:
	case MPPadRB:
		[self padSelectTab:button == MPPadRB ? 1 : -1];
		break;
	case MPPadLT:
	case MPPadRT:
		if (_tab == kTabSettings && _config.categories.count)
		{
			const NSInteger n = (NSInteger)_config.categories.count;
			NSInteger next = _category;
			do next = (next + (button == MPPadRT ? 1 : -1) + n) % n;	// past the shown game's hidden ones (2026-11-06)
			while (next != _category && Gta6HidesCategory(_config.categories[next][@"title"]));
			[self showSettingsCategory:next];
			[self.view layoutIfNeeded];
			[self padFocusPreferred];
		}
		break;
	case MPPadMenu:
		[self launch:NO];
		break;
	default:
		break;
	}
}
- (void)padTick { [_pad update]; }
- (void)padRelease	// the game gets the pad back
{
	MPPadPop(self);
	[_pad hide];
}

// ------------------------------------------------ layout
- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	const CGRect b = self.view.bounds;
	const UIEdgeInsets safe = self.view.safeAreaInsets;
	const CGFloat W = b.size.width, H = b.size.height, side = 58, sx = safe.left;
	const CGFloat x0 = sx + side;
	const CGRect content = CGRectMake(x0, 0, W - x0, H);

	_hero.frame = content;
	_heroDim.frame = content;
	const BOOL online = _tab == kTabOnline, gta6 = _gameShown == 2;	// GTA VI's picture behind its Data and Settings too
	const NSInteger heroKind = online ? 1 : gta6 ? 2 : 0;
	if ((!CGSizeEqualToSize(_heroSize, content.size) || _heroKind != heroKind) && content.size.width > 0)
	{
		_heroSize = content.size;
		_heroKind = heroKind;
		_hero.image = online ? OnlineHeroArt(content.size) : gta6 ? Gta6HeroArt(content.size) : HeroArt(content.size);
	}

	_sidebar.frame = CGRectMake(0, 0, sx + (_sidebarOpen ? side + 170 : side), H);
	const CGFloat top = fmax(safe.top, 12);
	_rstar.frame = CGRectMake(sx + (side - 30) / 2, top + 2, 30, 30);
	_gameIcon.frame = CGRectMake(sx + (side - 32) / 2, top + 64, 32, 32);
	_onlineIcon.frame = CGRectMake(sx + (side - 32) / 2, top + 108, 32, 32);
	_gta6Icon.frame = CGRectMake(sx + (side - 32) / 2, top + 152, 32, 32);
	_gameBar.frame = CGRectMake(sx + 2, top + (_gameShown == 1 ? 113 : _gameShown == 2 ? 157 : 69), 3, 22);
	_gameTitle.frame = CGRectMake(sx + side - 2, top + 64, 165, 32);
	_onlineTitle.frame = CGRectMake(sx + side - 2, top + 108, 165, 32);
	_gta6Title.frame = CGRectMake(sx + side - 2, top + 152, 165, 32);
	_sidebarButton.frame = CGRectMake(sx + (side - 40) / 2, H - fmax(safe.bottom, 10) - 40, 40, 40);
	_discordButton.frame = CGRectOffset(_sidebarButton.frame, 0, -46);
	_discordTitle.frame = CGRectMake(sx + side - 2, CGRectGetMinY(_discordButton.frame), 165, 40);
	_githubButton.frame = CGRectOffset(_discordButton.frame, 0, -46);	// 2026-11-08
	_githubTitle.frame = CGRectMake(sx + side - 2, CGRectGetMinY(_githubButton.frame), 165, 40);

	const CGFloat right = W - safe.right - 16;
	_avatar.frame = CGRectMake(right - 28, top, 28, 28);
	_avatar.layer.cornerRadius = 14;
	CGFloat x = right - 28 - 24;
	for (UIButton *t in _tabs.reverseObjectEnumerator)
	{
		if (t.hidden) continue;	// GTA VI has no MODS
		const CGFloat w = [[t attributedTitleForState:UIControlStateNormal] size].width + 8;
		t.frame = CGRectMake(x - w, top - 6, w, 40);
		x -= w + 18;
	}

	_games.frame = content;
	_online.frame = content;
	_gta6.frame = content;
	[self layoutOnline:content.size safe:safe];
	[self layoutGta6:content.size safe:safe];
	const CGRect page = CGRectMake(x0, top + 40, W - x0 - safe.right, H - top - 40 - fmax(safe.bottom, 8));
	_data.frame = page;
	_settings.frame = page;
	_mods.frame = page;
	[self layoutGames:content.size safe:safe];
	[self layoutData];
	[self layoutSettings];
	[self layoutMods];

	const CGSize ts = CGSizeMake(282, 68);
	_toast.bounds = CGRectMake(0, 0, ts.width, ts.height);
	_toast.center = CGPointMake(W - safe.right - 12 - ts.width / 2, H - fmax(safe.bottom, 10) - 4 - ts.height / 2);
}

- (void)toggleSidebar
{
	_sidebarOpen = !_sidebarOpen;
	[UIView animateWithDuration:0.25 animations:^{
		self->_gameTitle.alpha = self->_sidebarOpen ? 1 : 0;
		self->_onlineTitle.alpha = self->_sidebarOpen ? 1 : 0;
		self->_gta6Title.alpha = self->_sidebarOpen ? 1 : 0;
		self->_discordTitle.alpha = self->_sidebarOpen ? 1 : 0;
		self->_githubTitle.alpha = self->_sidebarOpen ? 1 : 0;	// 2026-11-08
		[self.view setNeedsLayout];
		[self.view layoutIfNeeded];
	}];
}

- (void)openDiscord
{
	if (NSString *link = CommunityLink())
		[UIApplication.sharedApplication openURL:[NSURL URLWithString:link] options:@{} completionHandler:nil];
}
- (void)openGithub	// 2026-11-08
{
	if (NSString *link = GithubLink())
		[UIApplication.sharedApplication openURL:[NSURL URLWithString:link] options:@{} completionHandler:nil];
}

// ------------------------------------------------ tabs
- (void)tabTapped:(UIButton *)b { [self selectTab:b.tag == kTabGames && _gameShown == 2 ? kTabGta6 : b.tag animated:YES]; }	// GTA VI's GAMES: its page
- (void)showGames { [self showGame:0]; [self selectTab:kTabGames animated:YES]; }
- (void)showOnline { [self showGame:1]; [self selectTab:kTabOnline animated:YES]; }
- (void)showGta6 { [self showGame:2]; [self selectTab:kTabGta6 animated:YES]; }
// 2026-11-05 (game batch 133b; the user: GTA VI with no MODS, "its own" Settings and Data, the round picture showing the game): the
// sidebar's pick. GTA VI's Settings are its own files (a second MPLauncherConfig while s_launcherGta6 says so; seeded from GTA V's
// the first time), its Data its own folder; what's drawn then takes its accent. A change not yet saved is saved as the game changes.
- (void)showGame:(NSInteger)game
{
	if (game == _gameShown) return;
	const bool gta6 = game == 2;
	if (gta6 != s_launcherGta6)
	{
		if (!_onQuit && _config.anyDirty)
			if (NSString *failed = [_config saveWithBenchmark:NO]) fprintf(stderr, "[launcher] not saved: %s\n", failed.UTF8String);
		s_launcherGta6 = gta6;
		if (gta6 && !_config6)
		{
			Gta6SeedSettings();
			_config6 = [MPLauncherConfig new];
		}
		_config = gta6 ? _config6 : _configV;
		_heroSize = CGSizeZero;	// drawn again: GTA VI's picture behind its Data and Settings
		[self reloadRows];
		[self refreshPresets];
	}
	_gameShown = game;
	_avatar.image = (game == 2 ? BundleImage(@"launcher-gta6-icon.png") : game == 1 ? BundleImage(@"launcher-online-icon.png") : nil) ?: GameIcon();
	_avatar.accessibilityLabel = game == 2 ? @"Grand Theft Auto VI" : game == 1 ? @"GTA Online" : @"Grand Theft Auto V";
	_gameBar.backgroundColor = Hex(kYellow);
	for (UIButton *t in _tabs) t.hidden = gta6 && t.tag == kTabMods;	// its mods are its install, no MODS page
	[self.view setNeedsLayout];
}
- (void)showData { [self selectTab:kTabData animated:YES]; }
- (void)showSettingsCategory:(NSInteger)category
{
	_category = category;
	[self reloadRows];
	[self selectTab:kTabSettings animated:YES];
}
- (void)selectTab:(NSInteger)tab animated:(BOOL)animated
{
	// 2026-11-05: the page and the game agree: GAMES while GTA VI is shown is its page, its page or Online's picks that game
	if ((tab == kTabGames || tab == kTabMods) && _gameShown == 2) tab = kTabGta6;	// GTA VI has no MODS
	else if (tab == kTabGames && _gameShown == 1) [self showGame:0];	// Online's GAMES: GTA V's page
	if (tab == kTabGta6 && _gameShown != 2) [self showGame:2];
	if (tab == kTabOnline && _gameShown != 1) [self showGame:1];
	_tab = tab;
	for (UIButton *t in _tabs)
	{
		NSString *title = TabTitle(t.tag);
		UIColor *c = t.tag == tab || (t.tag == kTabGames && tab == kTabGta6) ? UIColor.whiteColor : Hex(0xFFFFFF, 0.62);
		[t setAttributedTitle:Spaced(title, Font(13, UIFontWeightBold), c, 1.2) forState:UIControlStateNormal];
		[t setAttributedTitle:Spaced(title, Font(13, UIFontWeightBold), [c colorWithAlphaComponent:0.6], 1.2) forState:UIControlStateHighlighted];
		t.accessibilityTraits = UIAccessibilityTraitButton | (t.tag == tab ? UIAccessibilityTraitSelected : 0);
	}
	if (tab == kTabData)
	{
		_showSaves = NO;	// the DATA tab (again) shows the cards
		[self reloadData];
	}
	if (tab == kTabMods)
	{
		_showScriptHook = NO;	// the MODS tab (again) shows the mods
		[self reloadMods];
	}
	if (tab == kTabOnline) [self reloadOnline];
	if (tab == kTabGta6) [self reloadGta6];
	online_browse(tab == kTabOnline);	// nearby sessions, while the Online page shows
	if (tab != kTabGames) [_toast hideIfPassing];
	if (tab == kTabSettings && _onQuit) [self settingsLocked];	// shown, but read-only (below)
	void (^apply)(void) = ^{
		self->_games.alpha = tab == kTabGames;
		self->_data.alpha = tab == kTabData;
		self->_settings.alpha = tab == kTabSettings;
		self->_mods.alpha = tab == kTabMods;
		self->_online.alpha = tab == kTabOnline;
		self->_gta6.alpha = tab == kTabGta6;
		self->_heroDim.alpha = tab == kTabGames || tab == kTabOnline || tab == kTabGta6 ? 0 : 0.84;
	};
	_online.userInteractionEnabled = tab == kTabOnline;
	_gta6.userInteractionEnabled = tab == kTabGta6;
	_games.userInteractionEnabled = tab == kTabGames;
	_data.userInteractionEnabled = tab == kTabData;
	_mods.userInteractionEnabled = tab == kTabMods;
	_settings.userInteractionEnabled = tab == kTabSettings && !_onQuit;
	_rows.alpha = _onQuit ? 0.45 : 1;	// resume mode: read-only, see settingsLocked
	if (animated) [UIView animateWithDuration:0.22 animations:apply];
	else apply();
	[self.view setNeedsLayout];
}

// ------------------------------------------------ GAMES
- (void)buildGames
{
	_logo = [[UIImageView alloc] initWithImage:LogoImage()];
	_logo.contentMode = UIViewContentModeScaleAspectFit;
	_logo.isAccessibilityElement = YES;
	_logo.accessibilityLabel = @"Grand Theft Auto V";
	[_games addSubview:_logo];

	_play = [MPLPlayButton new];
	[_play setTitle:_onQuit ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	[_play addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
	[_games addSubview:_play];

	// after Exit Game (resume mode) the link under Play quits instead: the game is still loaded, a benchmark would need a new start
	_bench = [UIButton buttonWithType:UIButtonTypeCustom];
	NSMutableAttributedString *link = [Spaced(_onQuit ? @"Quit the game " : @"Run the benchmark ", Font(11.5, UIFontWeightMedium), UIColor.whiteColor, 0) mutableCopy];
	NSTextAttachment *arrow = [NSTextAttachment new];
	arrow.image = Symbol(_onQuit ? @"xmark.square" : @"arrow.up.forward.square", 10, UIImageSymbolWeightRegular, UIColor.whiteColor);
	[link appendAttributedString:[NSAttributedString attributedStringWithAttachment:arrow]];
	[_bench setAttributedTitle:link forState:UIControlStateNormal];
	_bench.accessibilityLabel = _onQuit ? @"Quit the game" : @"Run the benchmark";
	_bench.accessibilityHint = _onQuit ? @"Closes Grand Theft Auto V" : @"Starts the game's built-in benchmark once, with these settings";
	[_bench addTarget:self action:_onQuit ? @selector(quitTapped) : @selector(benchmarkTapped) forControlEvents:UIControlEventTouchUpInside];
	[_games addSubview:_bench];

	_tileScroll = [UIScrollView new];
	_tileScroll.showsHorizontalScrollIndicator = NO;
	_tileScroll.alwaysBounceHorizontal = YES;
	_tileScroll.clipsToBounds = YES;
	_tileScroll.delegate = self;
	NSMutableArray *tiles = [NSMutableArray array];
	for (NSDictionary *p in Presets())
	{
		MPLTile *t = [[MPLTile alloc] initWithPreset:p];
		[t addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
		[_tileScroll addSubview:t];
		[tiles addObject:t];
	}
	_tiles = tiles;
	[_games addSubview:_tileScroll];

	_next = [UIButton buttonWithType:UIButtonTypeCustom];
	_next.backgroundColor = Hex(0x111111, 0.85);
	_next.layer.cornerRadius = 17;
	_next.layer.borderColor = Hex(0xFFFFFF, 0.25).CGColor;
	_next.layer.borderWidth = 1;
	[_next setImage:Symbol(@"chevron.right", 14, UIImageSymbolWeightBold, UIColor.whiteColor) forState:UIControlStateNormal];
	_next.accessibilityLabel = @"More presets";
	[_next addTarget:self action:@selector(nextTiles) forControlEvents:UIControlEventTouchUpInside];
	[_games addSubview:_next];
}


// The GAMES page's places, which the GTA Online page takes as well (2026-10-29, the user: the two pages alike): the
// logo's box (by the GTA V logo's proportions), Play, the link under it, and the cards' left edge, top and height
struct MPLGamePlaces { CGRect logo, play, link; CGFloat cardsX, cardTop, cardH; };
- (MPLGamePlaces)gamePlaces:(CGSize)size
{
	const CGFloat W = size.width, H = size.height;
	const CGSize logoSize = _logo.image.size;
	const CGFloat k = IsPad() ? 1.4 : 1;	// an iPad's screen has room for a bigger logo and cards
	const CGFloat logoW = fmin(230 * k, W * 0.28), logoH = logoW * logoSize.height / fmax(1, logoSize.width);
	const CGFloat btnW = logoW * 0.9, btnH = IsPad() ? 52 : 46;
	const CGFloat block = logoH + 16 + btnH + 4 + 26;
	const CGFloat y = fmax(52, (H - block) / 2 + 12);
	MPLGamePlaces p;
	p.logo = CGRectMake(28, y, logoW, logoH);
	p.play = CGRectMake(28 + (logoW - btnW) / 2, y + logoH + 16, btnW, btnH);
	p.link = CGRectMake(p.play.origin.x - 10, CGRectGetMaxY(p.play) + 4, btnW + 20, 26);
	p.cardsX = 28 + logoW + 32;
	p.cardH = fmin(200 * k, H * 0.475);
	p.cardTop = fmax(60, (H - p.cardH) / 2 - 2);
	return p;
}
- (void)layoutGames:(CGSize)size safe:(UIEdgeInsets)safe
{
	const CGFloat W = size.width;
	const MPLGamePlaces p = [self gamePlaces:size];
	_logo.frame = p.logo;
	_play.frame = p.play;
	_bench.frame = p.link;

	const CGFloat tilesX = p.cardsX, tileH = p.cardH, tileTop = p.cardTop;
	_tileScroll.frame = CGRectMake(tilesX, tileTop - 6, W - tilesX, tileH + 12);
	CGFloat x = 0;
	for (MPLTile *t in _tiles)
	{
		const CGFloat w = [t.preset[@"wide"] boolValue] ? tileH * 1.28 : tileH * 0.80;
		t.frame = CGRectMake(x, 6, w, tileH);
		x += w + 12;
	}
	_tileScroll.contentSize = CGSizeMake(x + safe.right + 8, tileH + 12);
	_next.frame = CGRectMake(W - fmax(safe.right - 4, 24) - 17, tileTop + (tileH - 26) / 2 - 17, 34, 34);	// at the edge, over the next card
	[self scrollViewDidScroll:_tileScroll];
}
- (void)scrollViewDidScroll:(UIScrollView *)sv
{
	if (sv != _tileScroll && sv != _gta6TileScroll) return;	// GAMES's cards, or GTA VI's (2026-11-06)
	UIButton *next = sv == _tileScroll ? _next : _gta6Next;
	const BOOL atEnd = sv.contentOffset.x + sv.bounds.size.width >= sv.contentSize.width - 4;
	[UIView animateWithDuration:0.15 animations:^{ next.alpha = atEnd ? 0 : 1; }];
}
- (void)nextTiles { [self nextTilesIn:_tileScroll tiles:_tiles]; }
- (void)nextTilesIn:(UIScrollView *)sv tiles:(NSArray<MPLTile *> *)tiles
{
	const CGFloat maxX = fmax(0, sv.contentSize.width - sv.bounds.size.width);
	CGFloat target = maxX;
	for (MPLTile *t in tiles)	// the first card that isn't fully in view
		if (CGRectGetMaxX(t.frame) > sv.contentOffset.x + sv.bounds.size.width - 40) { target = fmin(maxX, t.frame.origin.x); break; }
	[sv setContentOffset:CGPointMake(target, 0) animated:YES];
}

// Resume mode: the game is running, and it reads its settings when it starts
- (BOOL)settingsLocked
{
	if (!_onQuit) return NO;
	[_toast showTitle:@"The game is still running"
	             body:@"These apply when it starts. Quit it to change them here, or use its pause menu." sticky:NO];
	return YES;
}
- (void)tileTapped:(MPLTile *)tile
{
	if (self.settingsLocked) return;
	NSDictionary *p = tile.preset;
	NSDictionary *values = p[@"values"];
	if (!values.count) { [self showSettingsCategory:0]; return; }
	for (NSString *key in values) [_config[key] choose:PresetValue(p, key)];
	[self refreshPresets];
	[self reloadRows];
	NSString *note = _config.hasXml ? @"Fine-tune it on the Settings page; Play saves it." : @"Graphics apply once the game has made its settings file (after its first start).";
	if ([p[@"exact"] boolValue])	// 2026-11-21: a 2 GB device's cards (TwoGBValues)
	{
		[_toast showTitle:[NSString stringWithFormat:@"%@ selected", p[@"name"]]
		             body:[NSString stringWithFormat:@"On a 2 GB %@ every card is the same: the settings tested on an iPhone 6s, 800 × 450 at 24 FPS "
		                   @"with the lowest detail. Raise what you like on the Settings page; Play saves it.%@", DeviceWord(),
		                   _config.hasXml ? @"" : @" Graphics apply once the game has made its settings file (after its first start)."]
		           sticky:NO];
		return;
	}
	NSArray<NSString *> *capped = p[@"capped"];
	NSString *kept = capped.count ? [NSString stringWithFormat:@" Kept to this %@'s memory: %@.", DeviceWord(), [capped componentsJoinedByString:@", "]] : @"";
#if MACPORT_METAL
	NSString *a12 = A12Path() ? [NSString stringWithFormat:@" DirectX 10: the %@'s experimental path.", ChipName()] : @"";
#else
	NSString *a12 = A12Path() ? @" DirectX 10: the A12's experimental path." : @"";
#endif
	[_toast showTitle:[NSString stringWithFormat:@"%@ selected", p[@"name"]]
	             body:[NSString stringWithFormat:@"Made for this %@ (%@, %@ GPU class) and the %@ of memory iOS gives the game.%@ %@%@",
	                   DeviceWord(), DeviceName(), GpuClassName(GpuClass()), LimitText(), kept, note, a12] sticky:NO];
}
// the card whose values all match lights up; none matching is Custom. GTA VI's page has the same cards (2026-11-06): both
// rows follow the shown game's settings (_config)
- (void)refreshPresets
{
	for (NSArray<MPLTile *> *row in @[_tiles ?: @[], _gta6Tiles ?: @[]])
	{
		MPLTile *match = nil;
		for (MPLTile *t in row)
		{
			NSDictionary *values = t.preset[@"values"];
			BOOL all = values.count > 0;
			for (NSString *key in values)
			{
				MPLSetting *s = _config[key];
				if (s.available && !s.locked && !SameValue(s.value, PresetValue(t.preset, key))) { all = NO; break; }
			}
			// the 2 GB set's cards are all alike (2026-11-21): the RECOMMENDED one lights up
			if (all && (!match || ([t.preset[@"exact"] boolValue] && t.preset[@"badge"]))) match = t;
		}
		for (MPLTile *t in row) t.active = match ? t == match : ![t.preset[@"values"] count];
	}
}

- (void)playTapped { [self launch:NO]; }
- (void)benchmarkTapped { [self launch:YES]; }
- (void)quitTapped
{
	if (_launching || _importing) return;	// an import half done would leave its pieces in the mods folder
	_launching = YES;
	[self padRelease];
	[_play setTitle:@"QUITTING" symbol:nil busy:YES];
	fprintf(stderr, "[launcher] quit\n");
	void (^onQuit)(void) = _onQuit;
	_onQuit = nil;
	if (onQuit) onQuit();	// the game exits behind the launcher; the app closes with it
}
- (void)launch:(BOOL)benchmark
{
	if (_launching || _importing) return;	// the game reads the mods folder as it starts: the import first
	if (!compat_FnOk() || !compat_ArtOk())	// 2026-11-08: an altered copy doesn't start (the note itself is on the game's loading
		// screen); 2026-11-13 (batch 153): nor one with altered pictures (launcherseal.mm)
	{
		[_toast showTitle:@"This copy was altered" body:compat_FnLine() sticky:YES];
		return;
	}
	if (_onQuit)	// resume mode: back to the game, which waited in its pause menu; nothing to write
	{
		_launching = YES;
		[self padRelease];
		[_play setTitle:@"CONTINUE" symbol:nil busy:YES];
		fprintf(stderr, "[launcher] continue\n");
		void (^onPlay)(void) = _onPlay;
		_onPlay = nil;
		_onQuit = nil;
		[UIView animateWithDuration:0.3 animations:^{ self.view.alpha = 0; } completion:^(BOOL) {
			[self willMoveToParentViewController:nil];
			[self.view removeFromSuperview];
			[self removeFromParentViewController];
			UIApplication.sharedApplication.idleTimerDisabled = YES;
			if (onPlay) onPlay();
		}];
		return;
	}
	if (_scan && ![_scan[@"ready"] boolValue])
	{
		[_toast showTitle:@"No game data" body:[NSString stringWithFormat:@"Move the GTAV folder to Files > On My %@ > GTA V, then open the app again.", DeviceWord()] sticky:YES];
		return;
	}
	_launching = YES;
	[self padRelease];
	[_play setTitle:benchmark ? @"BENCHMARK" : @"LAUNCHING" symbol:nil busy:YES];
	Gta6SetLaunch(_gta6Launch);	// 2026-11-05 (game batch 133): GTA VI's Play, or GTA V's (and GTA Online's) without its mods
	if (_gta6Launch) fprintf(stderr, "[launcher] Grand Theft Auto VI\n");
	NSString *failed = [_config saveWithBenchmark:benchmark];
	if (failed) fprintf(stderr, "[launcher] not saved: %s\n", failed.UTF8String);
	ApplyVerticalShape(false);	// the upright Resolution follows as the game starts (launcher_apply_vertical)
	if ([_config[@"metalhud"].value isEqualToString:@"1"])
	{
		CALayer *layer = _host.view.layer;
		// 2026-10-31 (a tester's screenshot: "Detected high number of interleaved blit command encoder ..." and "... render
		// passes with similar attachments" over the radar): the HUD without Apple's performance insights, which are about
		// how DXMT encodes the game's frames, nothing a player can change
		setenv("MTL_HUD_INSIGHTS_ENABLED", "0", 1);
		if (@available(iOS 16.0, *))	// (iOS 15: no such property; the environment variable above still applies)
			if ([layer isKindOfClass:CAMetalLayer.class])
				((CAMetalLayer *)layer).developerHUDProperties = @{@"mode": @"default", @"MTL_HUD_INSIGHTS_ENABLED": @"0"};
	}
	fprintf(stderr, "[launcher] %s\n", benchmark ? "benchmark" : "play");
	void (^onPlay)(void) = _onPlay;
	_onPlay = nil;
	[UIView animateWithDuration:0.4 delay:0.15 options:0 animations:^{ self.view.alpha = 0; } completion:^(BOOL) {
		[self willMoveToParentViewController:nil];
		[self.view removeFromSuperview];
		[self removeFromParentViewController];
		UIApplication.sharedApplication.idleTimerDisabled = YES;	// as while playing (user32_uikit.mm)
		if (onPlay) onPlay();
	}];
}

// ------------------------------------------------ GTA ONLINE (2026-10-29, game batch 99)
// The sandbox: the Online character, no story, the trainer; alone, hosting a session (this device is its server) or
// joining one (nearby on the network, or an invite pasted). Play starts the game in that mode (compat_SetOnlineMode).
- (void)buildOnline
{
	_onlineLogo = [[UIImageView alloc] initWithImage:BundleImage(@"launcher-online-logo.png") ?: LogoImage()];
	_onlineLogo.contentMode = UIViewContentModeScaleAspectFit;
	_onlineLogo.isAccessibilityElement = YES;
	_onlineLogo.accessibilityLabel = @"GTA Online";
	_onlineWho = Label(Font(12, UIFontWeightSemibold), UIColor.whiteColor);
	_onlineWho.numberOfLines = 2;
	_onlineWho.textAlignment = NSTextAlignmentCenter;	// under Play, where the GAMES page has its link
	_onlineWho.layer.shadowColor = UIColor.blackColor.CGColor;
	_onlineWho.layer.shadowOpacity = 0.9;
	_onlineWho.layer.shadowRadius = 3;
	_onlineWho.layer.shadowOffset = CGSizeZero;
	_onlinePlay = [MPLPlayButton new];
	[_onlinePlay addTarget:self action:@selector(onlinePlayTapped) forControlEvents:UIControlEventTouchUpInside];
	_onlineEdit = [UIButton buttonWithType:UIButtonTypeCustom];
	NSMutableAttributedString *link = [Spaced(@"Edit your character ", Font(11.5, UIFontWeightMedium), UIColor.whiteColor, 0) mutableCopy];
	NSTextAttachment *icon = [NSTextAttachment new];
	icon.image = Symbol(@"person.crop.circle", 10, UIImageSymbolWeightRegular, UIColor.whiteColor);
	[link appendAttributedString:[NSAttributedString attributedStringWithAttachment:icon]];
	[_onlineEdit setAttributedTitle:link forState:UIControlStateNormal];
	_onlineEdit.accessibilityHint = @"Starts the game in the character creator";
	[_onlineEdit addTarget:self action:@selector(editCharacterTapped) forControlEvents:UIControlEventTouchUpInside];
	for (UIView *v in @[_onlineLogo, _onlineWho, _onlinePlay, _onlineEdit]) [_online addSubview:v];

	// the pictures are landscape: Free Roam's from its top (its corner has a logo of its own), the others centred
	NSMutableArray *cards = [NSMutableArray array];
	NSArray *specs = @[@[@[@"launcher-online-freeroam.jpg", @0.31, @0.0, @1.4], @"Free Roam: just you"],
	                   @[@[@"launcher-online-host.jpg", @0.5, @0.4, @1.0], @"Host: friends join you"],
	                   @[@[@"launcher-online-join.jpg", @0.5, @0.4, @1.0], @"Join a session"]];
	for (NSArray *spec in specs)
	{
		MPLModeCard *c = [[MPLModeCard alloc] initWithArt:spec[0] title:spec[1]];
		c.tag = kOnlineFreeRoam + (NSInteger)cards.count;
		[c addTarget:self action:@selector(modeTapped:) forControlEvents:UIControlEventTouchUpInside];
		[_online addSubview:c];
		[cards addObject:c];
	}
	_modeCards = cards;
	UIView *noteBox = [UIView new];
	noteBox.backgroundColor = Hex(0x0E0E0E, 0.84);
	noteBox.layer.cornerRadius = 7;
	_onlineNote = Label(Font(11, UIFontWeightRegular), Hex(0xFFFFFF, 0.9));
	_onlineNote.numberOfLines = 0;
	[noteBox addSubview:_onlineNote];
	[_online addSubview:noteBox];
	// batch 159: Rockstar's GTA Online's switch (RealOnlineOn), a checkbox under the cards
	_realOnline = [UIButton buttonWithType:UIButtonTypeCustom];
	_realOnline.backgroundColor = Hex(0x0E0E0E, 0.84);
	_realOnline.layer.cornerRadius = 7;
	_realOnline.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
	_realOnline.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
	_realOnline.accessibilityHint = @"GTA Online's own scripts instead of the sandbox";
	[_realOnline addTarget:self action:@selector(realOnlineTapped) forControlEvents:UIControlEventTouchUpInside];
	[_online addSubview:_realOnline];
	_realOnline.hidden = YES;	// batch 162: the only GTA Online now, no switch

	_joinBox = [UIView new];
	_joinBox.backgroundColor = Hex(0x0E0E0E, 0.86);
	_joinBox.layer.cornerRadius = 8;
	_joinTitle = Label(Font(10, UIFontWeightHeavy), Hex(0xFFFFFF, 0.6));
	_joinTitle.attributedText = Spaced(@"NEARBY SESSIONS", Font(10, UIFontWeightHeavy), Hex(0xFFFFFF, 0.6), 1.2);
	_joinStatus = Label(Font(11, UIFontWeightRegular), Hex(0xFFFFFF, 0.8));
	_joinStatus.numberOfLines = 3;
	_pasteInvite = [UIButton buttonWithType:UIButtonTypeCustom];
	_pasteInvite.backgroundColor = UIColor.whiteColor;
	_pasteInvite.layer.cornerRadius = 5;
	[_pasteInvite setAttributedTitle:Spaced(@"PASTE INVITE", Font(11, UIFontWeightHeavy), UIColor.blackColor, 1.0) forState:UIControlStateNormal];
	[_pasteInvite addTarget:self action:@selector(pasteInviteTapped) forControlEvents:UIControlEventTouchUpInside];
	// batch 103: the host's session code, typed (a friend read it out, or it's on another screen)
	_enterCode = [UIButton buttonWithType:UIButtonTypeCustom];
	_enterCode.layer.cornerRadius = 5;
	_enterCode.layer.borderWidth = 1;
	_enterCode.layer.borderColor = UIColor.whiteColor.CGColor;
	[_enterCode setAttributedTitle:Spaced(@"ENTER CODE", Font(11, UIFontWeightHeavy), UIColor.whiteColor, 1.0) forState:UIControlStateNormal];
	[_enterCode addTarget:self action:@selector(enterCodeTapped) forControlEvents:UIControlEventTouchUpInside];
	_joinTitle.adjustsFontSizeToFitWidth = YES;
	_joinTitle.minimumScaleFactor = 0.6;
	// 2026-11-03 (testers: "When there are many rooms, due to the screen ratio on mobile phones, we can't see the content
	// at the bottom"): the sessions scroll, with the bar showing
	_nearbyScroll = [UIScrollView new];
	_nearbyScroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
	_nearbyScroll.showsHorizontalScrollIndicator = NO;
	for (UIView *v in @[_joinTitle, _nearbyScroll, _joinStatus, _pasteInvite, _enterCode]) [_joinBox addSubview:v];
	[_online addSubview:_joinBox];
	_nearbyRows = [NSMutableArray array];
	_onlineMode = kOnlineFreeRoam;
}

- (void)reloadOnline
{
	NSString *name = OnlineCharacterName();
	const BOOL real = RealOnlineOn();	// batch 159
	_onlineWho.text = real ? @"GTA Online's own character: made in its creator the first time."
	                : name ? [NSString stringWithFormat:@"Playing as %@", name] : @"First time: you'll create your character first.";
	_onlineEdit.hidden = name == nil || real;
	NSMutableAttributedString *box = [NSMutableAttributedString new];
	NSTextAttachment *tick = [NSTextAttachment new];
	tick.image = Symbol(real ? @"checkmark.square.fill" : @"square", 13, UIImageSymbolWeightSemibold, UIColor.whiteColor);
	[box appendAttributedString:[NSAttributedString attributedStringWithAttachment:tick]];
	[box appendAttributedString:Spaced([@"  " stringByAppendingString:RealOnlineTitle()], Font(11.5, UIFontWeightSemibold), UIColor.whiteColor, 0)];
	[_realOnline setAttributedTitle:box forState:UIControlStateNormal];
	_realOnline.accessibilityValue = real ? @"On" : @"Off";
	const BOOL storyRunning = _onQuit && compat_OnlineMode() == 0 && !compat_OnlineFreemode();
	[_onlinePlay setTitle:_onQuit && !storyRunning ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	_onlinePlay.dimmed = storyRunning;
	for (MPLModeCard *c in _modeCards) c.picked = c.tag == _onlineMode;
	NSString *note = nil;	// Join has none: its sessions box says what to do, in the room under the cards
	if (storyRunning)
		note = @"Story mode is running. Quit the game (the GTA V page, under Continue), open it again, then Play here.";
	else if (real)
		note = RealOnlineNote(_onlineMode, DeviceWord());
	else if (_onlineMode == kOnlineFreeRoam)
		note = @"Your Online character in an open Los Santos: no story, the trainer for everything, and GTA Online's races, deathmatches, survivals and contact missions from its Jobs page. Open your session to friends any time.";
	else if (_onlineMode == kOnlineHost && !online_server().empty())	// 2026-10-31
		note = [NSString stringWithFormat:@"This %@ runs the session. Friends join with your session code: the trainer's GTA Online page shows it and sends the invite. Your community server (Settings › GTA Online) finds you at once and connects players whose networks can't reach you%@. Up to 32 players.",
		        DeviceWord(), online_listed() ? @"; its list shows your session" : @""];
	else if (_onlineMode == kOnlineHost)
		note = [NSString stringWithFormat:@"This %@ runs the session, no servers in between. Friends anywhere join with your session code: the trainer's GTA Online page shows it and sends the invite. On the same Wi-Fi they also see it under Join. Up to 32 players.", DeviceWord()];
	_onlineNote.text = note;
	_onlineNote.superview.hidden = note == nil;
	_joinBox.hidden = _onlineMode != kOnlineJoin;
	if (_onlineMode == kOnlineJoin && !_nearbyTimer)
		_nearbyTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(reloadNearby) userInfo:nil repeats:YES];
	if (_onlineMode != kOnlineJoin) { [_nearbyTimer invalidate]; _nearbyTimer = nil; }
	[self reloadNearby];
	[self.view setNeedsLayout];
}

- (void)reloadNearby
{
	if (_tab != kTabOnline || _onlineMode != kOnlineJoin) return;
	std::vector<OnlineNearby> found = online_nearby();
	AddServerSessions(found);	// 2026-10-31: the community server's public ones
	bool same = found.size() == _nearbyShown.size();
	for (size_t i = 0; same && i < found.size(); i++) same = found[i].invite == _nearbyShown[i].invite && found[i].players == _nearbyShown[i].players;
	if (!same)
	{
		_nearbyShown = found;
		for (UIButton *b in _nearbyRows) [b removeFromSuperview];
		[_nearbyRows removeAllObjects];
		for (size_t i = 0; i < found.size(); i++)
		{
			const OnlineNearby &n = found[i];
			UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
			b.tag = (NSInteger)i;
			b.layer.cornerRadius = 6;
			b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
			b.titleLabel.numberOfLines = 2;
			NSMutableAttributedString *t = [Spaced([NSString stringWithFormat:@"%@'s session\n", U8(n.host)], Font(12, UIFontWeightBold), UIColor.whiteColor, 0) mutableCopy];
			[t appendAttributedString:Spaced(NearbyDetail(n), Font(10, UIFontWeightRegular), Hex(0xFFFFFF, 0.7), 0)];
			NSMutableParagraphStyle *oneLine = [NSMutableParagraphStyle new];	// 2026-11-09: a long name ends in "…", its details stay
			oneLine.lineBreakMode = NSLineBreakByTruncatingTail;
			[t addAttribute:NSParagraphStyleAttributeName value:oneLine range:NSMakeRange(0, t.length)];
			[b setAttributedTitle:t forState:UIControlStateNormal];
			b.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
			[b addTarget:self action:@selector(nearbyTapped:) forControlEvents:UIControlEventTouchUpInside];
			[_nearbyScroll addSubview:b];
			[_nearbyRows addObject:b];
		}
		_nearbyFlash = YES;	// layoutOnline shows the bar once when they don't all fit
	}
	for (UIButton *b in _nearbyRows)
		b.backgroundColor = _nearbyShown[(size_t)b.tag].invite == _joinInvite ? Hex(kYellow, 0.28) : Hex(0xFFFFFF, 0.07);
	_joinStatus.text = [(!_joinInvite.empty() ? [NSString stringWithFormat:@"Play joins %@.", _joinLabel ?: @"the session"]
	                    : found.empty() ? @"Looking on this Wi-Fi… none yet. A friend anywhere else: Enter Code, or Paste Invite with what they sent."
	                                    : @"Pick one, then Play. A friend elsewhere: Enter Code or Paste Invite.") stringByAppendingString:ServerJoinNote()];
	_joinTitle.attributedText = Spaced(online_server().empty() ? @"NEARBY SESSIONS" : @"SESSIONS", Font(10, UIFontWeightHeavy), Hex(0xFFFFFF, 0.6), 1.2);
	[self.view setNeedsLayout];
}

- (void)modeTapped:(MPLModeCard *)card { _onlineMode = card.tag; _nearbyFlash = YES; [self reloadOnline]; }
- (void)nearbyTapped:(UIButton *)b
{
	const OnlineNearby n = _nearbyShown[(size_t)b.tag];
	NSString *label = [NSString stringWithFormat:@"%@'s session", U8(n.host)];
	if (!n.locked)
	{
		online_set_join_password("");
		_joinInvite = n.invite;
		_joinLabel = label;
		[self reloadNearby];
		return;
	}
	// 2026-11-01: a session with a password: asked for first
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:label message:@"This session has a password: the host gives it to the players they invite."
	                                                      preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.placeholder = @"Password";
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
	}];
	__weak UIAlertController *weakAsk = ask;
	__weak typeof(self) me = self;
	const std::string invite = n.invite;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[ask addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		online_set_join_password(weakAsk.textFields.firstObject.text.UTF8String ?: "");
		[me pickInvite:invite label:label];
	}]];
	[self presentViewController:ask animated:YES completion:nil];
}
- (void)pickInvite:(const std::string &)invite label:(NSString *)label
{
	_joinInvite = invite;
	_joinLabel = label;
	[self reloadNearby];
}
- (void)pasteInviteTapped
{
	NSString *text = UIPasteboard.generalPasteboard.string;
	const std::string invite = online_extract_invite(text.UTF8String);
	if (invite.empty())
	{
		[_toast showTitle:@"No code or invite on the clipboard" body:@"Copy the session code or the whole message a friend sent from their trainer's GTA Online page, then Paste Invite." sticky:NO];
		return;
	}
	online_set_join_password("");	// 2026-11-01: a session with a password: Enter Code has its field
	_joinInvite = invite;
	NSRange s = [text rangeOfString:@"'s GTA V s"];	// "Join <name>'s GTA V session, code ..." (batch 99's: "... sandbox session")
	const std::string code = p2p_target_code(invite);
	_joinLabel = [text hasPrefix:@"Join "] && s.location != NSNotFound ? [NSString stringWithFormat:@"%@'s session", [text substringWithRange:NSMakeRange(5, s.location - 5)]]
	           : !code.empty() ? [NSString stringWithFormat:@"session %s", code.c_str()] : @"the invited session";
	[self reloadNearby];
}
// Batch 103: the host's code, typed
- (void)enterCodeTapped
{
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Join with a code"
		message:@"The code your friend's GTA Online page shows (the trainer), like K7Q2-M9XD-4PWA." preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.placeholder = @"XXXX-XXXX-XXXX";
		field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
	}];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {	// 2026-11-01
		field.placeholder = @"Password (if the session has one)";
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
	}];
	__weak UIAlertController *weakAsk = ask;
	__weak typeof(self) me = self;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[ask addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		online_set_join_password(weakAsk.textFields.lastObject.text.UTF8String ?: "");
		[me codeTyped:weakAsk.textFields.firstObject.text];
	}]];
	[self presentViewController:ask animated:YES completion:nil];
}
- (void)codeTyped:(NSString *)typed
{
	const std::string target = p2p_read_target(typed.UTF8String);
	if (target.empty())
	{
		if (typed.length)
			[_toast showTitle:@"That isn't a session code" body:@"A code has 12 letters and digits, like K7Q2-M9XD-4PWA: the host's trainer shows it on its GTA Online page." sticky:NO];
		return;
	}
	_joinInvite = target;
	_joinLabel = [NSString stringWithFormat:@"session %s", p2p_target_code(target).c_str()];
	[self reloadNearby];
}
- (void)onlinePlayTapped
{
	if (_onQuit)
	{
		if (compat_OnlineMode() == 0 && !compat_OnlineFreemode())
		{
			[_toast showTitle:@"Story mode is running" body:@"GTA Online starts with the game: Quit the game on the GTA V page, open the app again, then Play here." sticky:NO];
			return;
		}
		[self launch:NO];	// back to the running sandbox
		return;
	}
	if (_onlineMode == kOnlineJoin && _joinInvite.empty())
	{
		[_toast showTitle:@"Pick a session first" body:@"One found on this Wi-Fi, or Enter Code / Paste Invite with what a friend sent you." sticky:NO];
		return;
	}
	[self launchOnline:(int)_onlineMode creator:NO];
}
- (void)editCharacterTapped
{
	if (_onQuit) { [_toast showTitle:@"The game is running" body:@"In the game: the trainer's GTA Online page, Edit your character." sticky:NO]; return; }
	[self launchOnline:kOnlineFreeRoam creator:YES];
}
- (void)realOnlineTapped	// batch 159
{
	SetRealOnlineOn(!RealOnlineOn());
	[self reloadOnline];
}
- (void)launchOnline:(int)mode creator:(BOOL)creator
{
	if (_launching || _importing) return;
	online_set_mods_signature(OnlineModsSignature().UTF8String);
	const BOOL real = RealOnlineOn() && !creator;	// batch 159: Rockstar's GTA Online (its creator is its own)
	if (real)
		compat_SetOnlineFreemode(mode == kOnlineJoin ? _joinInvite.c_str() : NULL);
	else
		compat_SetOnlineMode(mode, mode == kOnlineJoin ? _joinInvite.c_str() : NULL);
	online_creator_at_start(creator);
	online_browse(false);
	[_nearbyTimer invalidate];
	_nearbyTimer = nil;
	fprintf(stderr, "[launcher] GTA Online%s: %s%s\n", real ? " (Rockstar's own scripts)" : "", mode == kOnlineHost ? "host" : mode == kOnlineJoin ? "join" : "free roam", creator ? " (creator first)" : "");
	[_onlinePlay setTitle:@"LAUNCHING" symbol:nil busy:YES];
	[self launch:NO];
}

// The GAMES page's places (gamePlaces): its logo's box, Play, its link's place under Play, its cards' row at its cards'
// height (the portrait ones' size, the three in view); the cards rise from there only if what goes under them wouldn't fit
- (void)layoutOnline:(CGSize)size safe:(UIEdgeInsets)safe
{
	const CGFloat W = size.width, H = size.height;
	const MPLGamePlaces p = [self gamePlaces:size];
	// the logo's letters as big as the GTA V logo's ("grand" spans 0.729 of that one's width, 0.775 of this one's),
	// centred on its box
	const CGSize ls = _onlineLogo.image.size;
	const CGFloat logoW = p.logo.size.width * 0.729 / 0.775, logoH = logoW * ls.height / fmax(1, ls.width);
	_onlineLogo.frame = CGRectMake(CGRectGetMidX(p.logo) - logoW / 2, CGRectGetMidY(p.logo) - logoH / 2, logoW, logoH);
	_onlinePlay.frame = p.play;
	// who plays (the first time: that the creator comes first), then the link to the creator
	const CGFloat whoH = ceil([_onlineWho sizeThatFits:CGSizeMake(p.link.size.width, CGFLOAT_MAX)].height);
	_onlineWho.frame = CGRectMake(p.link.origin.x, p.link.origin.y + 5, p.link.size.width, whoH);
	_onlineEdit.frame = CGRectMake(p.link.origin.x, CGRectGetMaxY(_onlineWho.frame), p.link.size.width, 24);

	const CGFloat gap = 12;
	const CGFloat cardW = fmin(p.cardH * 0.80, (W - p.cardsX - fmax(safe.right, 12) - 8 - 2 * gap) / 3), rowW = 3 * cardW + 2 * gap;
	UIView *noteBox = _onlineNote.superview;
	const CGSize noteSize = [_onlineNote sizeThatFits:CGSizeMake(rowW - 20, CGFLOAT_MAX)];
	const CGFloat noteH = noteBox.hidden ? 0 : noteSize.height + 12;
	const BOOL join = _onlineMode == kOnlineJoin;
	const CGFloat statusH = online_server().empty() ? 30 : 44;	// 2026-10-31: a line on the community server under it
	const CGFloat rowH = 38, boxH = 36 + (CGFloat)_nearbyRows.count * (rowH + 5) + statusH + 4, bottom = H - fmax(safe.bottom, 8);
	const BOOL showSwitch = !_realOnline.hidden;	// batch 159: Rockstar's GTA Online's switch, under the cards (batch 162: gone)
	const CGFloat switchH = showSwitch ? 28 : 0;
	const CGFloat below = (showSwitch ? 8 + switchH : 0) + (noteH > 0 ? 8 + noteH : 0) + (join ? 8 + boxH : 0);
	// 2026-11-03: Join's cards give up height (to 60%, their width stays) for its sessions before those scroll
	const CGFloat cardH = join ? fmax(p.cardH * 0.6, fmin(p.cardH, bottom - 52 - below)) : p.cardH;
	const CGFloat top = fmax(52, fmin(p.cardTop, bottom - below - cardH));
	CGFloat x = p.cardsX;
	for (MPLModeCard *c in _modeCards) { c.frame = CGRectMake(x, top, cardW, cardH); x += cardW + gap; }
	const CGFloat switchW = fmin(rowW, ceil([_realOnline sizeThatFits:CGSizeMake(rowW, switchH)].width) + 24);
	_realOnline.frame = CGRectMake(p.cardsX, top + cardH + 8, switchW, switchH);
	const CGFloat afterCards = showSwitch ? CGRectGetMaxY(_realOnline.frame) : top + cardH;
	noteBox.frame = CGRectMake(p.cardsX, afterCards + 8, rowW, noteH);
	_onlineNote.frame = CGRectMake(10, 6, rowW - 20, noteSize.height);
	const CGFloat boxY = noteH > 0 ? CGRectGetMaxY(noteBox.frame) + 8 : afterCards + 8;
	_joinBox.frame = CGRectMake(p.cardsX, boxY, rowW, fmax(70, fmin(bottom - boxY, boxH)));
	const CGFloat pasteW = rowW < 420 ? 104 : 120, codeW = rowW < 420 ? 96 : 110;
	_pasteInvite.frame = CGRectMake(rowW - 12 - pasteW, 6, pasteW, 24);
	_enterCode.frame = CGRectMake(CGRectGetMinX(_pasteInvite.frame) - 6 - codeW, 6, codeW, 24);
	_joinTitle.frame = CGRectMake(12, 10, fmin(200, CGRectGetMinX(_enterCode.frame) - 20), 14);
	// 2026-11-03: the rows in their scroll view between the title and the status line, all in view when they fit
	const CGFloat scrollH = fmax(0, _joinBox.bounds.size.height - 34 - statusH - 4);
	_nearbyScroll.frame = CGRectMake(0, 32, rowW, scrollH);
	CGFloat ry = 2;
	for (UIButton *b in _nearbyRows) { b.frame = CGRectMake(8, ry, rowW - 16, rowH); ry += rowH + 5; }
	_nearbyScroll.contentSize = CGSizeMake(rowW, ry);
	_joinStatus.frame = CGRectMake(12, CGRectGetMaxY(_nearbyScroll.frame), rowW - 24, statusH);
	if (join && _nearbyFlash && !_joinBox.hidden)
	{
		_nearbyFlash = NO;
		if (ry > scrollH + 1)	// more than the box shows: the bar, so it's clear the list goes on
			dispatch_async(dispatch_get_main_queue(), ^{ [self->_nearbyScroll flashScrollIndicators]; });
	}
}

// ------------------------------------------------ GRAND THEFT AUTO VI (2026-11-05, game batch 133)
// GTA V with the player's modpack (Gta6Install): the logo, Play (Install while nothing is), a line on what's installed and the
// folder's link where the GAMES page has its own; three cards with the user's artwork: Story (what Play starts), Install /
// Update (the folder: what's in it, what INSTALL did; the box's buttons: the folder, GTA V's copies, Remove) and Settings (the
// mod's heavy parts, as switches)
- (void)buildGta6
{
	_gta6Logo = [[UIImageView alloc] initWithImage:BundleImage(@"launcher-gta6-logo.png") ?: LogoImage()];
	_gta6Logo.contentMode = UIViewContentModeScaleAspectFit;
	_gta6Logo.isAccessibilityElement = YES;
	_gta6Logo.accessibilityLabel = @"Grand Theft Auto VI";
	_gta6Play = [MPLPlayButton new];
	[_gta6Play addTarget:self action:@selector(gta6PlayTapped) forControlEvents:UIControlEventTouchUpInside];
	// under Play, where GAMES has the benchmark link (2026-11-06, the user: "instead of the current notes and open the gta vi
	// folder, add like a BETA - work in progress"): a pink BETA tag and the words
	_gta6Beta = [UIView new];
	_gta6Beta.isAccessibilityElement = YES;
	_gta6Beta.accessibilityLabel = @"Beta: work in progress";
	UILabel *tag = Label(Font(9, UIFontWeightHeavy), UIColor.blackColor);
	tag.attributedText = Spaced(@"BETA", Font(9, UIFontWeightHeavy), UIColor.blackColor, 1.2);
	tag.textAlignment = NSTextAlignmentCenter;
	tag.backgroundColor = Hex(kGta6Pink);
	tag.layer.cornerRadius = 3;
	tag.clipsToBounds = YES;
	tag.tag = 1;
	UILabel *words = Label(Font(11.5, UIFontWeightMedium), UIColor.whiteColor);
	words.text = @"Work in progress";
	words.layer.shadowColor = UIColor.blackColor.CGColor;
	words.layer.shadowOpacity = 0.9;
	words.layer.shadowRadius = 3;
	words.layer.shadowOffset = CGSizeZero;
	words.tag = 2;
	for (UIView *v in @[tag, words]) [_gta6Beta addSubview:v];
	for (UIView *v in @[_gta6Logo, _gta6Play, _gta6Beta]) [_gta6 addSubview:v];
	__weak MPLauncherViewController *ncWeak = self;
	UIView *ncPage = NeoCityBuildRoleplayPage(self, ^{
		MPLauncherViewController *me = ncWeak;
		if (me) [me launchOnline:kOnlineFreeRoam creator:NO];
	});
	ncPage.tag = 8842;
	[_gta6 addSubview:ncPage];

	// GAMES's cards in GAMES's places (2026-11-06, the user: "the same kind of cards (performance etc.) as in gta 5 page ... those
	// cards will have the same placement"): the presets, for GTA VI's own settings while it's shown, on its own pictures
	_gta6TileScroll = [UIScrollView new];
	_gta6TileScroll.showsHorizontalScrollIndicator = NO;
	_gta6TileScroll.alwaysBounceHorizontal = YES;
	_gta6TileScroll.clipsToBounds = YES;
	_gta6TileScroll.delegate = self;
	NSMutableArray *tiles = [NSMutableArray array];
	for (NSDictionary *p in Gta6Presets())
	{
		MPLTile *t = [[MPLTile alloc] initWithPreset:p];
		[t addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
		[_gta6TileScroll addSubview:t];
		[tiles addObject:t];
	}
	_gta6Tiles = tiles;
	[_gta6 addSubview:_gta6TileScroll];
	_gta6Next = [UIButton buttonWithType:UIButtonTypeCustom];
	_gta6Next.backgroundColor = Hex(0x111111, 0.85);
	_gta6Next.layer.cornerRadius = 17;
	_gta6Next.layer.borderColor = Hex(0xFFFFFF, 0.25).CGColor;
	_gta6Next.layer.borderWidth = 1;
	[_gta6Next setImage:Symbol(@"chevron.right", 14, UIImageSymbolWeightBold, UIColor.whiteColor) forState:UIControlStateNormal];
	_gta6Next.accessibilityLabel = @"More presets";
	[_gta6Next addTarget:self action:@selector(gta6NextTiles) forControlEvents:UIControlEventTouchUpInside];
	[_gta6 addSubview:_gta6Next];
}

- (void)reloadGta6
{
	NSDictionary *st = Gta6Status();
	_gta6Status = st;
	const bool installed = [st[@"installed"] boolValue];
	const BOOL otherRunning = _onQuit && !Gta6Running();	// GTA V (or GTA Online) is what waits in its pause menu
	// the button: INSTALL while nothing is installed, UPDATE once the folder has a new or changed download, else Play (Continue
	// while GTA VI waits). Install again, the folder, Remove and the HUD's switches: Settings › GTA VI
	const BOOL install = !_onQuit && Gta6WantsInstall(st);
	if (_importing) [_gta6Play setTitle:@"INSTALLING" symbol:nil busy:YES];
	else if (install) [_gta6Play setTitle:installed ? @"UPDATE" : @"INSTALL" symbol:@"arrow.down.circle.fill" busy:NO];
	else [_gta6Play setTitle:_onQuit && !otherRunning ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	_gta6Play.dimmed = otherRunning;	// 2026-11-06: INSTALL with an empty folder asks for the file
	[self refreshPresets];
	[self.view setNeedsLayout];
}

// GAMES's places (gamePlaces), cards and arrow
- (void)layoutGta6:(CGSize)size safe:(UIEdgeInsets)safe
{
	if (UIView *ncPage = [_gta6 viewWithTag:8842])
	{
		NeoCityLayoutRoleplayPage(ncPage, CGRectMake(0, 0, size.width, size.height), safe);
		[_gta6 bringSubviewToFront:ncPage];
	}
	const CGFloat W = size.width;
	const MPLGamePlaces p = [self gamePlaces:size];
	_gta6Logo.frame = p.logo;	// aspect fit: this logo is nearly square, so it keeps to the box's height
	_gta6Play.frame = p.play;
	_gta6Beta.frame = p.link;	// BETA and the words, centred in the link's place
	UILabel *tag = (UILabel *)[_gta6Beta viewWithTag:1], *words = (UILabel *)[_gta6Beta viewWithTag:2];
	const CGFloat tagW = ceil([tag.attributedText size].width) + 10, tagH = 15, gap = 7;
	const CGFloat wordsW = fmin(ceil([words sizeThatFits:CGSizeMake(CGFLOAT_MAX, 20)].width), p.link.size.width - tagW - gap);
	const CGFloat x0 = fmax(0, (p.link.size.width - tagW - gap - wordsW) / 2);
	tag.frame = CGRectMake(x0, (p.link.size.height - tagH) / 2, tagW, tagH);
	words.frame = CGRectMake(x0 + tagW + gap, 0, wordsW, p.link.size.height);

	const CGFloat tilesX = p.cardsX, tileH = p.cardH, tileTop = p.cardTop;
	_gta6TileScroll.frame = CGRectMake(tilesX, tileTop - 6, W - tilesX, tileH + 12);
	CGFloat x = 0;
	for (MPLTile *t in _gta6Tiles)
	{
		const CGFloat w = [t.preset[@"wide"] boolValue] ? tileH * 1.28 : tileH * 0.80;
		t.frame = CGRectMake(x, 6, w, tileH);
		x += w + 12;
	}
	_gta6TileScroll.contentSize = CGSizeMake(x + safe.right + 8, tileH + 12);
	_gta6Next.frame = CGRectMake(W - fmax(safe.right - 4, 24) - 17, tileTop + (tileH - 26) / 2 - 17, 34, 34);
	[self scrollViewDidScroll:_gta6TileScroll];
}
- (void)gta6NextTiles { [self nextTilesIn:_gta6TileScroll tiles:_gta6Tiles]; }

- (void)gta6PlayTapped
{
	if (_launching || _importing) return;
	NSDictionary *st = _gta6Status ?: Gta6Status();
	if (_onQuit)
	{
		if (!Gta6Running())
		{
			[_toast showTitle:@"GTA V is running" body:@"GTA VI starts with the game: quit it on the GTA V page (under Continue), open the app again, then Play here." sticky:NO];
			return;
		}
		[self launch:NO];	// back to GTA VI, waiting in its pause menu
		return;
	}
	if (Gta6WantsInstall(st))
	{
		[self gta6Install];
		return;
	}
	if (![st[@"hook"] isEqualToString:@"on"])
		[_toast showTitle:@"GTA VI without its scripts" body:@"GTA VI has no ScriptHook of its own, so the HUD and the other script mods won't run; packs and archives do. Put GTAV-ScriptHook-Pack.zip in its folder and Install again." sticky:YES];
	// 2026-11-06 (game batch 140): GTA VI is the sandbox with Jason and Lucia (macport_gta6.cpp), not story mode:
	// free roam, no creator (the user: "not story mode but rather like online sandbox, with 2 characters to switch")
	compat_SetOnlineMode(kOnlineFreeRoam, NULL);
	online_creator_at_start(false);
	_gta6Launch = YES;
	[self launch:NO];
	_gta6Launch = NO;	// launch: has set the start's game (or said why not)
}
- (void)gta6Install
{
	if (_importing || _launching) return;
	if (_onQuit) { [_toast showTitle:@"The game is running" body:@"Quit it first: its mods are in use." sticky:NO]; return; }
	NSArray<NSDictionary *> *downloads = Gta6Downloads();
	if (!downloads.count)	// 2026-11-06: nothing in the folder yet: the file from Files (GTA-VI-Modpack.zip, or the downloads), copied in
	{
		UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.item", @"public.data", @"public.zip-archive"]
		                                                                                                inMode:UIDocumentPickerModeImport];
		picker.allowsMultipleSelection = YES;
		picker.delegate = self;
		_pickPurpose = kPickGta6;
		[self presentViewController:picker animated:YES completion:nil];
		[_toast showTitle:@"Pick GTA-VI-Modpack.zip"
		             body:[NSString stringWithFormat:@"It goes into Files › On My %@ › GTA V › GTAV › GTA VI, then installs.", DeviceWord()] sticky:NO];
		return;
	}
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (NSDictionary *d in downloads) [names addObject:d[@"name"]];
	ImportProgressStart(names);
	[self setImporting:YES];
	[self reloadGta6];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableArray<NSString *> *done = [NSMutableArray array], *problems = [NSMutableArray array];
		Gta6Install(done, problems);
		dispatch_async(dispatch_get_main_queue(), ^{
			[self setImporting:NO];
			[self reloadGta6];
			[self reloadRows];
			NSMutableArray *lines = [done mutableCopy];
			[lines addObjectsFromArray:problems];
			[self->_toast showTitle:done.count ? (problems.count ? @"GTA VI installed, with problems" : @"GTA VI installed") : @"Not installed"
			                   body:[lines componentsJoinedByString:@"\n"] sticky:YES];
		});
	});
}
// The files picked for INSTALL (copies, Import mode): into the GTA VI folder (one of the same name replaced), then INSTALL
- (void)gta6Picked:(NSArray<NSURL *> *)urls
{
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:Gta6Dir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSMutableArray<NSString *> *bad = [NSMutableArray array];
	int n = 0;
	for (NSURL *url in urls)
	{
		NSString *name = url.lastPathComponent;
		if (!name.length || !Gta6IsDownload(name)) { [bad addObject:name ?: @"?"]; continue; }
		NSString *dst = [Gta6Dir() stringByAppendingPathComponent:name];
		const BOOL scoped = [url startAccessingSecurityScopedResource];
		[fm removeItemAtPath:dst error:nil];
		if ([fm copyItemAtPath:url.path toPath:dst error:nil]) n++;
		else [bad addObject:name];
		if (scoped) [url stopAccessingSecurityScopedResource];
	}
	if (bad.count)
		[_toast showTitle:n ? @"Some files left out" : @"Not a GTA VI download"
		             body:[NSString stringWithFormat:@"%@: INSTALL takes GTA-VI-Modpack.zip, or mod downloads (.oiv, .zip, .rar, .7z, .rpf, .dll).",
		                   [bad componentsJoinedByString:@", "]] sticky:YES];
	[self reloadGta6];
	if (n) [self gta6Install];
}
- (void)gta6OpenFolder
{
	[NSFileManager.defaultManager createDirectoryAtPath:Gta6Dir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *path = [Gta6Dir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:path]];
	[UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL ok) {
		if (!ok)
			[self->_toast showTitle:@"The GTA VI folder" body:[NSString stringWithFormat:@"Files › On My %@ › GTA V › GTAV › GTA VI", DeviceWord()] sticky:NO];
	}];
}
- (void)gta6RemoveTapped
{
	if (_importing || _launching) return;
	if (_onQuit) { [_toast showTitle:@"The game is running" body:@"Quit it first: its mods are in use." sticky:NO]; return; }
	UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Remove GTA VI?"
		message:@"Deletes what Install put in GTA VI › Installed, with the mods' settings and saves there. The downloads in the GTA VI folder stay, so Install brings it back."
		preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) {
		NSError *err = nil;
		if (![NSFileManager.defaultManager removeItemAtPath:Gta6Root() error:&err])
			[self->_toast showTitle:@"Not removed" body:err.localizedDescription ?: @"" sticky:NO];
		[self reloadGta6];
		[self reloadRows];
	}]];
	[self presentViewController:a animated:YES completion:nil];
}
- (void)gta6OptionToggled:(MPLToggle *)t
{
	for (NSDictionary *o in Gta6Options())
		if ([o[@"title"] isEqualToString:t.accessibilityIdentifier]) Gta6OptionSet(o, t.on);
	if (_onQuit && Gta6Running()) [_toast showTitle:@"Saved" body:@"It applies when GTA VI starts again." sticky:NO];
}
- (void)gta6ShowSettings	// its Data's GTA VI card: Settings › GTA VI
{
	NSInteger i = 0;
	for (NSUInteger k = 0; k < _config.categories.count; k++)
		if ([_config.categories[k][@"title"] isEqualToString:@"GTA VI"]) i = (NSInteger)k;
	[self showSettingsCategory:i];
}

// ------------------------------------------------ DATA
- (void)buildData
{
	_dataTitle = Label(Font(22, UIFontWeightBold), UIColor.whiteColor);
	_dataTitle.text = @"Grand Theft Auto V";
	_dataSubtitle = Label(Font(12, UIFontWeightRegular), Hex(kGrey));
	_savesBack = [UIButton buttonWithType:UIButtonTypeCustom];
	[_savesBack setImage:Symbol(@"chevron.left", 17, UIImageSymbolWeightSemibold, UIColor.whiteColor) forState:UIControlStateNormal];
	[_savesBack setImage:Symbol(@"chevron.left", 17, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.6)) forState:UIControlStateHighlighted];
	[_savesBack addTarget:self action:@selector(hideSaves) forControlEvents:UIControlEventTouchUpInside];
	_savesBack.accessibilityLabel = @"Back";
	_savesBack.hidden = YES;
	[_data addSubview:_savesBack];
	_files =[self textButton:@"SHOW IN FILES" font:Font(11, UIFontWeightHeavy) color:UIColor.blackColor kern:1 action:@selector(openFiles)];
	_files.backgroundColor = UIColor.whiteColor;
	_files.layer.cornerRadius = 4;
	_importSave = [self textButton:@"IMPORT SAVE" font:Font(11, UIFontWeightHeavy) color:UIColor.blackColor kern:1 action:@selector(importSave)];
	_importSave.backgroundColor = UIColor.whiteColor;
	_importSave.layer.cornerRadius = 4;
	_importSave.accessibilityHint = @"Adds a GTA V save file (SGTA5…) from Files to one of the game's save slots";
	[_data addSubview:_importSave];
	_cards = [UIScrollView new];
	_cards.alwaysBounceVertical = YES;
	_cardsContent = [UIView new];
	[_cards addSubview:_cardsContent];
	for (UIView *v in @[_dataTitle, _dataSubtitle, _files, _cards]) [_data addSubview:v];
}
- (void)layoutData
{
	const CGFloat W = _data.bounds.size.width, H = _data.bounds.size.height;
	const CGFloat tx = _showSaves ? 50 : 22;	// the title after the back chevron
	_savesBack.frame = CGRectMake(12, 0, 34, 46);
	_dataTitle.frame = CGRectMake(tx, 0, W - 308 - tx, 28);
	_dataSubtitle.frame = CGRectMake(tx, 28, W - 308 - tx, 18);
	_files.frame = CGRectMake(W - 22 - 128, 6, 128, 32);
	_importSave.frame = CGRectMake(W - 22 - 128 - 10 - 120, 6, 120, 32);
	_cards.frame = CGRectMake(0, 56, W, H - 56);
	if (_showSaves)
	{
		// one row a slot (tags: 1 slot, 2 title, 3 date, 4 line), as the settings' rows
		const CGFloat rw = W - 44, rh = 50, x = 96;
		CGFloat y = 0;
		for (UIView *row in _cardsContent.subviews)
		{
			row.frame = CGRectMake(22, y, rw, rh);
			UILabel *date = (UILabel *)[row viewWithTag:3];
			[row viewWithTag:1].frame = CGRectMake(0, 0, x - 8, rh);
			[row viewWithTag:2].frame = date.text.length ? CGRectMake(x, 8, rw - x, 18) : CGRectMake(x, 0, rw - x, rh);
			date.frame = CGRectMake(x, 27, rw - x, 15);
			[row viewWithTag:4].frame = CGRectMake(0, rh - 1, rw, 1);
			y += rh;
		}
		_cardsContent.frame = CGRectMake(0, 0, W, y + 8);
		_cards.contentSize = _cardsContent.bounds.size;
		return;
	}
	const CGFloat gap = 10, cw = (W - 44 - gap) / 2, ch = 104;
	NSInteger i = 0;
	for (UIView *card in _cardsContent.subviews)
	{
		card.frame = CGRectMake(22 + (i % 2) * (cw + gap), (i / 2) * (ch + gap), cw, ch);
		for (UIView *v in card.subviews) if ([v isKindOfClass:UILabel.class]) { CGRect f = v.frame; f.size.width = cw - 28; v.frame = f; }
		UILabel *lines = (UILabel *)[card viewWithTag:7];	// top-aligned under the value
		lines.frame = CGRectMake(14, 54, cw - 28, fmin(46, ceil([lines sizeThatFits:CGSizeMake(cw - 28, 46)].height)));
		[card viewWithTag:8].center = CGPointMake(cw - 20, 22);	// a card that opens something: its chevron
		i++;
	}
	_cardsContent.frame = CGRectMake(0, 0, W, ((i + 1) / 2) * (ch + gap));
	_cards.contentSize = _cardsContent.bounds.size;
}
- (UIView *)card:(NSString *)title value:(NSString *)value lines:(NSArray<NSString *> *)lines accent:(BOOL)accent
{
	UIView *c = [UIView new];
	c.backgroundColor = Hex(0x141414, 0.95);
	c.layer.cornerRadius = 6;
	c.layer.borderColor = Hex(0xFFFFFF, 0.06).CGColor;
	c.layer.borderWidth = 1;
	UILabel *t = Label(Font(10, UIFontWeightHeavy), Hex(kGrey));
	t.attributedText = Spaced(title, Font(10, UIFontWeightHeavy), Hex(kGrey), 1.2);
	t.frame = CGRectMake(14, 10, 200, 14);
	UILabel *v = Label(Font(18, UIFontWeightBold), accent ? Hex(kYellow) : UIColor.whiteColor);
	v.text = value;
	v.adjustsFontSizeToFitWidth = YES;
	v.minimumScaleFactor = 0.7;
	v.frame = CGRectMake(14, 26, 200, 24);
	UILabel *l = Label(Font(11.5, UIFontWeightRegular), Hex(0xBDBDBD));
	l.numberOfLines = 3;
	l.text = [lines componentsJoinedByString:@"\n"];
	l.tag = 7;
	l.adjustsFontSizeToFitWidth = YES;
	l.minimumScaleFactor = 0.8;
	for (UIView *s in @[t, v, l]) [c addSubview:s];
	c.isAccessibilityElement = YES;
	c.accessibilityLabel = [NSString stringWithFormat:@"%@: %@. %@", title.capitalizedString, value, [lines componentsJoinedByString:@". "]];
	return c;
}
- (void)reloadData
{
	for (UIView *v in _cardsContent.subviews.copy) [v removeFromSuperview];
	// 2026-11-05 (game batch 133b): GTA VI's Data is its own: its install for the game data. Its saves went on 2026-11-06 (the user:
	// "remove the copy gta v saves button in the data section, as well as the saves tab"; GTA VI starts on the 100% save,
	// Gta6StartSave): no saves card, list, COPY GTA V SAVES or IMPORT SAVE while it's shown
	const bool gta6 = s_launcherGta6;
	if (gta6) _showSaves = NO;
	_importSave.hidden = gta6;
	_savesBack.hidden = !_showSaves;
	if (_showSaves)
	{
		[self reloadSaves];
		return;
	}
	_dataTitle.text = gta6 ? @"Grand Theft Auto VI" : @"Grand Theft Auto V";
	_dataSubtitle.text = [NSString stringWithFormat:gta6 ? @"Its install and this %@" : @"Game data, this %@ and your saves", DeviceWord()];
	NSDictionary *scan = _scan;
	// the game data
	const BOOL noOct18 = [scan[@"oct18"] intValue] == 0 && scan[@"oct18"];	// 2026-10-31: the October 18 patch missing
	NSString *status = !scan ? @"Scanning…" : ![scan[@"ready"] boolValue] ? @"Not found" : [scan[@"patches"] boolValue] ? @"Decrypts on first start"
	                 : noOct18 ? @"October 18 patch missing" : @"Ready";
	NSMutableArray *lines = [NSMutableArray array];
	if (scan) [lines addObject:[NSString stringWithFormat:@"%@ archives · %@", scan[@"archives"], ByteText([scan[@"bytes"] unsignedLongLongValue])]];
	if (noOct18) [lines addObject:@"Get it where you got the game: Paleto Bay and Trevor's missions crash without it"];
	[lines addObject:[NSString stringWithFormat:@"Files › On My %@ › GTA V › GTAV", DeviceWord()]];
	if (!gta6) [_cardsContent addSubview:[self card:@"GAME DATA" value:status lines:lines accent:scan && (![scan[@"ready"] boolValue] || noOct18)]];
	else
	{
		NSDictionary *st = Gta6Status();
		NSArray *dl = st[@"downloads"];
		UIView *install = [self card:@"GTA VI" value:[st[@"installed"] boolValue] ? ([st[@"upToDate"] boolValue] ? @"Installed" : @"The folder changed") : @"Not installed"
		                       lines:@[Gta6Summary(st),
		                               [NSString stringWithFormat:@"%lu installation file%@ · ScriptHook: %@", (unsigned long)dl.count, dl.count == 1 ? @"" : @"s",
		                                [st[@"hook"] isEqualToString:@"on"] ? @"its own" : @"none"],
		                               [NSString stringWithFormat:@"Files › On My %@ › GTA V › GTAV › GTA VI", DeviceWord()]]
		                      accent:![st[@"installed"] boolValue] || [st[@"hook"] isEqualToString:@"none"]];
		UIImageView *chevron = [[UIImageView alloc] initWithImage:Symbol(@"chevron.right", 12, UIImageSymbolWeightSemibold, Hex(kGrey))];
		chevron.tag = 8;
		[install addSubview:chevron];
		[install addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(gta6ShowSettings)]];
		__weak MPLauncherViewController *padSelf6 = self;
		MPPadSetAction(install, ^{ [padSelf6 gta6ShowSettings]; });	// a controller's A
		install.accessibilityTraits = UIAccessibilityTraitButton;
		install.accessibilityHint = @"Opens Settings at GTA VI: its install, folder and HUD settings";
		[_cardsContent addSubview:install];
	}
	// the device: model, chip and what the game may use of its RAM
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	const size_t available = os_proc_available_memory();
	const unsigned long long limit = available + vm.phys_footprint;
	id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
	const BOOL apple6 = [gpu supportsFamily:MTLGPUFamilyApple6] && !A12Path(), apple7 = [gpu supportsFamily:MTLGPUFamilyApple7];
	[_cardsContent addSubview:[self card:@"DEVICE" value:[NSString stringWithFormat:@"%@ · %@", DeviceName(), ChipName()] lines:@[
		available ? [NSString stringWithFormat:@"%d GB RAM · iOS lets the game use %llu MB", RamGB(), limit >> 20]
		          : [NSString stringWithFormat:@"%d GB RAM", RamGB()],
		RamTier() <= 2 ? @"Presets: the 2 GB set (tested on an iPhone 6s) on every card"	// 2026-11-21 (TwoGBValues)
		               : [NSString stringWithFormat:@"Presets for the %@ GPU class and the %d GB%@ memory tier", GpuClassName(GpuClass()), RamTier(), RamTier() == 12 ? @"+" : @""],
		[NSString stringWithFormat:@"%@ · %@", gpu.name ?: @"GPU", !apple6 && A12Path()
#if MACPORT_METAL
		                                       ? [NSString stringWithFormat:@"experimental %@ path, DirectX 10", ChipName()]
#else
		                                       ? @"experimental A12 path, DirectX 10"
#endif
		                                       : !apple6 ? @"older than the A13 the game needs"
		                                       : !apple7 ? @"supported, without tessellation and bokeh (they need an A14)"	// 2026-10-31: no corona glints in the game (GLINTS_ENABLED 0); tessellation is off there (batch 114)
		                                       : GpuSamplesBC() ? @"supported, reads BC textures" : @"supported"]] accent:!apple6 && !A12Path()]];
	// storage and heat
	NSNumber *free = nil;
	[[NSURL fileURLWithPath:NSHomeDirectory()] getResourceValue:&free forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
	NSString *thermal = ThermalName();
	[_cardsContent addSubview:[self card:@"STORAGE & HEAT" value:free ? [NSString stringWithFormat:@"%@ free", ByteText(free.unsignedLongLongValue)] : @"—" lines:@[
		[NSString stringWithFormat:@"Thermal state: %@", thermal],
		NSProcessInfo.processInfo.lowPowerModeEnabled ? @"Low Power Mode is on: the game runs slower" : @"Low Power Mode is off"]
		accent:NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious]];
	// the saves (2026-10-22; in the LAST SESSION card's place since the same day): a tap lists the slots. GTA V's only (2026-11-06)
	__weak MPLauncherViewController *padSelf = self;
	if (!gta6)
	{
		NSArray *slots = SaveSlots();
		int used = 0;
		NSDictionary *newest = nil;
		for (id s in slots)
			if (s != NSNull.null)
			{
				used++;
				if (!newest || [s[@"date"] compare:newest[@"date"]] == NSOrderedDescending) newest = s;
			}
		NSMutableArray *sl = [NSMutableArray array];
		if (newest) [sl addObject:[NSString stringWithFormat:@"Newest: %@", newest[@"title"]]];
		[sl addObject:@"Tap to see every slot"];
		[sl addObject:@"IMPORT SAVE adds a PC save (SGTA5…) from Files"];
		UIView *saves = [self card:@"SAVES" value:used ? [NSString stringWithFormat:@"%d of %d slots", used, kSaveSlots] : @"No saves yet"
		                     lines:sl accent:NO];
		UIImageView *chevron = [[UIImageView alloc] initWithImage:Symbol(@"chevron.right", 12, UIImageSymbolWeightSemibold, Hex(kGrey))];
		chevron.tag = 8;
		[saves addSubview:chevron];
		[saves addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showSaves)]];
		MPPadSetAction(saves, ^{ [padSelf showSaves]; });	// a controller's A
		saves.accessibilityTraits = UIAccessibilityTraitButton;
		saves.accessibilityHint = @"Lists the save slots";
		[_cardsContent addSubview:saves];
	}
	// 2026-10-31: the Logs folder, for a report: a tap opens it in Files
	UIView *logs = [self card:@"LOGS" value:CrashReportText() lines:@[@"run.log: the game's log · run.prev, prev2, prev3: the three before",
		[NSString stringWithFormat:@"Files › On My %@ › GTA V › Logs", DeviceWord()], @"Tap to open it, then share it with a report"] accent:NO];
	UIImageView *logsChevron = [[UIImageView alloc] initWithImage:Symbol(@"chevron.right", 12, UIImageSymbolWeightSemibold, Hex(kGrey))];
	logsChevron.tag = 8;
	[logs addSubview:logsChevron];
	[logs addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openLogs)]];
	MPPadSetAction(logs, ^{ [padSelf openLogs]; });
	logs.accessibilityTraits = UIAccessibilityTraitButton;
	logs.accessibilityHint = @"Opens the Logs folder in Files";
	[_cardsContent addSubview:logs];
	[self layoutData];
}
- (void)openLogs
{
	NSString *dir = [LogsDir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:dir]];
	if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
- (void)showSaves
{
	_showSaves = YES;
	[self reloadData];
	_cards.contentOffset = CGPointZero;
}
- (void)hideSaves
{
	_showSaves = NO;
	[self reloadData];
	_cards.contentOffset = CGPointZero;
}
// The 15 slots and the autosave, as the game's Load Game menu has them (an empty slot says so)
- (void)reloadSaves
{
	_dataTitle.text = @"Saves";
	_dataSubtitle.text = @"Rockstar Games › GTA V › Default";
	NSArray *slots = SaveSlots();
	for (int i = 0; i < kSaveSlots; i++)
	{
		id s = slots[i];
		const BOOL empty = s == NSNull.null;
		NSArray<NSString *> *parts = empty ? @[@"Empty", @""] : TitleParts(s[@"title"]);
		if (i == kAutosaveSlot && [parts[0] hasPrefix:@"(Autosave) "]) parts = @[[parts[0] substringFromIndex:11], parts[1]];	// the row says so
		UIView *row = [UIView new];
		UILabel *slot = Label(Font(10, UIFontWeightHeavy), Hex(kGrey));
		slot.attributedText = Spaced(SlotName(i).uppercaseString, Font(10, UIFontWeightHeavy), Hex(kGrey), 1.2);
		slot.tag = 1;
		UILabel *title = Label(Font(14, UIFontWeightSemibold), empty ? Hex(0xFFFFFF, 0.3) : UIColor.whiteColor);
		title.text = parts[0];
		title.tag = 2;
		UILabel *date = Label(Font(11.5, UIFontWeightRegular), Hex(kGrey));
		date.text = parts[1];
		date.tag = 3;
		UIView *line = [UIView new];
		line.backgroundColor = Hex(0xFFFFFF, 0.08);
		line.tag = 4;
		for (UIView *v in @[slot, title, date, line]) [row addSubview:v];
		row.isAccessibilityElement = YES;
		row.accessibilityLabel = date.text.length ? [NSString stringWithFormat:@"%@: %@, %@", SlotName(i), parts[0], date.text]
		                                          : [NSString stringWithFormat:@"%@: %@", SlotName(i), parts[0]];
		[_cardsContent addSubview:row];
	}
	[self layoutData];
}

// ---- importing a save (2026-10-22): one file goes to the slot picked for it, several to their own slots (by name)
// or the free ones; a slot's old save is kept in Replaced saves
- (void)importSave
{
	// as the touch layout's import (touchpad.mm): type strings, so no UniformTypeIdentifiers link; Import mode hands over copies
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.item", @"public.data"]
	                                                                                                inMode:UIDocumentPickerModeImport];
	picker.allowsMultipleSelection = YES;
	picker.delegate = self;
	_pickPurpose = kPickSaves;
	[self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	if (_pickPurpose == kPickMusic) { [self importMusicFrom:urls]; return; }
	if (_pickPurpose == kPickMods) { [self importModsFrom:urls]; return; }
	if (_pickPurpose == kPickGta6) { [self gta6Picked:urls]; return; }	// 2026-11-06
	if (_pickPurpose == kPickSettings)
	{
		NSURL *url = urls.firstObject;
		const BOOL scoped = [url startAccessingSecurityScopedResource];
		NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
		if (scoped) [url stopAccessingSecurityScopedResource];
		if (!data) { [_toast showTitle:@"Not imported" body:@"That file couldn't be read." sticky:NO]; return; }
		[self importGraphicsData:data];
		return;
	}
	NSMutableArray<NSDictionary *> *saves = [NSMutableArray array];
	NSMutableArray<NSString *> *rejected = [NSMutableArray array];
	for (NSURL *url in urls)
	{
		NSData *data = [NSData dataWithContentsOfURL:url];
		NSString *title = SaveTitle(data);
		if (title) [saves addObject:@{@"data": data, @"title": title, @"name": url.lastPathComponent ?: @""}];
		else [rejected addObject:url.lastPathComponent ?: @"?"];
	}
	if (!saves.count)
	{
		[_toast showTitle:@"Not imported" body:[NSString stringWithFormat:@"%@ %@ a GTA V save. A save is a file named like SGTA50000, about 520 KB.",
		                                        [rejected componentsJoinedByString:@", "], rejected.count == 1 ? @"isn't" : @"aren't"] sticky:YES];
		return;
	}
	if (saves.count == 1) { [self pickSlotFor:saves[0] rejected:rejected]; return; }
	// several: each to the slot its name says, else the next free manual one
	NSArray *slots = SaveSlots();
	NSMutableIndexSet *taken = [NSMutableIndexSet indexSet];
	NSMutableArray<NSDictionary *> *plan = [NSMutableArray array];
	NSMutableArray<NSString *> *lines = [NSMutableArray array];
	for (NSDictionary *save in saves)
	{
		int slot = SlotFromName(save[@"name"]);
		if (slot < 0 || [taken containsIndex:(NSUInteger)slot])
		{
			slot = -1;
			for (int i = 0; i < kAutosaveSlot && slot < 0; i++)
				if (slots[i] == NSNull.null && ![taken containsIndex:(NSUInteger)i]) slot = i;
		}
		if (slot < 0) { [rejected addObject:[NSString stringWithFormat:@"%@ (no free slot: import it alone to pick one)", save[@"name"]]]; continue; }
		[taken addIndex:(NSUInteger)slot];
		[plan addObject:@{@"save": save, @"slot": @(slot)}];
		id old = slots[slot];
		[lines addObject:old == NSNull.null ? [NSString stringWithFormat:@"%@: %@", SlotName(slot), save[@"title"]]
		                                    : [NSString stringWithFormat:@"%@: %@ (replaces %@)", SlotName(slot), save[@"title"], old[@"title"]]];
	}
	if (!plan.count) { [_toast showTitle:@"Not imported" body:[rejected componentsJoinedByString:@"\n"] sticky:YES]; return; }
	UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Import %lu saves?", (unsigned long)plan.count]
	                                                           message:[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n\nA replaced save is kept in Rockstar Games › GTA V › Replaced saves."]
	                                                    preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Import" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		[self importPlan:plan rejected:rejected];
	}]];
	[self presentViewController:a animated:YES completion:nil];
}
// One save: the player picks its slot, its own (by name) and the free ones first
- (void)pickSlotFor:(NSDictionary *)save rejected:(NSArray<NSString *> *)rejected
{
	NSArray *slots = SaveSlots();
	const int own = SlotFromName(save[@"name"]);
	NSMutableArray<NSNumber *> *order = [NSMutableArray array];
	if (own >= 0) [order addObject:@(own)];
	for (int i = 0; i < kSaveSlots; i++) if (i != own && slots[i] == NSNull.null) [order addObject:@(i)];
	for (int i = 0; i < kSaveSlots; i++) if (i != own && slots[i] != NSNull.null) [order addObject:@(i)];
	UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Import “%@”", save[@"title"]]
	                                                               message:@"Pick its slot. A save already there is kept in Rockstar Games › GTA V › Replaced saves."
	                                                        preferredStyle:UIAlertControllerStyleActionSheet];
	for (NSNumber *n in order)
	{
		const int slot = n.intValue;
		id old = slots[slot];
		NSString *title = old == NSNull.null ? [NSString stringWithFormat:@"%@ · empty", SlotName(slot)]
		                                     : [NSString stringWithFormat:@"%@ · replaces %@", SlotName(slot), old[@"title"]];
		[sheet addAction:[UIAlertAction actionWithTitle:title style:old == NSNull.null ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
		                                        handler:^(UIAlertAction *) { [self importPlan:@[@{@"save": save, @"slot": @(slot)}] rejected:rejected]; }]];
	}
	[sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	sheet.popoverPresentationController.sourceView = _importSave;
	sheet.popoverPresentationController.sourceRect = _importSave.bounds;
	[self presentViewController:sheet animated:YES completion:nil];
}
- (void)importPlan:(NSArray<NSDictionary *> *)plan rejected:(NSArray<NSString *> *)rejected
{
	NSDateFormatter *f = [NSDateFormatter new];
	f.dateFormat = @"yyyy-MM-dd HH.mm.ss";
	NSString *stamp = [f stringFromDate:NSDate.date];
	NSMutableArray<NSString *> *done = [NSMutableArray array], *failed = [rejected mutableCopy];
	for (NSDictionary *step in plan)
	{
		NSDictionary *save = step[@"save"];
		const int slot = [step[@"slot"] intValue];
		NSString *error = ImportSave(save[@"data"], slot, stamp);
		if (error) [failed addObject:[NSString stringWithFormat:@"%@: %@", save[@"name"], error]];
		else [done addObject:[NSString stringWithFormat:@"“%@” in %@", save[@"title"], SlotName(slot)]];
	}
	NSMutableString *body = [NSMutableString string];
	if (done.count) [body appendFormat:@"%@. Load it from the game's pause menu: Game › Load Game.", [done componentsJoinedByString:@", "]];
	if (failed.count) [body appendFormat:@"%@Not imported: %@", body.length ? @"\n" : @"", [failed componentsJoinedByString:@"; "]];
	[_toast showTitle:done.count ? @"Save imported" : @"Not imported" body:body sticky:failed.count > 0];
	if (_tab == kTabData) [self reloadData];
}
- (void)openFiles
{
	NSString *dir = [GameDir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:dir]];
	if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

// Counts the archives in the background; the notice in the corner says what it found
- (void)scan
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		RemoveImportLeftovers();
		NSFileManager *fm = NSFileManager.defaultManager;
		NSString *dir = GameDir();
		const BOOL ready = [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"common.rpf"]];
		NSUInteger archives = 0;
		unsigned long long bytes = 0;
		for (NSURL *u in [fm enumeratorAtURL:[NSURL fileURLWithPath:dir] includingPropertiesForKeys:@[NSURLFileSizeKey] options:0 errorHandler:nil])
			if ([u.pathExtension.lowercaseString isEqualToString:@"rpf"])
			{
				NSNumber *n = nil;
				[u getResourceValue:&n forKey:NSURLFileSizeKey error:nil];
				archives++;
				bytes += n.unsignedLongLongValue;
			}
		BOOL isDir = NO;
		const BOOL patches = [fm fileExistsAtPath:[DocsDir() stringByAppendingPathComponent:@"GTAV_patch"] isDirectory:&isDir] && isDir;
		const BOOL apple6 = [MTLCreateSystemDefaultDevice() supportsFamily:MTLGPUFamilyApple6] && !A12Path();	// A13: DXMT patch_dxmt_oldios.py
		const int oct18 = ready && !patches ? CheckOct18Patch() : -1;	// a GTAV_patch folder still to apply: the game's start does it
		if (CmdMSAA() > 0)	// 2026-10-31 (game batch 113)
			fprintf(stderr, "[launcher] MSAA: on, %dx from commandline.txt's -multiSample (purple lines or crashes on Apple GPUs)\n", CmdMSAA());
		dispatch_async(dispatch_get_main_queue(), ^{
			self->_scan = @{@"ready": @(ready), @"archives": @(archives), @"bytes": @(bytes), @"patches": @(patches), @"oct18": @(oct18)};
			if (self->_tab == kTabData) [self reloadData];
			if (self->_onQuit) return;	// back from the game (Exit Game): it is running, no news there
			NSString *title = @"Rockstar Games Launcher";
			NSString *patchNote = oct18 == 0 ? [@"\n\n" stringByAppendingString:Oct18Warning()] : @"";	// after a GPU's notice
			if (!ready)
			{
				[self->_play setTitle:@"NO GAME DATA" symbol:@"exclamationmark.triangle.fill" busy:NO];
				self->_play.dimmed = YES;
				if (!self->_quietScan) [self->_toast showTitle:title body:[NSString stringWithFormat:@"Scan Complete! No titles were found. Move the GTAV folder to Files > On My %@ > GTA V.", DeviceWord()] sticky:YES];
			}
			else if (self->_quietScan) return;	// a launcher made again for a language pick: the first one said it
			else if (!apple6 && A12Path())
				[self->_toast showTitle:title body:[NSString stringWithFormat:@"This %@'s %@ runs the game on an experimental path (DirectX 10, the lowest presets). If it doesn't start, send the Logs folder.%@", DeviceWord(), ChipName(), patchNote] sticky:YES];
			else if (!apple6)
				[self->_toast showTitle:title body:[NSString stringWithFormat:@"This %@'s GPU (%@) is older than the A13 the game needs. It will probably not start.%@", DeviceWord(), ChipName(), patchNote] sticky:YES];
			else if (patches)
				[self->_toast showTitle:title body:@"Scan Complete! Grand Theft Auto V found. Its data is decrypted at the first start." sticky:NO];
			else if (oct18 == 0)
				[self->_toast showTitle:title body:Oct18Warning() sticky:YES];
			else
				[self->_toast showTitle:title body:[NSString stringWithFormat:@"Scan Complete! Grand Theft Auto V is ready (%lu archives, %@).",
				                                    (unsigned long)archives, ByteText(bytes)] sticky:NO];
		});
	});
}

// ------------------------------------------------ MODS (2026-10-23; import, switches and remove 2026-10-27)
- (void)buildMods
{
	_modsTitle = Label(Font(22, UIFontWeightBold), UIColor.whiteColor);
	_modsTitle.text = @"Mods";
	_modsSubtitle = Label(Font(12, UIFontWeightRegular), Hex(kGrey));
	_modsSubtitle.text = @"They load from the mods folder; the game's own files stay as they are.";
	_modsSubtitle.adjustsFontSizeToFitWidth = YES;
	_modsSubtitle.minimumScaleFactor = 0.8;
	_importMod = [self textButton:@"IMPORT MOD" font:Font(11, UIFontWeightHeavy) color:UIColor.blackColor kern:1 action:@selector(importMod)];
	_importMod.backgroundColor = UIColor.whiteColor;
	_importMod.layer.cornerRadius = 4;
	_importMod.accessibilityHint = @"Adds a mod from Files as it was downloaded: its .zip, .rar, .7z or .oiv, or its dlc.rpf";
	_modsFolder = [self textButton:@"MODS FOLDER" font:Font(11, UIFontWeightHeavy) color:UIColor.whiteColor kern:1 action:@selector(openModsFolder)];
	_modsFolder.backgroundColor = Hex(0xFFFFFF, 0.12);
	_modsFolder.layer.cornerRadius = 4;
	_modsScroll = [UIScrollView new];
	_modsScroll.alwaysBounceVertical = YES;
	_modsContent = [UIView new];
	[_modsScroll addSubview:_modsContent];
	_modsTags = [UIScrollView new];
	_modsTags.showsHorizontalScrollIndicator = NO;
	_modsTags.alwaysBounceHorizontal = YES;
	_modsBack = [UIButton buttonWithType:UIButtonTypeCustom];
	[_modsBack setImage:Symbol(@"chevron.left", 17, UIImageSymbolWeightSemibold, UIColor.whiteColor) forState:UIControlStateNormal];
	[_modsBack setImage:Symbol(@"chevron.left", 17, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.6)) forState:UIControlStateHighlighted];
	[_modsBack addTarget:self action:@selector(hideScriptHook) forControlEvents:UIControlEventTouchUpInside];
	_modsBack.accessibilityLabel = @"Back";
	_modsBack.hidden = YES;
	for (UIView *v in @[_modsTitle, _modsSubtitle, _importMod, _modsFolder, _modsTags, _modsScroll, _modsBack]) [_mods addSubview:v];
	[self reloadMods];
}
// 2026-11-02: a tag tapped: its mods alone (ALL: every one)
- (void)modsTagTapped:(UIButton *)b
{
	_modsTag = b.tag == 0 ? nil : kModTagOrder[b.tag - 1];
	[self reloadMods];
	[_modsScroll setContentOffset:CGPointZero animated:NO];
}
// Files at the mods folder (the app's documents are shared with Files)
- (void)openModsFolder
{
	[NSFileManager.defaultManager createDirectoryAtPath:ModsDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *path = [ModsDir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:path]];
	[UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL ok) {
		if (!ok)
			[self->_toast showTitle:@"Mods folder" body:[NSString stringWithFormat:@"Files > On My %@ > GTA V > GTAV > mods", DeviceWord()] sticky:NO];
	}];
}
- (void)importMod
{
	if (_importing) return;
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.item", @"public.data", @"public.zip-archive"]
	                                                                                                inMode:UIDocumentPickerModeImport];
	picker.allowsMultipleSelection = YES;
	picker.delegate = self;
	_pickPurpose = kPickMods;
	[self presentViewController:picker animated:YES completion:nil];
}
- (void)importModsFrom:(NSArray<NSURL *> *)urls
{
	if (_importing || !urls.count) return;
	NSMutableArray<NSString *> *paths = [NSMutableArray array], *names = [NSMutableArray array];
	for (NSURL *url in urls) { [paths addObject:url.path]; [names addObject:url.lastPathComponent ?: @"?"]; }
	ImportProgressStart(names);
	[self setImporting:YES];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableArray<NSString *> *done = [NSMutableArray array], *problems = [NSMutableArray array];
		ImportModFiles(paths, names, done, problems);
		// 2026-10-28: Import mode handed over copies (tmp/<app>-Inbox), a DLC pack's 2 GB each: gone now, not when iOS clears tmp
		NSString *tmp = [NSTemporaryDirectory().stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
		for (NSString *p in paths)
			if ([p.stringByResolvingSymlinksInPath hasPrefix:tmp]) [NSFileManager.defaultManager removeItemAtPath:p error:nil];
		dispatch_async(dispatch_get_main_queue(), ^{
			[self setImporting:NO];
			[self reloadMods];
			NSMutableArray *lines = [done mutableCopy];
			if ([[done componentsJoinedByString:@"\n"] containsString:@" vehicle"])	// InstallPack's lines: an add-on car came in
				[lines addObject:@"In the game: trainer › Spawn a vehicle › Add-on cars."];
			[lines addObjectsFromArray:problems];
			[self->_toast showTitle:done.count ? (problems.count ? @"Imported, with problems" : @"Imported") : @"Not imported"
			                   body:[lines componentsJoinedByString:@"\n"] sticky:YES];
		});
	});
}
// IMPORT MOD at work (2026-10-28): the notice shows how far (importTick, ten times a second); IMPORT MOD and Play wait,
// Play saying why
- (void)setImporting:(BOOL)on
{
	_importing = on;
	_importMod.enabled = !on;
	_importMod.alpha = on ? 0.5 : 1;
	_play.enabled = !on;
	if (on) [_play setTitle:@"IMPORTING" symbol:nil busy:YES];
	else if (_scan && ![_scan[@"ready"] boolValue]) [_play setTitle:@"NO GAME DATA" symbol:@"exclamationmark.triangle.fill" busy:NO];
	else [_play setTitle:_onQuit ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	[_importTimer invalidate];
	_importTimer = nil;
	if (!on) return;
	[self importTick];
	__weak MPLauncherViewController *me = self;
	_importTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *) { [me importTick]; }];
	[NSRunLoop.mainRunLoop addTimer:_importTimer forMode:NSRunLoopCommonModes];	// also while a list scrolls
}
- (void)importTick
{
	NSString *step = nil;
	uint64_t total = 0;
	int file = 0, files = 0;
	const double at = ImportProgressNow(&step, &total, &file, &files);
	[_toast showProgress:at title:files > 1 ? [NSString stringWithFormat:@"Importing %d of %d…", file, files] : @"Importing…" step:step ?: @""
	              detail:total >> 20 ? [NSString stringWithFormat:@"%@ of %@", ByteText((unsigned long long)(at * total)), ByteText(total)] : @""];
}
// a mod's switch: the game skips a name starting with '_'
- (void)modToggled:(MPLToggle *)t
{
	NSString *name = t.accessibilityIdentifier;
	NSString *base = [name hasPrefix:@"_"] || [name hasPrefix:@"."] ? [name substringFromIndex:1] : name;
	NSString *target = t.on ? base : [@"_" stringByAppendingString:base];
	NSString *clash = t.on ? DeviceClash(base, ReadModJson([ModsDir() stringByAppendingPathComponent:name])[@"device"]) : nil;
	if (clash)
	{
		[_toast showTitle:@"Not switched on" body:[NSString stringWithFormat:@"%@ uses the same name inside as %@, so only one can load. Switch %@ off first.", base, clash, clash] sticky:NO];
		[self reloadMods];
		return;
	}
	NSError *err = nil;
	if (![target isEqualToString:name] &&
	    ![NSFileManager.defaultManager moveItemAtPath:[ModsDir() stringByAppendingPathComponent:name] toPath:[ModsDir() stringByAppendingPathComponent:target] error:&err])
		[_toast showTitle:@"Not switched" body:err.localizedDescription ?: @"" sticky:NO];
	[self reloadMods];
}
- (void)modRemoveTapped:(UIButton *)b
{
	NSString *name = b.accessibilityIdentifier;
	NSString *path = [ModsDir() stringByAppendingPathComponent:name];
	NSString *title = b.accessibilityValue ?: name;
	UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Remove %@?", title]
	                                                           message:[NSString stringWithFormat:@"Deletes mods/%@ from the %@. To keep it but not load it, switch it off instead.", name, DeviceWord()]
	                                                    preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) {
		NSError *err = nil;
		if (![NSFileManager.defaultManager removeItemAtPath:path error:&err])
			[self->_toast showTitle:@"Not removed" body:err.localizedDescription ?: @"" sticky:NO];
		else
			[self->_toast showTitle:@"Removed" body:[NSString stringWithFormat:@"%@ is gone from the mods folder.", title] sticky:NO];
		[self reloadMods];
	}]];
	[self presentViewController:a animated:YES completion:nil];
}
// a section's caption over the rows (tag 20: laid out as one)
- (UILabel *)modsSection:(NSString *)title
{
	UILabel *l = Label(Font(10, UIFontWeightHeavy), Hex(kGrey));
	l.attributedText = Spaced(title, Font(10, UIFontWeightHeavy), Hex(kGrey), 1.2);
	l.tag = 20;
	return l;
}
// one mod in the folder (tag 21): its name, what it holds, size and state; the switch renames it (a '_' in front: off),
// the bin deletes it
- (UIView *)installedRow:(NSDictionary *)mod
{
	const bool addon = [mod[@"kind"] isEqualToString:@"addon"], on = [mod[@"on"] boolValue];
	const int maps = [mod[@"maps"] intValue];
	NSMutableArray *models = [NSMutableArray array], *people = [NSMutableArray array];	// its cars, its characters (game batch 95)
	for (NSDictionary *v in mod[@"vehicles"]) if ([v isKindOfClass:NSDictionary.class] && v[@"model"]) [models addObject:v[@"model"]];
	for (NSDictionary *p in mod[@"peds"]) if ([p isKindOfClass:NSDictionary.class] && p[@"model"]) [people addObject:p[@"model"]];
	UIView *r = [UIView new];
	r.tag = 21;
	r.backgroundColor = Hex(0x141414, 0.95);
	r.layer.cornerRadius = 6;
	NSString *language = mod[@"language"];	// game batch 96: a translation
	NSArray *clothes = [mod[@"clothes"] isKindOfClass:NSArray.class] ? mod[@"clothes"] : @[];	// 2026-10-30: a pack of clothes
	NSDictionary *placed = [mod[@"placements"] isKindOfClass:NSDictionary.class] ? mod[@"placements"] : nil;	// 2026-10-30
	UIImageView *icon = [[UIImageView alloc] initWithImage:Symbol([mod[@"kind"] isEqualToString:@"scripthook"] ? @"chevron.left.forwardslash.chevron.right"
	                                                              : [mod[@"kind"] isEqualToString:@"native"] ? @"speedometer"
	                                                              : placed ? @"mappin.and.ellipse" : maps ? @"map.fill" : people.count && !models.count ? @"person.fill"
	                                                              : clothes.count && !models.count ? @"tshirt.fill" : addon && models.count ? @"car.fill"
	                                                              : language.length ? @"character.bubble.fill" : @"shippingbox.fill",
	                                                              17, UIImageSymbolWeightSemibold, Hex(kYellow))];
	icon.contentMode = UIViewContentModeCenter;
	icon.tag = 1;
	UILabel *n = Label(Font(14, UIFontWeightSemibold), UIColor.whiteColor);
	n.text = mod[@"title"];
	n.tag = 2;
	UILabel *d = Label(Font(11, UIFontWeightRegular), Hex(0xBDBDBD));
	d.text = ModSummary(mod);
	d.tag = 3;
	MPLToggle *t = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 44, 26)];
	t.on = on;
	t.tag = 4;
	t.accessibilityIdentifier = mod[@"name"];
	t.accessibilityLabel = [NSString stringWithFormat:@"Load %@", n.text];
	[t addTarget:self action:@selector(modToggled:) forControlEvents:UIControlEventValueChanged];
	UIButton *bin = [UIButton buttonWithType:UIButtonTypeCustom];
	[bin setImage:Symbol(@"trash", 14, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.6)) forState:UIControlStateNormal];
	bin.tag = 5;
	bin.accessibilityIdentifier = mod[@"name"];
	bin.accessibilityValue = n.text;
	bin.accessibilityLabel = [NSString stringWithFormat:@"Remove %@", n.text];
	[bin addTarget:self action:@selector(modRemoveTapped:) forControlEvents:UIControlEventTouchUpInside];
	for (UIView *v in @[icon, n, d, t, bin]) [r addSubview:v];
	UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(modRowTapped:)];	// 2026-10-30: all of it
	tap.name = mod[@"name"];
	tap.delegate = self;
	[r addGestureRecognizer:tap];
	return r;
}
// a kind of mod that works (tag 22), with its category
- (UIView *)catalogCard:(NSDictionary *)mod
{
	static NSDictionary<NSString *, NSNumber *> *tints = @{@"Vehicles": @0xE0782E, @"Characters": @0xC2261B, @"World": @0x1F6F6A,
	                                                       @"Gameplay": @0x6A4BC4};
	UIView *c = [UIView new];
	c.tag = 22;
	c.backgroundColor = Hex(0x141414, 0.95);
	c.layer.cornerRadius = 6;
	c.layer.borderColor = Hex(0xFFFFFF, 0.06).CGColor;
	c.layer.borderWidth = 1;
	UIView *tile = [UIView new];
	tile.tag = 1;
	tile.backgroundColor = Hex([tints[mod[@"category"]] unsignedIntValue] ?: 0x3C3C3C);
	tile.layer.cornerRadius = 8;
	UIImageView *icon = [[UIImageView alloc] initWithImage:Symbol(mod[@"symbol"], 18, UIImageSymbolWeightSemibold, UIColor.whiteColor)];
	icon.contentMode = UIViewContentModeCenter;
	icon.tag = 2;
	[tile addSubview:icon];
	UILabel *n = Label(Font(14, UIFontWeightSemibold), UIColor.whiteColor);
	n.text = mod[@"name"];
	n.adjustsFontSizeToFitWidth = YES;
	n.minimumScaleFactor = 0.8;
	n.tag = 3;
	UILabel *d = Label(Font(11, UIFontWeightRegular), Hex(0xBDBDBD));
	d.text = mod[@"detail"];
	d.numberOfLines = 2;
	d.tag = 4;
	UILabel *chip = Label(Font(9, UIFontWeightHeavy), Hex(0xFFFFFF, 0.75));
	chip.attributedText = Spaced([mod[@"category"] uppercaseString], Font(9, UIFontWeightHeavy), Hex(0xFFFFFF, 0.75), 1);
	chip.textAlignment = NSTextAlignmentCenter;
	chip.backgroundColor = Hex(0x2A2A2A);
	chip.layer.cornerRadius = 4;
	chip.clipsToBounds = YES;
	chip.tag = 5;
	UILabel *st = Label(Font(10.5, UIFontWeightSemibold), Hex(0x3FB950));
	st.text = [NSString stringWithFormat:@"● Works with the mods folder · %@", mod[@"size"]];
	st.tag = 6;
	for (UIView *v in @[tile, n, d, chip, st]) [c addSubview:v];
	UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(catalogCardTapped:)];	// 2026-10-30
	tap.name = mod[@"name"];
	[c addGestureRecognizer:tap];
	return c;
}
// 2026-10-30: a mod's row or a catalogue card tapped: everything about it (ModDetails), the row's line cut off
- (void)modRowTapped:(UITapGestureRecognizer *)g
{
	for (NSDictionary *m in InstalledMods())
		if ([m[@"name"] isEqualToString:g.name])
			_message = [MPLMessage showTitle:m[@"title"] body:ModDetails(m) in:self.view];
}
- (void)catalogCardTapped:(UITapGestureRecognizer *)g
{
	for (NSDictionary *m in ModCatalog())
		if ([m[@"name"] isEqualToString:g.name])
			_message = [MPLMessage showTitle:m[@"name"] body:[NSString stringWithFormat:@"%@\n\nUsual size: %@. Works with the mods folder: IMPORT MOD above takes the download.", m[@"detail"], m[@"size"]] in:self.view];
}
// the rows' taps leave their switch and bin alone
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch
{
	for (UIView *v = touch.view; v && v != g.view; v = v.superview)
		if ([v isKindOfClass:UIControl.class]) return NO;
	return YES;
}
- (void)reloadMods
{
	for (UIView *v in _modsContent.subviews.copy) [v removeFromSuperview];
	[_shLine removeFromSuperview];
	_shLine = nil;
	// 2026-11-03 (the user: "after scripthook is imported, make it like its own section/line ScriptHook right above the
	// tags and below the Mods and Import Mods Mods Folder buttons"): the ScriptHook pack leaves the list for its line
	NSDictionary *pack = nil;
	NSMutableArray<NSDictionary *> *mods = [NSMutableArray array];
	for (NSDictionary *m in InstalledMods())
		if ([m[@"kind"] isEqualToString:@"scripthook"]) { if (!pack) pack = m; }
		else [mods addObject:m];
	NSArray<NSDictionary *> *installed = mods;
	if (!pack) _showScriptHook = NO;
	_modsBack.hidden = !_showScriptHook;
	_modsTitle.text = _showScriptHook ? pack[@"title"] : @"Mods";
	_modsSubtitle.text = _showScriptHook ? @"Its script mods and settings. Changes apply the next time you start the game."
	                                     : @"They load from the mods folder; the game's own files stay as they are.";
	if (_showScriptHook)
	{
		for (UIView *v in _modsTags.subviews.copy) [v removeFromSuperview];
		[self reloadScriptHook:pack];
		return;
	}
	if (pack)
	{
		_shLine = [self scriptHookLine:pack];
		[_mods addSubview:_shLine];
	}
	// 2026-11-02: the tags the mods here have, in kModTagOrder's order; the picked one leaves its mods alone
	NSMutableSet<NSString *> *present = [NSMutableSet set];
	for (NSDictionary *m in installed) [present addObjectsFromArray:ModTags(m, false)];
	for (NSDictionary *m in ModCatalog()) [present addObjectsFromArray:ModTags(m, true)];
	if (_modsTag && ![present containsObject:_modsTag]) _modsTag = nil;
	for (UIView *v in _modsTags.subviews.copy) [v removeFromSuperview];
	for (NSInteger i = 0; i <= (NSInteger)kModTagOrder.count; i++)
	{
		NSString *tag = i ? kModTagOrder[i - 1] : nil;
		if (tag && ![present containsObject:tag]) continue;
		const bool on = tag ? [tag isEqualToString:_modsTag ?: @""] : !_modsTag;
		UIButton *b = [self textButton:(tag ?: @"All").uppercaseString font:Font(10, UIFontWeightHeavy) color:on ? UIColor.blackColor : UIColor.whiteColor
		                          kern:1 action:@selector(modsTagTapped:)];
		b.tag = i;
		b.backgroundColor = on ? UIColor.whiteColor : Hex(0xFFFFFF, 0.12);
		b.layer.cornerRadius = 4;
		[_modsTags addSubview:b];
	}
	NSArray<NSDictionary *> *shown = [installed filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *m, NSDictionary *) {
		return !self->_modsTag || [ModTags(m, false) containsObject:self->_modsTag];
	}]];
	NSArray<NSDictionary *> *cards = [ModCatalog() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *m, NSDictionary *) {
		return !self->_modsTag || [ModTags(m, true) containsObject:self->_modsTag];
	}]];
	[_modsContent addSubview:[self modsSection:_modsTag ? [NSString stringWithFormat:@"IN YOUR MODS FOLDER · %lu OF %lu", (unsigned long)shown.count, (unsigned long)installed.count]
	                                                    : [NSString stringWithFormat:@"IN YOUR MODS FOLDER · %lu", (unsigned long)installed.count]]];
	for (NSDictionary *m in shown) [_modsContent addSubview:[self installedRow:m]];
	if (!shown.count)
	{
		UILabel *empty = Label(Font(12, UIFontWeightRegular), Hex(0xBDBDBD));
		empty.numberOfLines = 2;
		empty.text = installed.count ? @"None with this tag." : @"No mods yet. IMPORT MOD takes a mod as it's downloaded: its .zip, .rar, .7z or .oiv, or its dlc.rpf.";
		empty.tag = 23;
		[_modsContent addSubview:empty];
	}
	if (cards.count)
	{
		[_modsContent addSubview:[self modsSection:@"MODS THAT WORK"]];
		for (NSDictionary *m in cards) [_modsContent addSubview:[self catalogCard:m]];
	}
	[self layoutMods];
}
- (void)layoutMods
{
	const CGFloat W = _mods.bounds.size.width, H = _mods.bounds.size.height;
	if (W <= 0) return;
	const CGFloat titleX = _showScriptHook ? 50 : 22;	// the title after the back chevron
	_modsBack.frame = CGRectMake(12, 0, 34, 46);
	_modsTitle.frame = CGRectMake(titleX, 0, W - 330 - titleX + 22, 28);
	_modsSubtitle.frame = CGRectMake(titleX, 28, W - 330 - titleX + 22, 18);
	_modsFolder.frame = CGRectMake(W - 22 - 128, 6, 128, 32);
	_importMod.frame = CGRectMake(W - 22 - 128 - 10 - 120, 6, 120, 32);
	_importMod.hidden = _modsFolder.hidden = _showScriptHook;
	_modsTags.hidden = _showScriptHook;
	// 2026-11-03: the ScriptHook add-on's buttons (IMPORT SCRIPT; SHRINK MOD when opted in) where IMPORT MOD and MODS
	// FOLDER are, on its page alone, right to left; a switch of its (AUTO HEAT: ON / OFF) is a row of the page instead
	NSMutableArray<NSNumber *> *buttons = [NSMutableArray array];
	if (_showScriptHook)
		for (NSUInteger i = 0; i < modhost_mods_count(); i++)
			if (!AddonSwitchTitle(modhost_mods_label(i))) [buttons addObject:@(i)];
	const NSUInteger addons = modhost_mods_count();
	if (!_addonButtons) _addonButtons = [NSMutableArray array];
	while (_addonButtons.count < addons)
	{
		UIButton *b = [self textButton:@"" font:Font(10, UIFontWeightHeavy) color:UIColor.whiteColor kern:1 action:@selector(addonButtonTapped:)];
		b.tag = (NSInteger)_addonButtons.count;
		b.backgroundColor = Hex(0xFFFFFF, 0.12);
		b.layer.cornerRadius = 4;
		[_mods addSubview:b];
		[_addonButtons addObject:b];
	}
	CGFloat ax = W - 22;
	for (UIButton *b in _addonButtons) b.hidden = YES;
	for (NSNumber *n in buttons)
	{
		const NSUInteger i = n.unsignedIntegerValue;
		UIButton *b = _addonButtons[i];
		NSString *label = modhost_mods_label(i);
		const bool first = ax == W - 22;	// the right-most, white as IMPORT MOD
		UIColor *c = first ? UIColor.blackColor : UIColor.whiteColor;
		[b setAttributedTitle:Spaced(label, Font(11, UIFontWeightHeavy), c, 1) forState:UIControlStateNormal];
		[b setAttributedTitle:Spaced(label, Font(11, UIFontWeightHeavy), [c colorWithAlphaComponent:0.6], 1) forState:UIControlStateHighlighted];
		b.backgroundColor = first ? UIColor.whiteColor : Hex(0xFFFFFF, 0.12);
		const CGFloat bw = MAX(ceil([b.currentAttributedTitle size].width) + 28, 120);
		b.frame = CGRectMake(ax - bw, 6, bw, 32);
		b.hidden = NO;
		ax -= bw + 10;
	}
	if (buttons.count) _modsTitle.frame = CGRectMake(titleX, 0, MAX(ax - titleX - 12, 120), 28), _modsSubtitle.frame = CGRectMake(titleX, 28, MAX(ax - titleX - 12, 120), 18);
	if (self.narrowScreen)	// 2026-11-13 (batch 153): a 4.7" screen: the line under the buttons, the whole width (above the list's 54)
		_modsSubtitle.frame = CGRectMake(titleX, 39, W - titleX - 22, 15);
	// the ScriptHook line (tag 21's parts, and 6: the chevron), the tags and the list under it
	const CGFloat lw = W - 44, lh = 50;
	_shLine.frame = CGRectMake(22, 54, lw, lh);
	[_shLine viewWithTag:1].frame = CGRectMake(14, 0, 22, lh);
	[_shLine viewWithTag:2].frame = CGRectMake(46, 8, lw - 190, 18);
	[_shLine viewWithTag:3].frame = CGRectMake(46, 27, lw - 190, 15);
	[_shLine viewWithTag:6].frame = CGRectMake(lw - 14 - 14, 0, 14, lh);
	[_shLine viewWithTag:4].frame = CGRectMake(lw - 14 - 14 - 14 - 44, (lh - 26) / 2, 44, 26);
	[_shLine viewWithTag:5].frame = CGRectMake(lw - 14 - 14 - 14 - 44 - 10 - 36, (lh - 36) / 2, 36, 36);
	const CGFloat below = _showScriptHook ? -34 : _shLine ? lh + 8 : 0;	// the page: no tags, its list right under the title
	CGFloat tx = 22;	// 2026-11-02: the tags' row
	for (UIButton *b in _modsTags.subviews)
	{
		if (![b isKindOfClass:UIButton.class]) continue;
		const CGFloat bw = ceil([b.currentAttributedTitle size].width) + 20;
		b.frame = CGRectMake(tx, 2, bw, 26);
		tx += bw + 8;
	}
	_modsTags.frame = CGRectMake(0, 54 + below, W, 30);
	_modsTags.contentSize = CGSizeMake(tx + 14, 30);
	_modsScroll.frame = CGRectMake(0, 90 + below, W, H - 90 - below);
	const CGFloat gap = 10, inner = W - 44;
	const int columns = inner > 900 ? 3 : 2;
	const CGFloat cw = (inner - gap * (columns - 1)) / columns, ch = 112, rh = 50;
	CGFloat y = 0;
	int col = 0;
	for (UIView *v in _modsContent.subviews)
	{
		if (v.tag != 22 && col) { y += ch + gap; col = 0; }	// a row of cards ends before anything else
		switch (v.tag)
		{
		case 20: v.frame = CGRectMake(22, y + (y > 0 ? 8 : 0), inner, 16); y += (y > 0 ? 8 : 0) + 24; break;
		case 23: v.frame = CGRectMake(22, y, inner, 34); y += 42; break;
		case 21:
			v.frame = CGRectMake(22, y, inner, rh);
			[v viewWithTag:1].frame = CGRectMake(14, 0, 22, rh);
			[v viewWithTag:2].frame = CGRectMake(46, 8, inner - 160, 18);
			[v viewWithTag:3].frame = CGRectMake(46, 27, inner - 160, 15);
			[v viewWithTag:4].frame = CGRectMake(inner - 14 - 44, (rh - 26) / 2, 44, 26);
			[v viewWithTag:5].frame = CGRectMake(inner - 14 - 44 - 10 - 36, (rh - 36) / 2, 36, 36);
			y += rh + 6;
			break;
		case 22:
		{
			v.frame = CGRectMake(22 + col * (cw + gap), y, cw, ch);
			[v viewWithTag:1].frame = CGRectMake(12, 12, 34, 34);
			[[v viewWithTag:1] viewWithTag:2].frame = CGRectMake(0, 0, 34, 34);
			[v viewWithTag:3].frame = CGRectMake(56, 10, cw - 56 - 12, 18);
			UILabel *chip = (UILabel *)[v viewWithTag:5];
			const CGFloat chipW = [chip.attributedText size].width + 12;
			chip.frame = CGRectMake(56, 31, chipW, 15);
			[v viewWithTag:4].frame = CGRectMake(12, 52, cw - 24, 30);
			[v viewWithTag:6].frame = CGRectMake(12, ch - 24, cw - 24, 16);
			if (++col == columns) { y += ch + gap; col = 0; }
			break;
		}
		}
	}
	if (col) y += ch + gap;
	_modsContent.frame = CGRectMake(0, 0, W, y + 8);
	_modsScroll.contentSize = _modsContent.bounds.size;
}
// 2026-11-03: one of the ScriptHook add-on's buttons; its label may change (AUTO HEAT: ON / OFF)
- (void)addonButtonTapped:(UIButton *)b
{
	modhost_mods_tap((NSUInteger)b.tag, self);
	[self reloadMods];
}
// the pack's line (tags as a tag 21 row's, and 6: a chevron): its switch and bin as a mod's; a tap anywhere else opens
// its page
- (UIView *)scriptHookLine:(NSDictionary *)pack
{
	UIView *r = [self installedRow:pack];
	for (UIGestureRecognizer *g in r.gestureRecognizers.copy) [r removeGestureRecognizer:g];
	r.tag = 0;
	r.layer.borderColor = Hex(kYellow, 0.35).CGColor;
	r.layer.borderWidth = 1;
	UIImageView *chevron = [[UIImageView alloc] initWithImage:Symbol(@"chevron.right", 13, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.6))];
	chevron.contentMode = UIViewContentModeCenter;
	chevron.tag = 6;
	[r addSubview:chevron];
	UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showScriptHook)];
	tap.delegate = self;	// its switch and bin keep their taps
	[r addGestureRecognizer:tap];
	__weak MPLauncherViewController *padSelf = self;
	MPPadSetAction(r, ^{ [padSelf showScriptHook]; });	// a controller's A
	r.accessibilityHint = @"Opens ScriptHook's page: its scripts, IMPORT SCRIPT and AUTO HEAT";
	return r;
}
- (void)showScriptHook
{
	_showScriptHook = YES;
	[self reloadMods];
	[_modsScroll setContentOffset:CGPointZero animated:NO];
}
- (void)hideScriptHook
{
	_showScriptHook = NO;
	[self reloadMods];
	[_modsScroll setContentOffset:CGPointZero animated:NO];
}
// The ScriptHook page (2026-11-03, the user: "a arrow to enter a new page that shows the installed scripts for toggling
// and again an import script button and auto heat toggle as its own entry for toggle on/off"): the add-on's switches
// (AUTO HEAT) as rows, then the .NET script mods in the pack's scripts folder, each switched as the trainer's Add-ons ›
// Mods does it (name.dll.off: kept, not loaded) or deleted
- (void)reloadScriptHook:(NSDictionary *)pack
{
	NSUInteger switches = 0;
	for (NSUInteger i = 0; i < modhost_mods_count(); i++)
	{
		NSString *label = modhost_mods_label(i);
		NSString *title = AddonSwitchTitle(label);
		if (!title) continue;
		if (!switches++) [_modsContent addSubview:[self modsSection:@"SETTINGS"]];
		const bool on = [label hasSuffix:@": ON"];
		UIView *r = [self scriptRow:title detail:[title isEqualToString:@"AUTO HEAT"]
		                                ? (on ? @"On: a hot phone eases off MetalShade's bloom, haze and AO, then caps the frame rate at 30"
		                                      : @"Off: graphics and frame rate stay as you set them")
		                                : (on ? @"On" : @"Off")
		                         symbol:[title isEqualToString:@"AUTO HEAT"] ? @"thermometer.medium" : @"switch.2" on:on bin:NO];
		MPLToggle *t = (MPLToggle *)[r viewWithTag:4];
		t.accessibilityIdentifier = [NSString stringWithFormat:@"%lu", (unsigned long)i];
		[t addTarget:self action:@selector(addonSwitchToggled:) forControlEvents:UIControlEventValueChanged];
		[_modsContent addSubview:r];
	}
	NSString *dir = [[ModsDir() stringByAppendingPathComponent:pack[@"name"]] stringByAppendingPathComponent:@"scripts"];
	NSMutableArray<NSString *> *files = [NSMutableArray array];
	for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)])
		if ([n.lowercaseString hasSuffix:@".dll"] || [n.lowercaseString hasSuffix:@".dll.off"] || [n.lowercaseString hasSuffix:@".asi"] || [n.lowercaseString hasSuffix:@".asi.off"]) [files addObject:n];	// 2026-11-10: Windows .asi too (the add-on's interpreter)
	[_modsContent addSubview:[self modsSection:[NSString stringWithFormat:@"SCRIPT MODS · %lu", (unsigned long)files.count]]];
	for (NSString *f in files)
	{
		const bool on = ![f.lowercaseString hasSuffix:@".off"];
		NSString *name = (on ? f : f.stringByDeletingPathExtension).stringByDeletingPathExtension;
		const unsigned long long bytes = [[NSFileManager.defaultManager attributesOfItemAtPath:[dir stringByAppendingPathComponent:f] error:nil] fileSize];
		const bool library = [@[@"nativeui", @"lemonui.shvdn3", @"lemonui.shvdn2"] containsObject:name.lowercaseString];	// the pack's own
		NSString *what = on ? (library ? @"menu library other mods use" : @"loads with the game") : @"off: kept, not loaded";
		UIView *r = [self scriptRow:name detail:[NSString stringWithFormat:@"%llu KB · %@", (bytes + 1023) >> 10, what]
		                     symbol:library ? @"books.vertical.fill" : @"puzzlepiece.extension.fill" on:on bin:YES];
		MPLToggle *t = (MPLToggle *)[r viewWithTag:4];
		t.accessibilityIdentifier = [dir stringByAppendingPathComponent:f];
		[t addTarget:self action:@selector(scriptToggled:) forControlEvents:UIControlEventValueChanged];
		UIButton *bin = (UIButton *)[r viewWithTag:5];
		bin.accessibilityIdentifier = [dir stringByAppendingPathComponent:f];
		bin.accessibilityValue = name;
		[bin addTarget:self action:@selector(scriptRemoveTapped:) forControlEvents:UIControlEventTouchUpInside];
		[_modsContent addSubview:r];
	}
	UILabel *note = Label(Font(12, UIFontWeightRegular), Hex(0xBDBDBD));
	note.numberOfLines = 2;
	note.tag = 23;
	note.text = !modhost_loaded() ? ([pack[@"on"] boolValue] ? @"IMPORT SCRIPT and AUTO HEAT show here after the next start of the app."
	                                                         : @"ScriptHook is switched off: switch it on (Mods page) and start the app again for IMPORT SCRIPT and AUTO HEAT.")
	          : files.count ? @"Their settings files: trainer › Add-ons › Mods in the game."
	                        : @"No script mods yet. IMPORT SCRIPT takes a mod as it's downloaded from gta5-mods: its .zip, .dll or .asi.";
	[_modsContent addSubview:note];
	[self layoutMods];
}
// a row of the ScriptHook page, laid out as a mod's (tag 21)
- (UIView *)scriptRow:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol on:(bool)on bin:(bool)withBin
{
	UIView *r = [UIView new];
	r.tag = 21;
	r.backgroundColor = Hex(0x141414, 0.95);
	r.layer.cornerRadius = 6;
	UIImageView *icon = [[UIImageView alloc] initWithImage:Symbol(symbol, 16, UIImageSymbolWeightSemibold, Hex(kYellow))];
	icon.contentMode = UIViewContentModeCenter;
	icon.tag = 1;
	UILabel *n = Label(Font(14, UIFontWeightSemibold), UIColor.whiteColor);
	n.text = title;
	n.tag = 2;
	UILabel *d = Label(Font(11, UIFontWeightRegular), Hex(0xBDBDBD));
	d.text = detail;
	d.tag = 3;
	MPLToggle *t = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 44, 26)];
	t.on = on;
	t.tag = 4;
	t.accessibilityLabel = title;
	for (UIView *v in @[icon, n, d, t]) [r addSubview:v];
	if (withBin)
	{
		UIButton *bin = [UIButton buttonWithType:UIButtonTypeCustom];
		[bin setImage:Symbol(@"trash", 14, UIImageSymbolWeightSemibold, Hex(0xFFFFFF, 0.6)) forState:UIControlStateNormal];
		bin.tag = 5;
		bin.accessibilityLabel = [NSString stringWithFormat:@"Delete %@", title];
		[r addSubview:bin];
	}
	return r;
}
// AUTO HEAT's switch: the add-on flips it (and says what it does)
- (void)addonSwitchToggled:(MPLToggle *)t
{
	modhost_mods_tap((NSUInteger)t.accessibilityIdentifier.integerValue, self);
	[self reloadMods];
}
- (void)scriptToggled:(MPLToggle *)t
{
	NSString *path = t.accessibilityIdentifier;
	const bool off = [path.lowercaseString hasSuffix:@".off"];
	NSString *to = off ? path.stringByDeletingPathExtension : [path stringByAppendingString:@".off"];
	NSError *err = nil;
	if (![NSFileManager.defaultManager moveItemAtPath:path toPath:to error:&err])
		[_toast showTitle:@"Not switched" body:err.localizedDescription ?: @"" sticky:NO];
	[self reloadMods];
}
- (void)scriptRemoveTapped:(UIButton *)b
{
	NSString *path = b.accessibilityIdentifier, *name = b.accessibilityValue ?: path.lastPathComponent;
	UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Delete %@?", name]
	                                                           message:@"Its file goes from ScriptHook's scripts folder; its settings files stay. To keep it but not load it, switch it off instead."
	                                                    preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[a addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) {
		NSError *err = nil;
		if (![NSFileManager.defaultManager removeItemAtPath:path error:&err])
			[self->_toast showTitle:@"Not deleted" body:err.localizedDescription ?: @"" sticky:NO];
		[self reloadMods];
	}]];
	[self presentViewController:a animated:YES completion:nil];
}

// ------------------------------------------------ SETTINGS
- (void)buildSettings
{
	_settingsHeader = Label(Font(10, UIFontWeightHeavy), Hex(kGrey));
	_settingsHeader.attributedText = Spaced(@"GAME SETTINGS", Font(10, UIFontWeightHeavy), Hex(kGrey), 1.4);
	[_settings addSubview:_settingsHeader];
	NSMutableArray *buttons = [NSMutableArray array];
	for (NSDictionary *c in _config.categories)
	{
		UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
		b.tag = (NSInteger)buttons.count;
		b.accessibilityLabel = c[@"title"];
		[b addTarget:self action:@selector(categoryTapped:) forControlEvents:UIControlEventTouchUpInside];
		UIView *bar = [UIView new];
		bar.backgroundColor = Hex(kYellow);
		bar.tag = 99;
		bar.userInteractionEnabled = NO;
		[b addSubview:bar];
		UILabel *title = [UILabel new];
		title.tag = 98;
		title.userInteractionEnabled = NO;
		[b addSubview:title];
		[_settings addSubview:b];
		[buttons addObject:b];
	}
	_categoryButtons = buttons;
	_panelTitle = Label(Font(20, UIFontWeightBold), UIColor.whiteColor);
	_panelTitle.adjustsFontSizeToFitWidth = YES;	// 2026-11-13 (batch 153): a 4.7" iPhone's width: smaller, not cut
	_panelTitle.minimumScaleFactor = 0.7;
	_panelDetail = Label(Font(12, UIFontWeightRegular), Hex(kGrey));
	_undo = [self textButton:@"UNDO CHANGES" font:Font(10.5, UIFontWeightHeavy) color:UIColor.whiteColor kern:1 action:@selector(undoTapped)];
	_undo.layer.borderColor = Hex(0xFFFFFF, 0.5).CGColor;
	_undo.layer.borderWidth = 1;
	_undo.layer.cornerRadius = 4;
	_shareSettings = [self rowButton:@"IMPORT / EXPORT"];
	_shareSettings.accessibilityLabel = @"Import or export graphics settings";
	__weak MPLauncherViewController *weakSelf = self;
	__weak UIButton *weakShare = _shareSettings;
	_shareSettings.showsMenuAsPrimaryAction = YES;
	_shareSettings.menu = [UIMenu menuWithTitle:@"Display, Graphics, Advanced Graphics and Performance" children:@[
		[UIAction actionWithTitle:@"Export as a file…" image:Symbol(@"square.and.arrow.up", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
		                  handler:^(UIAction *) { [weakSelf exportGraphicsAsText:NO from:weakShare]; }],
		[UIAction actionWithTitle:@"Copy as text" image:Symbol(@"doc.on.doc", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
		                  handler:^(UIAction *) { [weakSelf exportGraphicsAsText:YES from:weakShare]; }],
		[UIAction actionWithTitle:@"Import a file…" image:Symbol(@"folder", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
		                  handler:^(UIAction *) { [weakSelf importGraphicsFromClipboard:NO]; }],
		[UIAction actionWithTitle:@"Paste settings" image:Symbol(@"doc.on.clipboard", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
		                  handler:^(UIAction *) { [weakSelf importGraphicsFromClipboard:YES]; }]]];
	// 2026-11-02 evening (the user: "the languages folder should not act as a setting but rather as a button at the top
	// of the section (just like setting import etc.)")
	_languageFolder = [self rowButton:@"LANGUAGES FOLDER"];
	_languageFolder.accessibilityHint = LanguageFolderDetail();
	_languageFolder.hidden = YES;
	[_languageFolder addTarget:self action:@selector(openLanguageFolder) forControlEvents:UIControlEventTouchUpInside];
	// 2026-11-08 (the user: "move the ... GTA VI - Files button to the top of the section (like import/export buttons are etc)")
	_gta6Folder = [self rowButton:@"FILES"];
	_gta6Folder.hidden = YES;
	[_gta6Folder addTarget:self action:@selector(gta6OpenFolder) forControlEvents:UIControlEventTouchUpInside];
	_rows = [UIScrollView new];
	_rows.alwaysBounceVertical = YES;
	_rows.indicatorStyle = UIScrollViewIndicatorStyleWhite;
	_rowsContent = [UIView new];
	[_rows addSubview:_rowsContent];
	for (UIView *v in @[_panelTitle, _panelDetail, _undo, _shareSettings, _languageFolder, _gta6Folder, _rows]) [_settings addSubview:v];
	[self reloadRows];
}
- (void)categoryTapped:(UIButton *)b
{
	_category = b.tag;
	[self reloadRows];
	[_rows setContentOffset:CGPointZero animated:NO];
}
- (void)undoTapped
{
	[_config revert];
	[self reloadRows];
	[self refreshPresets];
}
- (void)layoutSettings
{
	const CGFloat W = _settings.bounds.size.width, H = _settings.bounds.size.height;
	// 2026-11-13 (batch 153, the user: "iphone se or other 4,7inch devices have the content not really fitting in the
	// launcher"): on a narrow screen (a 4.7" iPhone's 667 points) the categories take less, the page's line goes under
	// its buttons, the rows' details get three lines (layoutRows) and the steppers are narrower (reloadRows)
	const bool narrow = self.narrowScreen;
	const CGFloat listX = 22, listW = narrow ? fmax(118, round(W * 0.21)) : fmin(172, W * 0.27);
	_settingsHeader.frame = CGRectMake(listX, 2, listW, 16);
	CGFloat cy = 24;
	for (UIButton *b in _categoryButtons)
	{
		if (b.hidden) continue;	// 2026-11-05: GTA VI's settings have no GTA Online
		b.frame = CGRectMake(listX - 12, cy, listW + 12, 34);
		cy += 38;
		[b viewWithTag:99].frame = CGRectMake(0, 7, 3, 20);
		[b viewWithTag:98].frame = CGRectMake(12, 0, listW, 34);
		((UILabel *)[b viewWithTag:98]).adjustsFontSizeToFitWidth = narrow;	// batch 153: "Advanced Graphics" in bold, on a 4.7" screen
		((UILabel *)[b viewWithTag:98]).minimumScaleFactor = 0.8;
	}
	const CGFloat px = listX + listW + 14, pw = W - px - 10;
	// Import / Export (the graphics pages), the languages folder (Language) or GTA VI's folder at the right, Undo left of it
	const CGFloat topW = !_shareSettings.hidden ? 130 : !_languageFolder.hidden ? 150 : !_gta6Folder.hidden ? 110 : 0, shareW = topW ? topW + 8 : 0;
	const CGFloat undoW = narrow && _undo.hidden ? 0 : 130;	// batch 153: room for Undo only while it shows (narrow)
	_panelTitle.frame = CGRectMake(px, 0, pw - undoW - shareW, 26);
	_panelDetail.frame = narrow ? CGRectMake(px, 36, pw, 18) : CGRectMake(px, 26, pw - 130 - shareW, 18);
	_shareSettings.frame = CGRectMake(px + pw - 130, 4, 130, 30);
	_languageFolder.frame = CGRectMake(px + pw - 150, 4, 150, 30);
	_gta6Folder.frame = CGRectMake(px + pw - 110, 4, 110, 30);
	_undo.frame = CGRectMake(px + pw - shareW - 120, 4, 120, 30);
	const CGFloat rowsY = narrow ? 58 : 50;
	_rows.frame = CGRectMake(px, rowsY, pw, H - rowsY);
	[self layoutRows];
}
// 2026-11-13 (batch 153): a 4.7" iPhone (667 points across) or anything as narrow
- (bool)narrowScreen
{
	const CGFloat w = self.view.bounds.size.width;
	return w > 0 && w < 700;
}
- (void)reloadRows
{
	if (!_rows) return;
	// 2026-11-05 (game batch 133b): GTA VI's own settings: no GTA Online category, its accent on the picked one; GTA V's: no
	// GTA VI category (2026-11-06)
	if (Gta6HidesCategory(_config.categories[_category][@"title"])) _category = 0;
	for (UIButton *b in _categoryButtons)
	{
		const BOOL sel = b.tag == _category;
		NSString *title = _config.categories[b.tag][@"title"];
		b.hidden = Gta6HidesCategory(title);
		[b viewWithTag:99].backgroundColor = Hex(kYellow);
		((UILabel *)[b viewWithTag:98]).attributedText = Spaced(title, Font(14, sel ? UIFontWeightBold : UIFontWeightMedium),
		                                                       sel ? UIColor.whiteColor : Hex(kGrey), 0);
		[b viewWithTag:99].hidden = !sel;
		b.accessibilityTraits = UIAccessibilityTraitButton | (sel ? UIAccessibilityTraitSelected : 0);
	}
	NSDictionary *c = _config.categories[_category];
	_panelTitle.text = c[@"title"];
	_panelDetail.text = c[@"detail"];
	const BOOL graphicsPage = [GraphicsPages() containsObject:c[@"title"]], languagePage = [c[@"title"] isEqualToString:@"Language"],
	           gta6Page = [c[@"title"] isEqualToString:@"GTA VI"];
	if (_shareSettings.hidden == graphicsPage || _languageFolder.hidden == languagePage || _gta6Folder.hidden == gta6Page)
	{
		_shareSettings.hidden = !graphicsPage;
		_languageFolder.hidden = !languagePage;
		_gta6Folder.hidden = !gta6Page;
		[self layoutSettings];
	}
	for (UIView *v in _rowsContent.subviews.copy) [v removeFromSuperview];
	__weak MPLauncherViewController *weakSelf = self;
	if ([c[@"title"] isEqualToString:@"Display"] && CmdMSAA() > 0)	// 2026-10-31 (game batch 113): first, in yellow
	{
		UIButton *off = [self rowButton:@"TURN OFF"];
		off.layer.borderColor = Hex(kYellow).CGColor;
		[off addTarget:self action:@selector(msaaOffTapped) forControlEvents:UIControlEventTouchUpInside];
		UIView *row = [self actionRow:[NSString stringWithFormat:@"MSAA Is On (%d×)", CmdMSAA()] detail:kMSAAWarning button:off];
		((UILabel *)[row viewWithTag:1]).textColor = Hex(kYellow);
		[_rowsContent addSubview:row];
	}
	for (MPLSetting *s in c[@"items"])
	{
		UIView *row = [UIView new];
		UILabel *title = Label(Font(14, UIFontWeightSemibold), UIColor.whiteColor);
		title.text = s.title;
		title.tag = 1;
		UILabel *detail = Label(Font(11.5, UIFontWeightRegular), Hex(kGrey));
		detail.text = s.available ? s.detail : [s.detail stringByAppendingString:@" Start the game once to make its settings file."];
		detail.numberOfLines = 2;
		detail.tag = 2;
		UIView *line = [UIView new];
		line.backgroundColor = Hex(0xFFFFFF, 0.08);
		line.tag = 3;
		UIView *control;
		if (s.toggle)
		{
			MPLToggle *t = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 48, 28)];
			t.on = [s.value isEqualToString:s.values[1]];
			t.enabled = s.available && !s.locked;
			t.accessibilityLabel = s.title;
			__weak MPLToggle *weakToggle = t;
			[t addAction:[UIAction actionWithHandler:^(UIAction *) {
				s.index = weakToggle.on ? 1 : 0;
				[weakSelf settingChanged];
			}] forControlEvents:UIControlEventValueChanged];
			control = t;
		}
		else
		{
			MPLStepper *st = [[MPLStepper alloc] initWithFrame:CGRectMake(0, 0, self.narrowScreen ? 140 : 170, 32)];	// batch 153: narrower on a 4.7" screen
			st.setting = s;
			st.changed = ^{ [weakSelf settingChanged]; };
			[st refresh];
			control = st;
		}
		control.tag = 4;
		for (UIView *v in @[title, detail, line, control]) [row addSubview:v];
		[_rowsContent addSubview:row];
	}
	if ([c[@"title"] isEqualToString:@"HUD & Controls"])	// 2026-10-21: the touch layout, edited here and shared
	{
		UIButton *edit = [self rowButton:@"EDIT"];
		[edit addTarget:self action:@selector(editTouchControls) forControlEvents:UIControlEventTouchUpInside];
		[_rowsContent addSubview:[self actionRow:@"Touch Controls Layout" detail:@"Move and resize the buttons for every situation (on foot, driving, the phone, menus) over a sketch of the HUD." button:edit]];
		UIButton *share = [self rowButton:@"SHARE"];
		__weak UIButton *weakShare = share;
		share.showsMenuAsPrimaryAction = YES;
		share.menu = [UIMenu menuWithChildren:@[
			[UIAction actionWithTitle:@"Share as a file…" image:Symbol(@"square.and.arrow.up", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
			                  handler:^(UIAction *) { touchpad_share_layout(false, weakShare); }],
			[UIAction actionWithTitle:@"Copy as text" image:Symbol(@"doc.on.doc", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
			                  handler:^(UIAction *) { touchpad_share_layout(true, weakShare); }]]];
		[_rowsContent addSubview:[self actionRow:@"Share Your Layout" detail:@"Sends your layout as a small file (AirDrop, Discord, Files), or copies it as text to paste in a message." button:share]];
		UIButton *import = [self rowButton:@"IMPORT"];
		import.showsMenuAsPrimaryAction = YES;
		import.menu = [UIMenu menuWithChildren:@[
			[UIAction actionWithTitle:@"Import a file…" image:Symbol(@"folder", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
			                  handler:^(UIAction *) { touchpad_import_layout(false); }],
			[UIAction actionWithTitle:@"Paste a layout" image:Symbol(@"doc.on.clipboard", 15, UIImageSymbolWeightRegular, UIColor.labelColor) identifier:nil
			                  handler:^(UIAction *) { touchpad_import_layout(true); }]]];
		[_rowsContent addSubview:[self actionRow:@"Import a Layout" detail:@"Replaces yours with a layout someone shared: its file (save it to Files first) or its text, copied." button:import]];
	}
	if ([c[@"title"] isEqualToString:@"Audio"])	// 2026-10-25: Self Radio's tracks (game batch 86)
	{
		UIButton *import = [self rowButton:@"IMPORT"];
		[import addTarget:self action:@selector(importMusic) forControlEvents:UIControlEventTouchUpInside];
		const NSUInteger tracks = MusicTrackCount();
		[_rowsContent addSubview:[self actionRow:@"Self Radio Music"
		                                  detail:[NSString stringWithFormat:@"%@. Your own MP3, M4A, AAC, WAV, FLAC, ALAC or AIFF files (10 s or longer) from Files. Apple Music and Spotify songs are protected.",
		                                          tracks ? [NSString stringWithFormat:@"%lu %@", (unsigned long)tracks, tracks == 1 ? @"track" : @"tracks"] : @"No tracks yet"]
		                                  button:import]];
		UIButton *folder = [self rowButton:@"FILES"];
		[folder addTarget:self action:@selector(openMusicFolder) forControlEvents:UIControlEventTouchUpInside];
		[_rowsContent addSubview:[self actionRow:@"The Music Folder"
		                                  detail:[NSString stringWithFormat:@"Files › On My %@ › GTA V › Rockstar Games › GTA V › User Music. The game finds new tracks when it starts (or: Perform Quick Scan).", DeviceWord()]
		                                  button:folder]];
	}
	[_serverTimer invalidate];
	_serverTimer = nil;
	if ([c[@"title"] isEqualToString:@"GTA Online"])	// 2026-10-31: a community server (tools/online_server)
	{
		UIButton *set = [self rowButton:online_server().empty() ? @"ADD" : @"CHANGE"];
		[set addTarget:self action:@selector(editServerTapped) forControlEvents:UIControlEventTouchUpInside];
		UIView *server = [self actionRow:@"Community Server" detail:ServerRowDetail() button:set];
		_serverDetail = (UILabel *)[server viewWithTag:2];
		[_rowsContent addSubview:server];
		if (!online_server().empty())	// 2026-11-12: its join password
		{
			UIButton *spw = [self rowButton:online_server_password().empty() ? @"SET" : @"CHANGE"];
			[spw addTarget:self action:@selector(editServerPasswordTapped) forControlEvents:UIControlEventTouchUpInside];
			[_rowsContent addSubview:[self actionRow:@"Server Password" detail:ServerPasswordRowDetail() button:spw]];
		}
		// 2026-11-02 evening (the user: "GTA Online launcher setting section is design wise inconsistent w the rest - on/off
		// switches are done differently on the previous pages"): the yellow switches, not ON / OFF buttons
		MPLToggle *list = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 48, 28)];
		list.on = online_listed();
		list.accessibilityLabel = @"List Hosted Sessions";
		[list addTarget:self action:@selector(listedTapped) forControlEvents:UIControlEventValueChanged];
		[_rowsContent addSubview:[self actionRow:@"List Hosted Sessions" detail:ListedRowDetail() button:list]];
		UIButton *pw = [self rowButton:online_password().empty() ? @"SET" : @"CHANGE"];	// 2026-11-01
		[pw addTarget:self action:@selector(editPasswordTapped) forControlEvents:UIControlEventTouchUpInside];
		[_rowsContent addSubview:[self actionRow:@"Session Password" detail:PasswordRowDetail() button:pw]];
		MPLToggle *mic = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 48, 28)];	// 2026-11-01
		mic.on = compat_VoiceMicOn() != 0;
		mic.accessibilityLabel = @"Voice Chat Microphone";
		[mic addTarget:self action:@selector(micTapped) forControlEvents:UIControlEventValueChanged];
		[_rowsContent addSubview:[self actionRow:@"Voice Chat Microphone" detail:MicRowDetail() button:mic]];
		// 2026-11-03 (game batch 124): Talk Mode and Voice Range, dropdowns as Language's
		NSMutableArray<UIMenuElement *> *talkModes = [NSMutableArray array];
		for (int mode : { (int)VOICE_TALK_PUSH, (int)VOICE_TALK_TOGGLE })
		{
			UIAction *a = [UIAction actionWithTitle:MenuText(TalkModeTitle(mode)) image:nil identifier:nil handler:^(UIAction *) { [weakSelf talkModePicked:mode]; }];
			a.subtitle = MenuText(TalkModeDetail(mode));
			a.state = mode == compat_VoiceTalkMode() ? UIMenuElementStateOn : UIMenuElementStateOff;
			[talkModes addObject:a];
		}
		UIButton *talk = [self dropdownButton:TalkModeTitle(compat_VoiceTalkMode())];
		talk.accessibilityLabel = @"Talk Mode";
		talk.menu = [UIMenu menuWithTitle:MenuText(kTalkModeMenuNote) children:talkModes];
		[_rowsContent addSubview:[self actionRow:@"Talk Mode" detail:TalkModeDetail(compat_VoiceTalkMode()) button:talk]];
		NSMutableArray<UIMenuElement *> *ranges = [NSMutableArray array];
		for (int metres : kVoiceRanges)
		{
			UIAction *a = [UIAction actionWithTitle:MenuText(VoiceRangeTitle(metres)) image:nil identifier:nil handler:^(UIAction *) { [weakSelf voiceRangePicked:metres]; }];
			a.state = metres == compat_VoiceRange() ? UIMenuElementStateOn : UIMenuElementStateOff;
			[ranges addObject:a];
		}
		UIButton *range = [self dropdownButton:VoiceRangeTitle(compat_VoiceRange())];
		range.accessibilityLabel = @"Voice Range";
		range.menu = [UIMenu menuWithTitle:MenuText(kVoiceRangeMenuNote) children:ranges];
		[_rowsContent addSubview:[self actionRow:@"Voice Range" detail:VoiceRangeDetail(compat_VoiceRange()) button:range]];
		UIButton *how = [self rowButton:@"HOW"];
		[how addTarget:self action:@selector(runServerTapped) forControlEvents:UIControlEventTouchUpInside];
		[_rowsContent addSubview:[self actionRow:@"Run a Server" detail:@"A spare PC (Windows, Mac, Linux) runs one for your group: the GTAV Online Server folder in the release." button:how]];
		if (!online_server().empty())
			_serverTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshServerRow) userInfo:nil repeats:YES];
	}
	if ([c[@"title"] isEqualToString:@"GTA VI"])	// 2026-11-06: what GTA VI's page had in its box
	{
		NSDictionary *st = Gta6Status();
		const bool installed = [st[@"installed"] boolValue];
		UIButton *install = [self rowButton:!installed ? @"INSTALL" : [st[@"upToDate"] boolValue] ? @"INSTALL AGAIN" : @"UPDATE"];
		[install addTarget:self action:@selector(gta6Install) forControlEvents:UIControlEventTouchUpInside];
		[_rowsContent addSubview:[self actionRow:@"Install" detail:Gta6InstallDetail(st) button:install]];
		_gta6Folder.accessibilityHint = Gta6FolderDetail(st);	// 2026-11-08: the row it had is the button at the top now
		if (installed)
		{
			for (NSDictionary *o in Gta6Options())	// the HUD's heavy parts, in the mod's own files: they apply when GTA VI starts
			{
				const int state = Gta6OptionState(o);
				if (state < 0) continue;
				MPLToggle *t = [[MPLToggle alloc] initWithFrame:CGRectMake(0, 0, 48, 28)];
				t.on = state == 1;
				t.accessibilityLabel = o[@"title"];
				t.accessibilityIdentifier = o[@"title"];
				[t addTarget:self action:@selector(gta6OptionToggled:) forControlEvents:UIControlEventValueChanged];
				[_rowsContent addSubview:[self actionRow:o[@"title"] detail:o[@"detail"] button:t]];
			}
			UIButton *remove = [self rowButton:@"REMOVE"];
			[remove addTarget:self action:@selector(gta6RemoveTapped) forControlEvents:UIControlEventTouchUpInside];
			[_rowsContent addSubview:[self actionRow:@"Remove GTA VI" detail:kGta6RemoveDetail button:remove]];
		}
	}
	if ([c[@"title"] isEqualToString:@"Language"])	// 2026-10-31: the pick applies at once (useLanguage:)
	{
		// 2026-11-02 evening: one row, a dropdown of Automatic, English and each translation (kLanguageMenuNote); the
		// folder is the button at the top. A menu's texts aren't the hooked views', so they're translated here
		NSArray<NSDictionary *> *languages = LanguageRows();
		NSDictionary *current = languages.firstObject;
		for (NSDictionary *r in languages) if ([r[@"inUse"] boolValue]) current = r;
		NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
		for (NSDictionary *r in languages)
		{
			NSString *choice = r[@"choice"];
			UIAction *a = [UIAction actionWithTitle:MenuText(r[@"title"]) image:nil identifier:nil handler:^(UIAction *) { [weakSelf useLanguage:choice]; }];
			a.subtitle = MenuText(r[@"detail"]);
			a.state = r == current ? UIMenuElementStateOn : UIMenuElementStateOff;
			[items addObject:a];
		}
		UIButton *pick = [self dropdownButton:current[@"title"]];
		pick.accessibilityLabel = @"Language";
		pick.menu = [UIMenu menuWithTitle:MenuText(kLanguageMenuNote) children:items];
		[_rowsContent addSubview:[self actionRow:@"Language" detail:current[@"detail"] button:pick]];
	}
	_undo.hidden = !_config.anyDirty;
	if (self.narrowScreen) [self layoutSettings];	// batch 153: the title's room follows Undo there (layoutSettings lays the rows out too)
	else [self layoutRows];
}
// 2026-10-31 (game batch 113): Settings › Display's TURN OFF
- (void)msaaOffTapped
{
	const bool ok = CmdMSAAOff();
	fprintf(stderr, "[launcher] MSAA: %s\n", ok ? "-multiSample taken out of commandline.txt" : "couldn't write commandline.txt");
	[_toast showTitle:ok ? @"MSAA is off" : @"MSAA is still on"
	             body:ok ? @"commandline.txt doesn't turn it on any more: the game starts without it." : [NSString stringWithFormat:@"commandline.txt couldn't be written (%@).", CmdPath()]
	           sticky:!ok];
	[self reloadRows];
}
// 2026-10-31: Settings › GTA Online
- (void)refreshServerRow
{
	if (!_serverDetail || _tab != kTabSettings) { [_serverTimer invalidate]; _serverTimer = nil; return; }
	NSString *text = ServerRowDetail();
	if ([text isEqualToString:_serverDetail.text]) return;
	_serverDetail.text = text;
	[self layoutRows];	// one line while it looked the server up, two now perhaps
}
- (void)editServerTapped
{
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Community Server"
		message:@"The address your group's server shows when it starts, like 203.0.113.7 or myserver.example.net (with :port if it isn't 7788)." preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.text = @(online_server().c_str());
		field.placeholder = @"address or address:port";
		field.keyboardType = UIKeyboardTypeURL;
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
		field.clearButtonMode = UITextFieldViewModeWhileEditing;
	}];
	__weak UIAlertController *weakAsk = ask;
	__weak typeof(self) me = self;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	if (!online_server().empty())
		[ask addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) { [me serverTyped:@""]; }]];
	[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) { [me serverTyped:weakAsk.textFields.firstObject.text]; }]];
	[self presentViewController:ask animated:YES completion:nil];
}
- (void)serverTyped:(NSString *)typed
{
	const std::string spec = ServerSpecFrom(typed);
	online_set_server(spec);
	fprintf(stderr, "[launcher] community server: %s\n", spec.empty() ? "none" : "set");
	[self reloadRows];
}
- (void)editServerPasswordTapped	// 2026-11-12
{
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Server Password"
		message:@"The join password the server's owner gave you. Case counts." preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.text = @(online_server_password().c_str());
		field.placeholder = @"Password";
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
		field.clearButtonMode = UITextFieldViewModeWhileEditing;
	}];
	__weak UIAlertController *weakAsk = ask;
	__weak typeof(self) me = self;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	if (!online_server_password().empty())
		[ask addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) { [me serverPasswordTyped:@""]; }]];
	[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) { [me serverPasswordTyped:weakAsk.textFields.firstObject.text]; }]];
	[self presentViewController:ask animated:YES completion:nil];
}
- (void)serverPasswordTyped:(NSString *)typed
{
	online_set_server_password(typed.UTF8String ?: "");
	fprintf(stderr, "[launcher] server password: %s\n", online_server_password().empty() ? "none" : "set");
	[self reloadRows];
}
- (void)listedTapped
{
	online_set_listed(!online_listed());
	[self reloadRows];
}
- (void)editPasswordTapped	// 2026-11-01
{
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Session Password"
		message:@"Players joining your sessions type it. Give it to the friends you invite." preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.text = @(online_password().c_str());
		field.placeholder = @"Password";
		field.autocapitalizationType = UITextAutocapitalizationTypeNone;
		field.autocorrectionType = UITextAutocorrectionTypeNo;
		field.spellCheckingType = UITextSpellCheckingTypeNo;
		field.clearButtonMode = UITextFieldViewModeWhileEditing;
	}];
	__weak UIAlertController *weakAsk = ask;
	__weak typeof(self) me = self;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	if (!online_password().empty())
		[ask addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *) { [me passwordTyped:@""]; }]];
	[ask addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) { [me passwordTyped:weakAsk.textFields.firstObject.text]; }]];
	[self presentViewController:ask animated:YES completion:nil];
}
- (void)micTapped	// 2026-11-01: on asks iOS for the microphone first
{
	if (compat_VoiceMicOn())
	{
		[NSUserDefaults.standardUserDefaults setBool:NO forKey:@"voiceMic"];
		compat_AudioCategoryRefresh();
		fprintf(stderr, "[launcher] voice chat microphone: off\n");
		[self reloadRows];
		return;
	}
	__weak typeof(self) me = self;
	[AVAudioSession.sharedInstance requestRecordPermission:^(BOOL granted) {
		dispatch_async(dispatch_get_main_queue(), ^{
			typeof(self) l = me;
			[NSUserDefaults.standardUserDefaults setBool:granted forKey:@"voiceMic"];
			compat_AudioCategoryRefresh();
			fprintf(stderr, "[launcher] voice chat microphone: %s\n", granted ? "on" : "not allowed");
			if (!granted)
				[l->_toast showTitle:@"The microphone isn't allowed" body:@"Settings › GTA V › Microphone lets voice chat use it." sticky:NO];
			[l reloadRows];
		});
	}];
}
- (void)passwordTyped:(NSString *)typed
{
	online_set_password(typed.UTF8String ?: "");
	fprintf(stderr, "[launcher] session password: %s\n", online_password().empty() ? "none" : "set");
	[self reloadRows];
}
- (void)talkModePicked:(int)mode { voice_set_talk_mode(mode); [self reloadRows]; }	// 2026-11-03 (game batch 124)
- (void)voiceRangePicked:(int)metres { voice_set_range(metres); [self reloadRows]; }
- (void)runServerTapped { [_toast showTitle:@"Run a Server" body:RunServerHelp() sticky:YES]; }
- (void)openLanguageFolder
{
	compat_L10nPrepareFolder();
	NSString *dir = [compat_L10nFolder() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:dir]];
	if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
// The pick, then the launcher made again in it (the views shown keep the text they were given): the same Play, host
// and settings (changes not yet saved stay), on this page
- (void)useLanguage:(NSString *)choice
{
	if (_launching || _importing) return;
	compat_L10nChoose(choice);
	UIViewController *host = _host;
	if (!host) { [self reloadRows]; return; }
	MPLauncherViewController *vc = [[MPLauncherViewController alloc] initWithPlay:_onPlay host:host];
	vc.onQuit = self.onQuit;
	vc->_config = _config;
	vc->_quietScan = YES;
	const NSInteger category = _category;
	[host addChildViewController:vc];
	vc.view.frame = self.view.frame;
	vc.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[host.view insertSubview:vc.view aboveSubview:self.view];
	[vc didMoveToParentViewController:host];
	[vc showSettingsCategory:category];
	[NSNotificationCenter.defaultCenter removeObserver:self];
	MPPadPop(self);
	[self willMoveToParentViewController:nil];
	[self.view removeFromSuperview];
	[self removeFromParentViewController];
	fprintf(stderr, "[launcher] language: %s\n", (compat_L10nInUse() ?: @"English").UTF8String);
}
// ---- Self Radio's tracks (2026-10-25): copies of the picked files in User Music; the game's scan does the rest
- (void)importMusic
{
	// type strings as the save import's; Import mode hands over copies
	// 2026-11-05 (testers: "When i try to import FLAC music files it no longer recognizes them"): public.data too, so a file
	// iOS doesn't type as audio (a .flac from a cloud drive or another app, typed as plain data) can be picked;
	// importMusicFrom goes by the extension
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.audio", @"public.mpeg-4-audio", @"public.mp3", @"org.xiph.flac", @"public.aiff-audio", @"com.microsoft.waveform-audio", @"public.data"]
	                                                                                                inMode:UIDocumentPickerModeImport];
	picker.allowsMultipleSelection = YES;
	picker.delegate = self;
	_pickPurpose = kPickMusic;
	[self presentViewController:picker animated:YES completion:nil];
}
- (void)importMusicFrom:(NSArray<NSURL *> *)urls
{
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:MusicDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSUInteger done = 0;
	NSMutableArray<NSString *> *failed = [NSMutableArray array];
	for (NSURL *url in urls)
	{
		NSString *name = url.lastPathComponent ?: @"Track";
		if (![MusicExtensions() containsObject:name.pathExtension.lowercaseString]) { [failed addObject:[name stringByAppendingString:@" (not a format the game plays)"]]; continue; }
		NSString *dest = [MusicDir() stringByAppendingPathComponent:name];
		for (int i = 2; [fm fileExistsAtPath:dest]; i++)	// a track of that name is there: "Name 2.mp3"
			dest = [MusicDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@", name.stringByDeletingPathExtension, i, name.pathExtension]];
		const BOOL scoped = [url startAccessingSecurityScopedResource];
		NSError *error = nil;
		const BOOL ok = [fm moveItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&error] || [fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&error];
		if (scoped) [url stopAccessingSecurityScopedResource];
		if (ok) done++;
		else [failed addObject:name];
	}
	fprintf(stderr, "[launcher] user music: %lu imported, %lu not\n", (unsigned long)done, (unsigned long)failed.count);
	NSMutableString *body = [NSMutableString string];
	if (done) [body appendFormat:@"%lu %@ in User Music. The game finds %@ when it starts (or Settings › Audio › Perform Quick Scan); then tune to Self Radio.",
	                             (unsigned long)done, done == 1 ? @"track" : @"tracks", done == 1 ? @"it" : @"them"];
	if (failed.count) [body appendFormat:@"%@Not imported: %@", body.length ? @"\n" : @"", [failed componentsJoinedByString:@", "]];
	[_toast showTitle:done ? @"Music imported" : @"Not imported" body:body sticky:failed.count > 0];
	[self reloadRows];
}
- (void)openMusicFolder
{
	[NSFileManager.defaultManager createDirectoryAtPath:MusicDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *dir = [MusicDir() stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
	NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:dir]];
	if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
// ---- graphics settings (2026-10-25): MPLauncherConfig graphicsExport / graphicsImport
- (void)exportGraphicsAsText:(BOOL)text from:(UIView *)source
{
	NSData *json = [_config graphicsExport];
	if (!json) return;
	if (text)
	{
		UIPasteboard.generalPasteboard.string = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
		[_toast showTitle:@"Settings copied" body:@"Paste them in a message. On the other device: Settings › Import / Export › Paste settings." sticky:NO];
		return;
	}
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
	                                     [NSString stringWithFormat:@"GTA V graphics settings (%@).json", DeviceName()]]];
	if (![json writeToURL:url atomically:YES]) return;
	UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ url ] applicationActivities:nil];
	share.popoverPresentationController.sourceView = source ?: self.view;	// iPad: the popover's arrow
	share.popoverPresentationController.sourceRect = (source ?: self.view).bounds;
	[self presentViewController:share animated:YES completion:nil];
}
- (void)importGraphicsFromClipboard:(BOOL)clipboard
{
	if (clipboard)
	{
		NSString *text = UIPasteboard.generalPasteboard.string;
		if (!text.length) { [_toast showTitle:@"Not imported" body:@"The clipboard has no text. Copy the settings first (Import / Export › Copy as text)." sticky:NO]; return; }
		[self importGraphicsData:[text dataUsingEncoding:NSUTF8StringEncoding]];
		return;
	}
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.json", @"public.text", @"public.data"]
	                                                                                                inMode:UIDocumentPickerModeImport];
	picker.delegate = self;
	_pickPurpose = kPickSettings;
	[self presentViewController:picker animated:YES completion:nil];
}
- (void)importGraphicsData:(NSData *)data
{
	NSString *summary = nil;
	NSString *error = data.length <= 256 * 1024 ? [_config graphicsImport:data summary:&summary] : @"That file is too big to be graphics settings.";
	if (error) { [_toast showTitle:@"Not imported" body:error sticky:YES]; return; }
	fprintf(stderr, "[launcher] graphics settings imported: %s\n", summary.UTF8String);
	[_toast showTitle:@"Settings imported" body:summary sticky:YES];
	[self reloadRows];
	[self settingChanged];
}
// A row like the settings' with a button instead of a value (tags as reloadRows': 1 title, 2 detail, 3 line, 4 control)
- (UIButton *)rowButton:(NSString *)text
{
	UIButton *b = [self textButton:text font:Font(10.5, UIFontWeightHeavy) color:UIColor.whiteColor kern:1 action:nil];
	b.layer.borderColor = Hex(0xFFFFFF, 0.5).CGColor;
	b.layer.borderWidth = 1;
	b.layer.cornerRadius = 4;
	b.frame = CGRectMake(0, 0, 110, 30);
	return b;
}
// 2026-11-02 evening: a choice from a menu, in the stepper's box (Settings › Language)
- (UIButton *)dropdownButton:(NSString *)text
{
	UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
	b.frame = CGRectMake(0, 0, 170, 32);
	b.backgroundColor = Hex(0x1A1A1A, 0.9);
	b.layer.cornerRadius = 4;
	[b setAttributedTitle:Spaced(text, Font(13.5, UIFontWeightBold), UIColor.whiteColor, 0) forState:UIControlStateNormal];
	[b setImage:Symbol(@"chevron.up.chevron.down", 11, UIImageSymbolWeightBold, Hex(kGrey)) forState:UIControlStateNormal];
	b.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;	// the chevron after the name
	b.imageEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 0);
	b.titleLabel.adjustsFontSizeToFitWidth = YES;
	b.titleLabel.minimumScaleFactor = 0.7;
	b.showsMenuAsPrimaryAction = YES;
	return b;
}
- (UIView *)actionRow:(NSString *)titleText detail:(NSString *)detailText button:(UIView *)button
{
	UIView *row = [UIView new];
	UILabel *title = Label(Font(14, UIFontWeightSemibold), UIColor.whiteColor);
	title.text = titleText;
	title.tag = 1;
	UILabel *detail = Label(Font(11.5, UIFontWeightRegular), Hex(kGrey));
	detail.text = detailText;
	detail.numberOfLines = 2;
	detail.tag = 2;
	UIView *line = [UIView new];
	line.backgroundColor = Hex(0xFFFFFF, 0.08);
	line.tag = 3;
	button.tag = 4;
	for (UIView *v in @[title, detail, line, button]) [row addSubview:v];
	return row;
}
// The touch controls' edit mode (touchpad.mm) over the launcher's art; the launcher comes back with Done
- (void)editTouchControls
{
	UIView *launcher = self.view;
	launcher.userInteractionEnabled = NO;
	[UIView animateWithDuration:0.2 animations:^{ launcher.alpha = 0; }];
	__weak MPLauncherViewController *weakSelf = self;
	touchpad_edit_from_launcher(launcher, _hero.image, ^{
		MPLauncherViewController *me = weakSelf;
		if (!me) return;
		me.view.userInteractionEnabled = YES;
		[UIView animateWithDuration:0.25 animations:^{ me.view.alpha = 1; }];
		[me reloadTouchSettings];
	});
}
// The edit mode's steering switch and opacity and an imported layout change HUD & Controls' rows behind the launcher's back
- (void)reloadTouchSettings
{
	for (NSString *key in @[@"vehicleSteering", @"gyroSteering", @"touchLookSensitivity", @"touchOpacity", @"holdToLook"])
	{
		MPLSetting *s = _config[key];
		id stored = [NSUserDefaults.standardUserDefaults objectForKey:key];
		if (s && stored && !s.dirty) [s load:[NSString stringWithFormat:@"%@", stored]];
	}
	[self reloadRows];
	[self refreshPresets];
}
- (void)layoutRows
{
	const CGFloat W = _rows.bounds.size.width;
	CGFloat y = 0;
	for (UIView *row in _rowsContent.subviews)
	{
		UIView *control = [row viewWithTag:4];
		const CGFloat cw = control.bounds.size.width, textW = W - cw - 20;
		UILabel *detail = (UILabel *)[row viewWithTag:2];
		detail.numberOfLines = self.narrowScreen ? 3 : 2;	// batch 153: a third line on a 4.7" screen
		const CGFloat dh = ceil([detail sizeThatFits:CGSizeMake(textW, self.narrowScreen ? 56 : 40)].height);
		const CGFloat h = fmax(54, 12 + 18 + 2 + dh + 12);
		row.frame = CGRectMake(0, y, W, h);
		[row viewWithTag:1].frame = CGRectMake(0, 12, textW, 18);
		detail.frame = CGRectMake(0, 32, textW, dh);
		control.center = CGPointMake(W - cw / 2 - 4, h / 2);
		[row viewWithTag:3].frame = CGRectMake(0, h - 1, W, 1);
		y += h;
	}
	_rowsContent.frame = CGRectMake(0, 0, W, y + 8);
	_rows.contentSize = _rowsContent.bounds.size;
}
- (void)settingChanged
{
	for (UIView *row in _rowsContent.subviews)
	{
		UIView *control = [row viewWithTag:4];
		if ([control isKindOfClass:MPLStepper.class]) [(MPLStepper *)control refresh];
	}
	const bool undoWas = _undo.hidden;
	_undo.hidden = !_config.anyDirty;
	if (self.narrowScreen && undoWas != _undo.hidden) [self layoutSettings];	// batch 153: the title's room follows Undo
	[self refreshPresets];
}
@end
#endif

// ---------------------------------------------------------------- entry points
#if TARGET_OS_IPHONE
static NSString *const kShortcutPlay = @"com.macport.gtav.play";	// the home screen's Play: the game at once (2026-10-29:
	// its Launcher went with Show Launcher at Start, the launcher opens at every start)
#endif

// A benchmark started from the launcher runs once: its options come out of commandline.txt at the next start
static void UndoBenchmarkOptions()
{
	NSFileManager *fm = NSFileManager.defaultManager;
	if (![fm fileExistsAtPath:BenchmarkMark()]) return;
	NSString *text = ReadText(CmdPath());
	if (text) WriteText(CmdPath(), CmdRewrite(text, @[@"-benchmark", @"-benchmarkIterations="], @[]));
	[fm removeItemAtPath:BenchmarkMark() error:nil];
	fprintf(stderr, "[launcher] benchmark options removed from commandline.txt\n");
}

#if TARGET_OS_IPHONE
// The game's first launch used to write Windowed 1 and VSync 2 (Half) into settings.xml (game batch 61 now writes
// Fullscreen and Off): windowed doesn't follow the Resolution setting on the phone, and Half caps the game at 30 FPS.
// Once per install, those two values are moved to the new defaults; anything else that was chosen stays.
static void ResetOldDisplayDefaults()
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if ([d boolForKey:@"displayDefaults20261018"]) return;
	NSString *xml = ReadText(XmlPath()), *out = xml;
	if ([XmlGet(out, @"Windowed") isEqualToString:@"1"]) out = XmlSet(out, @"Windowed", @"0");
	if ([XmlGet(out, @"VSync") isEqualToString:@"2"]) out = XmlSet(out, @"VSync", @"0");
	if (out && ![out isEqualToString:xml])
	{
		if (!WriteText(XmlPath(), out)) return;	// try again next start
		fprintf(stderr, "[launcher] settings.xml: Windowed / VSync moved to Fullscreen / Off (once)\n");
	}
	[d setBool:YES forKey:@"displayDefaults20261018"];
}

// DirectX 11 is the default since 2026-10-21 (the user's choice after DirectX 10 drew mission markers and race
// checkpoints as solid walls, which game batch 69 fixed; the first launch and the presets): once per install, 10 and
// 10.1 move to 11. Choosing 10 again in the menu or the launcher sticks.
static void MoveToDirectX11()
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if ([d boolForKey:@"dx11Default20261021"]) return;
	NSString *xml = ReadText(XmlPath());
	NSString *dx = XmlGet(xml, @"DX_Version");
	if (dx && ![dx isEqualToString:@"2"])
	{
		if (!WriteText(XmlPath(), XmlSet(xml, @"DX_Version", @"2"))) return;	// try again next start
		fprintf(stderr, "[launcher] settings.xml: DirectX %s moved to DirectX 11 (once)\n", [dx isEqualToString:@"1"] ? "10.1" : "10");
	}
	[d setBool:YES forKey:@"dx11Default20261021"];
}

// 2026-11-17: a tier 1 GPU (the A12 and older) runs DirectX 10 only, with either renderer: the native one decides that
// itself (MacportNativeMetalDxVersion), DXMT's tier 1 path takes settings.xml's, which the launcher's DirectX Version row
// now shows locked at 10 there (and MoveToDirectX11 above may have moved to 11)
static void KeepDirectX10OnTier1()
{
	if (!GpuTier1()) return;
	NSString *xml = ReadText(XmlPath());
	NSString *dx = XmlGet(xml, @"DX_Version");
	if (dx && ![dx isEqualToString:@"0"] && WriteText(XmlPath(), XmlSet(xml, @"DX_Version", @"0")))
		fprintf(stderr, "[launcher] settings.xml: DirectX %s moved to DirectX 10 (this GPU's argument buffers are tier 1)\n", [dx isEqualToString:@"1"] ? "10.1" : "11");
}

// Aspect Ratio 19.5:9 (9) on a 19.5:9 iPhone (2026-10-22, testers' request): Auto (0) takes the frame's 16:9 and stretches
// the HUD over the wider screen. Once per install, Auto moves to 19.5:9 (the game's first launch writes 19.5:9 since
// batch 75); another choice stays. With the vertical mode on, the landscape value it keeps aside is the one moved.
static void MoveToPhoneAspect()
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if ([d boolForKey:@"phoneAspect20261022"]) return;
	const CGSize screen = UIScreen.mainScreen.nativeBounds.size;
	if (IsPad() || MIN(screen.width, screen.height) <= 0 || MAX(screen.width, screen.height) / MIN(screen.width, screen.height) < 2.1)
	{
		[d setBool:YES forKey:@"phoneAspect20261022"];
		return;
	}
	NSString *xml = ReadText(XmlPath());
	NSString *ar = XmlGet(xml, @"AspectRatio");
	if (!ar) return;	// no settings.xml yet: the game's first launch writes 19.5:9 itself; look again next start
	if ([[d stringForKey:@"landscapeAspectRatio"] isEqualToString:@"0"])
		[d setObject:@"9" forKey:@"landscapeAspectRatio"];
	else if ([ar isEqualToString:@"0"])
	{
		if (!WriteText(XmlPath(), XmlSet(xml, @"AspectRatio", @"9"))) return;	// try again next start
		fprintf(stderr, "[launcher] settings.xml: Aspect Ratio Auto moved to 19.5:9 (once)\n");
	}
	[d setBool:YES forKey:@"phoneAspect20261022"];
}

// 2026-11-21 (the user: the 2 GB set "as the default settings and the only settings for any of the 2gb ram devices"): once per
// install a 2 GB device's settings move to it as its cards set it (TwoGBValues, PresetValue): macport.ini and commandline.txt
// at once, settings.xml and pc_settings.bin if the game has made them. On a new install the game's first start writes their
// part itself (SettingsManager.cpp MacportLowMemoryDefaults, PauseMenu.cpp's 24 FPS), and texturelow=1 waits in macport.ini for
// the Low its Texture Quality will be. Whatever is changed afterwards stays.
static void ApplyTwoGBSettings()
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	if (RamTier() > 2 || [d boolForKey:@"twoGBSettings20261121"]) return;
	MPLauncherConfig *config = [MPLauncherConfig new];
	NSDictionary *preset = @{@"values": TwoGBValues(), @"exact": @YES};
	NSUInteger moved = 0;
	for (NSString *key in preset[@"values"])
	{
		MPLSetting *s = config[key];
		if (!s) continue;	// a row this build hasn't
		const NSInteger before = s.index;
		[s choose:PresetValue(preset, key)];
		moved += s.index != before;
	}
	NSString *failed = [config saveWithBenchmark:NO];
	if (!failed && !config.hasXml && !IniWrite(@{@"texturelow": @"1"})) failed = @"macport.ini";
	if (failed)
	{
		fprintf(stderr, "[launcher] 2 GB settings: couldn't write %s (again at the next start)\n", failed.UTF8String);
		return;
	}
	fprintf(stderr, "[launcher] 2 GB settings: %lu rows moved to the 2 GB set (once)%s\n", (unsigned long)moved,
	        config.hasXml ? "" : "; settings.xml comes from the game's first start");
	[d setBool:YES forKey:@"twoGBSettings20261121"];
}
#endif

// The Vertical Mode's style: 0 off, 1 Dual Screen (the old switch's on), 2 Full Screen (2026-10-23); always 0 on the Mac
static NSInteger VerticalStyle() { return [NSUserDefaults.standardUserDefaults integerForKey:@"verticalMode"]; }

#if TARGET_OS_IPHONE

// The upright Resolution list Full Screen will have (compat: the screen turned, under its top inset)
extern "C" int compat_GetPortraitDisplayModes(int *w, int *h, int max);
// The mode nearest "WxH" in pixels in a list (so about the same render targets, memory and GPU time), "WxH" if empty
static NSString *NearestMode(NSString *res, bool upright)
{
	int rw = 0, rh = 0;
	if (sscanf(res.UTF8String, "%dx%d", &rw, &rh) != 2) return res;
	int w[64], h[64];
	const int n = upright ? compat_GetPortraitDisplayModes(w, h, 64) : compat_GetDisplayModes(w, h, 64);
	int best = -1;
	for (int i = 0; i < n; i++)
		if (best < 0 || fabs((double)w[i] * h[i] - (double)rw * rh) < fabs((double)w[best] * h[best] - (double)rw * rh)) best = i;
	return best >= 0 ? [NSString stringWithFormat:@"%dx%d", w[best], h[best]] : res;
}

// The vertical mode (2026-10-22). Dual Screen shows a 16:9 frame in a 16:9 strip, so the game's Aspect Ratio is 16:9
// (5) while it's on; Full Screen (2026-10-23) is an upright frame, Auto (0), and an upright Resolution: the upright
// mode nearest the chosen one in pixels, written when the game starts (`session`); the launcher shows the landscape
// one nearest it again, so its list and the presets stay landscape. The device's own Aspect Ratio (the phone's 19.5:9
// for the 16:9 frame stretched over the landscape screen, an iPad's Auto) is kept and comes back when it's off. At
// every start, and as the game starts.
static void ApplyVerticalShape(bool session)
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSString *xml = ReadText(XmlPath());
	NSString *ar = XmlGet(xml, @"AspectRatio"), *kept = [d stringForKey:@"landscapeAspectRatio"];
	if (!ar) return;
	const NSInteger style = VerticalStyle();
	NSString *out = xml, *want = style == 1 ? @"5" : style == 2 ? @"0" : nil;
	if (want && ![ar isEqualToString:want])
	{
		out = XmlSet(out, @"AspectRatio", want);
		if (!kept) [d setObject:ar forKey:@"landscapeAspectRatio"];
		fprintf(stderr, "[launcher] vertical mode: Aspect Ratio %s (was %s)\n", style == 1 ? "16:9" : "Auto", ar.UTF8String);
	}
	else if (!want && kept)
	{
		if ([ar isEqualToString:@"5"] || [ar isEqualToString:@"0"]) out = XmlSet(out, @"AspectRatio", kept);
		[d removeObjectForKey:@"landscapeAspectRatio"];
		fprintf(stderr, "[launcher] landscape: Aspect Ratio %s again\n", kept.UTF8String);
	}
	NSString *w = XmlGet(out, @"ScreenWidth"), *h = XmlGet(out, @"ScreenHeight");
	if (w && h)
	{
		NSString *res = [NSString stringWithFormat:@"%@x%@", w, h];
		const bool upright = h.intValue > w.intValue, wantUpright = session && style == 2;
		if (upright != wantUpright)
		{
			NSString *to = NearestMode(res, wantUpright);
			NSArray<NSString *> *wh = [to componentsSeparatedByString:@"x"];
			if (wh.count == 2 && ![to isEqualToString:res])
			{
				out = XmlSet(XmlSet(out, @"ScreenWidth", wh[0]), @"ScreenHeight", wh[1]);
				fprintf(stderr, "[launcher] %s: Resolution %s (was %s)\n", wantUpright ? "vertical mode, full screen" : "landscape", to.UTF8String, res.UTF8String);
			}
		}
	}
	if (![out isEqualToString:xml]) WriteText(XmlPath(), out);
}
void launcher_apply_vertical(void) { ApplyVerticalShape(true); }

bool launcher_wanted(UISceneConnectionOptions *options)
{
	UndoBenchmarkOptions();
	[NSFileManager.defaultManager createDirectoryAtPath:MusicDir() withIntermediateDirectories:YES attributes:nil error:nil];	// Self Radio's, in Files
	compat_L10nPrepareFolder();	// launcherlang in Files, with the texts to translate
	ResetOldDisplayDefaults();
	MoveToDirectX11();
	KeepDirectX10OnTier1();
	MoveToPhoneAspect();
	ApplyTwoGBSettings();
	ApplyVerticalShape(false);
	if (const char *env = getenv("MACPORT_LAUNCHER")) if (*env) return atoi(env) != 0;
	// every start: no Show Launcher at Start any more (a "showLauncher" a player had set off is ignored: they had no way back)
	return ![options.shortcutItem.type isEqualToString:kShortcutPlay];
}

void launcher_present_resume(UIViewController *host, void (^onContinue)(void), void (^onQuit)(void))
{
	MPLauncherViewController *vc = [[MPLauncherViewController alloc] initWithPlay:onContinue host:host];
	vc.onQuit = onQuit;
	[host addChildViewController:vc];
	vc.view.frame = host.view.bounds;
	vc.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	vc.view.alpha = 0;
	[host.view addSubview:vc.view];
	[vc didMoveToParentViewController:host];
	[UIView animateWithDuration:0.3 animations:^{ vc.view.alpha = 1; }];
	UIApplication.sharedApplication.idleTimerDisabled = NO;
	fprintf(stderr, "[launcher] shown after Exit Game (the game waits)\n");
}

void launcher_present(UIViewController *host, void (^onPlay)(void))
{
	compat_ModAddon();	// 2026-11-03: the ScriptHook add-on, if its pack is on: its Mods page buttons come with it
	MPLauncherViewController *vc = [[MPLauncherViewController alloc] initWithPlay:onPlay host:host];
	[host addChildViewController:vc];
	vc.view.frame = host.view.bounds;
	vc.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[host.view addSubview:vc.view];
	[vc didMoveToParentViewController:host];
	UIApplication.sharedApplication.idleTimerDisabled = NO;	// the screen may lock while the launcher waits
	fprintf(stderr, "[launcher] shown\n");
}
#else
#include "launcher_mac.mm"	// the Mac's window
#endif
