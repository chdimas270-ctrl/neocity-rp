// Cocoa side of the user32 emulation: the application object, game windows (an NSWindow whose
// content view is backed by a CAMetalLayer for DXMT), event translation and screen queries.
// No Windows headers here (see macwin.h).
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/CAMetalLayer.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Metal/Metal.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <string>
#include <vector>

#include "bootlogo.h"
#include "macwin.h"

struct macwin_window
{
	NSWindow *window;
	NSView *view;
	CAMetalLayer *layer;
	void *userdata;
	unsigned style;
};

static std::vector<macwin_event> s_pending;		// main thread only
static pthread_mutex_t s_wakeLock = PTHREAD_MUTEX_INITIALIZER;
static bool s_wakePosted = false;
static double s_scale = 1.0;
static bool s_cursorHidden = false;
static bool s_cursorLocked = false;
static bool s_overlayInput = false;	// the trainer (cheatmenu_mac.mm) has the keyboard and the mouse
static bool s_metalHud = false;		// the launcher's Metal Performance HUD (macwin_set_metal_hud)

static uint32_t NowMs()
{
	return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull);
}

static macwin_event MakeEvent(int type, macwin_window *w)
{
	macwin_event e;
	memset(&e, 0, sizeof(e));
	e.type = type;
	e.window = w;
	e.userdata = w ? w->userdata : NULL;
	e.timeMs = NowMs();
	return e;
}

static double PrimaryHeight()
{
	NSArray<NSScreen *> *screens = [NSScreen screens];
	return screens.count ? screens[0].frame.size.height : 0;
}

// Windows game-pixel rect (top-left origin) <-> Cocoa screen rect (bottom-left origin, points)
static NSRect ToCocoa(int x, int y, int w, int h)
{
	double px = x / s_scale, py = y / s_scale, pw = w / s_scale, ph = h / s_scale;
	return NSMakeRect(px, PrimaryHeight() - py - ph, pw, ph);
}
static void FromCocoa(NSRect r, int *x, int *y, int *w, int *h)
{
	if (x) *x = (int)lround(r.origin.x * s_scale);
	if (y) *y = (int)lround((PrimaryHeight() - r.origin.y - r.size.height) * s_scale);
	if (w) *w = (int)lround(r.size.width * s_scale);
	if (h) *h = (int)lround(r.size.height * s_scale);
}

// ---------------------------------------------------------------- views and windows
@interface MacwinView : NSView
@property (assign) macwin_window *owner;
@end

@implementation MacwinView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (CALayer *)makeBackingLayer
{
	CAMetalLayer *layer = [CAMetalLayer layer];
	layer.contentsScale = s_scale;
	layer.opaque = YES;
	layer.framebufferOnly = YES;
	if (s_metalHud)	// 2026-10-31: without Apple's performance insights (a tester's screenshot: two warnings over the radar)
	{
		setenv("MTL_HUD_INSIGHTS_ENABLED", "0", 1);
		layer.developerHUDProperties = @{@"mode": @"default", @"MTL_HUD_INSIGHTS_ENABLED": @"0"};
	}
	return layer;
}
- (void)viewDidChangeBackingProperties
{
	[super viewDidChangeBackingProperties];
	self.layer.contentsScale = s_scale;
}
// a click on the game beside the open trainer (cheatmenu_mac.mm) closes it, as a popover's would; in play the game has
// the clicks already (macwin_poll). Only an open trainer: the character creator has the input too (2026-10-29: a click
// that got here opened the trainer over it, and closing that gave the game the mouse, its cursor hidden)
- (void)mouseDown:(NSEvent *)event { if (s_overlayInput && macwin_trainer_open()) macwin_trainer_toggle(); }
- (void)rightMouseDown:(NSEvent *)event { if (s_overlayInput && macwin_trainer_open()) macwin_trainer_toggle(); }
// keys are translated in macwin_poll; these keep AppKit from beeping
- (void)keyDown:(NSEvent *)event {}
- (void)keyUp:(NSEvent *)event {}
- (void)flagsChanged:(NSEvent *)event {}
@end

@interface MacwinWindow : NSWindow
@property (assign) macwin_window *owner;
@end

@implementation MacwinWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface MacwinDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate>
@end

static void UpdatePresentation(macwin_window *w);

extern "C" bool compat_GameResponsive(void);			// user32_window.cpp
extern "C" void compat_MapZoomAdd(float logScale);		// input_state.cpp
extern "C" void compat_HangReport(const char *why);	// exceptions.cpp

// Quitting normally goes through the game (WM_CLOSE, its confirmation screen). If the game has stopped pumping
// messages, nothing would answer: write the thread stacks and leave instead.
static bool QuitIfGameHung(void)
{
	if (compat_GameResponsive()) return false;
	compat_HangReport("Quit while the game wasn't responding (no message pump for 3+ s)");
	_exit(1);
}

@implementation MacwinDelegate
- (void)toggleTrainer:(id)sender { macwin_trainer_toggle(); }	// the app menu's Trainer (Command-T)
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(toggleTrainer:))
	{
		item.state = macwin_trainer_open() ? NSControlStateValueOn : NSControlStateValueOff;
		return macwin_main_view() != NULL && !macwin_creator_open();	// once the game has its window; not over the creator
	}
	return YES;
}
- (macwin_window *)ownerOf:(NSNotification *)n { return ((MacwinWindow *)n.object).owner; }
- (BOOL)windowShouldClose:(NSWindow *)sender
{
	QuitIfGameHung();
	s_pending.push_back(MakeEvent(MW_CLOSE, ((MacwinWindow *)sender).owner));
	return NO;	// the game decides (WM_CLOSE -> DestroyWindow)
}
- (void)windowDidResize:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_RESIZE, [self ownerOf:n])); UpdatePresentation([self ownerOf:n]); }
- (void)windowDidMove:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_MOVE, [self ownerOf:n])); UpdatePresentation([self ownerOf:n]); }
- (void)windowDidChangeScreen:(NSNotification *)n { UpdatePresentation([self ownerOf:n]); }
- (void)windowDidBecomeKey:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_ACTIVATE, [self ownerOf:n])); UpdatePresentation([self ownerOf:n]); }
- (void)windowDidResignKey:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_DEACTIVATE, [self ownerOf:n])); }
- (void)windowDidMiniaturize:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_MINIMIZE, [self ownerOf:n])); }
- (void)windowDidDeminiaturize:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_RESTORE, [self ownerOf:n])); }
- (void)windowDidChangeBackingProperties:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_RESIZE, [self ownerOf:n])); }
- (void)applicationDidBecomeActive:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_APP_ACTIVE, NULL)); }
- (void)applicationDidResignActive:(NSNotification *)n { s_pending.push_back(MakeEvent(MW_APP_INACTIVE, NULL)); }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app
{
	QuitIfGameHung();
	// The game answers with its own confirmation screen, which can't be seen while it is paused in the background
	// (quit from the Dock): a second Quit within 5 s leaves at once.
	static CFAbsoluteTime s_lastQuit;
	const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	if (s_lastQuit && now - s_lastQuit < 5)
	{
		fprintf(stderr, "[macport] quit twice: leaving without the game's confirmation\n");
		_exit(0);
	}
	s_lastQuit = now;
	s_pending.push_back(MakeEvent(MW_QUIT, NULL));
	return NSTerminateCancel;	// the game shuts down through WM_CLOSE
}
@end

static MacwinDelegate *s_delegate;

static NSWindowStyleMask MaskFor(unsigned style)
{
	if (!(style & MWS_TITLED)) return NSWindowStyleMaskBorderless;
	NSWindowStyleMask m = NSWindowStyleMaskTitled;
	if (style & MWS_RESIZABLE) m |= NSWindowStyleMaskResizable;
	if (style & MWS_MINIATURIZABLE) m |= NSWindowStyleMaskMiniaturizable;
	if (style & MWS_CLOSABLE) m |= NSWindowStyleMaskClosable;
	return m;
}

static void OnMain(void (^block)(void))
{
	if ([NSThread isMainThread]) block();
	else dispatch_sync(dispatch_get_main_queue(), block);
}
static void OnMainAsync(void (^block)(void))
{
	if ([NSThread isMainThread]) block();
	else dispatch_async(dispatch_get_main_queue(), block);
}

extern int (*g_compatMemoryReport)(char *buf, int size);	// kernel32_misc.cpp: the game's heap report, once it registered it
// MACPORT_MEMLOG=1 (2026-11-12, the 2 GB mode work): the iPhone's memory lines on the Mac (user32_uikit.mm's), to measure
// memory cuts here first: every 10 s the footprint, its peak and Metal's allocated size, every 30 s the dirty and
// compressed pages by kind. Off unless set, so the players' run.log stays as it was.
static void MacLogMemory(void)
{
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	fprintf(stderr, "[macport] memory: footprint %llu MB (peak %llu), Metal %llu MB\n", vm.phys_footprint >> 20,
	        vm.ledger_phys_footprint_peak >> 20, (unsigned long long)device.currentAllocatedSize >> 20);
}
static void MacLogMemoryBreakdown(void)
{
	enum { kGame, kMalloc, kStack, kGpuMapped, kOther, kCount };
	static const char *const names[kCount] = { "game heaps (VirtualAlloc)", "malloc", "stacks", "GPU mappings", "other" };
	uint64_t bytes[kCount] = {};
	const uint64_t page = vm_kernel_page_size;
	vm_address_t addr = 0;
	natural_t depth = 0;
	char regions[1024];	// the game heaps' regions with 4 MB or more in them: "start MB" (the reservations' log names them)
	int nr = snprintf(regions, sizeof(regions), "[macport] game heap regions:");
	for (;;)
	{
		vm_size_t size = 0;
		vm_region_submap_info_data_64_t info;
		mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
		if (vm_region_recurse_64(mach_task_self(), &addr, &size, &depth, (vm_region_recurse_info_t)&info, &count) != KERN_SUCCESS)
			break;
		if (info.is_submap) { depth++; continue; }
		if (info.share_mode != SM_EMPTY && info.share_mode != SM_SHARED)
		{
			const unsigned tag = info.user_tag & 0xff;
			int k = kOther;
			if (tag == VM_MEMORY_APPLICATION_SPECIFIC_1) k = kGame;
			else if ((tag >= VM_MEMORY_MALLOC && tag <= VM_MEMORY_MALLOC_MEDIUM) || tag == VM_MEMORY_MALLOC_NANO) k = kMalloc;
			else if (tag == VM_MEMORY_STACK) k = kStack;
			else if (tag == VM_MEMORY_IOKIT || tag == VM_MEMORY_IOSURFACE || tag == VM_MEMORY_IOACCELERATOR) k = kGpuMapped;
			const uint64_t in = (uint64_t)(info.pages_dirtied + info.pages_swapped_out) * page;
			bytes[k] += in;
			if (k == kGame && in >= (4ull << 20) && nr < (int)sizeof(regions) - 40)
				nr += snprintf(regions + nr, sizeof(regions) - nr, " %#lx %llu", (unsigned long)addr, in >> 20);
		}
		addr += size;
	}
	fprintf(stderr, "%s\n", regions);
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	char line[512];
	int n = snprintf(line, sizeof(line), "[macport] memory breakdown: internal %llu MB, compressed %llu MB, graphics ledger %lld MB (+%lld compressed)",
	                 vm.internal >> 20, vm.compressed >> 20, vm.ledger_tag_graphics_footprint >> 20, vm.ledger_tag_graphics_footprint_compressed >> 20);
	for (int k = 0; k < kCount && n < (int)sizeof(line); k++)
		n += snprintf(line + n, sizeof(line) - n, "; %s %llu MB", names[k], bytes[k] >> 20);
	fprintf(stderr, "%s\n", line);
	if (g_compatMemoryReport)	// the game's heaps by bucket and its GPU resources by kind (game/Core/main.cpp)
	{
		char report[1024];
		if (g_compatMemoryReport(report, sizeof(report)) > 0)
			fprintf(stderr, "[macport] game heaps: %s\n", report);
	}
}
static void *MacMemoryLogThread(void *)
{
	pthread_setname_np("macport memory log");
	for (unsigned n = 1;; n++)
	{
		sleep(10);
		MacLogMemory();
		if (n % 3 == 0)
			MacLogMemoryBreakdown();
	}
	return NULL;
}

extern "C" {

void macwin_init(void)
{
	static bool done = false;
	if (done) return;
	done = true;
	if (getenv("MACPORT_MEMLOG"))
	{
		pthread_t t;
		if (pthread_create(&t, NULL, MacMemoryLogThread, NULL) == 0)
			pthread_detach(t);
	}
	const char *retina = getenv("GTA5_RETINA");
	OnMain(^{
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
		s_delegate = [MacwinDelegate new];
		[NSApp setDelegate:s_delegate];

		// minimal menu: app menu with the trainer (2026-10-28, cheatmenu_mac.mm; F4 too) and Quit (Cmd+Q asks the game to close)
		NSMenu *bar = [NSMenu new];
		NSMenuItem *appItem = [NSMenuItem new];
		[bar addItem:appItem];
		NSMenu *appMenu = [NSMenu new];
		NSMenuItem *trainer = [appMenu addItemWithTitle:@"Trainer" action:@selector(toggleTrainer:) keyEquivalent:@"t"];
		trainer.target = s_delegate;
		[appMenu addItem:NSMenuItem.separatorItem];
		[appMenu addItemWithTitle:@"Quit Grand Theft Auto V" action:@selector(terminate:) keyEquivalent:@"q"];
		appItem.submenu = appMenu;
		[NSApp setMainMenu:bar];

		// the Dock icon: GTA5.icns next to the executable (tools/make_icons.sh, copied by mac_deploy.sh), unless the
		// process runs from an app bundle that has its own
		if (![NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIconFile"])
		{
			NSString *icns = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
			                     stringByAppendingPathComponent:@"GTA5.icns"];
			NSImage *icon = [[NSImage alloc] initWithContentsOfFile:icns];
			if (icon) NSApp.applicationIconImage = icon;
		}

		[NSApp finishLaunching];
		if (retina && atoi(retina) && [NSScreen mainScreen]) s_scale = [NSScreen mainScreen].backingScaleFactor;
		[NSApp activateIgnoringOtherApps:YES];
	});
}

bool macwin_is_main_thread(void) { return [NSThread isMainThread]; }

// 2026-10-28: the content view of the game's window (the key one, else the first one showing), NULL before it has one
void *macwin_main_view(void)
{
	NSWindow *w = NSApp.keyWindow;
	if (![w isKindOfClass:[MacwinWindow class]]) w = NSApp.mainWindow;
	if (![w isKindOfClass:[MacwinWindow class]])
	{
		w = nil;
		for (NSWindow *x in NSApp.windows)
			if ([x isKindOfClass:[MacwinWindow class]] && x.visible) { w = x; break; }
	}
	return (__bridge void *)w.contentView;
}
void macwin_set_metal_hud(bool on) { s_metalHud = on; }
// The trainer took (or gave back) the keyboard and the mouse: user32_window.cpp lets every key and button go, frees the
// cursor while it shows and gives the game its cursor state back after (MW_OVERLAY)
void macwin_overlay_input(bool on)
{
	if (s_overlayInput == on) return;
	s_overlayInput = on;
	macwin_event ev = MakeEvent(MW_OVERLAY, NULL);
	ev.down = on;
	s_pending.push_back(ev);
}
double macwin_pixel_scale(void) { return s_scale; }

macwin_window *macwin_create(int x, int y, int cw, int ch, unsigned style, const char *title, void *userdata)
{
	macwin_init();
	macwin_window *w = (macwin_window *)calloc(1, sizeof(macwin_window));
	w->userdata = userdata;
	w->style = style;
	NSString *t = [NSString stringWithUTF8String:title ? title : ""];
	OnMain(^{
		NSRect content = ToCocoa(x, y, cw > 0 ? cw : 1280, ch > 0 ? ch : 720);
		MacwinWindow *win = [[MacwinWindow alloc] initWithContentRect:content styleMask:MaskFor(style) backing:NSBackingStoreBuffered defer:NO];
		win.owner = w;
		win.releasedWhenClosed = NO;
		win.delegate = s_delegate;
		win.title = t;
		win.acceptsMouseMovedEvents = YES;
		win.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
		win.backgroundColor = NSColor.blackColor;
		MacwinView *view = [[MacwinView alloc] initWithFrame:NSMakeRect(0, 0, content.size.width, content.size.height)];
		view.owner = w;
		view.wantsLayer = YES;
		view.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
		win.contentView = view;
		[win makeFirstResponder:view];
		w->window = win;
		w->view = view;
		w->layer = (CAMetalLayer *)view.layer;
		UpdatePresentation(w);
	});
	return w;
}

void macwin_destroy(macwin_window *w)
{
	if (!w) return;
	OnMain(^{
		[w->window orderOut:nil];
		w->window.delegate = nil;
		((MacwinWindow *)w->window).owner = NULL;
		((MacwinView *)w->view).owner = NULL;
		w->window = nil;
		w->view = nil;
		w->layer = nil;
	});
	// drop pending events that still point at this window
	for (auto &e : s_pending) if (e.window == w) { e.window = NULL; e.userdata = NULL; }
	free(w);
}

void macwin_show(macwin_window *w, int how)
{
	OnMainAsync(^{
		NSWindow *win = w->window;
		switch (how)
		{
		case 0: [win orderOut:nil]; break;
		case 2: [win miniaturize:nil]; break;
		case 3: if (!win.zoomed) [win zoom:nil]; [win makeKeyAndOrderFront:nil]; break;
		case 4: [win orderFront:nil]; break;
		default:
			if (win.miniaturized) [win deminiaturize:nil];
			[win makeKeyAndOrderFront:nil];
			[NSApp activateIgnoringOtherApps:YES];
			break;
		}
		UpdatePresentation(w);
		if (how != 0 && w->view) bootlogo_show((__bridge void *)w->view);	// 2026-11-05: the first time, the boot logo (bootlogo.mm)
	});
}

void macwin_set_title(macwin_window *w, const char *title)
{
	NSString *t = [NSString stringWithUTF8String:title ? title : ""];
	OnMainAsync(^{ w->window.title = t; });
}

// A borderless window covering its whole screen is the game's fullscreen mode (DXGI makes the window
// a WS_POPUP the size of the monitor, and "Windowed Borderless" does the same): hide the menu bar and Dock while it
// is up. Checked whenever the window is created, shown, moved, resized, changes screen or becomes key, since the game
// can create its window at full size straight away; a point of rounding from game pixels is allowed.
static void UpdatePresentation(macwin_window *w)
{
	NSWindow *win = w ? w->window : nil;
	if (!win) return;
	NSScreen *screen = win.screen ?: [NSScreen mainScreen];
	const NSRect f = win.frame, s = screen ? screen.frame : NSZeroRect;
	const bool covers = screen && fabs(f.origin.x - s.origin.x) <= 1 && fabs(f.origin.y - s.origin.y) <= 1 &&
	                    fabs(f.size.width - s.size.width) <= 1 && fabs(f.size.height - s.size.height) <= 1;
	const bool full = !(w->style & MWS_TITLED) && win.visible && covers;
	NSApplicationPresentationOptions want = full ? (NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar)
	                                             : NSApplicationPresentationDefault;
	if (NSApp.presentationOptions != want)
	{
		fprintf(stderr, "[macwin] %s: window %.0f,%.0f %.0fx%.0f, screen %.0f,%.0f %.0fx%.0f, style %#x\n",
		        full ? "fullscreen, hiding the Dock and menu bar" : "windowed, Dock and menu bar back",
		        f.origin.x, f.origin.y, f.size.width, f.size.height, s.origin.x, s.origin.y, s.size.width, s.size.height,
		        w->style);
		NSApp.presentationOptions = want;
	}
	win.level = NSNormalWindowLevel;
}

void macwin_set_style(macwin_window *w, unsigned style)
{
	w->style = style;
	OnMainAsync(^{
		NSRect content = [w->window contentRectForFrameRect:w->window.frame];
		w->window.styleMask = MaskFor(style);
		[w->window setFrame:[w->window frameRectForContentRect:content] display:YES];
		UpdatePresentation(w);
	});
}

void macwin_set_client_rect(macwin_window *w, int x, int y, int cw, int ch)
{
	OnMainAsync(^{
		NSRect content = ToCocoa(x, y, cw, ch);
		[w->window setFrame:[w->window frameRectForContentRect:content] display:YES];
		UpdatePresentation(w);
	});
}

void macwin_get_client_rect(macwin_window *w, int *x, int *y, int *cw, int *ch)
{
	__block NSRect content;
	OnMain(^{ content = [w->window contentRectForFrameRect:w->window.frame]; });
	FromCocoa(content, x, y, cw, ch);
}

int macwin_title_height(void)
{
	NSRect frame = [NSWindow frameRectForContentRect:NSMakeRect(0, 0, 100, 100) styleMask:NSWindowStyleMaskTitled];
	return (int)lround((frame.size.height - 100) * s_scale);
}

void macwin_activate(macwin_window *w)
{
	OnMainAsync(^{ [w->window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; });
}
bool macwin_is_key(macwin_window *w) { return w && w->window && w->window.isKeyWindow; }
bool macwin_is_minimized(macwin_window *w) { return w && w->window && w->window.miniaturized; }
void *macwin_metal_layer(macwin_window *w) { return w ? (__bridge void *)w->layer : NULL; }
void *macwin_view(macwin_window *w) { return w ? (__bridge void *)w->view : NULL; }

// ---------------------------------------------------------------- events
static void ClientPos(NSEvent *e, macwin_window *w, int *x, int *y)
{
	NSPoint p = [w->view convertPoint:e.locationInWindow fromView:nil];
	*x = (int)lround(p.x * s_scale);
	*y = (int)lround(p.y * s_scale);
}

static macwin_window *OwnerOf(NSEvent *e)
{
	if ([e.window isKindOfClass:[MacwinWindow class]]) return ((MacwinWindow *)e.window).owner;
	NSWindow *key = NSApp.keyWindow;
	if ([key isKindOfClass:[MacwinWindow class]]) return ((MacwinWindow *)key).owner;
	return NULL;
}

static int ButtonIndex(NSEvent *e)
{
	switch (e.type)
	{
	case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: return 0;
	case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp: return 1;
	default: return e.buttonNumber == 2 ? 2 : e.buttonNumber == 3 ? 3 : e.buttonNumber == 4 ? 4 : 2;
	}
}

static double s_wheelAccum = 0, s_hwheelAccum = 0;

// Returns true if AppKit should also see the event.
static bool Translate(NSEvent *e)
{
	macwin_window *w = OwnerOf(e);
	// 2026-10-28, the trainer (cheatmenu_mac.mm): F4 opens and closes it as Command-T does (the menu); while it shows,
	// the keyboard and the mouse are its, and the game sees none of them
	const bool key = e.type == NSEventTypeKeyDown || e.type == NSEventTypeKeyUp;
	if (key && e.keyCode == kVK_F4 && w && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl)))
	{
		if (e.type == NSEventTypeKeyDown && !e.isARepeat) macwin_trainer_toggle();
		return false;
	}
	if (s_overlayInput && w)
		switch (e.type)
		{
		case NSEventTypeKeyDown: case NSEventTypeKeyUp: case NSEventTypeFlagsChanged:
		case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged:
		case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
		case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:
		case NSEventTypeScrollWheel:
			return true;
		default:
			break;
		}
	switch (e.type)
	{
	case NSEventTypeKeyDown:
	case NSEventTypeKeyUp:
	{
		bool cmd = (e.modifierFlags & NSEventModifierFlagCommand) != 0;
		if (!w) return true;
		if (cmd && e.keyCode == kVK_ANSI_T) return true;	// the trainer's shortcut: the menu's alone
		macwin_event ev = MakeEvent(e.type == NSEventTypeKeyDown ? MW_KEYDOWN : MW_KEYUP, w);
		ev.keyCode = e.keyCode;
		ev.isRepeat = e.type == NSEventTypeKeyDown && e.isARepeat;
		ev.modifiers = (unsigned)e.modifierFlags;
		s_pending.push_back(ev);
		if (e.type == NSEventTypeKeyDown && !cmd)
		{
			NSString *chars = e.characters;
			for (NSUInteger i = 0; i < chars.length; i++)
			{
				unichar c = [chars characterAtIndex:i];
				if (c >= 0xF700 && c <= 0xF8FF) continue;	// function-key private use codes
				if (c == 0x7F) c = 0x08;					// Backspace sends DEL on macOS
				if (c == 0x03) c = 0x0D;					// keypad Enter
				macwin_event ce = MakeEvent(MW_CHAR, w);
				ce.ch = c;
				ce.keyCode = e.keyCode;
				s_pending.push_back(ce);
			}
		}
		return cmd;	// Cmd shortcuts go to the menu (Cmd+Q)
	}
	case NSEventTypeFlagsChanged:
	{
		if (!w) return true;
		static const struct { unsigned short key; NSUInteger mask; } mods[] = {
			{ kVK_Shift, NX_DEVICELSHIFTKEYMASK }, { kVK_RightShift, NX_DEVICERSHIFTKEYMASK },
			{ kVK_Control, NX_DEVICELCTLKEYMASK }, { kVK_RightControl, NX_DEVICERCTLKEYMASK },
			{ kVK_Option, NX_DEVICELALTKEYMASK }, { kVK_RightOption, NX_DEVICERALTKEYMASK },
			{ kVK_Command, NX_DEVICELCMDKEYMASK }, { kVK_RightCommand, NX_DEVICERCMDKEYMASK },
			{ kVK_CapsLock, NSEventModifierFlagCapsLock },
		};
		for (auto &m : mods)
			if (m.key == e.keyCode)
			{
				macwin_event ev = MakeEvent(MW_FLAGS, w);
				ev.keyCode = e.keyCode;
				ev.down = (e.modifierFlags & m.mask) != 0;
				ev.modifiers = (unsigned)e.modifierFlags;
				s_pending.push_back(ev);
			}
		return true;
	}
	case NSEventTypeMouseMoved:
	case NSEventTypeLeftMouseDragged:
	case NSEventTypeRightMouseDragged:
	case NSEventTypeOtherMouseDragged:
	{
		if (!w) return true;
		macwin_event ev = MakeEvent(MW_MOUSEMOVE, w);
		ClientPos(e, w, &ev.x, &ev.y);
		ev.dx = e.deltaX * s_scale;
		ev.dy = e.deltaY * s_scale;
		s_pending.push_back(ev);
		return true;
	}
	case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
	case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:
	{
		if (!w) return true;
		// clicks on the title bar / resize border belong to AppKit only
		NSPoint p = [w->view convertPoint:e.locationInWindow fromView:nil];
		bool inside = NSPointInRect(p, w->view.bounds);
		bool down = e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeRightMouseDown || e.type == NSEventTypeOtherMouseDown;
		if (inside || !down)
		{
			macwin_event ev = MakeEvent(down ? MW_MOUSEDOWN : MW_MOUSEUP, w);
			ClientPos(e, w, &ev.x, &ev.y);
			ev.button = ButtonIndex(e);
			s_pending.push_back(ev);
		}
		return true;
	}
	case NSEventTypeMagnify:	// 2026-10-29: a trackpad's pinch zooms the pause map (input_state.cpp, game batch 101)
		if (w && !s_overlayInput) compat_MapZoomAdd((float)log1p(MAX(-0.9, e.magnification)));
		return true;
	case NSEventTypeScrollWheel:
	{
		if (!w) return true;
		double dy = e.scrollingDeltaY, dx = e.scrollingDeltaX;
		if (e.hasPreciseScrollingDeltas) { dy /= 10.0; dx /= 10.0; }	// trackpad points -> notches
		s_wheelAccum += dy;
		s_hwheelAccum += dx;
		int notchesY = (int)s_wheelAccum, notchesX = (int)s_hwheelAccum;
		if (!e.hasPreciseScrollingDeltas)
		{
			if (!notchesY && dy != 0) notchesY = dy > 0 ? 1 : -1;
			if (!notchesX && dx != 0) notchesX = dx > 0 ? 1 : -1;
			s_wheelAccum = s_hwheelAccum = 0;
		}
		else { s_wheelAccum -= notchesY; s_hwheelAccum -= notchesX; }
		if (notchesY)
		{
			macwin_event ev = MakeEvent(MW_WHEEL, w);
			ClientPos(e, w, &ev.x, &ev.y);
			ev.wheel = notchesY * 120;
			s_pending.push_back(ev);
		}
		if (notchesX)
		{
			macwin_event ev = MakeEvent(MW_HWHEEL, w);
			ClientPos(e, w, &ev.x, &ev.y);
			ev.wheel = -notchesX * 120;
			s_pending.push_back(ev);
		}
		return true;
	}
	default:
		return true;
	}
}

int macwin_poll(macwin_event *out, int max, double timeout)
{
	macwin_init();
	if (![NSThread isMainThread]) return 0;
	@autoreleasepool
	{
		NSDate *until = timeout < 0 ? [NSDate distantFuture] : timeout == 0 ? [NSDate distantPast] : [NSDate dateWithTimeIntervalSinceNow:timeout];
		bool first = true;
		for (;;)
		{
			NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:(first && s_pending.empty()) ? until : [NSDate distantPast]
			                                   inMode:NSDefaultRunLoopMode dequeue:YES];
			first = false;
			if (!e) break;
			if (e.type == NSEventTypeApplicationDefined && e.subtype == 0x6D77)	// 'mw' wake
			{
				pthread_mutex_lock(&s_wakeLock);
				s_wakePosted = false;
				pthread_mutex_unlock(&s_wakeLock);
				continue;
			}
			if (Translate(e)) [NSApp sendEvent:e];
			if ((int)s_pending.size() >= max) break;
		}
	}
	int n = (int)s_pending.size() < max ? (int)s_pending.size() : max;
	for (int i = 0; i < n; i++) out[i] = s_pending[i];
	s_pending.erase(s_pending.begin(), s_pending.begin() + n);
	return n;
}

void macwin_wake(void)
{
	pthread_mutex_lock(&s_wakeLock);
	bool post = !s_wakePosted;
	s_wakePosted = true;
	pthread_mutex_unlock(&s_wakeLock);
	if (!post) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		NSEvent *e = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
		                            windowNumber:0 context:nil subtype:0x6D77 data1:0 data2:0];
		[NSApp postEvent:e atStart:NO];
	});
}

void macwin_quit_requested_reset(void) {}
bool macwin_app_suspended(void) { return false; }
// The game's frame limit (batch 49): nothing to set on the Mac (the display runs at its own rate); returns the screen's
// highest refresh rate, which decides whether DXMT paces presents to the limit.
int macwin_set_frame_rate_limit(int)
{
	__block int fps = 60;
	OnMain(^{ fps = (int)NSScreen.mainScreen.maximumFramesPerSecond ?: 60; });
	return fps;
}
void macwin_set_status(const char *) {}

// The FPS counter (2026-10-18 layout, as on iOS): a small rounded panel in the top-right corner,
//   60 FPS  16.7 ms                  the game's line (device_d3d11.cpp: fps, average frame time; not its slowest frame)
//   RAM 1.83 GB  GPU 0.90 GB         footprint, and Metal's share of it
//   ● 4.2 W                          thermal state as the dot's colour (named unless nominal), temperature, power
static NSView *s_overlay;
static NSTextField *s_overlayText;
static NSColor *ThermalColor(int state)
{
	switch (state)
	{
	case 1: return [NSColor colorWithSRGBRed:1.0 green:0.85 blue:0.3 alpha:1];
	case 2: return [NSColor colorWithSRGBRed:1.0 green:0.55 blue:0.2 alpha:1];
	case 3: return [NSColor colorWithSRGBRed:1.0 green:0.3 blue:0.25 alpha:1];
	default: return [NSColor colorWithSRGBRed:0.35 green:0.85 blue:0.45 alpha:1];
	}
}
static NSAttributedString *OverlayText(const char *game)
{
	NSFont *big = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightBold];
	NSFont *small = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
	NSColor *dim = [NSColor colorWithWhite:1 alpha:0.7];
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	void (^add)(NSString *, NSFont *, NSColor *) = ^(NSString *s, NSFont *f, NSColor *c) {
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:s attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: c}]];
	};
	float fps, ms, worst;
	if (sscanf(game, "%f fps %f ms max %f", &fps, &ms, &worst) == 3)
	{
		add([NSString stringWithFormat:@"%.0f FPS", fps], big, NSColor.whiteColor);
		add([NSString stringWithFormat:@"  %.1f ms", ms], small, dim);
		// 2026-11-18: the game's automatic frame limit holds a lower one while the device runs hot ("... hot: 40",
		// device_d3d11.cpp / game.cpp MacportAutoFrameLimit): said in the "serious" colour
		const char *hot = strstr(game, "hot:");
		if (hot && atoi(hot + 4) > 0)
			add([NSString stringWithFormat:@"  hot: %d", atoi(hot + 4)], small, ThermalColor(2));
	}
	else
		add(@(game), small, NSColor.whiteColor);
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	add([NSString stringWithFormat:@"\nRAM %.2f GB  GPU %.2f GB", vm.phys_footprint / 1073741824.0, device.currentAllocatedSize / 1073741824.0],
	    small, dim);
	const macwin_power p = macwin_power_sample();
	add(@"\n● ", small, ThermalColor(p.thermal));
	NSMutableString *power = [NSMutableString string];
	if (p.thermal > 0) [power appendFormat:@"%@  ", @(macwin_thermal_name(p.thermal)).capitalizedString];
	if (!isnan(p.temp_c)) [power appendFormat:@"%.1f °C  ", p.temp_c];
	if (!isnan(p.total_w)) [power appendFormat:@"%.1f W", p.total_w];
	else if (!isnan(p.cpu_w)) [power appendFormat:@"CPU %.1f W", p.cpu_w];
	add(power, small, p.thermal > 0 ? ThermalColor(p.thermal) : dim);
	NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
	para.alignment = NSTextAlignmentRight;
	para.lineSpacing = 1;
	[out addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, out.length)];
	return out;
}
void macwin_set_overlay(const char *utf8)
{
	NSAttributedString *text = utf8 && *utf8 ? OverlayText(utf8) : nil;
	OnMainAsync(^{
		NSView *host = NSApp.keyWindow.contentView ?: NSApp.mainWindow.contentView;
		if (!s_overlay && text && host)
		{
			s_overlay = [[NSView alloc] initWithFrame:NSZeroRect];
			s_overlay.wantsLayer = YES;
			s_overlay.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.5].CGColor;
			s_overlay.layer.cornerRadius = 8;
			// stays in the top-right corner (the game's view is flipped: y grows downwards)
			s_overlay.autoresizingMask = NSViewMinXMargin | (host.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
			s_overlayText = [NSTextField labelWithString:@""];
			s_overlayText.drawsBackground = NO;
			[s_overlay addSubview:s_overlayText];
		}
		if (!s_overlay) return;
		if (host && s_overlay.superview != host) [host addSubview:s_overlay];
		s_overlay.hidden = text == nil;
		if (!text) return;
		s_overlayText.attributedStringValue = text;
		[s_overlayText sizeToFit];
		const NSSize sz = s_overlayText.frame.size;
		const CGFloat padX = 6, padY = 4;
		s_overlayText.frame = NSMakeRect(padX, padY, sz.width, sz.height);
		const NSRect b = s_overlay.superview.bounds;
		const CGFloat w = sz.width + 2 * padX, h = sz.height + 2 * padY;
		const CGFloat top = s_overlay.superview.isFlipped ? NSMinY(b) + 6 : NSMaxY(b) - h - 6;
		s_overlay.frame = NSMakeRect(NSMaxX(b) - w - 6, top, w, h);
	});
}

// ---------------------------------------------------------------- who is talking (2026-11-13, game batch 154)
// As on iOS (user32_uikit.mm): voice_audio.mm's list of those talking, a microphone and a name a line at the top right,
// under the FPS counter when it's up and below the game's own corner; the player's own microphone yellow, the others' green
static NSView *s_talkersView;
static NSTextField *s_talkersText;
static NSAttributedString *TalkersText(const std::string &list)
{
	NSFont *font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.8];
	shadow.shadowOffset = NSMakeSize(0, -1);
	shadow.shadowBlurRadius = 2;
	NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: shadow };
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	int lines = 0, more = 0;
	size_t at = 0;
	while (at < list.size())
	{
		size_t end = list.find('\n', at);
		if (end == std::string::npos) end = list.size();
		const bool self = list[at] == '\1';
		const size_t from = at + (self ? 1 : 0);
		at = end + 1;
		if (end <= from) continue;
		if (lines == 6) { more++; continue; }
		NSColor *tint = self ? [NSColor colorWithSRGBRed:1.0 green:0.82 blue:0.25 alpha:1] : [NSColor colorWithSRGBRed:0.4 green:0.9 blue:0.5 alpha:1];
		NSImage *mic = [NSImage imageWithSystemSymbolName:@"mic.fill" accessibilityDescription:nil];
		mic = [mic imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightBold]
		                                         configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ tint ]]]];
		if (lines++) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:attrs]];
		if (mic)
		{
			NSTextAttachment *a = [NSTextAttachment new];
			a.image = mic;
			a.bounds = NSMakeRect(0, font.descender + 1, mic.size.width, mic.size.height);
			[out appendAttributedString:[NSAttributedString attributedStringWithAttachment:a]];
		}
		NSString *name = [[NSString alloc] initWithBytes:list.data() + from length:end - from encoding:NSUTF8StringEncoding]
		                 ?: [[NSString alloc] initWithBytes:list.data() + from length:end - from encoding:NSISOLatin1StringEncoding];
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:name ?: @""] attributes:attrs]];
	}
	if (more)
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"\n+%d", more] attributes:attrs]];
	NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
	para.alignment = NSTextAlignmentRight;
	para.lineSpacing = 2;
	para.lineBreakMode = NSLineBreakByTruncatingTail;
	[out addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, out.length)];
	return lines ? out : nil;
}
void macwin_set_talkers(const char *utf8)
{
	const std::string list = utf8 ? utf8 : "";
	OnMainAsync(^{
		NSAttributedString *text = TalkersText(list);
		NSView *host = NSApp.keyWindow.contentView ?: NSApp.mainWindow.contentView;
		if (!s_talkersView && text && host)
		{
			s_talkersView = [[NSView alloc] initWithFrame:NSZeroRect];
			s_talkersView.wantsLayer = YES;
			s_talkersView.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.4].CGColor;
			s_talkersView.layer.cornerRadius = 8;
			s_talkersText = [NSTextField labelWithString:@""];
			s_talkersText.drawsBackground = NO;
			s_talkersText.maximumNumberOfLines = 0;
			[s_talkersView addSubview:s_talkersText];
		}
		if (!s_talkersView) return;
		if (host && s_talkersView.superview != host) [host addSubview:s_talkersView positioned:NSWindowAbove relativeTo:nil];
		s_talkersView.hidden = text == nil;
		if (!text || !s_talkersView.superview) return;
		s_talkersText.attributedStringValue = text;
		[s_talkersText sizeToFit];
		NSSize sz = s_talkersText.frame.size;
		sz.width = MIN(sz.width, 220);
		const CGFloat padX = 8, padY = 5, w = sz.width + 2 * padX, h = sz.height + 2 * padY;
		s_talkersText.frame = NSMakeRect(padX, padY, sz.width, sz.height);
		NSView *sv = s_talkersView.superview;
		const NSRect b = sv.bounds;
		CGFloat down = MAX(64.0, NSHeight(b) * 0.22);	// from the top edge
		if (s_overlay && !s_overlay.hidden && s_overlay.superview == sv)
			down = MAX(down, (sv.isFlipped ? NSMaxY(s_overlay.frame) : NSMaxY(b) - NSMinY(s_overlay.frame)) + 8);
		s_talkersView.autoresizingMask = NSViewMinXMargin | (sv.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
		s_talkersView.frame = NSMakeRect(NSMaxX(b) - w - 10, sv.isFlipped ? NSMinY(b) + down : NSMaxY(b) - down - h, w, h);
	});
}

// ---------------------------------------------------------------- cursor
void macwin_cursor_show(bool show)
{
	OnMainAsync(^{
		if (show && s_cursorHidden) { [NSCursor unhide]; s_cursorHidden = false; }
		else if (!show && !s_cursorHidden) { [NSCursor hide]; s_cursorHidden = true; }
	});
}
void macwin_cursor_lock(bool lock)
{
	if (lock == s_cursorLocked) return;
	s_cursorLocked = lock;
	CGAssociateMouseAndMouseCursorPosition(lock ? false : true);
}
void macwin_cursor_warp(int x, int y)
{
	CGWarpMouseCursorPosition(CGPointMake(x / s_scale, y / s_scale));	// CG global coords are top-left based
	if (!s_cursorLocked) CGAssociateMouseAndMouseCursorPosition(true);	// no post-warp suppression delay
}
void macwin_cursor_pos(int *x, int *y)
{
	NSPoint p = [NSEvent mouseLocation];		// Cocoa coords
	*x = (int)lround(p.x * s_scale);
	*y = (int)lround((PrimaryHeight() - p.y) * s_scale);
}

// ---------------------------------------------------------------- screens
int macwin_screen_count(void) { macwin_init(); return (int)[NSScreen screens].count; }

bool macwin_screen_info(int index, int *x, int *y, int *w, int *h, int *wx, int *wy, int *ww, int *wh, int *hz, char *name, int nameSize)
{
	macwin_init();
	NSArray<NSScreen *> *screens = [NSScreen screens];
	if (index < 0 || index >= (int)screens.count) return false;
	NSScreen *s = screens[index];
	FromCocoa(s.frame, x, y, w, h);
	FromCocoa(s.visibleFrame, wx, wy, ww, wh);
	if (hz)
	{
		NSNumber *num = s.deviceDescription[@"NSScreenNumber"];
		CGDisplayModeRef mode = CGDisplayCopyDisplayMode((CGDirectDisplayID)num.unsignedIntValue);
		double rate = mode ? CGDisplayModeGetRefreshRate(mode) : 0;
		if (mode) CGDisplayModeRelease(mode);
		if (@available(macOS 12.0, *)) { if (rate == 0) rate = (double)s.maximumFramesPerSecond; }
		*hz = rate > 0 ? (int)lround(rate) : 60;
	}
	if (name && nameSize > 0)
	{
		NSString *n = s.localizedName ?: @"Display";
		strlcpy(name, n.UTF8String, (size_t)nameSize);
	}
	return true;
}

// ---------------------------------------------------------------- dialogs, clipboard, URLs
int macwin_message_box(const char *text, const char *caption, int buttons, int icon)
{
	macwin_init();
	__block int result = 0;
	NSString *t = [NSString stringWithUTF8String:text ? text : ""];
	NSString *c = [NSString stringWithUTF8String:caption ? caption : ""];
	OnMain(^{
		NSAlert *a = [NSAlert new];
		a.messageText = c.length ? c : @"Grand Theft Auto V";
		a.informativeText = t;
		a.alertStyle = icon == 2 ? NSAlertStyleCritical : icon == 1 ? NSAlertStyleWarning : NSAlertStyleInformational;
		NSArray<NSString *> *labels;
		switch (buttons)
		{
		case 1: labels = @[@"OK", @"Cancel"]; break;
		case 2: labels = @[@"Abort", @"Retry", @"Ignore"]; break;
		case 3: labels = @[@"Yes", @"No", @"Cancel"]; break;
		case 4: labels = @[@"Yes", @"No"]; break;
		case 5: labels = @[@"Retry", @"Cancel"]; break;
		default: labels = @[@"OK"]; break;
		}
		for (NSString *l in labels) [a addButtonWithTitle:l];
		NSModalResponse r = [a runModal];
		result = (int)(r - NSAlertFirstButtonReturn);
	});
	return result;
}

// 2026-10-25, the Mac app for others: an alert saying `text`, with Choose Folder… and Quit; the folder picked (absolute
// path, UTF-8), false for Quit. Main thread, before the game's window (paths.cpp: no game data found).
bool macwin_choose_folder(const char *title, const char *text, char *out, size_t size)
{
	macwin_init();
	__block bool chosen = false;
	NSString *t = [NSString stringWithUTF8String:title ? title : ""], *x = [NSString stringWithUTF8String:text ? text : ""];
	OnMain(^{
		[NSApp activateIgnoringOtherApps:YES];
		NSAlert *a = [NSAlert new];
		a.messageText = t;
		a.informativeText = x;
		[a addButtonWithTitle:@"Choose Folder…"];
		[a addButtonWithTitle:@"Quit"];
		if ([a runModal] != NSAlertFirstButtonReturn) return;
		NSOpenPanel *panel = [NSOpenPanel openPanel];
		panel.canChooseDirectories = YES;
		panel.canChooseFiles = NO;
		panel.allowsMultipleSelection = NO;
		panel.message = @"The GTAV folder: the one with common.rpf, x64a.rpf and the update folder";
		panel.prompt = @"Use This Folder";
		if ([panel runModal] != NSModalResponseOK || !panel.URL.path) return;
		strlcpy(out, panel.URL.path.fileSystemRepresentation, size);
		chosen = true;
	});
	return chosen;
}

void macwin_clipboard_set(const char *utf8)
{
	NSString *s = [NSString stringWithUTF8String:utf8 ? utf8 : ""];
	OnMain(^{
		NSPasteboard *pb = NSPasteboard.generalPasteboard;
		[pb clearContents];
		[pb setString:s forType:NSPasteboardTypeString];
	});
}

char *macwin_clipboard_get(void)
{
	__block char *out = NULL;
	OnMain(^{
		NSString *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
		if (s) out = strdup(s.UTF8String);
	});
	return out;
}

void macwin_open_url(const char *utf8)
{
	NSString *s = [NSString stringWithUTF8String:utf8 ? utf8 : ""];
	OnMainAsync(^{
		NSURL *url = [NSURL URLWithString:s];
		if (!url) url = [NSURL fileURLWithPath:s];
		if (url) [[NSWorkspace sharedWorkspace] openURL:url];
	});
}

} // extern "C"
