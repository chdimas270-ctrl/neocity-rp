// The boot logo (2026-11-05, the user: "instead of the 2 EULA text screens at the beginning make it like a zoom out
// animation of the gta 5 or gtao logo until the game loads").
// From the moment the game starts until it has loaded: a black cover over the game with the GTA V logo (GTA Online's when
// the launcher started the sandbox, GTA VI's for GTA VI's Play) zooming out, from close up (2.7x) to its size at rest in
// 3.2 s (ease-out cubic) while
// it fades in from black, then drifting back further (to 0.88x over 40 s) while the game loads. Core Animation runs it,
// so it stays smooth however busy the game's threads are. The game's two legal pages (its loading screen movie's LEGAL
// context: Rockstar's legal text, then the page of spinner icons, 15 s) and its loading screen go on under it as before;
// the game says when it's done (batch 137: loadingscreens.cpp, commands_script.cpp, gamesessionstatemachine.cpp):
//   0  its scripts take the loading screen away (SHUTDOWN_LOADING_SCREEN; the sandbox calls it too): the cover fades out
//      (0.6 s) while the logo recedes;
//   1  its loading screens start (again): a pending end (2) is off;
//   2  they shut down: the end, unless they start again within 2.5 s (a way in without the scripts' call; the language
//      reload and a map change start them again at once);
//   3  it shows something the player must see or answer (a warning or save message, the display calibration, the
//      language choice, the pause menu, the landing page): the cover goes at once (0.3 s);
//   4  batch 162: Rockstar's own GTA Online: the player is in free roam (macport_online.cpp MacportFreemodeBootCover).
// Batch 162 (2026-11-21, the user: "the gta online loading screen using the gta online logo ... should span right up until we
// really get into the game (right now it kind of finished loading at the legal screens)"): in that mode 0 and 2 don't end the
// cover (its start takes the loading screen down and up again on the way); 4 ends it, 3 still makes way (the character
// creator, a warning that stays).
// After 180 s (GTA Online: 300 s) it goes anyway. Put up by the window backends: on iOS just before the game thread starts, after the data
// checks (user32_window.cpp: the "can't find its game data" and first-start patching texts stay in sight), over the root
// view; on the Mac when the game first shows its window (user32_cocoa.mm), over its content view. It takes no touches or
// clicks. GTA VI's Play (MACPORT_GTA6) gets the GTA VI logo (2026-11-06, the user: "also the same kind of loading animation
// but with gta6 logo would be nice"); MACPORT_BOOT_LOGO=0 turns it off, MACPORT_BOOT_LOGO_TRACE=1 logs its scale and
// opacity now and then (the game's screenshots leave the cover out).
// Loading (2026-11-06, the user: "add some kind of loading progress, or the default spinner into the new loading screens"): a
// white spinner of eight spokes (the system's, drawn by Core Animation on both) in the bottom right corner, and under the logo
// a thin bar that follows the game's load stages (batch 139, CLoadingScreens::TickLoadingProgress: 20% the map, 60% the
// session and the save, 85% the scripts' start): it glides toward the next stage while one runs (never past 80% of the way)
// and fills as the cover goes. 2026-11-07 (the user: "the loading progress bar should appear after the zoom out animation is
// finished"): the bar comes in once the logo has come to rest (kIntroSeconds), not with the spinner; it sat across the
// zooming logo before.
// The pictures: ios/launcher/boot-logo-gtav.webp, boot-logo-online.webp and boot-logo-gta6.webp (tools/make_boot_logos.swift;
// an app without them takes the launcher's logos), decoded off the main thread at the size this screen shows them at rest
// (x1.3 for the zoom's start), released when the cover goes. Log: "[macport] boot logo: ..."
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#define MPBLView UIView
#else
#import <AppKit/AppKit.h>
#define MPBLView NSView
#endif
#include <atomic>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include "bootlogo.h"
#import <CoreText/CoreText.h>

#define COMPAT_EXPORT extern "C" __attribute__((visibility("default")))
extern "C" NSString *compat_FnLine(void);	// freenotice.mm: 2026-11-08, the note along the bottom of every start, in the language in use

extern "C" int compat_OnlineMode(void);	// online.mm: 0 story mode, else the GTA Online sandbox
extern "C" int compat_OnlineFreemode(void);	// online.mm: Rockstar's own GTA Online (batch 162: its logo too)

// ---- the motion
static const double kStartScale = 2.7;		// at the start, times the logo's size at rest
static const double kIntroSeconds = 3.2;	// from there to its size at rest (most of the way in the first 2 s)
static const double kFadeInSeconds = 0.8;	// in from black meanwhile
static const double kDriftScale = 0.88;		// then back to this while the game loads...
static const double kDriftSeconds = 40;		// ...over this long
static const double kEndSeconds = 0.6;		// fading into the game once it has loaded
static const double kYieldSeconds = 0.3;	// out of the way when the game needs the screen
static const double kEndScale = 0.85;		// how far the logo recedes as the cover fades
static const double kShutdownGrace = 2.5;	// loading screens down this long without starting again: loaded
static const double kMaxSeconds = 180;
static const double kMaxSecondsFreeRoam = 300;	// batch 162: GTA Online's whole start, its sky camera too, on the slowest phones
// the logo at rest: centred, at most this share of the screen's width and height
static const double kBoxWidth = 0.70, kBoxHeight = 0.58;
static const double kDecodeMargin = 1.3;	// decoded at its size at rest times this, for the zoom's start
// the loading signs: the spinner (points across, in from the corner's safe edges), the bar under the logo
static const double kSpinnerSize = 22, kSpinnerInset = 26, kSpinnerPeriod = 0.8, kSpinnerFrom = 0.6;
static const double kBarHeight = 3, kBarGap = 22;
static const double kStages[] = {0, 20, 60, 85, 100};	// percent: the start, then batch 139's stages, then loaded
static const double kGlideSeconds = 25;	// the crawl toward the next stage (ease-out: most of it early)

enum BootLogoState { kNone, kUp, kEnding, kGone };
static BootLogoState s_state = kNone;		// main thread
static std::atomic<bool> s_up{false};		// for the game's threads: whether its news matter
static unsigned s_generation;				// main thread: a pending end after the loading screens shut down
static double s_shownAt;
static const char *s_which = "";
static bool s_holdForFreeRoam;				// main thread; batch 162: Rockstar's own GTA Online: up until event 4 (or 3)

struct UIEdgeInsetsLike { CGFloat top, left, bottom, right; };

@interface MPBootLogoView : MPBLView
@property (nonatomic, strong) CALayer *logo;
@property (nonatomic, strong) CALayer *spinner, *track, *fill;	// 2026-11-06: the loading signs
@property (nonatomic, strong) CATextLayer *line;	// 2026-11-08: compat_FnLine, along the bottom (2026-11-13: in with the bar)
@property (nonatomic) CGSize pictureSize;	// pixels (the aspect ratio of the box)
@property (nonatomic) double target;		// the stage reached, percent
- (void)placeLogo;
- (void)glideTo:(double)target;
@end

// The system's spinner, drawn by Core Animation (the same on iOS and the Mac): eight round-ended spokes, each fading from
// white as the light goes round clockwise
static CALayer *MakeSpinner(CGFloat size)
{
	const int n = 8;
	const CGFloat w = size * 0.11, h = size * 0.29;
	CAReplicatorLayer *r = [CAReplicatorLayer layer];
	r.bounds = CGRectMake(0, 0, size, size);
	CALayer *spoke = [CALayer layer];
	spoke.bounds = CGRectMake(0, 0, w, h);
#if TARGET_OS_IPHONE
	spoke.position = CGPointMake(size / 2, h / 2);	// the top spoke (y down)
	const CGFloat turn = 2 * M_PI / n;				// clockwise
#else
	spoke.position = CGPointMake(size / 2, size - h / 2);	// the top spoke (y up)
	const CGFloat turn = -2 * M_PI / n;
#endif
	spoke.cornerRadius = w / 2;
	spoke.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
	spoke.opacity = 0.25;	// the spokes whose turn hasn't come yet
	[r addSublayer:spoke];
	r.instanceCount = n;
	r.instanceTransform = CATransform3DMakeRotation(turn, 0, 0, 1);
	r.instanceDelay = kSpinnerPeriod / n;
	CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
	fade.fromValue = @1.0;
	fade.toValue = @0.25;
	fade.duration = kSpinnerPeriod;
	fade.repeatCount = HUGE_VALF;
	[spoke addAnimation:fade forKey:@"spin"];
	r.opacity = 0;	// in after kSpinnerFrom (StartZoom)
	return r;
}

@implementation MPBootLogoView
- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	_logo = [CALayer layer];
	_logo.contentsGravity = kCAGravityResizeAspect;
	_logo.minificationFilter = kCAFilterTrilinear;	// mipmapped: no shimmer on its thin outlines as it shrinks
	_logo.opacity = 0;
	_spinner = MakeSpinner(kSpinnerSize);
	_track = [CALayer layer];	// the bar: white on a faint track, round ends; in with the spinner
	_track.backgroundColor = CGColorCreateSRGB(1, 1, 1, 0.18);
	_track.cornerRadius = kBarHeight / 2;
	_track.masksToBounds = YES;
	_track.opacity = 0;
	_fill = [CALayer layer];
	_fill.backgroundColor = CGColorCreateSRGB(1, 1, 1, 0.92);
	_fill.anchorPoint = CGPointMake(0, 0.5);
	[_track addSublayer:_fill];
	_target = -1;
	_line = [CATextLayer layer];
	_line.string = compat_FnLine();
	const CGFloat lineSize = 10;	// 2026-11-10 (the user): it was 13
	CTFontRef lineFont = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, lineSize, NULL);
	_line.font = lineFont;
	CFRelease(lineFont);
	_line.fontSize = lineSize;
	_line.foregroundColor = CGColorCreateSRGB(1, 1, 1, 0.72);
	_line.alignmentMode = kCAAlignmentCenter;
	_line.wrapped = YES;
#if TARGET_OS_IPHONE
	_line.contentsScale = UIScreen.mainScreen.scale;
	self.backgroundColor = UIColor.blackColor;
	self.userInteractionEnabled = NO;	// touches go on to the game and its controls
	self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	for (CALayer *l in @[_logo, _track, _spinner, _line]) [self.layer addSublayer:l];
#else
	CALayer *root = [CALayer layer];	// layer-hosting: the view's layer is this one, its sublayer the logo
	root.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
	self.layer = root;
	self.wantsLayer = YES;
	self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	_line.contentsScale = NSScreen.mainScreen.backingScaleFactor ?: 2;
	for (CALayer *l in @[_logo, _track, _spinner, _line]) [root addSublayer:l];
#endif
	return self;
}
#if TARGET_OS_IPHONE
- (void)layoutSubviews { [super layoutSubviews]; [self placeLogo]; }
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event { return nil; }
#else
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self placeLogo]; }
- (NSView *)hitTest:(NSPoint)point { return nil; }	// clicks go on to the game's view
#endif
// the logo's size at rest, points
- (CGSize)restSize
{
	const CGSize b = self.bounds.size;
	const CGFloat aspect = self.pictureSize.height > 0 ? self.pictureSize.width / self.pictureSize.height : 1.1;
	CGFloat w = b.width * kBoxWidth, h = w / aspect;
	if (h > b.height * kBoxHeight) { h = b.height * kBoxHeight; w = h * aspect; }
	return CGSizeMake(round(w), round(h));
}
- (void)placeLogo
{
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	const CGSize s = [self restSize];
	const CGRect b = self.bounds;
	_logo.bounds = CGRectMake(0, 0, s.width, s.height);
	_logo.position = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
	// the loading signs: the bar centred under the logo at rest, the spinner in the bottom right corner (inside the safe area)
	UIEdgeInsetsLike safe = {0, 0, 0, 0};
#if TARGET_OS_IPHONE
	safe = { self.safeAreaInsets.top, self.safeAreaInsets.left, self.safeAreaInsets.bottom, self.safeAreaInsets.right };
#endif
	const CGFloat barW = round(fmin(fmax(s.width * 0.5, 160), 360));
	const CGFloat barY = fmin(CGRectGetMidY(b) + s.height / 2 + kBarGap, b.size.height - safe.bottom - 40);	// from the top
	const CGFloat spinX = b.size.width - safe.right - kSpinnerInset - kSpinnerSize / 2;
	const CGFloat spinY = b.size.height - fmax(safe.bottom, 8) - kSpinnerInset - kSpinnerSize / 2;	// from the top
#if TARGET_OS_IPHONE
	_track.position = CGPointMake(CGRectGetMidX(b), barY);
	_spinner.position = CGPointMake(spinX, spinY);
#else
	_track.position = CGPointMake(CGRectGetMidX(b), b.size.height - barY);	// y up
	_spinner.position = CGPointMake(spinX, b.size.height - spinY);
#endif
	// 2026-11-08: the notice along the bottom, clear of the spinner's corner
	const CGFloat lineW = fmin(b.size.width - 2 * (kSpinnerInset + kSpinnerSize + 12 + fmax(safe.left, safe.right)), 720), lineH = 36;
	_line.bounds = CGRectMake(0, 0, fmax(lineW, 200), lineH);
	const CGFloat lineY = b.size.height - fmax(safe.bottom, 6) - lineH / 2 + 8;	// from the top; the box has room for a wrapped second line
#if TARGET_OS_IPHONE
	_line.position = CGPointMake(CGRectGetMidX(b), lineY);
#else
	_line.position = CGPointMake(CGRectGetMidX(b), b.size.height - lineY);
#endif
	const bool resized = fabs(_track.bounds.size.width - barW) > 0.5;
	_track.bounds = CGRectMake(0, 0, barW, kBarHeight);
	_fill.position = CGPointMake(0, kBarHeight / 2);
	if (resized && _target >= 0)	// a new size (the Mac's window): where the glide is going, at once
	{
		[_fill removeAnimationForKey:@"glide"];
		_fill.bounds = CGRectMake(0, 0, barW * [self crawlFor:_target] / 100, kBarHeight);
	}
	[CATransaction commit];
}
// how far the bar crawls once `target` is reached: 80% of the way to the next stage (the end: all of it)
- (double)crawlFor:(double)target
{
	if (target >= 100) return 100;
	double next = 100;
	for (double s : kStages) if (s > target) { next = s; break; }
	return target + (next - target) * 0.8;
}
// A stage reached (compat_BootLogoProgress; 0 as the cover goes up, 100 as it goes): there quickly from wherever the bar is,
// then on toward the next one, slower and slower
- (void)glideTo:(double)target
{
	if (target <= _target) return;
	_target = target;
	const CGFloat w = _track.bounds.size.width;
	CALayer *now = (CALayer *)_fill.presentationLayer;
	const double from = now ? now.bounds.size.width : _fill.bounds.size.width;
	const double at = fmax(from, w * target / 100), crawl = w * [self crawlFor:target] / 100;
	[_fill removeAnimationForKey:@"glide"];
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	_fill.bounds = CGRectMake(0, 0, crawl, kBarHeight);
	[CATransaction commit];
	CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"bounds.size.width"];
	CAMediaTimingFunction *quick = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
	if (target >= 100)
	{
		a.values = @[@(from), @(w)];
		a.duration = 0.35;
		a.timingFunctions = @[quick];
	}
	else
	{
		const double reach = target > 0 ? 0.6 : 0.01;
		a.values = @[@(from), @(at), @(crawl)];
		a.keyTimes = @[@0, @(reach / (reach + kGlideSeconds)), @1];
		a.timingFunctions = @[quick, [CAMediaTimingFunction functionWithControlPoints:0.15 :0.6 :0.3 :1]];
		a.duration = reach + kGlideSeconds;
	}
	[_fill addAnimation:a forKey:@"glide"];
}
@end

static MPBootLogoView *s_cover;	// main thread, while up or ending
static std::atomic<int> s_stageSent{-1};	// batch 139's last stage (percent), as sent to the main thread

static NSString *PicturePath(NSString *name)
{
	NSString *path = [NSBundle.mainBundle pathForResource:name ofType:nil];
	if (path) return path;
#if !TARGET_OS_IPHONE
	// ~/gtamac/bin/GTA5 has ios/launcher's pictures in launcher/ beside it (tools/mac_deploy.sh), as launcher_mac.mm finds them
	NSString *exeDir = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
	for (NSString *dir in @[@"launcher", @"../Resources/launcher"])
	{
		NSString *p = [[exeDir stringByAppendingPathComponent:dir] stringByAppendingPathComponent:name];
		if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
	}
#endif
	return nil;
}

// The picture at the size a screen of `screen` points (x scale pixels) shows it at rest, times the margin, never larger
// than it is. Off the main thread: the whole file is decoded once here (WebP through UIImage / NSBitmapImageRep, PNG too)
// and dropped for the smaller copy.
static CGImageRef LoadPicture(NSString *path, CGSize screen, double scale, CGSize *pictureSize)
{
	CGImageRef full = NULL;
	@autoreleasepool
	{
#if TARGET_OS_IPHONE
		UIImage *img = [UIImage imageWithContentsOfFile:path];
		full = img.CGImage;
#else
		NSData *data = [NSData dataWithContentsOfFile:path];
		NSBitmapImageRep *rep = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
		full = rep.CGImage;
#endif
		if (full) CGImageRetain(full);
	}
	if (!full) return NULL;
	const size_t w = CGImageGetWidth(full), h = CGImageGetHeight(full);
	*pictureSize = CGSizeMake(w, h);
	const double aspect = (double)w / (double)MAX(h, (size_t)1);
	double bw = screen.width * kBoxWidth, bh = bw / aspect;
	if (bh > screen.height * kBoxHeight) { bh = screen.height * kBoxHeight; bw = bh * aspect; }
	const double k = fmin(1.0, bw * scale * kDecodeMargin / (double)w);
	const size_t ow = MAX((size_t)1, (size_t)lround(w * k)), oh = MAX((size_t)1, (size_t)lround(h * k));
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef ctx = CGBitmapContextCreate(NULL, ow, oh, 8, 0, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
	CGColorSpaceRelease(space);
	CGImageRef out = NULL;
	if (ctx)
	{
		CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
		CGContextDrawImage(ctx, CGRectMake(0, 0, ow, oh), full);
		out = CGBitmapContextCreateImage(ctx);
		CGContextRelease(ctx);
	}
	CGImageRelease(full);
	return out;
}

static void StartZoom(MPBootLogoView *v)
{
	CALayer *logo = v.logo;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	logo.transform = CATransform3DMakeScale(kDriftScale, kDriftScale, 1);	// where the motion ends
	logo.opacity = 1;
	[CATransaction commit];

	const double total = kIntroSeconds + kDriftSeconds;
	CAKeyframeAnimation *zoom = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
	zoom.values = @[@(kStartScale), @1.0, @(kDriftScale)];
	zoom.keyTimes = @[@0, @(kIntroSeconds / total), @1];
	zoom.timingFunctions = @[[CAMediaTimingFunction functionWithControlPoints:0.33 :1 :0.68 :1],	// ease-out cubic: 0.67 of the way at 1 s
	                         [CAMediaTimingFunction functionWithControlPoints:0.3 :0 :0.7 :1]];	// the slow drift, from and to a stop
	zoom.duration = total;
	[logo addAnimation:zoom forKey:@"zoom"];

	CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
	fade.fromValue = @0;
	fade.toValue = @1;
	fade.duration = kFadeInSeconds;
	fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
	[logo addAnimation:fade forKey:@"fade"];

	// the spinner once the logo is on its way in, the bar once it's at rest; the bar crawls toward the first stage meanwhile
	CALayer *spinner = v.spinner;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	spinner.opacity = 1;
	v.track.opacity = 1;
	[CATransaction commit];
	[v glideTo:0];
	CABasicAnimation *in = [CABasicAnimation animationWithKeyPath:@"opacity"];
	in.fromValue = @0;
	in.toValue = @0;
	in.duration = kSpinnerFrom;
	CABasicAnimation *up = [CABasicAnimation animationWithKeyPath:@"opacity"];
	up.fromValue = @0;
	up.toValue = @1;
	up.beginTime = kSpinnerFrom;
	up.duration = 0.5;
	CAAnimationGroup *g = [CAAnimationGroup animation];
	g.animations = @[in, up];
	g.duration = kSpinnerFrom + 0.5;
	[spinner addAnimation:g forKey:@"in"];
	// 2026-11-07: the bar after the zoom (kIntroSeconds), fading in as the spinner did
	CABasicAnimation *barHidden = [CABasicAnimation animationWithKeyPath:@"opacity"];
	barHidden.fromValue = @0;
	barHidden.toValue = @0;
	barHidden.duration = kIntroSeconds;
	CABasicAnimation *barIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
	barIn.fromValue = @0;
	barIn.toValue = @1;
	barIn.beginTime = kIntroSeconds;
	barIn.duration = 0.5;
	CAAnimationGroup *bar = [CAAnimationGroup animation];
	bar.animations = @[barHidden, barIn];
	bar.duration = kIntroSeconds + 0.5;
	[v.track addAnimation:bar forKey:@"in"];
	// 2026-11-13 (batch 153, the user: "the free forever notice should appear when the animation ends, same as the progress
	// bar"): the notice line comes in with the bar, once the logo has come to rest
	[v.line addAnimation:[bar copy] forKey:@"in"];
}

static void End(const char *why, double seconds)
{
	if (s_state != kUp) return;
	s_state = kEnding;
	s_up = false;
	MPBootLogoView *v = s_cover;
	fprintf(stderr, "[macport] boot logo: %s after %.1f s (the load's last stage %.0f%%)\n", why, CACurrentMediaTime() - s_shownAt, v.target);
	[v glideTo:100];	// full as it fades
	CALayer *logo = v.logo, *cover = v.layer;
	// on from where the zoom has it now: the logo recedes further as the cover fades
	CALayer *now = (CALayer *)logo.presentationLayer;
	const double scale = now ? [[now valueForKeyPath:@"transform.scale"] doubleValue] : kDriftScale;
	const float opacity = now ? now.opacity : logo.opacity;
	[logo removeAllAnimations];
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	[CATransaction setCompletionBlock:^{
		[v removeFromSuperview];
		v.logo.contents = nil;	// the picture's memory back now
		if (s_cover == v) s_cover = nil;
		s_state = kGone;
	}];
	logo.transform = CATransform3DMakeScale(scale * kEndScale, scale * kEndScale, 1);
	logo.opacity = opacity;
	cover.opacity = 0;
	CABasicAnimation *shrink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
	shrink.fromValue = @(scale);
	shrink.toValue = @(scale * kEndScale);
	shrink.duration = seconds;
	shrink.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
	[logo addAnimation:shrink forKey:@"end"];
	CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
	fade.fromValue = @1;
	fade.toValue = @0;
	fade.duration = seconds;
	fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
	[cover addAnimation:fade forKey:@"end"];
	[CATransaction commit];
}

void bootlogo_show(void *hostView)
{
	MPBLView *host = (__bridge MPBLView *)hostView;
	if (!host) return;
	if (s_state == kUp || s_state == kEnding)
	{
		// the Mac's game window made anew: the cover goes along
		if (s_cover && s_cover.superview != host)
		{
			s_cover.frame = host.bounds;
			[host addSubview:s_cover];
		}
		return;
	}
	if (s_state != kNone) return;
	s_state = kGone;	// unless it goes up below
	const char *env = getenv("MACPORT_BOOT_LOGO");
	if (env && !strcmp(env, "0")) { fprintf(stderr, "[macport] boot logo: off (MACPORT_BOOT_LOGO=0)\n"); return; }
	const char *gta6Root = getenv("MACPORT_GTA6");	// GTA VI's Play (launcher.mm Gta6SetLaunch; "0" or empty: not)
	const bool gta6 = gta6Root && gta6Root[0] && strcmp(gta6Root, "0");
	const bool online = !gta6 && (compat_OnlineMode() != 0 || compat_OnlineFreemode() != 0);	// batch 162: Rockstar's own GTA Online too
	NSString *path = PicturePath(gta6 ? @"boot-logo-gta6.webp" : online ? @"boot-logo-online.webp" : @"boot-logo-gtav.webp");
	if (!path)	// an app without them
		path = PicturePath(gta6 ? @"launcher-gta6-logo.png" : online ? @"launcher-online-logo.png" : @"launcher-logo.png");
	if (!path) { fprintf(stderr, "[macport] boot logo: no picture in the app (ios/launcher/boot-logo-*.webp)\n"); return; }

	MPBootLogoView *v = [[MPBootLogoView alloc] initWithFrame:host.bounds];
	[host addSubview:v];
	s_cover = v;
	s_state = kUp;
	s_up = true;
	s_which = gta6 ? "GTA VI" : online ? "GTA Online" : "GTA V";
	s_holdForFreeRoam = !gta6 && compat_OnlineFreemode() != 0;
	s_shownAt = CACurrentMediaTime();

	// the size it's decoded at: the screen's (the Mac: a window may go full screen later)
	CGSize screen = host.bounds.size;
	double scale = 2;
#if TARGET_OS_IPHONE
	UIScreen *display = host.window.windowScene.screen ?: UIScreen.mainScreen;
	scale = display.scale;
#else
	NSScreen *display = host.window.screen ?: NSScreen.mainScreen;
	scale = host.window ? host.window.backingScaleFactor : display ? display.backingScaleFactor : 2;
	if (display) screen = CGSizeMake(fmax(screen.width, display.frame.size.width), fmax(screen.height, display.frame.size.height));
#endif
	NSString *name = path.lastPathComponent;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
		CGSize pictureSize = CGSizeZero;
		CGImageRef image = LoadPicture(path, screen, scale, &pictureSize);
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!image)
			{
				fprintf(stderr, "[macport] boot logo: can't read %s\n", name.UTF8String);
				End("no picture", kYieldSeconds);
				return;
			}
			if (s_state != kUp || s_cover != v)	// the game was quicker
			{
				CGImageRelease(image);
				return;
			}
			v.pictureSize = pictureSize;
			[CATransaction begin];
			[CATransaction setDisableActions:YES];
			v.logo.contents = (__bridge id)image;
			[CATransaction commit];
			fprintf(stderr, "[macport] boot logo: %s (%s %.0fx%.0f, shown from %zux%zu px), %.2f s after it went up\n", s_which,
			        name.UTF8String, pictureSize.width, pictureSize.height, CGImageGetWidth(image), CGImageGetHeight(image),
			        CACurrentMediaTime() - s_shownAt);
			CGImageRelease(image);
			[v placeLogo];
			StartZoom(v);
			if (getenv("MACPORT_BOOT_LOGO_TRACE"))	// the motion as Core Animation has it (a screenshot of the game leaves the cover out)
				for (double t : {0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0, 10.0, 20.0, 40.0})
					dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
						if (s_cover != v || s_state != kUp) return;
						CALayer *now = (CALayer *)v.logo.presentationLayer;
						fprintf(stderr, "[macport] boot logo: at %.2f s scale %.3f opacity %.2f, logo %.0fx%.0f pt in %.0fx%.0f\n", t,
						        [[now valueForKeyPath:@"transform.scale"] doubleValue], now.opacity, v.logo.bounds.size.width,
						        v.logo.bounds.size.height, v.bounds.size.width, v.bounds.size.height);
					});
		});
	});
	const double maxSeconds = s_holdForFreeRoam ? kMaxSecondsFreeRoam : kMaxSeconds;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(maxSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (s_cover == v) End(s_holdForFreeRoam ? "not in free roam after 300 s, the game shown" : "still loading after 180 s, the loading screen shown", kEndSeconds);
	});
}

// The load's stages (batch 139: CLoadingScreens::TickLoadingProgress; 20 the map, 60 the session, 85 the scripts), from the
// game's main thread
COMPAT_EXPORT void compat_BootLogoProgress(float percent)
{
	if (!s_up.load(std::memory_order_relaxed)) return;
	const int stage = (int)lround(fmin(fmax((double)percent, 0.0), 99.0));
	if (s_stageSent.exchange(stage) == stage) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		if (s_state != kUp || !s_cover) return;
		fprintf(stderr, "[macport] boot logo: the load at %d%%, %.1f s after it went up\n", stage, CACurrentMediaTime() - s_shownAt);
		[s_cover glideTo:stage];
	});
}

// batch 162: said once: GTA Online's start would have ended the cover here
static void HeldForFreeRoam(const char *why)
{
	static bool s_told = false;
	if (s_told) return;
	s_told = true;
	fprintf(stderr, "[macport] boot logo: staying up for free roam (%s, %.1f s)\n", why, CACurrentMediaTime() - s_shownAt);
}

// The game's news (batch 137), from any of its threads
COMPAT_EXPORT void compat_BootLogo(int event, const char *why)
{
	if (!s_up.load(std::memory_order_relaxed)) return;
	const std::string reason = why ? why : "";
	dispatch_async(dispatch_get_main_queue(), ^{
		if (s_state != kUp) return;
		switch (event)
		{
		case 0:		// the game has loaded
			if (s_holdForFreeRoam)	// batch 162: GTA Online's start goes on from here (its scripts call this every frame)
			{
				HeldForFreeRoam(reason.c_str());
				break;
			}
			End(reason.c_str(), kEndSeconds);
			break;
		case 1:		// loading screens (again)
			s_generation++;
			break;
		case 4:		// batch 162: GTA Online: the player is in free roam
			End(reason.c_str(), kEndSeconds);
			break;
		case 2:		// loading screens down: loaded, unless they come back
		{
			if (s_holdForFreeRoam)	// batch 162: as 0
			{
				HeldForFreeRoam(reason.c_str());
				break;
			}
			const unsigned gen = ++s_generation;
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kShutdownGrace * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
				if (gen == s_generation) End(reason.c_str(), kEndSeconds);
			});
			break;
		}
		default:	// the player must see the screen
			End(reason.c_str(), kYieldSeconds);
			break;
		}
	});
}
