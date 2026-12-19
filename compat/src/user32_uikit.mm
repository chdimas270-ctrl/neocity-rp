// UIKit side of the user32 emulation for the iOS build (MACPORT_IOS, iPhone and iPad): one fullscreen landscape window whose
// view is backed by a CAMetalLayer for DXMT; touches arrive as mouse events, controllers through macpad.mm.
// Same C interface as user32_cocoa.mm (macwin.h); no Windows headers here.
//
// UIKit owns the main thread (macwin_run_app -> UIApplicationMain never returns). The game thread starts once the
// scene is connected, and a display link on the main run loop pumps the Win32 queue (user32_window.cpp).
#include <mach/vm_statistics.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <GameController/GameController.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#include <atomic>
#include <mach/mach.h>
#include <os/proc.h>
#include <stdio.h>
#include <unistd.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <string>
#include <vector>
#include <algorithm>

#include "bootlogo.h"
#include "hudpanel.h"
#include "launcher.h"
#include "macwin.h"
#include "padfocus.h"
#include "touchpad.h"
#include <macport/macport_audio.h>

struct macwin_window
{
	void *userdata;
	unsigned style;
};

static std::vector<macwin_event> s_pending;			// main thread only
static double s_scale = 2.0;							// game pixels per point
static std::atomic<int> s_screenW{1688}, s_screenH{780};	// game pixels (updated on layout)
static std::atomic<bool> s_suspended{false}, s_active{false};
static std::atomic<int> s_touchX{0}, s_touchY{0};
static bool s_pad;									// an iPad (set at scene connect; UIDevice is main-thread API)
static void (*s_onLaunched)(void);
static void (*s_onTick)(void);
static macwin_window *s_main;							// the game window the view's events go to
static UIWindow *s_window;
static UIView *s_view;		// the game's view (its layer is the frame's CAMetalLayer)
static UIView *s_root;		// the root view controller's: the game's view, the vertical mode's panel, the touch controls
// The vertical mode (2026-10-22, the launcher's HUD & Controls > Vertical Mode; iPad too since the 22nd's evening): the
// device upright, the game's
// 16:9 frame in a strip at the top (full width), its minimap enlarged and a panel with health, armour, the weapon, the
// clock and the wanted stars under it (hudpanel.mm), the touch controls in the rest (touchpad_set_portrait). Decided
// when the game starts, for the whole session: the game can't follow a rotation, so the strip's size is its screen.
static bool s_portrait;
// The Full Screen style (2026-10-23; the launcher's Vertical Mode: Full Screen, verticalMode 2): the game draws the whole
// upright screen below the status bar's inset, as a portrait game does, the touch controls over its lower part (the
// area the Dual Screen style has under its panel, so both share their layout) and the game's own HUD (game batch 76: a
// 16:9 band for its menus, the minimap top left). The strip and panel style is Dual Screen (verticalMode 1).
static bool s_portraitFull;
static CGFloat s_portraitInset = -1;	// points kept clear at the top of the upright screen (-1: not measured yet)
static UIView *s_panel;
static bool s_startPending;			// the game starts once the screen has turned upright
static bool s_landscapeOverGame;	// a portrait session's launcher after Exit Game: shown in landscape, the game waits
static bool s_gameStarted;
static CADisplayLink *s_link;
static int s_maxFps = 60;			// the screen's highest refresh rate (120 on ProMotion, with CADisableMinimumFrameDurationOnPhone)
static int s_frameLimit;			// the game's frame limit (0 = none), for the display link's preferred rate
static std::atomic<double> s_linkHz{0};	// the display link's current rate (memory log)
static CAFrameRateRange LinkRange(int fps);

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

// ---------------------------------------------------------------- keyboard and mouse (2026-10-25, the user's list)
// A hardware keyboard (Bluetooth, USB, an iPad's Magic Keyboard or Smart Keyboard) and a mouse or trackpad, as on the
// PC: GameController's GCKeyboard and GCMouse hand over their keys and raw motion, translated here to the Mac's key
// codes and events the Win32 layer already takes from AppKit (user32_cocoa.mm), so the game gets its WM_KEYDOWN, raw
// input and DirectInput as on Windows, with the PC's key bindings and its keyboard and mouse prompts.
// - While the keyboard or mouse is in use the touch controls hide, as for a controller (pad 0 stays, idle); a finger
//   on the screen brings them back.
// - The mouse: while the game hides its cursor (play; Windows' cursor clipped and hidden, UpdateCursorLock) an iPad
//   locks its pointer to the game and GCMouse's motion turns the camera. In the game's menus the pointer is free and
//   UIKit's (hover, clicks as indirect touches; Info.plist UIApplicationSupportsIndirectInputEvents) drive the game's
//   cursor, and it reaches the Trainer button. An iPhone has no pointer lock: there a mouse (AssistiveTouch) is a
//   finger, as before.
// - Over the launcher or the trainer the game gets nothing: the arrow keys, Return and Escape move their focus ring
//   (padfocus.h) as a controller's d-pad, A and B do.
static bool UIKitInFront();
static bool PointerLocked();
static void KeyboardMouseUsed();
static void TouchUsed();
static void KeyText(UIKey *key);
static void SetUpKeyboardMouse();
static void UpdateKeyboardMouse();
static int s_pointerButton;			// the button of the indirect touch going on (0 left, 1 right)
static bool s_pointerLockWanted;	// what prefersPointerLocked says
// 2026-11-05 (testers: "Last update made the apple Magic Keyboard mouse movement buggy, the cursor is visible at all
// times"): iPadOS doesn't always give the lock it was asked for (a game in a window rather than full screen, a request
// made while a screen was still going away). Asked again every second; refused for half a second, the game plays as if
// it had it: GCMouse's motion and buttons go to the game, the pointer is hidden over its view (UIPointerInteraction) and
// UIKit's hover and clicks are left out (UpdateKeyboardMouse, PointerCaptured).
static bool s_softLock;
static bool PointerCaptured();
extern "C" void compat_TrainerQueueCommand(const char *command);	// cheatmenu.mm (2026-11-07: the full-screen hint)

// ---------------------------------------------------------------- view, view controller
@interface MacwinView : UIView <UIPointerInteractionDelegate>
@end
static __weak UIPointerInteraction *s_pointerInteraction;	// the game view's: the pointer hidden while soft-locked

extern "C" void compat_MapZoomAdd(float logScale);	// input_state.cpp

@implementation MacwinView
{
	// 2026-10-29: a second finger makes the two a pinch (the pause map's zoom, compat_MapZoomAdd) instead of the mouse;
	// after it the finger left on the screen is ignored until it lifts too
	UITouch *_mouseTouch, *_pinchTouch;
	BOOL _ignoreRest;
	CGFloat _pinchDistance;
}
+ (Class)layerClass { return [CAMetalLayer class]; }
- (instancetype)initWithFrame:(CGRect)frame
{
	if ((self = [super initWithFrame:frame]))
	{
		CAMetalLayer *layer = (CAMetalLayer *)self.layer;
		layer.opaque = YES;
		layer.framebufferOnly = YES;
		self.multipleTouchEnabled = YES;	// 2026-10-29: two fingers pinch (below); one is the mouse, as before
		self.backgroundColor = UIColor.blackColor;
		[self addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hover:)]];
		UIPointerInteraction *pointer = [[UIPointerInteraction alloc] initWithDelegate:self];	// 2026-11-05
		[self addInteraction:pointer];
		s_pointerInteraction = pointer;
	}
	return self;
}
// 2026-11-05: the pointer as UIKit draws it, hidden over the game while it plays as if locked (s_softLock)
- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region
{
	return s_softLock ? [UIPointerStyle hiddenPointerStyle] : nil;
}
- (void)touchAt:(UITouch *)t type:(int)type event:(UIEvent *)event
{
	CGPoint p = [t locationInView:self];
	CGPoint q = [t previousLocationInView:self];
	macwin_event e = MakeEvent(type, s_main);
	e.x = (int)lround(p.x * s_scale);
	e.y = (int)lround(p.y * s_scale);
	e.dx = (p.x - q.x) * s_scale;
	e.dy = (p.y - q.y) * s_scale;
	e.button = 0;
	e.absolute = true;
	// 2026-10-25: a mouse's or trackpad's click (the pointer unlocked: the game's menus) is that button; a finger
	// brings the touch controls back
	if (t.type == UITouchTypeIndirectPointer)
	{
		if (type == MW_MOUSEDOWN) s_pointerButton = (event.buttonMask & UIEventButtonMaskSecondary) ? 1 : 0;
		e.button = s_pointerButton;
		KeyboardMouseUsed();
	}
	else if (type == MW_MOUSEDOWN) TouchUsed();
	s_touchX = e.x; s_touchY = e.y;
	if (type == MW_MOUSEDOWN)
	{
		macwin_event m = MakeEvent(MW_MOUSEMOVE, s_main);		// the pointer moves to the finger first
		m.x = e.x; m.y = e.y;
		m.absolute = true;
		s_pending.push_back(m);
	}
	s_pending.push_back(e);
}
- (CGFloat)pinchSpan { return hypot([_mouseTouch locationInView:self].x - [_pinchTouch locationInView:self].x,
                                     [_mouseTouch locationInView:self].y - [_pinchTouch locationInView:self].y); }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for (UITouch *t in touches)
	{
		if (t.type == UITouchTypeIndirectPointer)	// a mouse's click (soft-locked: GCMouse's buttons have it, MouseButton)
		{
			if (!s_softLock) [self touchAt:t type:MW_MOUSEDOWN event:event];
			continue;
		}
		if (!_mouseTouch)
		{
			_mouseTouch = t;
			_ignoreRest = NO;
			if (touches.count < 2) [self touchAt:t type:MW_MOUSEDOWN event:event];	// two at once: a pinch, no click
		}
		else if (!_pinchTouch && !_ignoreRest)
		{
			// the second finger: the mouse lets go where it is (a press with both landing together never went down)
			_pinchTouch = t;
			if (![touches containsObject:_mouseTouch]) [self touchAt:_mouseTouch type:MW_MOUSEUP event:event];
			_pinchDistance = self.pinchSpan;
		}
	}
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for (UITouch *t in touches)
		if (t.type == UITouchTypeIndirectPointer) { if (!s_softLock) [self touchAt:t type:MW_MOUSEMOVE event:event]; return; }
	if (_pinchTouch)
	{
		const CGFloat d = self.pinchSpan;
		if (_pinchDistance > 20 && d > 20) compat_MapZoomAdd((float)log(d / _pinchDistance));
		_pinchDistance = d;
	}
	else if (_mouseTouch && !_ignoreRest && [touches containsObject:_mouseTouch])
		[self touchAt:_mouseTouch type:MW_MOUSEMOVE event:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for (UITouch *t in touches)
	{
		if (t.type == UITouchTypeIndirectPointer) { [self touchAt:t type:MW_MOUSEUP event:event]; continue; }
		if (_pinchTouch && (t == _pinchTouch || t == _mouseTouch))
		{
			// the pinch is over: the other finger does nothing until it lifts
			if (t == _mouseTouch) _mouseTouch = _pinchTouch;
			_pinchTouch = nil;
			_ignoreRest = YES;
		}
		else if (t == _mouseTouch)
		{
			if (!_ignoreRest) [self touchAt:t type:MW_MOUSEUP event:event];
			_mouseTouch = nil;
			_ignoreRest = NO;
		}
	}
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self touchesEnded:touches withEvent:event]; }
// the pointer over the game while it isn't locked (the game's menus): the game's cursor follows it
- (void)hover:(UIHoverGestureRecognizer *)g
{
	if (g.state != UIGestureRecognizerStateBegan && g.state != UIGestureRecognizerStateChanged) return;
	if (PointerCaptured() || UIKitInFront()) return;	// 2026-11-05: soft-locked too (GCMouse's motion turns the camera)
	const CGPoint p = [g locationInView:self];
	macwin_event e = MakeEvent(MW_MOUSEMOVE, s_main);
	e.x = (int)lround(p.x * s_scale);
	e.y = (int)lround(p.y * s_scale);
	e.dx = e.x - s_touchX;
	e.dy = e.y - s_touchY;
	e.absolute = true;
	s_touchX = e.x; s_touchY = e.y;
	s_pending.push_back(e);
	KeyboardMouseUsed();
}
@end

@interface MacwinViewController : UIViewController
@end

// The upright screen's top inset (the notch or the Dynamic Island; an iPad's status bar), measured in landscape before
// the screen turns, so the launcher can list the full-screen vertical mode's resolutions: a phone's notch is at its
// left or right then, an iPad's bar at its top either way
static CGFloat PortraitInset()
{
	if (s_portraitInset < 0 && s_window)
	{
		const UIEdgeInsets safe = s_window.safeAreaInsets;
		const bool upright = s_window.bounds.size.height > s_window.bounds.size.width;
		s_portraitInset = upright || s_pad ? safe.top : MAX(safe.left, safe.right);
	}
	return MAX(0, s_portraitInset);
}
// The full-screen vertical mode's game screen, pixels (the launcher's Resolution list for it, user32_window.cpp)
extern "C" __attribute__((visibility("default"))) void compat_PortraitScreenSize(int *w, int *h)
{
	OnMain(^{
		CGSize size = s_window ? s_window.bounds.size : UIScreen.mainScreen.bounds.size;
		if (size.width > size.height) { CGFloat t = size.width; size.width = size.height; size.height = t; }	// upright
		*w = (int)lround(size.width * 2.0);	// the full-screen style draws at 2 pixels a point, as landscape does
		*h = (int)lround((size.height - PortraitInset()) * 2.0);
	});
}

// The game's minimap in the full-screen vertical mode (game batch 76 sends it as for the panel, hudpanel.mm): a tap on
// it pauses, as in landscape. Fractions of the frame; w 0: not drawn.
static CGRect s_fullscreenMap;
extern "C" void uikit_minimap_moved(CGRect fraction)
{
	s_fullscreenMap = fraction;
	if (s_portraitFull) [s_root setNeedsLayout];
}

// The vertical mode's places: the game's 16:9 strip under the top safe area, the panel under it, the controls in the
// rest (above the home indicator). Full Screen: the game the whole screen under the top inset, the controls in the
// same area over it.
static void LayoutPortrait(UIView *root)
{
	const CGRect b = root.bounds;
	const UIEdgeInsets safe = root.safeAreaInsets;
	const CGFloat w = b.size.width, gameH = round(w * 9 / 16), panelH = round(MIN(200, MAX(150, w * 0.44)));
	const CGRect game = CGRectMake(0, safe.top, w, gameH);
	const CGRect panel = CGRectMake(0, CGRectGetMaxY(game), w, panelH);
	const CGRect controls = CGRectMake(safe.left, CGRectGetMaxY(panel), w - safe.left - safe.right,
	                                   b.size.height - safe.bottom - CGRectGetMaxY(panel));
	if (s_portraitFull)
	{
		const CGFloat top = PortraitInset();
		const CGRect full = CGRectMake(0, top, w, b.size.height - top);
		s_view.frame = full;
		s_panel.hidden = YES;
		const CGRect map = s_fullscreenMap.size.width > 0
			? CGRectMake(full.origin.x + s_fullscreenMap.origin.x * full.size.width, full.origin.y + s_fullscreenMap.origin.y * full.size.height,
			             s_fullscreenMap.size.width * full.size.width, s_fullscreenMap.size.height * full.size.height)
			: CGRectZero;
		touchpad_set_portrait(controls, full, map);
		if (!s_gameStarted)
		{
			s_screenW = (int)lround(full.size.width * s_scale);
			s_screenH = (int)lround(full.size.height * s_scale);
		}
		return;
	}
	s_view.frame = game;
	s_panel.frame = panel;
	s_panel.hidden = NO;
	[s_panel layoutIfNeeded];
	const CGRect map = CGRectOffset(hudpanel_map_frame(), panel.origin.x, panel.origin.y);
	touchpad_set_portrait(controls, game, map);
	if (!s_gameStarted)	// the game's screen: the strip, at the screen's own scale (a 2532-pixel phone: 1170x658)
	{
		s_screenW = (int)lround(game.size.width * s_scale);
		s_screenH = (int)lround(game.size.height * s_scale);
	}
}

static void StartGameNow();
static void SetAudioCategory(const char *why);	// the audio session, below
static void ResumeAudio(const char *why, bool rebuild);

@implementation MacwinViewController
- (void)loadView
{
	UIView *root = [[UIView alloc] initWithFrame:UIScreen.mainScreen.bounds];
	root.backgroundColor = UIColor.blackColor;
	MacwinView *game = [[MacwinView alloc] initWithFrame:root.bounds];
	[root addSubview:game];
	s_view = game;
	s_root = root;
	self.view = root;
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
// 2026-10-25: an iPad's pointer is locked to the game while it hides its cursor (play), as the PC clips it; free in
// its menus and over the launcher and the trainer (WantPointerLock)
- (BOOL)prefersPointerLocked { return s_pointerLockWanted; }
// a hardware keyboard's text (WM_CHAR, the game's text boxes); its keys come from GCKeyboard (KeyChanged)
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
	bool unhandled = false;
	for (UIPress *press in presses)
	{
		if (!press.key) { unhandled = true; continue; }
		KeyText(press.key);
	}
	if (unhandled) [super pressesBegan:presses withEvent:event];
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
	return s_portrait && !s_landscapeOverGame ? UIInterfaceOrientationMaskPortrait : UIInterfaceOrientationMaskLandscape;
}
- (void)viewDidLayoutSubviews
{
	[super viewDidLayoutSubviews];
	const CGRect b = self.view.bounds;
	const bool upright = b.size.height > b.size.width;
	if (s_portrait)
	{
		if (upright) LayoutPortrait(self.view);	// else the launcher over the waiting game covers it all
	}
	else
	{
		s_view.frame = b;
		s_panel.hidden = YES;
		int w = (int)lround(b.size.width * s_scale), h = (int)lround(b.size.height * s_scale);
		if (w > 0 && h > 0 && (w != s_screenW || h != s_screenH))
		{
			s_screenW = w; s_screenH = h;
			if (s_main) s_pending.push_back(MakeEvent(MW_RESIZE, s_main));
		}
	}
	if (s_startPending && (!s_portrait || upright))
	{
		s_startPending = false;
		dispatch_async(dispatch_get_main_queue(), ^{ StartGameNow(); });	// after this layout pass
	}
}
@end

// Turns the screen (iOS 16 and later; the app's own supported orientations decide which way)
static void RequestOrientation(void)
{
	UIViewController *root = s_window.rootViewController;
	if (@available(iOS 16.0, *))
	{
		[root setNeedsUpdateOfSupportedInterfaceOrientations];
		UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
		    initWithInterfaceOrientations:root.supportedInterfaceOrientations];
		[s_window.windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *error) {
			fprintf(stderr, "[macport] orientation: %s\n", error.localizedDescription.UTF8String);
		}];
	}
	else
		[UIViewController attemptRotationToDeviceOrientation];	// iOS 15 (2026-11-16)
}

// the game, batch 73: whether this session is the vertical mode's Dual Screen style (its HUD sends the panel's values
// then); batch 76: its Full Screen style (the frame is upright, the minimap goes top left)
extern "C" __attribute__((visibility("default"))) bool compat_PortraitMode(void) { return s_portrait && !s_portraitFull; }
extern "C" __attribute__((visibility("default"))) bool compat_PortraitFullscreen(void) { return s_portrait && s_portraitFull; }

// Exit Game in the pause menu (game batch 73, its update thread): the launcher, until Continue (0) or Quit (1). A
// portrait session turns the screen sideways for it meanwhile and upright again after Continue.
extern "C" __attribute__((visibility("default"))) int compat_ReturnToLauncher(void)
{
	if ([NSThread isMainThread]) return 1;	// it would wait on itself
	__block int result = 1;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_main_queue(), ^{
		if (s_portrait)
		{
			s_landscapeOverGame = true;
			RequestOrientation();
		}
		launcher_present_resume(s_window.rootViewController, ^{
			result = 0;
			if (s_portrait)
			{
				s_landscapeOverGame = false;
				RequestOrientation();
			}
			dispatch_semaphore_signal(done);
		}, ^{
			result = 1;
			dispatch_semaphore_signal(done);
		});
	});
	dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
	return result;
}

// ---------------------------------------------------------------- app and scene
// The iOS data is the phone's, its BC textures converted to ETC2/EAC ahead of time (tools/etc_convert.py), which DXMT
// takes as they are only on its path for GPUs that can't sample BC. An M-series iPad can, so DXMT would upload the
// converted blocks as BC: DXMT_FORCE_BC_DECODE puts it on the iPhone's path. Set before the game loads DXMT.
// The launcher's "Original BC Textures" (for unconverted archives) is gone (2026-10-21): players who turned it on
// with the converted data got broken textures. A saved "on" is dropped.
// Whether the GPU samples BC textures itself (M-series iPads); iOS 16.0-16.3 can't say (no iPhone does)
static bool GpuSamplesBCLogged(id<MTLDevice> device)
{
	if (@available(iOS 16.4, *)) return device.supportsBCTextureCompression;
	return false;
}

static void ChooseTexturePath()
{
	static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	bool bc = false;
	if (@available(iOS 16.4, *)) bc = device.supportsBCTextureCompression;	// iOS 16.0-16.3 can't say
	[NSUserDefaults.standardUserDefaults removeObjectForKey:@"nativeBC"];
	if (!bc || getenv("DXMT_FORCE_BC_DECODE")) return;
	setenv("DXMT_FORCE_BC_DECODE", "1", 0);
	fprintf(stderr, "[macport] GPU samples BC: textures as ETC2/EAC (converted archives, the iPhone's path)\n");
}
static void StartGameNow()
{
	if (s_gameStarted) return;
	s_gameStarted = true;
	SetAudioCategory("the launcher's setting");	// Audio > Music From Other Apps, maybe changed there
	fprintf(stderr, "[macport] game screen %dx%d%s\n", s_screenW.load(), s_screenH.load(),
	        s_portraitFull ? " (vertical mode, full screen)" : s_portrait ? " (vertical mode, dual screen)" : "");
	// The vertical mode's strip is about the frame's own size (1170x657 pixels for a 1152x648 frame): MetalFX would
	// enlarge the frame 2x only for Core Animation to shrink it again. The game sets its variable without overwriting.
	// Full Screen draws at 2 pixels a point like landscape, so MetalFX stays as chosen there.
	if (s_portrait && !s_portraitFull && !getenv("DXMT_METALFX_SPATIAL_SWAPCHAIN"))
	{
		setenv("DXMT_METALFX_SPATIAL_SWAPCHAIN", "0", 1);
		fprintf(stderr, "[macport] vertical mode: MetalFX off for this session\n");
	}
	// The screen's pixels: DXMT's MetalFX output stops there (2x of 1406x650 would be 2812x1300 on a 2532x1170 panel,
	// shrunk again by Core Animation; tools/patch_dxmt_iosperf.py)
	const CGSize native = UIScreen.mainScreen.nativeBounds.size;
	char pixels[32];
	snprintf(pixels, sizeof pixels, "%dx%d", (int)lround(native.width), (int)lround(native.height));
	setenv("MACPORT_SCREEN_PIXELS", pixels, 0);
	ChooseTexturePath();
	if (s_onLaunched) s_onLaunched();
}
// The launcher's Play (or the start without it): the vertical mode, if chosen, turns the screen upright first; the
// game starts after that layout (or after 2 s in landscape, should iOS not turn it)
static void StartGame()
{
	launcher_apply_vertical();	// settings.xml: the Aspect Ratio and Resolution this style needs
	// 0 off, 1 Dual Screen (the old switch's on), 2 Full Screen; iPads too (the strip is 16:9 there as well)
	const NSInteger vertical = [NSUserDefaults.standardUserDefaults integerForKey:@"verticalMode"];
	s_portrait = vertical == 1 || vertical == 2;
	s_portraitFull = vertical == 2;
	if (!s_portrait) { StartGameNow(); return; }
	PortraitInset();	// measured while still in landscape
	// the strip is small: the game draws it at the screen's own pixels; Full Screen at 2 a point, as landscape
	s_scale = s_portraitFull ? 2.0 : UIScreen.mainScreen.scale;
	s_startPending = true;
	RequestOrientation();
	[s_root setNeedsLayout];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		if (!s_startPending) return;
		fprintf(stderr, "[macport] vertical mode: the screen didn't turn, starting in landscape\n");
		s_portrait = false;
		s_portraitFull = false;
		s_scale = 2.0;
		s_startPending = false;
		if (@available(iOS 16.0, *))
			[s_window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
		else
			[UIViewController attemptRotationToDeviceOrientation];	// iOS 15
		[s_root setNeedsLayout];
		[s_root layoutIfNeeded];
		StartGameNow();
	});
}

@interface MacwinTicker : NSObject
@end
@implementation MacwinTicker
- (void)tick:(CADisplayLink *)link
{
	s_linkHz = 1.0 / (link.targetTimestamp - link.timestamp);	// the rate the display link runs at now
	UpdateKeyboardMouse();
	if (s_onTick) s_onTick();
}
@end
static MacwinTicker *s_ticker;

@interface MacwinSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

// [macport] 2026-10-19: the app's comings and goings in the log, with the time since start: iOS ends an app in the
// background without a report, and the previous run's summary at the top of the next log quotes the last of these.
extern "C" double compat_Uptime(void);
static void LogAppEvent(const char *what)
{
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	fprintf(stderr, "[macport] app: %s at %.1f s (footprint %llu MB, %zu MB left)\n", what, compat_Uptime(),
	        vm.phys_footprint >> 20, os_proc_available_memory() >> 20);
}

@implementation MacwinSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
	UIWindowScene *ws = (UIWindowScene *)scene;
	s_pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
	self.window = [[UIWindow alloc] initWithWindowScene:ws];
	MacwinViewController *vc = [MacwinViewController new];
	self.window.rootViewController = vc;
	[self.window makeKeyAndVisible];
	s_window = self.window;
	(void)vc.view;	// loads s_root with s_view in it
	s_panel = hudpanel_create(s_root, s_view.layer);	// the vertical mode's (hidden in landscape), under the controls
	s_panel.hidden = YES;
	touchpad_attach(s_root);
	SetUpKeyboardMouse();
	CGSize size = ws.screen.bounds.size;
	if (size.width < size.height) { CGFloat t = size.width; size.width = size.height; size.height = t; }	// landscape
	s_screenW = (int)lround(size.width * s_scale);
	s_screenH = (int)lround(size.height * s_scale);

	s_ticker = [MacwinTicker new];
	s_link = [CADisplayLink displayLinkWithTarget:s_ticker selector:@selector(tick:)];
	s_maxFps = (int)ws.screen.maximumFramesPerSecond;
	s_link.preferredFrameRateRange = LinkRange(s_frameLimit);
	[s_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
	fprintf(stderr, "[macport] display: up to %d Hz\n", s_maxFps);

	// the game starts at once, or when the launcher's Play is pressed (launcher.mm)
	static bool launched = false;
	if (!launched)
	{
		launched = true;
		if (launcher_wanted(options)) launcher_present(vc, ^{ StartGame(); });
		else StartGame();
	}
}
- (void)sceneDidBecomeActive:(UIScene *)scene
{
	LogAppEvent("active");
	s_suspended = false;
	s_active = true;
	if (macport_audio_needs_resume()) ResumeAudio("app active", false);
	s_pending.push_back(MakeEvent(MW_APP_ACTIVE, NULL));
	if (s_main) s_pending.push_back(MakeEvent(MW_ACTIVATE, s_main));
}
- (void)sceneWillResignActive:(UIScene *)scene
{
	LogAppEvent("inactive (a call, the app switcher, Control Center or going to the background)");
	s_active = false;
	if (s_main) s_pending.push_back(MakeEvent(MW_DEACTIVATE, s_main));
	s_pending.push_back(MakeEvent(MW_APP_INACTIVE, NULL));
	if (s_onTick) s_onTick();		// deliver before the app stops running
}
// iOS ends an app that submits GPU work in the background: the game's message pump blocks meanwhile.
- (void)sceneDidEnterBackground:(UIScene *)scene { LogAppEvent("in the background"); s_suspended = true; }
- (void)sceneWillEnterForeground:(UIScene *)scene { LogAppEvent("back in the foreground"); s_suspended = false; }
@end

// ---------------------------------------------------------------- memory log
extern "C" int compat_DetailedLog(void);	// launcher.mm (2026-11-17): the launcher's Detailed Logging row
// iOS ends the app with SIGKILL and no crash report when its footprint reaches the jetsam limit: log the footprint,
// what's left before the limit and Metal's share every 10 s, and every memory warning.
static void LogMemory(const char *why)
{
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	static bool s_capsLogged;
	if (!s_capsLogged)
	{
		s_capsLogged = true;
		fprintf(stderr, "[macport] GPU %s: BC %d, 32-bit float filtering %d, Apple6 %d Apple7 %d Apple8 %d Apple9 %d, argument buffers tier %d\n",
		        device.name.UTF8String, (int)GpuSamplesBCLogged(device), (int)device.supports32BitFloatFiltering,
		        (int)[device supportsFamily:MTLGPUFamilyApple6], (int)[device supportsFamily:MTLGPUFamilyApple7], (int)[device supportsFamily:MTLGPUFamilyApple8],
		        (int)[device supportsFamily:MTLGPUFamilyApple9], (int)device.argumentBuffersSupport + 1);
	}
	// thermal: a hot phone runs its GPU slower, so fps from back-to-back runs aren't comparable; then the battery's
	// temperature and the power numbers of the FPS counter's third line (power_info.mm), where readable
	char power[96];
	macwin_power_text(power, sizeof(power));
	fprintf(stderr, "[macport] memory%s: footprint %llu MB (peak %llu), %zu MB left, Metal %llu MB, thermal %s\n", why,
	        vm.phys_footprint >> 20, vm.ledger_phys_footprint_peak >> 20, os_proc_available_memory() >> 20,
	        (unsigned long long)device.currentAllocatedSize >> 20, power);
	char detail[160];
	macwin_power_detail(detail, sizeof(detail));
	fprintf(stderr, "[macport] power: %s; display link %.0f Hz\n", detail, s_linkHz.load());
	if (!compat_DetailedLog())
		return;	// (2026-11-17: the threads line is the launcher's Detailed Logging's)
	char threads[256];	// 2026-11-14: which thread holds a CPU-bound frame back
	macwin_thread_cpu(threads, sizeof(threads));
	if (threads[0])
		fprintf(stderr, "[macport] threads (CPU since the last line, %% of a core): %s\n", threads);
}

// Where the footprint goes, every 30 s, in one line: dirty + compressed pages of the process's VM regions by kind
// (VirtualAlloc = the game's heaps, malloc, stacks, ...), and the kernel's graphics ledger (Metal / IOSurface memory).
// Walking the regions counts their pages, so it stays at one walk (until 2026-10-26 it also listed VM tags, the largest
// regions and reservations and the game's heaps, from the 4 GB work).
static void LogMemoryBreakdown(void)
{
	enum { kGame, kMalloc, kStack, kGpuMapped, kOther, kCount };
	static const char *const names[kCount] = { "game heaps (VirtualAlloc)", "malloc", "stacks", "GPU mappings", "other" };
	uint64_t bytes[kCount] = {};
	const uint64_t page = vm_kernel_page_size;
	vm_address_t addr = 0;
	natural_t depth = 0;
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
			bytes[k] += (uint64_t)(info.pages_dirtied + info.pages_swapped_out) * page;
		}
		addr += size;
	}
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	char line[512];
	int n = snprintf(line, sizeof(line), "[macport] memory breakdown: internal %llu MB, compressed %llu MB, graphics ledger %lld MB (+%lld compressed)",
	                 vm.internal >> 20, vm.compressed >> 20, vm.ledger_tag_graphics_footprint >> 20,
	                 vm.ledger_tag_graphics_footprint_compressed >> 20);
	for (int k = 0; k < kCount && n < (int)sizeof(line); k++)
		n += snprintf(line + n, sizeof(line) - n, "; %s %llu MB", names[k], bytes[k] >> 20);
	fprintf(stderr, "%s\n", line);
	// MACPORT_MEMLOG=1 (2026-11-12, the 2 GB mode work): the game's heaps by bucket and its GPU resources by kind too
	extern int (*g_compatMemoryReport)(char *buf, int size);
	static const bool s_detail = getenv("MACPORT_MEMLOG") != NULL;
	if (s_detail && g_compatMemoryReport)
	{
		char report[1024];
		if (g_compatMemoryReport(report, sizeof(report)) > 0)
			fprintf(stderr, "[macport] game heaps: %s\n", report);
	}
}

static void *MemoryLogThread(void *)
{
	pthread_setname_np("macport memory log");
	for (unsigned n = 1;; n++)
	{
		sleep(10);
		LogMemory("");
		if (n % 3 == 0 && compat_DetailedLog()) LogMemoryBreakdown();	// (2026-11-17: Detailed Logging's, a walk of every region)
	}
	return NULL;
}

// ---------------------------------------------------------------- keyboard and mouse: the devices (see above)
// HID keyboard usages (GCKeyCode) -> the Mac's virtual key codes (Carbon kVK_*, input_state.cpp's table); 0xFF: none
static uint8_t MacKeyFor(GCKeyCode hid)
{
	static uint8_t table[256];
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		memset(table, 0xFF, sizeof(table));
		static const uint8_t letters[26] = { 0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
		                                     0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06 };	// A..Z
		for (int i = 0; i < 26; i++) table[0x04 + i] = letters[i];
		static const uint8_t digits[10] = { 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D };	// 1..9, 0
		for (int i = 0; i < 10; i++) table[0x1E + i] = digits[i];
		static const uint8_t pairs[][2] = {
			{0x28,0x24}, {0x29,0x35}, {0x2A,0x33}, {0x2B,0x30}, {0x2C,0x31}, {0x2D,0x1B}, {0x2E,0x18}, {0x2F,0x21}, {0x30,0x1E},	// Return Esc Backspace Tab Space - = [ ]
			{0x31,0x2A}, {0x32,0x2A}, {0x33,0x29}, {0x34,0x27}, {0x35,0x32}, {0x36,0x2B}, {0x37,0x2F}, {0x38,0x2C}, {0x39,0x39},	// \ (ISO #) ; ' ` , . / Caps
			{0x3A,0x7A}, {0x3B,0x78}, {0x3C,0x63}, {0x3D,0x76}, {0x3E,0x60}, {0x3F,0x61}, {0x40,0x62}, {0x41,0x64},	// F1..F8
			{0x42,0x65}, {0x43,0x6D}, {0x44,0x67}, {0x45,0x6F},	// F9..F12
			{0x49,0x72}, {0x4A,0x73}, {0x4B,0x74}, {0x4C,0x75}, {0x4D,0x77}, {0x4E,0x79},	// Insert Home PgUp Delete End PgDn
			{0x4F,0x7C}, {0x50,0x7B}, {0x51,0x7D}, {0x52,0x7E},	// arrows: right left down up
			{0x53,0x47}, {0x54,0x4B}, {0x55,0x43}, {0x56,0x4E}, {0x57,0x45}, {0x58,0x4C},	// keypad: NumLock / * - + Enter
			{0x59,0x53}, {0x5A,0x54}, {0x5B,0x55}, {0x5C,0x56}, {0x5D,0x57}, {0x5E,0x58}, {0x5F,0x59}, {0x60,0x5B}, {0x61,0x5C},	// keypad 1..9
			{0x62,0x52}, {0x63,0x41}, {0x67,0x51},	// keypad 0 . =
			{0x64,0x0A}, {0x65,0x6E},	// ISO \ (by the left Shift), Menu
			{0x68,0x69}, {0x69,0x6B}, {0x6A,0x71}, {0x6B,0x6A}, {0x6C,0x40}, {0x6D,0x4F}, {0x6E,0x50}, {0x6F,0x5A},	// F13..F20
			{0x85,0x5F}, {0x87,0x5E}, {0x89,0x5D}, {0x90,0x68}, {0x91,0x66},	// JIS: keypad , _ Yen Kana Eisu
			{0xE0,0x3B}, {0xE1,0x38}, {0xE2,0x3A}, {0xE3,0x37}, {0xE4,0x3E}, {0xE5,0x3C}, {0xE6,0x3D}, {0xE7,0x36},	// Ctrl Shift Alt Cmd, left then right
		};
		for (auto &kv : pairs) table[kv[0]] = kv[1];
	});
	return hid >= 0 && hid < 256 ? table[hid] : 0xFF;
}
static bool IsModifier(uint8_t mac) { return mac >= 0x36 && mac <= 0x3E && mac != 0x39; }	// MW_FLAGS keys (Caps Lock apart)

static bool s_keyboardInUse;
static bool s_keysDown[256];		// HID usages the game was told are down
static bool s_capsOn;
static unsigned s_mouseButtonsDown;	// GCMouse buttons the game was told are down
static double s_scrollAccum;
static std::atomic<bool> s_gameWantsLock{false};	// the Win32 layer's cursor lock (macwin_cursor_lock, any thread)

// the launcher, the trainer, an alert or a share sheet over the game
static bool UIKitInFront()
{
	return padfocus_holds_pad() || s_window.rootViewController.presentedViewController != nil || !s_gameStarted;
}
static bool PointerLocked()
{
	if (@available(iOS 14.0, *)) return s_window.windowScene.pointerLockState.locked;
	return false;
}
// the game has the mouse: locked by iPadOS, or played as if locked while iPadOS refuses (s_softLock)
static bool PointerCaptured() { return PointerLocked() || s_softLock; }
static void KeyboardMouseUsed()
{
	if (s_keyboardInUse) return;
	s_keyboardInUse = true;
	touchpad_set_keyboard_in_use(true);
	fprintf(stderr, "[macport] keyboard / mouse in use: touch controls hidden\n");
}
static void TouchUsed()
{
	if (!s_keyboardInUse) return;
	s_keyboardInUse = false;
	touchpad_set_keyboard_in_use(false);
	fprintf(stderr, "[macport] touch in use: touch controls back\n");
}

// the first responder (a text field of the trainer's), by the usual nil-targeted action
static __weak UIResponder *s_firstResponder;
@interface UIResponder (MacwinFirstResponder)
- (void)macwin_noteFirstResponder:(id)sender;
@end
@implementation UIResponder (MacwinFirstResponder)
- (void)macwin_noteFirstResponder:(id)sender { s_firstResponder = self; }
@end
static bool TextFieldFocused()
{
	s_firstResponder = nil;
	[UIApplication.sharedApplication sendAction:@selector(macwin_noteFirstResponder:) to:nil from:nil forEvent:nil];
	return [s_firstResponder conformsToProtocol:@protocol(UIKeyInput)];
}

// a key over the launcher or the trainer: their focus ring, as a controller's d-pad, A and B
static void PadKey(GCKeyCode hid)
{
	if (TextFieldFocused()) return;	// typing in the trainer's search
	switch (hid)
	{
	case 0x52: MPPadInject(MPPadUp); break;
	case 0x51: MPPadInject(MPPadDown); break;
	case 0x50: MPPadInject(MPPadLeft); break;
	case 0x4F: MPPadInject(MPPadRight); break;
	case 0x28: case 0x58: case 0x2C: MPPadInject(MPPadA); break;	// Return, keypad Enter, Space
	case 0x29: case 0x2A: MPPadInject(MPPadB); break;					// Escape, Backspace
	}
}

static void SendKey(uint8_t mac, bool down)
{
	macwin_event e = MakeEvent(MW_KEYDOWN, s_main);
	e.keyCode = mac;
	if (mac == 0x39)	// Caps Lock: the state it toggles to, as AppKit's flags say it
	{
		if (!down) return;
		s_capsOn = !s_capsOn;
		e.type = MW_FLAGS;
		e.down = s_capsOn;
	}
	else if (IsModifier(mac))
	{
		e.type = MW_FLAGS;
		e.down = down;
	}
	else e.type = down ? MW_KEYDOWN : MW_KEYUP;
	s_pending.push_back(e);
}

static void KeyChanged(GCKeyCode hid, bool pressed)
{
	const uint8_t mac = MacKeyFor(hid);
	if (hid < 0 || hid >= 256) return;
	if (UIKitInFront())
	{
		if (pressed) PadKey(hid);
		else if (s_keysDown[hid] && mac != 0xFF) { s_keysDown[hid] = false; SendKey(mac, false); }	// held into the launcher
		return;
	}
	if (mac == 0xFF || pressed == s_keysDown[hid]) return;
	KeyboardMouseUsed();
	s_keysDown[hid] = pressed;
	SendKey(mac, pressed);
}
static void ReleaseKeys()
{
	for (int hid = 0; hid < 256; hid++)
		if (s_keysDown[hid]) { s_keysDown[hid] = false; SendKey(MacKeyFor(hid), false); }
}

// a press's text, for the game's text boxes (WM_CHAR); Cmd shortcuts are the system's
static void KeyText(UIKey *key)
{
	if (UIKitInFront() || (key.modifierFlags & UIKeyModifierCommand)) return;
	NSString *chars = key.characters;
	for (NSUInteger i = 0; i < chars.length; i++)
	{
		unichar c = [chars characterAtIndex:i];
		if (c >= 0xF700 && c <= 0xF8FF) continue;	// function keys' private use codes
		if (c == 0x7F) c = 0x08;					// Backspace as Windows sends it
		if (c == 0x0A) c = 0x0D;
		macwin_event e = MakeEvent(MW_CHAR, s_main);
		e.ch = c;
		const uint8_t mac = MacKeyFor(key.keyCode);
		e.keyCode = mac == 0xFF ? 0 : mac;
		s_pending.push_back(e);
	}
}

// The mouse while the pointer is locked: raw motion, as Windows' raw input, moving a cursor of our own (clamped to
// the screen) for anything reading GetCursorPos meanwhile. Unlocked, UIKit's pointer drives the game (MacwinView).
static void MouseMoved(float dx, float dy)
{
	if (!PointerCaptured() || UIKitInFront()) return;	// 2026-11-05: soft-locked too
	KeyboardMouseUsed();
	macwin_event e = MakeEvent(MW_MOUSEMOVE, s_main);
	e.dx = dx;
	e.dy = -dy;	// GameController's y is up
	s_touchX = std::min(std::max(s_touchX + (int)lround(e.dx), 0), s_screenW - 1);
	s_touchY = std::min(std::max(s_touchY + (int)lround(e.dy), 0), s_screenH - 1);
	e.x = s_touchX; e.y = s_touchY;
	s_pending.push_back(e);
}
static void MouseButton(int index, bool pressed)
{
	const unsigned bit = 1u << index;
	if (pressed && (!PointerCaptured() || UIKitInFront())) return;	// unlocked: the click is a touch on the view
	if (!pressed && !(s_mouseButtonsDown & bit)) return;
	if (pressed) { s_mouseButtonsDown |= bit; KeyboardMouseUsed(); }
	else s_mouseButtonsDown &= ~bit;
	macwin_event e = MakeEvent(pressed ? MW_MOUSEDOWN : MW_MOUSEUP, s_main);
	e.button = index;
	e.x = s_touchX; e.y = s_touchY;
	s_pending.push_back(e);
}
// the wheel (as SDL reads it: the first axis is the vertical one, negative going up; 1 a notch)
static void MouseScroll(float x, float y)
{
	(void)y;
	if (UIKitInFront()) { s_scrollAccum = 0; return; }
	s_scrollAccum += -x;
	const int notches = (int)s_scrollAccum;
	if (!notches) return;
	s_scrollAccum -= notches;
	KeyboardMouseUsed();
	macwin_event e = MakeEvent(MW_WHEEL, s_main);
	e.wheel = notches * 120;
	e.x = s_touchX; e.y = s_touchY;
	s_pending.push_back(e);
}

static void WatchMouse(GCMouse *mouse) API_AVAILABLE(ios(14.0))
{
	GCMouseInput *in = mouse.mouseInput;
	in.mouseMovedHandler = ^(GCMouseInput *, float dx, float dy) { MouseMoved(dx, dy); };
	in.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *, float, BOOL pressed) { MouseButton(0, pressed); };
	in.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *, float, BOOL pressed) { MouseButton(1, pressed); };
	in.middleButton.pressedChangedHandler = ^(GCControllerButtonInput *, float, BOOL pressed) { MouseButton(2, pressed); };
	for (NSUInteger i = 0; i < in.auxiliaryButtons.count && i < 2; i++)
	{
		const int index = 3 + (int)i;	// the side buttons: X1, X2
		in.auxiliaryButtons[i].pressedChangedHandler = ^(GCControllerButtonInput *, float, BOOL pressed) { MouseButton(index, pressed); };
	}
	in.scroll.valueChangedHandler = ^(GCControllerDirectionPad *, float x, float y) { MouseScroll(x, y); };
}
static void WatchKeyboard(GCKeyboard *keyboard) API_AVAILABLE(ios(14.0))
{
	keyboard.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *, GCControllerButtonInput *, GCKeyCode code, BOOL pressed) {
		KeyChanged(code, pressed);
	};
}
static void SetUpKeyboardMouse()
{
	if (@available(iOS 14.0, *))
	{
		NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
		[nc addObserverForName:GCKeyboardDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
			fprintf(stderr, "[macport] keyboard connected\n");
			WatchKeyboard(note.object);
		}];
		[nc addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
			fprintf(stderr, "[macport] keyboard disconnected\n");
			ReleaseKeys();
		}];
		[nc addObserverForName:GCMouseDidConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
			GCMouse *m = note.object;
			fprintf(stderr, "[macport] mouse connected: %s\n", m.vendorName.UTF8String ?: "?");
			WatchMouse(m);
		}];
		[nc addObserverForName:GCMouseDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
			fprintf(stderr, "[macport] mouse disconnected (%lu left)\n", (unsigned long)GCMouse.mice.count);
			for (int i = 0; i < 5; i++) MouseButton(i, false);
		}];
		if (GCKeyboard.coalescedKeyboard) WatchKeyboard(GCKeyboard.coalescedKeyboard);
		for (GCMouse *m in GCMouse.mice) WatchMouse(m);
		fprintf(stderr, "[macport] keyboard %s, %lu mice\n", GCKeyboard.coalescedKeyboard ? "connected" : "none", (unsigned long)GCMouse.mice.count);
	}
}
// Every display frame: the pointer locked while the game hides its cursor (play) with a mouse there, and the game's
// view the first responder (its presses' text) while a keyboard is there and nothing of UIKit's is in front
static void UpdateKeyboardMouse()
{
	if (@available(iOS 14.0, *))
	{
		const bool front = UIKitInFront();
		const bool want = s_gameWantsLock && !front && s_active && (GCMouse.current != nil || GCMouse.mice.count > 0);
		UIViewController *root = s_window.rootViewController;
		static double s_wantSince, s_askedAt;
		static int s_lockSeen = -1;
		const double now = CACurrentMediaTime();
		if (want != s_pointerLockWanted)
		{
			s_pointerLockWanted = want;
			s_wantSince = s_askedAt = now;
			[root setNeedsUpdateOfPrefersPointerLocked];
			fprintf(stderr, "[macport] pointer %s\n", want ? "locked to the game (it hides its cursor)" : "free");
		}
		// 2026-11-05: what iPadOS made of it, and if it refused, asked again each second and played as if locked meanwhile
		const bool locked = PointerLocked();
		if ((int)locked != s_lockSeen)
		{
			s_lockSeen = locked;
			const CGSize w = s_window.bounds.size, sc = UIScreen.mainScreen.bounds.size;
			fprintf(stderr, "[macport] pointer lock %s by iPadOS (window %.0fx%.0f of a %.0fx%.0f screen, %lu mice)\n", locked ? "given" : "not held",
			        w.width, w.height, sc.width, sc.height, (unsigned long)GCMouse.mice.count);
		}
		if (want && !locked && now - s_askedAt > 1.0)
		{
			s_askedAt = now;
			[root setNeedsUpdateOfPrefersPointerLocked];
		}
		const bool soft = want && !locked && now - s_wantSince > 0.5;
		if (soft != s_softLock)
		{
			s_softLock = soft;
			[s_pointerInteraction invalidate];	// the pointer hidden over the game, or shown again
			fprintf(stderr, "[macport] pointer: %s\n", soft ? "iPadOS didn't lock it: the game takes the mouse's own motion, the pointer hidden over it"
			                                              : "back to iPadOS's lock or the free pointer");
		}
		// 2026-11-07 (the user: "the mouse is better on ipad now but it doesnt support infinite mouse movement (the edges
		// open up the bottom dock and stuff) - it doesnt act as true fullscreen"): iPadOS locks the pointer only to an app
		// that has the screen to itself, and since iPadOS 26 an app can't ask for that (UIRequiresFullScreen is deprecated;
		// no API makes a window full screen). In Windowed Apps or Stage Manager the game is a window: the soft lock hides the
		// pointer and turns the camera, but the pointer itself still moves, and iPadOS shows its Dock, menu bar and windows
		// at the screen's edges. Refused for 3 s of play: a line in the game's feed says how to go full screen (once, then
		// again after 10 minutes if it's still refused).
		static double s_fullScreenHintAt = -1e9;
		if (want && !locked && s_gameStarted && now - s_wantSince > 3.0 && now - s_fullScreenHintAt > 600.0)
		{
			s_fullScreenHintAt = now;
			const CGSize w = s_window.bounds.size, sc = (s_window.windowScene.screen ?: UIScreen.mainScreen).bounds.size;
			const bool windowed = w.width + 1 < sc.width || w.height + 1 < sc.height;
			compat_TrainerQueueCommand(!s_pad ? "online notice An iPhone can't keep a mouse's cursor inside a game: it stays on screen and stops at the edges. An iPad in full screen keeps it in" :	// 2026-11-09
				windowed ?
				"online notice The mouse stays in the game only in full screen: click the window's green button (top left), or Settings › Multitasking & Gestures › Full Screen Apps" :
				"online notice iPadOS didn't lock the mouse to the game: Settings › Multitasking & Gestures › Full Screen Apps keeps it in the game");
			fprintf(stderr, "[macport] pointer: iPadOS keeps it free (%s, window %.0fx%.0f of a %.0fx%.0f screen): the player was told how to go full screen\n",
			        windowed ? "a window" : "the screen's size", w.width, w.height, sc.width, sc.height);
		}
		if (front && s_mouseButtonsDown) for (int i = 0; i < 5; i++) MouseButton(i, false);
		if (!front && GCKeyboard.coalescedKeyboard && !root.isFirstResponder && !TextFieldFocused()) [root becomeFirstResponder];
	}
}

// ---------------------------------------------------------------- the audio session
// Playback: the game is heard whenever the volume is up, like a video; the Ring/Silent switch doesn't mute it
// (SoloAmbient did). 2026-10-25 (the user: the game froze on a timer or a call, and with Spotify): mixable unless the
// launcher's Audio > Music From Other Apps says Stop It (otherAppsAudio 1), so Spotify and the like play along and
// don't interrupt the game. An interruption (a call, the Clock app's timer or alarm, Siri) still stops the output
// unit: it starts again when the interruption ends, when the app is active again, or from the watch below (iOS
// doesn't always send the end). The game mixes on its own clock meanwhile (game batch 86), so it never waits on it.
// 2026-11-01: with voice chat's microphone on (launcher › Settings › GTA Online; voice_audio.mm), PlayAndRecord: the
// sound stays on the speaker or A2DP headphones (not the earpiece, not call-quality Bluetooth), the microphone the
// device's own.
static bool s_mixAudio = true, s_recordAudio = false;
extern "C" int compat_VoiceMicOn(void);
static void SetAudioCategory(const char *why)
{
	const bool mix = [NSUserDefaults.standardUserDefaults integerForKey:@"otherAppsAudio"] == 0;
	const bool record = compat_VoiceMicOn() != 0;
	AVAudioSession *session = AVAudioSession.sharedInstance;
	NSError *error = nil;
	const AVAudioSessionCategoryOptions options = (mix ? AVAudioSessionCategoryOptionMixWithOthers : 0) |
		(record ? AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetoothA2DP : 0);
	if (![session setCategory:record ? AVAudioSessionCategoryPlayAndRecord : AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault
	                  options:options error:&error])
		fprintf(stderr, "[macport] audio session: category not set (%s)\n", error.localizedDescription.UTF8String);
	else if (mix != s_mixAudio || record != s_recordAudio || !why[0])
		fprintf(stderr, "[macport] audio session: %s%s%s%s\n", mix ? "mixes with other apps' audio" : "stops other apps' audio",
		        record ? ", the microphone on for voice chat" : "", why[0] ? ", " : "", why);
	s_mixAudio = mix;
	s_recordAudio = record;
}
// the launcher's Voice Chat Microphone switched (2026-11-01)
extern "C" __attribute__((visibility("default"))) void compat_AudioCategoryRefresh(void) { SetAudioCategory("voice chat's microphone"); }
static void ResumeAudio(const char *why, bool rebuild)
{
	static int s_failures;
	NSError *error = nil;
	if (![AVAudioSession.sharedInstance setActive:YES error:&error])
	{
		if (s_failures++ % 30 == 0)	// a call still going on: once, then every 30th try
			fprintf(stderr, "[macport] audio session: not active yet (%s: %s)\n", why, error.localizedDescription.UTF8String);
		return;
	}
	s_failures = 0;
	macport_audio_resume(rebuild, why);
}
static void SetUpAudioSession(void)
{
	AVAudioSession *session = AVAudioSession.sharedInstance;
	SetAudioCategory("");
	[session setPreferredSampleRate:48000 error:nil];
	[session setActive:YES error:nil];
	NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
	[nc addObserverForName:AVAudioSessionInterruptionNotification object:session queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
		const NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
		if (type == AVAudioSessionInterruptionTypeBegan)
		{
			NSNumber *reason = nil;
			if (@available(iOS 14.5, *)) reason = note.userInfo[AVAudioSessionInterruptionReasonKey];
			fprintf(stderr, "[macport] audio session: interrupted (a call, a timer or an alarm, Siri, another app; reason %d) at %.1f s\n",
			        reason ? reason.intValue : -1, compat_Uptime());
		}
		else
		{
			fprintf(stderr, "[macport] audio session: interruption ended at %.1f s\n", compat_Uptime());
			ResumeAudio("interruption ended", false);
		}
	}];
	[nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:session queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
		fprintf(stderr, "[macport] audio session: the media server was reset\n");
		SetAudioCategory("again after the reset");
		[AVAudioSession.sharedInstance setPreferredSampleRate:48000 error:nil];
		ResumeAudio("media server reset", true);
	}];
	[nc addObserverForName:AVAudioSessionRouteChangeNotification object:session queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
		AVAudioSessionRouteDescription *route = AVAudioSession.sharedInstance.currentRoute;
		fprintf(stderr, "[macport] audio session: route now %s (reason %d)\n",
		        route.outputs.firstObject.portName.UTF8String ?: "none", [note.userInfo[AVAudioSessionRouteChangeReasonKey] intValue]);
	}];
	// the watch: once a second while the app is active, an output unit that stopped (or runs without callbacks)
	// goes again
	[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *) {
		if (s_active && !s_suspended && macport_audio_needs_resume()) ResumeAudio("watch", false);
	}];
}

@interface MacwinAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation MacwinAppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options
{
	SetUpAudioSession();
	app.idleTimerDisabled = YES;	// no screen lock while playing with a controller
	pthread_t t;
	if (pthread_create(&t, NULL, MemoryLogThread, NULL) == 0) pthread_detach(t);
	return YES;
}
- (void)applicationDidReceiveMemoryWarning:(UIApplication *)app { LogMemory(" warning"); }
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session
                              options:(UISceneConnectionOptions *)options
{
	UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:session.role];
	c.delegateClass = [MacwinSceneDelegate class];
	return c;
}
@end

extern "C" {

void macwin_run_app(void (*onLaunched)(void), void (*onTick)(void))
{
	s_onLaunched = onLaunched;
	s_onTick = onTick;
	static char arg0[] = "GTA5";
	static char *argv[] = { arg0, NULL };
	@autoreleasepool { UIApplicationMain(1, argv, nil, NSStringFromClass([MacwinAppDelegate class])); }
	abort();	// UIApplicationMain doesn't return
}

bool macwin_app_suspended(void) { return s_suspended; }

static UILabel *s_status;
void macwin_set_status(const char *utf8)
{
	NSString *text = utf8 && *utf8 ? [NSString stringWithUTF8String:utf8] : nil;
	OnMainAsync(^{
		if (!s_status && text && s_view)
		{
			s_status = [[UILabel alloc] initWithFrame:CGRectInset(s_view.bounds, 40, 40)];
			s_status.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
			s_status.textAlignment = NSTextAlignmentCenter;
			s_status.textColor = UIColor.whiteColor;
			s_status.numberOfLines = 0;
			s_status.font = [UIFont systemFontOfSize:17];
			[s_view addSubview:s_status];
		}
		s_status.text = text;
		s_status.hidden = text == nil;
	});
}

// The boot logo (bootlogo.mm, 2026-11-05) over all of the root view (the game, the vertical mode's panel, the touch
// controls), as the game thread starts: after the data checks, whose texts (above) it would cover
void macwin_boot_logo(void)
{
	OnMain(^{ bootlogo_show((__bridge void *)s_root); });
}

// The FPS counter (2026-10-18 layout): a small rounded panel in the top-right corner,
//   60 FPS  16.7 ms                  the game's line (device_d3d11.cpp: fps, average frame time; not its slowest frame)
//   RAM 1.83 GB  free 2.10 GB        footprint, and what's left before iOS ends the app
//   ● 35.2 °C  4.2 W                 thermal state as the dot's colour (named unless nominal), battery temperature, power
static UIView *s_overlay;
static UILabel *s_overlayText;
static UIColor *ThermalColor(int state)
{
	switch (state)
	{
	case 1: return [UIColor colorWithRed:1.0 green:0.85 blue:0.3 alpha:1];
	case 2: return [UIColor colorWithRed:1.0 green:0.55 blue:0.2 alpha:1];
	case 3: return [UIColor colorWithRed:1.0 green:0.3 blue:0.25 alpha:1];
	default: return [UIColor colorWithRed:0.35 green:0.85 blue:0.45 alpha:1];
	}
}
static NSAttributedString *OverlayText(const char *game)
{
	UIFont *big = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightBold];
	UIFont *small = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
	UIColor *dim = [UIColor colorWithWhite:1 alpha:0.7];
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	void (^add)(NSString *, UIFont *, UIColor *) = ^(NSString *s, UIFont *f, UIColor *c) {
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:s attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: c}]];
	};
	float fps, ms, worst;
	if (sscanf(game, "%f fps %f ms max %f", &fps, &ms, &worst) == 3)
	{
		add([NSString stringWithFormat:@"%.0f FPS", fps], big, UIColor.whiteColor);
		add([NSString stringWithFormat:@"  %.1f ms", ms], small, dim);
		// 2026-11-18: the game's automatic frame limit holds a lower one while the device runs hot ("... hot: 40",
		// device_d3d11.cpp / game.cpp MacportAutoFrameLimit): said in the "serious" colour
		const char *hot = strstr(game, "hot:");
		if (hot && atoi(hot + 4) > 0)
			add([NSString stringWithFormat:@"  hot: %d", atoi(hot + 4)], small, ThermalColor(2));
	}
	else
		add(@(game), small, UIColor.whiteColor);
	task_vm_info_data_t vm = {};
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
	add([NSString stringWithFormat:@"\nRAM %.2f GB  free %.2f GB", vm.phys_footprint / 1073741824.0, os_proc_available_memory() / 1073741824.0],
	    small, dim);
	const macwin_power p = macwin_power_sample();
	add(@"\n● ", small, ThermalColor(p.thermal));
	NSMutableString *power = [NSMutableString string];
	if (p.thermal > 0) [power appendFormat:@"%@  ", @(macwin_thermal_name(p.thermal)).capitalizedString];
	if (!isnan(p.temp_c)) [power appendFormat:@"%.1f °C  ", p.temp_c];
	if (!isnan(p.total_w)) [power appendFormat:@"%.1f W", p.total_w];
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
		if (!s_overlay && text && s_view)
		{
			s_overlay = [[UIView alloc] initWithFrame:CGRectZero];
			s_overlay.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
			s_overlay.layer.cornerRadius = 8;
			s_overlay.userInteractionEnabled = NO;
			s_overlay.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
			s_overlayText = [[UILabel alloc] initWithFrame:CGRectZero];
			s_overlayText.numberOfLines = 0;
			[s_overlay addSubview:s_overlayText];
			[s_view addSubview:s_overlay];
		}
		if (!s_overlay) return;
		s_overlay.hidden = text == nil;
		if (!text) return;
		s_overlayText.attributedText = text;
		[s_overlayText sizeToFit];
		const CGSize sz = s_overlayText.bounds.size;
		const CGFloat padX = 8, padY = 5;
		s_overlayText.frame = CGRectMake(padX, padY, sz.width, sz.height);
		const UIEdgeInsets safe = s_view.safeAreaInsets;
		const CGFloat w = sz.width + 2 * padX, h = sz.height + 2 * padY;
		s_overlay.frame = CGRectMake(s_view.bounds.size.width - safe.right - w - 6, safe.top + 6, w, h);
	});
}

// ---------------------------------------------------------------- who is talking (2026-11-13, game batch 154)
// The Chinese players' list: "an indicator showing who is currently speaking in the match, for example a small
// voice/microphone icon in the top-right corner together with the player's name". voice_audio.mm's list (the game's
// NetworkVoice.cpp), a microphone and a name a line, right-aligned at the top right: below the FPS counter when it's up,
// and below the game's own corner (money, wanted stars, the weapon and its ammo). The player's own microphone is yellow
// (it sends), the others' green. Names in any script (UIKit draws them, not the game's fonts).
static UIView *s_talkersView;
static UILabel *s_talkersText;
static NSString *TalkerString(const char *utf8, size_t length)	// a name as the game holds it: UTF-8, else Latin-1
{
	NSString *s = [[NSString alloc] initWithBytes:utf8 length:length encoding:NSUTF8StringEncoding];
	return s ?: [[NSString alloc] initWithBytes:utf8 length:length encoding:NSISOLatin1StringEncoding];
}
static NSAttributedString *TalkersText(const std::string &list)
{
	UIFont *font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
	shadow.shadowOffset = CGSizeMake(0, 1);
	shadow.shadowBlurRadius = 2;
	NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor, NSShadowAttributeName: shadow };
	UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightBold];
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
		UIColor *tint = self ? [UIColor colorWithRed:1.0 green:0.82 blue:0.25 alpha:1] : [UIColor colorWithRed:0.4 green:0.9 blue:0.5 alpha:1];
		UIImage *mic = [[UIImage systemImageNamed:@"mic.fill" withConfiguration:cfg] imageWithTintColor:tint renderingMode:UIImageRenderingModeAlwaysOriginal];
		if (lines++) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:attrs]];
		if (mic)
		{
			NSTextAttachment *a = [NSTextAttachment textAttachmentWithImage:mic];
			a.bounds = CGRectMake(0, font.descender + 1, mic.size.width, mic.size.height);
			[out appendAttributedString:[NSAttributedString attributedStringWithAttachment:a]];
		}
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:TalkerString(list.data() + from, end - from)] attributes:attrs]];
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
static void PlaceTalkers()	// main thread
{
	if (!s_talkersView || s_talkersView.hidden || !s_view) return;
	const CGSize fit = [s_talkersText sizeThatFits:CGSizeMake(220, CGFLOAT_MAX)];
	const CGFloat padX = 8, padY = 5, w = MIN(fit.width, 220) + 2 * padX, h = fit.height + 2 * padY;
	s_talkersText.frame = CGRectMake(padX, padY, w - 2 * padX, fit.height);
	const UIEdgeInsets safe = s_view.safeAreaInsets;
	const CGSize size = s_view.bounds.size;
	CGFloat top = safe.top + MAX(64.0, (size.height - safe.top - safe.bottom) * 0.22);
	if (s_overlay && !s_overlay.hidden) top = MAX(top, CGRectGetMaxY(s_overlay.frame) + 8);
	s_talkersView.frame = CGRectMake(size.width - safe.right - w - 10, top, w, h);
}
void macwin_set_talkers(const char *utf8)
{
	const std::string list = utf8 ? utf8 : "";
	OnMainAsync(^{
		NSAttributedString *text = TalkersText(list);
		if (!s_talkersView && text && s_view)
		{
			s_talkersView = [[UIView alloc] initWithFrame:CGRectZero];
			s_talkersView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
			s_talkersView.layer.cornerRadius = 8;
			s_talkersView.userInteractionEnabled = NO;
			s_talkersView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
			s_talkersText = [[UILabel alloc] initWithFrame:CGRectZero];
			s_talkersText.numberOfLines = 0;
			[s_talkersView addSubview:s_talkersText];
		}
		if (!s_talkersView) return;
		if (s_view && s_talkersView.superview != s_view) [s_view addSubview:s_talkersView];
		s_talkersView.hidden = text == nil;
		if (!text) return;
		s_talkersText.attributedText = text;
		[s_talkersView.superview bringSubviewToFront:s_talkersView];
		PlaceTalkers();
	});
}

// The game's frame limit (batch 49): the display link (which pumps the game's messages) keeps the panel at a rate the
// limit divides (120 Hz for 24 or 30 fps), so a paced frame shows for the same number of refreshes every time.
// With a limit the link asks for the screen's top rate (120 Hz) with the limit as its floor. Asking for the limit
// itself (24 Hz) let iOS run the panel at 24 Hz and, it seems, judge the app's CPU needs by it: the performance cores
// fell to ~0.05 W and the game to 18.6 fps with most frames over 50 ms; at 120 Hz it held 24.0 fps (2026-10-13).
// 0 = no limit: the top rate as well, half of it the floor (2026-10-21). The system's default range kept a ProMotion
// panel, and so the game's presents, at 60 Hz: Off was a 60 FPS cap.
// MACPORT_LINK_HZ=<hz> in the environment asks for that rate instead, to compare.
static CAFrameRateRange LinkRange(int fps)
{
	static const int s_override = getenv("MACPORT_LINK_HZ") ? atoi(getenv("MACPORT_LINK_HZ")) : 0;
	const int top = s_override > 0 ? s_override : s_maxFps;
	if (top <= 0) return CAFrameRateRangeDefault;
	const int floor = fps > 0 ? (fps < top ? fps : top) : (top >= 60 ? top / 2 : top);
	return CAFrameRateRangeMake(floor, top, top);
}
int macwin_set_frame_rate_limit(int fps)
{
	OnMainAsync(^{
		s_frameLimit = fps > 0 ? fps : 0;
		if (s_link)
			s_link.preferredFrameRateRange = LinkRange(s_frameLimit);
	});
	return s_maxFps;
}
// The screen's top rate, for the game's Frame Limiter row (batch 71: its steps above it are passed over; presents can't
// come faster than the screen takes them)
extern "C" __attribute__((visibility("default"))) int compat_DisplayMaxFps(void) { return s_maxFps; }

void macwin_init(void) {}
bool macwin_is_main_thread(void) { return [NSThread isMainThread]; }
double macwin_pixel_scale(void) { return s_scale; }

int macwin_poll(macwin_event *out, int max, double timeout)
{
	(void)timeout;		// UIKit delivers events to the views; the display link calls in every frame
	if (![NSThread isMainThread]) return 0;
	int n = (int)s_pending.size() < max ? (int)s_pending.size() : max;
	for (int i = 0; i < n; i++) out[i] = s_pending[i];
	s_pending.erase(s_pending.begin(), s_pending.begin() + n);
	return n;
}

void macwin_wake(void) {}
void macwin_quit_requested_reset(void) {}

// ---------------------------------------------------------------- windows: all share the one fullscreen view
macwin_window *macwin_create(int, int, int, int, unsigned style, const char *, void *userdata)
{
	macwin_window *w = (macwin_window *)calloc(1, sizeof(macwin_window));
	w->userdata = userdata;
	w->style = style;
	OnMain(^{ if (!s_main) s_main = w; });
	return w;
}

void macwin_destroy(macwin_window *w)
{
	if (!w) return;
	OnMain(^{
		if (s_main == w) s_main = NULL;
		for (auto &e : s_pending) if (e.window == w) { e.window = NULL; e.userdata = NULL; }
	});
	free(w);
}

void macwin_show(macwin_window *, int) {}
void macwin_set_title(macwin_window *, const char *) {}
void macwin_set_style(macwin_window *w, unsigned style) { if (w) w->style = style; }
void macwin_set_client_rect(macwin_window *, int, int, int, int) {}
void macwin_get_client_rect(macwin_window *, int *x, int *y, int *cw, int *ch)
{
	if (x) *x = 0;
	if (y) *y = 0;
	if (cw) *cw = s_screenW;
	if (ch) *ch = s_screenH;
}
int macwin_title_height(void) { return 0; }
void macwin_activate(macwin_window *) {}
bool macwin_is_key(macwin_window *w) { return w && w == s_main && s_active; }
bool macwin_is_minimized(macwin_window *) { return s_suspended; }
void *macwin_metal_layer(macwin_window *) { return s_view ? (__bridge void *)s_view.layer : NULL; }
void *macwin_view(macwin_window *) { return (__bridge void *)s_view; }

// ---------------------------------------------------------------- cursor: a phone's finger, an iPad's pointer
// The Win32 layer's lock (the game clips and hides its cursor: play) locks an iPad's pointer to the game while a mouse
// is there (UpdateKeyboardMouse); the position is the last touch's, hover's or the locked mouse's own cursor
void macwin_cursor_show(bool) {}
void macwin_cursor_lock(bool lock) { s_gameWantsLock = lock; }
void macwin_cursor_warp(int x, int y) { s_touchX = x; s_touchY = y; }
void macwin_cursor_pos(int *x, int *y) { *x = s_touchX; *y = s_touchY; }

// The touch controls' pointer (touchpad.mm, game batch 71: the in-game browser, where the overlay keeps the touches so a
// drag can scroll instead of clicking): the event a touch on the game's view would make, at the point it chose
void macwin_touch_mouse(int type, double x, double y, double dx, double dy)
{
	macwin_event e = MakeEvent(type, s_main);
	e.x = (int)lround(x * s_scale);
	e.y = (int)lround(y * s_scale);
	e.dx = dx * s_scale;
	e.dy = dy * s_scale;
	e.button = 0;
	e.absolute = true;	// the game hides and clips the cursor in the world: without this it stays where that began
	s_touchX = e.x; s_touchY = e.y;
	s_pending.push_back(e);
}

// ---------------------------------------------------------------- screens
int macwin_screen_count(void) { return 1; }

bool macwin_screen_info(int index, int *x, int *y, int *w, int *h, int *wx, int *wy, int *ww, int *wh, int *hz, char *name, int nameSize)
{
	if (index != 0) return false;
	if (x) *x = 0;
	if (y) *y = 0;
	if (w) *w = s_screenW;
	if (h) *h = s_screenH;
	if (wx) *wx = 0;
	if (wy) *wy = 0;
	if (ww) *ww = s_screenW;
	if (wh) *wh = s_screenH;
	if (hz) *hz = 60;		// ProMotion screens go to 120; the game paces for 60
	if (name && nameSize > 0) strlcpy(name, s_pad ? "iPad" : "iPhone", (size_t)nameSize);
	return true;
}
// 2026-11-07: the panel's pixels for the Resolution list's sizes past the screen's own (user32_window.cpp ModesFor): the
// game's threads read what StartGameNow put in MACPORT_SCREEN_PIXELS on the main thread; the launcher (main thread) asks
// UIScreen itself. An iPad or a 2x iPhone has none past its own (the game draws at 2 pixels a point already).
bool macwin_screen_pixels(int *w, int *h)
{
	int a = 0, b = 0;
	const char *e = getenv("MACPORT_SCREEN_PIXELS");
	if (!(e && sscanf(e, "%dx%d", &a, &b) == 2) && NSThread.isMainThread)
	{
		const CGSize native = UIScreen.mainScreen.nativeBounds.size;
		a = (int)lround(native.width);
		b = (int)lround(native.height);
	}
	if (a <= 0 || b <= 0) return false;
	*w = MAX(a, b);
	*h = MIN(a, b);
	return true;
}

// ---------------------------------------------------------------- dialogs, clipboard, URLs
int macwin_message_box(const char *text, const char *caption, int buttons, int icon)
{
	(void)icon;
	NSString *t = [NSString stringWithUTF8String:text ? text : ""];
	NSString *c = [NSString stringWithUTF8String:caption ? caption : ""];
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
	fprintf(stderr, "[MessageBox] %s: %s\n", caption ? caption : "", text ? text : "");
	__block int result = 0;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	const bool mainThread = [NSThread isMainThread];
	OnMainAsync(^{
		UIViewController *root = s_window.rootViewController;
		if (!root) { dispatch_semaphore_signal(done); return; }
		UIAlertController *a = [UIAlertController alertControllerWithTitle:c.length ? c : @"Grand Theft Auto V" message:t
		                                                    preferredStyle:UIAlertControllerStyleAlert];
		for (NSUInteger i = 0; i < labels.count; i++)
			[a addAction:[UIAlertAction actionWithTitle:labels[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
				result = (int)i;
				dispatch_semaphore_signal(done);
			}]];
		[root presentViewController:a animated:YES completion:nil];
	});
	if (!mainThread) dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);	// the main thread can't wait on itself
	return result;
}

void macwin_clipboard_set(const char *utf8)
{
	NSString *s = [NSString stringWithUTF8String:utf8 ? utf8 : ""];
	OnMainAsync(^{ UIPasteboard.generalPasteboard.string = s; });
}

char *macwin_clipboard_get(void)
{
	__block char *out = NULL;
	OnMain(^{
		NSString *s = UIPasteboard.generalPasteboard.string;
		if (s) out = strdup(s.UTF8String);
	});
	return out;
}

void macwin_open_url(const char *utf8)
{
	NSString *s = [NSString stringWithUTF8String:utf8 ? utf8 : ""];
	OnMainAsync(^{
		NSURL *url = [NSURL URLWithString:s];
		if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
	});
}

} // extern "C"
