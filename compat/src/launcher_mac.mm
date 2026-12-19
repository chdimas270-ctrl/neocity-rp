// The launcher on the Mac (2026-10-28, the user: "macOS build - add trainer and launcher from iOS build"), included at
// the end of launcher.mm: the iOS launcher's window in AppKit. The same pages (GAMES with the presets and Play, MODS with
// IMPORT MOD, DATA with the saves, SETTINGS with every graphics option), the same options, presets, mods and saves
// code and the same files (all shared above); what differs is the Mac's: a window with the traffic lights over the
// sidebar, Finder and open panels for Files and the document pickers, and no touch rows.
// - It opens before the game thread starts (user32_window.cpp compat_RunMainEventLoop) when macwin_launcher_wanted
//   says so: MACPORT_LAUNCHER=0/1 decides outright; else the Option key held as the game opens; else, when started
//   from Finder, the Dock or `open` (the parent is launchd), always (2026-10-29: no "Show Launcher at Start" any more,
//   a player who switched it off had no way back). A start from a shell (scripts, tests) skips it unless asked. Play writes what changed (MPLauncherConfig save) and the game opens its own window.
// - After Exit Game in the pause menu (game batch 98, compat_ReturnToLauncher) it opens again over the waiting game, as
//   on iOS: CONTINUE goes back to the pause menu, "Quit the game" quits; the settings are read-only then.
// - Keys: Return plays (on GAMES), Escape goes back (the saves list, then GAMES), Command-1 to 4 the tabs.
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <unistd.h>
#include "macwin.h"

// ---------------------------------------------------------------- look (the UIKit helpers' AppKit twins)
static NSColor *Hex(uint32_t rgb, CGFloat alpha = 1)
{
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}
static NSFont *Font(CGFloat size, NSFontWeight weight) { return [NSFont systemFontOfSize:size weight:weight]; }
static NSFont *Italic(NSFont *font)
{
	NSFontDescriptor *d = [font.fontDescriptor fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitItalic];
	NSFont *f = d ? [NSFont fontWithDescriptor:d size:font.pointSize] : nil;
	return f ?: font;
}
static NSAttributedString *Spaced(NSString *text, NSFont *font, NSColor *color, CGFloat kern)
{
	return [[NSAttributedString alloc] initWithString:text ?: @"" attributes:@{
		NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSKernAttributeName: @(kern) }];
}
static NSTextField *Label(NSFont *font, NSColor *color)
{
	NSTextField *l = [NSTextField labelWithString:@""];
	l.font = font;
	l.textColor = color;
	l.drawsBackground = NO;
	l.lineBreakMode = NSLineBreakByTruncatingTail;
	return l;
}
static NSTextField *WrapLabel(NSFont *font, NSColor *color, NSInteger lines)	// up to `lines`, the last one cut short
{
	NSTextField *l = Label(font, color);
	l.maximumNumberOfLines = lines;
	l.lineBreakMode = NSLineBreakByWordWrapping;
	l.cell.wraps = YES;
	l.cell.truncatesLastVisibleLine = YES;
	return l;
}
static CGFloat LabelHeight(NSTextField *l, CGFloat width)
{
	return ceil([l.cell cellSizeForBounds:NSMakeRect(0, 0, width, CGFLOAT_MAX)].height);
}
// An SF Symbol drawn in one colour
static NSImage *Symbol(NSString *name, CGFloat size, NSFontWeight weight, NSColor *color)
{
	NSImage *img = [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
	                   imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:weight]];
	if (!img) return nil;
	return [NSImage imageWithSize:img.size flipped:NO drawingHandler:^BOOL(NSRect r) {
		[img drawInRect:r];
		[color set];
		NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
		return YES;
	}];
}
// A picture drawn with UIKit's top-left origin (as the iOS artwork code), at the screen's scale when shown
static NSImage *Render(CGSize size, void (^draw)(CGContextRef c))
{
	return [NSImage imageWithSize:size flipped:YES drawingHandler:^BOOL(NSRect) {
		draw(NSGraphicsContext.currentContext.CGContext);
		return YES;
	}];
}
static void DrawImage(NSImage *img, CGRect rect)	// right side up in a flipped context
{
	[img drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
static void LinearGradient(CGContextRef c, CGPoint from, CGPoint to, NSArray<NSColor *> *colors, const CGFloat *locations)
{
	NSMutableArray *cg = [NSMutableArray array];
	for (NSColor *u in colors) [cg addObject:(__bridge id)u.CGColor];
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)cg, locations);
	CGContextDrawLinearGradient(c, g, from, to, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
	CGGradientRelease(g);
	CGColorSpaceRelease(space);
}

// The user's artwork (ios/launcher, tools/make_launcher_art.swift): in the app's Resources (tools/make_mac_app.sh), or a
// launcher folder beside the executable (~/gtamac/bin/launcher, tools/mac_deploy.sh exe)
static NSImage *BundleImage(NSString *name)
{
	NSString *path = [NSBundle.mainBundle pathForResource:name ofType:nil];
	if (!path)
	{
		NSString *exeDir = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
		for (NSString *dir in @[@"launcher", @"../Resources/launcher"])
		{
			NSString *p = [[exeDir stringByAppendingPathComponent:dir] stringByAppendingPathComponent:name];
			if ([NSFileManager.defaultManager fileExistsAtPath:p]) { path = p; break; }
		}
	}
	return path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
}
static void DrawFilled(NSImage *img, CGRect rect, CGPoint focus, CGFloat zoom)	// cropped around focus, as iOS's
{
	const CGSize is = img.size;
	const CGFloat k = fmax(rect.size.width / is.width, rect.size.height / is.height) * fmax(1, zoom);
	const CGSize ds = CGSizeMake(is.width * k, is.height * k);
	const CGFloat x = rect.origin.x + rect.size.width / 2 - focus.x * ds.width;
	const CGFloat y = rect.origin.y + rect.size.height / 2 - focus.y * ds.height;
	DrawImage(img, CGRectMake(fmin(rect.origin.x, fmax(CGRectGetMaxX(rect) - ds.width, x)),
	                          fmin(rect.origin.y, fmax(CGRectGetMaxY(rect) - ds.height, y)), ds.width, ds.height));
}
static void HeroShade(CGContextRef c, CGFloat w, CGFloat h)	// darker at the top (tabs), the left (logo), the bottom (cards)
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
// The GAMES page's picture: ~/Documents/Launcher/background.jpg (or .png/.heic) if there is one, else the bundled
// Vinewood sunset, else a dusk gradient
static NSImage *HeroArt(CGSize size)
{
	NSImage *picture = nil;
	for (NSString *name in @[@"background.jpg", @"background.png", @"background.heic"])
		if (!picture) picture = [[NSImage alloc] initWithContentsOfFile:[DocsDir() stringByAppendingPathComponent:[@"Launcher" stringByAppendingPathComponent:name]]];
	if (!picture) picture = BundleImage(@"launcher-background.jpg");
	return Render(size, ^(CGContextRef c) {
		const CGFloat w = size.width, h = size.height;
		if (picture) DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake(0.5, 0.55), 1);
		else
		{
			const CGFloat stops[3] = { 0, 0.6, 1 };
			LinearGradient(c, CGPointZero, CGPointMake(0, h), @[Hex(0x3A1035), Hex(0xC2561B), Hex(0xF6A453)], stops);
		}
		HeroShade(c, w, h);
	});
}
// A preset card's picture: its part of the bundled artwork (else its colours and its symbol), the frame rate in big italics
static NSImage *TileArt(NSDictionary *preset, CGSize size)
{
	NSImage *picture = nil;
	NSArray *crop = nil;
	for (NSArray *art in preset[@"art"])
		if (!picture && (picture = BundleImage(art[0]))) crop = art;
	return Render(size, ^(CGContextRef c) {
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
			if (NSImage *sym = Symbol(preset[@"symbol"], h * 0.30, NSFontWeightSemibold, Hex(0xFFFFFF, 0.9)))
				DrawImage(sym, CGRectMake(w - sym.size.width - h * 0.10, h * 0.10, sym.size.width, sym.size.height));
		}
		NSString *fps = preset[@"fps"];
		if ([fps isEqualToString:@"24"] && ScreenMaxFps() % 24) fps = @"30";	// PresetValue's limit on a 60 Hz screen
		NSFont *big = Italic(Font(h * (fps ? (picture ? 0.30 : 0.40) : 0.15), NSFontWeightBlack));
		NSString *text = fps ?: @"YOUR\nSETTINGS";
		NSShadow *shadow = [NSShadow new];
		shadow.shadowOffset = NSMakeSize(0, -2);
		shadow.shadowBlurRadius = 6;
		shadow.shadowColor = Hex(0, 0.5);
		NSDictionary *attrs = @{NSFontAttributeName: big, NSForegroundColorAttributeName: NSColor.whiteColor, NSKernAttributeName: @(-1), NSShadowAttributeName: shadow};
		const CGSize ts = [text boundingRectWithSize:CGSizeMake(w, h) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs].size;
		const CGPoint at = CGPointMake(h * 0.09, h - ts.height - h * 0.06);
		[text drawWithRect:CGRectMake(at.x, at.y, w, ts.height) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs];
		if (fps)
			[@"FPS" drawAtPoint:CGPointMake(at.x + ts.width + 4, at.y + ts.height * 0.58)
			     withAttributes:@{NSFontAttributeName: Font(h * 0.08, NSFontWeightHeavy), NSForegroundColorAttributeName: NSColor.whiteColor,
			                      NSKernAttributeName: @1.5, NSShadowAttributeName: shadow}];
	});
}
// The R* mark of the sidebar and the notices
static NSImage *RockstarMark(CGFloat s)
{
	NSImage *mark = BundleImage(@"launcher-rstar.png");
	return Render(CGSizeMake(s, s), ^(CGContextRef c) {
		if (mark)
		{
			const CGFloat k = s / fmax(mark.size.width, mark.size.height);
			const CGSize d = CGSizeMake(mark.size.width * k, mark.size.height * k);
			DrawImage(mark, CGRectMake((s - d.width) / 2, (s - d.height) / 2, d.width, d.height));
			return;
		}
		[Hex(kYellow) setFill];
		[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, s, s) xRadius:s * 0.2 yRadius:s * 0.2] fill];
		NSDictionary *a = @{NSFontAttributeName: Italic(Font(s * 0.70, NSFontWeightBlack)), NSForegroundColorAttributeName: NSColor.blackColor};
		const CGSize rs = [@"R" sizeWithAttributes:a];
		[@"R" drawAtPoint:CGPointMake(s * 0.42 - rs.width / 2, (s - rs.height) / 2 - s * 0.03) withAttributes:a];
	});
}
static NSImage *LogoImage()
{
	if (NSImage *logo = BundleImage(@"launcher-logo.png")) return logo;
	const CGSize size = CGSizeMake(500, 420);	// not bundled: the title in type
	return Render(size, ^(CGContextRef c) {
		NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
		p.lineHeightMultiple = 0.8;
		[@"grand\ntheft\nauto V" drawInRect:NSMakeRect(0, 0, size.width, size.height) withAttributes:@{
			NSFontAttributeName: Font(120, NSFontWeightBlack), NSForegroundColorAttributeName: NSColor.whiteColor,
			NSStrokeColorAttributeName: NSColor.blackColor, NSStrokeWidthAttributeName: @-4, NSParagraphStyleAttributeName: p}];
	});
}
static NSImage *GameIcon() { return NSApp.applicationIconImage ?: LogoImage(); }

// A view's picture as PNG, for the tests (its layers: the pictures are layer contents, which cacheDisplayInRect leaves out)
static void SnapshotView(NSView *v, NSString *path)
{
	[v displayIfNeeded];
	[CATransaction flush];
	const NSSize size = v.bounds.size;
	const CGFloat scale = v.window.backingScaleFactor ?: 2;
	const size_t pw = (size_t)(size.width * scale), ph = (size_t)(size.height * scale);
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef c = CGBitmapContextCreate(NULL, pw, ph, 8, 0, space, kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(space);
	if (!c) return;
	CGContextScaleCTM(c, scale, scale);
	if (v.isFlipped) { CGContextTranslateCTM(c, 0, size.height); CGContextScaleCTM(c, 1, -1); }	// its layers run top-down; the bitmap's rows bottom-up
	[v.layer renderInContext:c];
	CGImageRef img = CGBitmapContextCreateImage(c);
	CGContextRelease(c);
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
	CGImageRelease(img);
	[[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
	fprintf(stderr, "[launcher] test: %s\n", path.lastPathComponent.UTF8String);
}

// ---------------------------------------------------------------- controls
@interface MPLFlipped : NSView	// a container laid out from the top, as UIKit's
@end
@implementation MPLFlipped
- (BOOL)isFlipped { return YES; }
@end
// 2026-10-30: a click on a MODS tab row or card, with the mod it's for
@interface MPLModClick : NSClickGestureRecognizer
@property (nonatomic, copy) NSString *modName;
@end
@implementation MPLModClick
@end

// A text button: white, outlined or tinted, with the launcher's spaced capitals
@interface MPLButton : NSButton
+ (instancetype)text:(NSString *)text size:(CGFloat)size color:(NSColor *)color fill:(NSColor *)fill border:(NSColor *)border target:(id)target action:(SEL)action;
@property (nonatomic) BOOL waiting;	// 2026-10-28: dimmed, clicks ignored (IMPORT MOD while one imports): a disabled button's
@end								// title is drawn in a grey lost on the white
@implementation MPLButton
+ (instancetype)text:(NSString *)text size:(CGFloat)size color:(NSColor *)color fill:(NSColor *)fill border:(NSColor *)border target:(id)target action:(SEL)action
{
	MPLButton *b = [MPLButton new];
	b.bordered = NO;
	b.attributedTitle = Spaced(text, Font(size, NSFontWeightHeavy), color, 1);
	b.wantsLayer = YES;
	b.layer.cornerRadius = 4;
	b.layer.backgroundColor = fill.CGColor;
	b.layer.borderColor = border.CGColor;
	b.layer.borderWidth = border ? 1 : 0;
	b.target = target;
	b.action = action;
	return b;
}
- (void)setHighlighted:(BOOL)highlighted { [super setHighlighted:highlighted]; self.alphaValue = _waiting ? 0.5 : highlighted ? 0.6 : 1; }
- (void)setWaiting:(BOOL)waiting
{
	_waiting = waiting;
	self.alphaValue = waiting ? 0.5 : 1;
	self.accessibilityEnabled = !waiting;
	[self.window invalidateCursorRectsForView:self];
}
- (void)mouseDown:(NSEvent *)e { if (!_waiting) [super mouseDown:e]; }
- (void)resetCursorRects { if (!_waiting) [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
@end

// The yellow switch
@interface MPLToggle : NSControl
@property (nonatomic) BOOL on;
@end
@implementation MPLToggle
{
	CALayer *_track, *_knob;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	_track = [CALayer layer];
	_track.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
	_track.cornerRadius = frame.size.height / 2;
	_knob = [CALayer layer];
	_knob.backgroundColor = NSColor.whiteColor.CGColor;
	_knob.frame = CGRectInset(CGRectMake(0, 0, frame.size.height, frame.size.height), 3, 3);
	_knob.cornerRadius = (frame.size.height - 6) / 2;
	[self.layer addSublayer:_track];
	[self.layer addSublayer:_knob];
	self.on = NO;
	return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setOn:(BOOL)on
{
	_on = on;
	_track.backgroundColor = (on ? Hex(kYellow) : Hex(0x3A3A3A)).CGColor;
	CGRect k = _knob.frame;
	k.origin.x = on ? self.bounds.size.width - k.size.width - 3 : 3;
	_knob.frame = k;
}
- (void)setEnabled:(BOOL)enabled { [super setEnabled:enabled]; self.alphaValue = enabled ? 1 : 0.35; }
- (void)mouseDown:(NSEvent *)e {}
- (void)mouseUp:(NSEvent *)e
{
	if (!self.enabled || !NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) return;
	self.on = !self.on;
	[self sendAction:self.action to:self.target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

// "‹  High  ›": arrows step through the choices, as in the pause menu
@interface MPLStepper : MPLFlipped
@property (nonatomic, strong) MPLSetting *setting;
@property (nonatomic, copy) void (^changed)(void);
@property (nonatomic) BOOL locked;	// after Exit Game: shown, not changed
- (void)refresh;
@end
@implementation MPLStepper
{
	NSButton *_left, *_right;
	NSTextField *_value;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	const CGFloat h = frame.size.height;
	self.wantsLayer = YES;
	self.layer.backgroundColor = Hex(0x1A1A1A, 0.9).CGColor;
	self.layer.cornerRadius = 4;
	_left = [NSButton buttonWithImage:Symbol(@"chevron.left", 13, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(back)];
	_right = [NSButton buttonWithImage:Symbol(@"chevron.right", 13, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(forward)];
	for (NSButton *b in @[_left, _right]) b.bordered = NO;
	_left.frame = NSMakeRect(0, 0, 40, h);
	_right.frame = NSMakeRect(frame.size.width - 40, 0, 40, h);
	_value = Label(Font(13.5, NSFontWeightBold), NSColor.whiteColor);
	_value.alignment = NSTextAlignmentCenter;
	_value.frame = NSMakeRect(36, (h - 18) / 2, frame.size.width - 72, 18);
	for (NSView *v in @[_value, _left, _right]) [self addSubview:v];
	return self;
}
- (void)step:(NSInteger)d
{
	const NSInteger i = self.setting.index + d;
	if (self.locked || !self.setting.available || i < 0 || i >= (NSInteger)self.setting.values.count) return;
	self.setting.index = i;
	[self refresh];
	if (self.changed) self.changed();
}
- (void)back { [self step:-1]; }
- (void)forward { [self step:1]; }
- (void)refresh
{
	MPLSetting *s = self.setting;
	_value.stringValue = s.label ?: @"";
	_value.textColor = s.dirty ? Hex(kYellow) : NSColor.whiteColor;	// changed since the last start
	_left.alphaValue = s.available && s.index > 0 ? 1 : 0.25;
	_right.alphaValue = s.available && s.index + 1 < (NSInteger)s.values.count ? 1 : 0.25;
}
@end

// A tag in a card's corner (RECOMMENDED, ACTIVE, SELECTED): a filled box with its words centred in it, at iOS's sizes
// (2026-10-29, the user: "the recommended and selected titles have the container larger than on iOS"; they were text
// fields, 18 points tall with the words at the top, from 9.5-point letters)
@interface MPLBadge : NSView
@property (nonatomic, copy) NSAttributedString *text;
@property (nonatomic, strong) NSColor *fill;
@end
@implementation MPLBadge
- (BOOL)isFlipped { return YES; }
- (void)setText:(NSAttributedString *)text { _text = [text copy]; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty
{
	[self.fill setFill];
	NSRectFill(self.bounds);
	const NSSize size = self.text.size;
	[self.text drawAtPoint:NSMakePoint((self.bounds.size.width - size.width) / 2, (self.bounds.size.height - size.height) / 2)];
}
- (NSView *)hitTest:(NSPoint)point { return nil; }	// the card's clicks
@end
static MPLBadge *Badge(NSString *text, NSColor *fill)
{
	MPLBadge *b = [MPLBadge new];
	b.fill = fill;
	b.text = Spaced(text ?: @"", Font(8.5, NSFontWeightHeavy), NSColor.blackColor, 0.8);
	return b;
}
static void PlaceBadge(MPLBadge *b, CGFloat x, bool fromRight, CGFloat cardWidth)	// iOS's: 6 in, 16 tall, 6 either side of the words
{
	const CGFloat w = b.text.size.width + 12;
	b.frame = NSMakeRect(fromRight ? cardWidth - w - x : x, 6, w, 16);
}

// A card in the GAMES row: picture over a black caption strip, like the launcher's news cards
@interface MPLTile : NSControl
@property (nonatomic, strong) NSDictionary *preset;
@property (nonatomic) BOOL active;
- (instancetype)initWithPreset:(NSDictionary *)preset;
@end
@implementation MPLTile
{
	NSView *_art;
	NSTextField *_caption;
	MPLBadge *_badge, *_activeBadge;
	CGSize _artSize;
	BOOL _hover;
}
- (instancetype)initWithPreset:(NSDictionary *)preset
{
	if (!(self = [super initWithFrame:NSZeroRect])) return nil;
	_preset = preset;
	self.wantsLayer = YES;
	self.layer.backgroundColor = NSColor.blackColor.CGColor;
	self.layer.borderWidth = 2;
	self.layer.masksToBounds = YES;
	_art = [NSView new];
	_art.wantsLayer = YES;
	_art.layer.contentsGravity = kCAGravityResizeAspectFill;
	_art.layer.masksToBounds = YES;
	[self addSubview:_art];
	_caption = Label(Font(12.5, NSFontWeightBold), NSColor.whiteColor);
	_caption.stringValue = PresetCaption(preset) ?: @"";
	_badge = Badge(preset[@"badge"], NSColor.whiteColor);
	_badge.hidden = preset[@"badge"] == nil;
	_activeBadge = Badge(@"ACTIVE", Hex(kYellow));
	for (NSView *v in @[_caption, _badge, _activeBadge]) [self addSubview:v];
	self.active = NO;
	[self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
	return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	const CGFloat w = size.width, h = size.height, strip = 32;
	_art.frame = NSMakeRect(0, 0, w, h - strip);
	_caption.frame = NSMakeRect(10, h - strip + (strip - 17) / 2, w - 20, 17);
	if (!CGSizeEqualToSize(_artSize, CGSizeMake(w, h - strip)) && w > 0)
	{
		_artSize = CGSizeMake(w, h - strip);
		_art.layer.contents = TileArt(self.preset, _artSize);
	}
	PlaceBadge(_badge, 6, true, w);
	PlaceBadge(_activeBadge, 6, false, w);
}
- (void)setActive:(BOOL)active
{
	_active = active;
	[self updateBorder];
	_activeBadge.fill = Hex(kYellow);	// the shown game's (GTA VI's pink on its page)
	_activeBadge.needsDisplay = YES;
	_activeBadge.hidden = !active;
}
- (void)updateBorder
{
	self.layer.borderColor = (_active ? Hex(kYellow) : _hover ? Hex(0xFFFFFF, 0.55) : NSColor.blackColor).CGColor;
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; [self updateBorder]; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; [self updateBorder]; }
- (void)mouseDown:(NSEvent *)e { self.alphaValue = 0.85; }
- (void)mouseUp:(NSEvent *)e
{
	self.alphaValue = 1;
	if (NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) [self sendAction:self.action to:self.target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

// A GTA Online mode card (2026-10-29): its picture (ios/launcher/launcher-online-*.jpg, tools/make_online_art.swift)
// cropped as the GAMES cards' are (art: file, focus x, focus y, zoom), a caption strip, the launcher's yellow border and a
// SELECTED badge when picked
@interface MPLModeCard : NSControl
@property (nonatomic) BOOL selected;
- (instancetype)initWithArt:(NSArray *)art title:(NSString *)title;
@end
@implementation MPLModeCard
{
	NSArray *_crop;
	NSView *_art;
	NSTextField *_caption;
	MPLBadge *_badge;
	CGSize _artSize;
	BOOL _hover;
}
- (instancetype)initWithArt:(NSArray *)art title:(NSString *)title
{
	if (!(self = [super initWithFrame:NSZeroRect])) return nil;
	_crop = art;
	self.wantsLayer = YES;
	self.layer.backgroundColor = NSColor.blackColor.CGColor;
	self.layer.borderWidth = 2;
	self.layer.masksToBounds = YES;
	_art = [NSView new];
	_art.wantsLayer = YES;
	_art.layer.masksToBounds = YES;
	[self addSubview:_art];
	_caption = Label(Font(12.5, NSFontWeightBold), NSColor.whiteColor);
	_caption.stringValue = title;
	_badge = Badge(@"SELECTED", Hex(kYellow));
	[self addSubview:_caption];
	[self addSubview:_badge];
	self.selected = NO;
	[self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
	return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	const CGFloat w = size.width, h = size.height, strip = 32;
	_art.frame = NSMakeRect(0, 0, w, h - strip);
	_caption.frame = NSMakeRect(10, h - strip + (strip - 17) / 2, w - 20, 17);
	if (!CGSizeEqualToSize(_artSize, _art.frame.size) && w > 0)
	{
		_artSize = _art.frame.size;
		NSImage *picture = BundleImage(_crop[0]);
		const CGPoint focus = CGPointMake([_crop[1] doubleValue], [_crop[2] doubleValue]);
		const CGFloat zoom = [_crop[3] doubleValue];
		_art.layer.contents = Render(_artSize, ^(CGContextRef c) {
			if (picture) DrawFilled(picture, CGRectMake(0, 0, self->_artSize.width, self->_artSize.height), focus, zoom);
			const CGFloat stops[2] = { 0, 1 };
			LinearGradient(c, CGPointMake(0, self->_artSize.height * 0.7), CGPointMake(0, self->_artSize.height), @[Hex(0, 0), Hex(0, 0.45)], stops);
		});
	}
	PlaceBadge(_badge, 6, false, w);
}
- (void)setSelected:(BOOL)selected { _selected = selected; _badge.hidden = !selected; [self updateBorder]; }
- (void)updateBorder { self.layer.borderColor = (_selected ? Hex(kYellow) : _hover ? Hex(0xFFFFFF, 0.55) : NSColor.blackColor).CGColor; }
- (void)mouseEntered:(NSEvent *)e { _hover = YES; [self updateBorder]; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; [self updateBorder]; }
- (void)mouseDown:(NSEvent *)e { self.alphaValue = 0.85; }
- (void)mouseUp:(NSEvent *)e
{
	self.alphaValue = 1;
	if (NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) [self sendAction:self.action to:self.target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

// The GTA Online page's picture: the Diamond heist's planning table, shaded as the GAMES page's
static NSImage *OnlineHeroArt(CGSize size)
{
	NSImage *picture = BundleImage(@"launcher-online-hero.jpg");
	return Render(size, ^(CGContextRef c) {
		const CGFloat w = size.width, h = size.height;
		if (picture) DrawFilled(picture, CGRectMake(0, 0, w, h), CGPointMake(0.5, 0.45), 1);
		else
		{
			const CGFloat stops[3] = { 0, 0.6, 1 };
			LinearGradient(c, CGPointZero, CGPointMake(0, h), @[Hex(0x1A0B2E), Hex(0x7A1E6E), Hex(0xE0567A)], stops);
		}
		CGContextSetRGBFillColor(c, 0, 0, 0, 0.22);	// busier than the sunset: the text on it needs the help
		CGContextFillRect(c, CGRectMake(0, 0, w, h));
		HeroShade(c, w, h);
	});
}

// The Grand Theft Auto VI page's picture (2026-11-05): Vice City's skyline at dusk (the user's bg.jpg), shaded as the GAMES page's
static NSImage *Gta6HeroArt(CGSize size)
{
	NSImage *picture = BundleImage(@"launcher-gta6-hero.jpg");
	return Render(size, ^(CGContextRef c) {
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
	});
}

// The Play button: a white face with a gradient, Rockstar's yellow along its bottom edge, a soft shadow off the
// artwork, an icon before the label, a spinner while the game starts, and a shine that crosses it every few seconds
@interface MPLPlayButton : NSControl
- (void)setTitle:(NSString *)title symbol:(NSString *)symbol busy:(BOOL)busy;
@property (nonatomic) BOOL dimmed;	// nothing to play: greyed, no shine
@end
@implementation MPLPlayButton
{
	NSImageView *_face;
	NSView *_shineClip;
	CAGradientLayer *_shine;
	NSTextField *_label;
	NSProgressIndicator *_spinner;
	NSImage *_up, *_down;
	CGSize _faceSize;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = Hex(0, 0.55);
	shadow.shadowBlurRadius = 12;
	shadow.shadowOffset = NSMakeSize(0, -5);
	self.shadow = shadow;
	_face = [NSImageView new];
	_face.imageScaling = NSImageScaleAxesIndependently;
	_shineClip = [NSView new];
	_shineClip.wantsLayer = YES;
	_shineClip.layer.masksToBounds = YES;
	_shineClip.layer.cornerRadius = 5;
	_shine = [CAGradientLayer layer];
	_shine.colors = @[(__bridge id)Hex(0xFFFFFF, 0).CGColor, (__bridge id)Hex(0xFFFFFF, 0.85).CGColor, (__bridge id)Hex(0xFFFFFF, 0).CGColor];
	_shine.startPoint = CGPointMake(0, 0.5);
	_shine.endPoint = CGPointMake(1, 0.5);
	[_shineClip.layer addSublayer:_shine];
	[self addSubview:_face];
	[self addSubview:_shineClip];
	_label = Label(Font(19, NSFontWeightHeavy), Hex(0x111111));
	_label.alignment = NSTextAlignmentCenter;
	_spinner = [NSProgressIndicator new];
	_spinner.style = NSProgressIndicatorStyleSpinning;
	_spinner.controlSize = NSControlSizeSmall;
	_spinner.displayedWhenStopped = NO;
	_spinner.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
	[self addSubview:_label];
	[self addSubview:_spinner];
	return self;
}
- (BOOL)isFlipped { return YES; }
- (NSImage *)faceImage:(CGSize)s pressed:(BOOL)pressed
{
	return Render(s, ^(CGContextRef c) {
		const CGFloat r = 6;
		NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, s.width, s.height) xRadius:r yRadius:r];
		CGContextSaveGState(c);
		[shape addClip];
		const CGFloat stops[3] = { 0, 0.55, 1 };
		LinearGradient(c, CGPointZero, CGPointMake(0, s.height),
		               pressed ? @[Hex(0xD8D8D8), Hex(0xC9C9C9), Hex(0xB4B4B4)] : @[Hex(0xFFFFFF), Hex(0xF0F0F0), Hex(0xD2D2D2)], stops);
		[Hex(0xFFFFFF, pressed ? 0.25 : 0.95) setFill];	// the lit top edge
		NSRectFill(NSMakeRect(0, 1, s.width, 1));
		[Hex(kYellow) setFill];							// Rockstar's yellow along the bottom
		NSRectFill(NSMakeRect(0, s.height - 3, s.width, 3));
		[Hex(0, 0.18) setFill];
		NSRectFill(NSMakeRect(0, s.height - 4, s.width, 1));
		CGContextRestoreGState(c);
		NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(NSMakeRect(0, 0, s.width, s.height), 0.5, 0.5) xRadius:r - 0.5 yRadius:r - 0.5];
		rim.lineWidth = 1;
		[Hex(0, 0.45) setStroke];
		[rim stroke];
	});
}
- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	if (!CGSizeEqualToSize(_faceSize, size) && size.width > 0)
	{
		_faceSize = size;
		_up = [self faceImage:size pressed:NO];
		_down = [self faceImage:size pressed:YES];
		_face.frame = NSMakeRect(0, 0, size.width, size.height);
		_face.image = _up;
		_shineClip.frame = NSInsetRect(_face.frame, 1, 1);
		[self startShine];
	}
	[self layoutLabel];
}
- (void)layoutLabel
{
	const NSSize b = self.bounds.size;
	[_label sizeToFit];	// the cell's own measure (its insets, the icon's attachment)
	const CGFloat textW = _label.frame.size.width, textH = _label.frame.size.height;
	const CGFloat spin = _spinner.hidden ? 0 : 16 + 10;
	const CGFloat x = (b.width - textW - spin) / 2;
	_spinner.frame = NSMakeRect(x, (b.height - 2 - 16) / 2, 16, 16);
	_label.frame = NSMakeRect(x + spin, (b.height - 2 - textH) / 2, textW, textH);
}
- (void)startShine
{
	[_shine removeAllAnimations];
	const CGSize s = _shineClip.bounds.size;
	if (s.width <= 0) return;
	const CGFloat band = s.height * 1.6;
	_shine.frame = CGRectMake(-band * 1.5, -s.height, band, s.height * 3);
	_shine.transform = CATransform3DMakeRotation(-0.35, 0, 0, 1);
	if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion || _dimmed || !self.enabled) return;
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
		icon.image = Symbol(symbol, 14, NSFontWeightBold, Hex(0x111111));
		icon.bounds = CGRectMake(0, -1, icon.image.size.width, icon.image.size.height);
		[t appendAttributedString:[NSAttributedString attributedStringWithAttachment:icon]];
		[t appendAttributedString:Spaced(@"  ", Font(19, NSFontWeightHeavy), Hex(0x111111), 0)];
	}
	[t appendAttributedString:Spaced(title, Font(19, NSFontWeightHeavy), Hex(0x111111), 2.4)];
	_label.attributedStringValue = t;
	_spinner.hidden = !busy;
	if (busy) [_spinner startAnimation:nil]; else [_spinner stopAnimation:nil];
	[self layoutLabel];
}
- (void)setDimmed:(BOOL)dimmed
{
	_dimmed = dimmed;
	self.alphaValue = dimmed ? 0.6 : 1;
	[self startShine];
}
- (void)setEnabled:(BOOL)enabled { [super setEnabled:enabled]; [self startShine]; }	// 2026-10-28: off while a mod imports
- (void)mouseDown:(NSEvent *)e
{
	if (!self.enabled) return;
	_face.image = _down;
	NSEvent *up = [self.window nextEventMatchingMask:NSEventMaskLeftMouseUp];	// tracks until the button goes up
	_face.image = _up;
	if (NSPointInRect([self convertPoint:up.locationInWindow fromView:nil], self.bounds)) [self sendAction:self.action to:self.target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

// The notice in the corner ("Scan Complete!"). 2026-10-28: while a mod imports, how far (showProgress): the percentage,
// what it's on, the bytes, and Rockstar's yellow filling its bottom edge with a shine running along it, as on Play
@interface MPLToast : MPLFlipped
@property (nonatomic, copy) void (^onOpen)(NSString *title, NSString *body);	// a click: the whole message (2026-10-29)
- (void)showTitle:(NSString *)title body:(NSString *)body sticky:(BOOL)sticky;
- (void)showProgress:(double)at title:(NSString *)title step:(NSString *)step detail:(NSString *)detail;
- (void)hideIfPassing;
- (void)hide;
@property (nonatomic) NSRect home;	// where it shows (laid out by the window)
@end
@implementation MPLToast
{
	NSImageView *_icon;
	NSTextField *_title, *_body;
	NSTextField *_more;		// 2026-10-29: "Click to read it all", when the message is longer than the notice shows
	NSString *_fullBody;
	NSButton *_close;
	NSTextField *_percent, *_step, *_detail;	// the progress notice's
	NSView *_track, *_fill;
	CAGradientLayer *_shine;
	double _at;
	CGFloat _shineWidth;	// the bar's, when its shine started
	NSUInteger _generation;
	BOOL _sticky, _shown;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = Hex(0x1C1C1C).CGColor;
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = Hex(0, 0.6);
	shadow.shadowBlurRadius = 12;
	self.shadow = shadow;
	_icon = [NSImageView imageViewWithImage:RockstarMark(44)];
	_title = Label(Font(14, NSFontWeightBold), NSColor.whiteColor);
	_body = WrapLabel(Font(12.5, NSFontWeightRegular), Hex(0xC8C8C8), 4);
	_more = Label(Font(11.5, NSFontWeightSemibold), Hex(kYellow));
	_more.stringValue = @"Click to read it all ›";
	_more.hidden = YES;
	_close = [NSButton buttonWithImage:Symbol(@"xmark", 11, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(hide)];
	_close.bordered = NO;
	_percent = Label([NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightHeavy], Hex(kYellow));
	_percent.alignment = NSTextAlignmentRight;
	_step = Label(Font(12.5, NSFontWeightRegular), Hex(0xC8C8C8));
	_step.lineBreakMode = NSLineBreakByTruncatingHead;	// "…pack_1.zip › mpxmas_604490 (9 of 15)": the pack and the count tell
	_detail = Label([NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular], Hex(kGrey));
	_track = [NSView new];
	_track.wantsLayer = YES;
	_track.layer.backgroundColor = Hex(0xFFFFFF, 0.08).CGColor;
	_fill = [NSView new];
	_fill.wantsLayer = YES;
	_fill.layer.backgroundColor = Hex(kYellow).CGColor;
	_fill.layer.masksToBounds = YES;
	_shine = [CAGradientLayer layer];
	_shine.colors = @[(__bridge id)Hex(0xFFFFFF, 0).CGColor, (__bridge id)Hex(0xFFFFFF, 0.8).CGColor, (__bridge id)Hex(0xFFFFFF, 0).CGColor];
	_shine.startPoint = CGPointMake(0, 0.5);
	_shine.endPoint = CGPointMake(1, 0.5);
	[_fill.layer addSublayer:_shine];
	[_track addSubview:_fill];
	for (NSView *v in @[_icon, _title, _body, _more, _close, _percent, _step, _detail, _track]) [self addSubview:v];
	for (NSView *v in @[_percent, _step, _detail, _track]) v.hidden = YES;
	self.hidden = YES;
	return self;
}
// Whether the message is longer than the notice's four lines (then three and the hint to click)
- (BOOL)bodyOverflows
{
	const CGFloat width = self.bounds.size.width - 70 - 28;
	if (!_fullBody.length || width <= 0) return NO;
	const NSRect r = [_fullBody boundingRectWithSize:NSMakeSize(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
	                                     attributes:@{NSFontAttributeName: _body.font}];
	NSLayoutManager *lm = [NSLayoutManager new];
	return ceil(r.size.height) > ceil([lm defaultLineHeightForFont:_body.font] * 4) + 1;
}
- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	[self place];
}
- (void)place
{
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	const BOOL progress = !_track.hidden;	// its three lines in the middle
	_icon.frame = NSMakeRect(14, (h - 44) / 2, 44, 44);
	_title.frame = progress ? NSMakeRect(70, 20, w - 70 - 80, 18) : NSMakeRect(70, 10, w - 70 - 34, 18);
	const BOOL more = !progress && [self bodyOverflows];
	_more.hidden = !more;
	_body.maximumNumberOfLines = more ? 3 : 4;
	_body.frame = NSMakeRect(70, 30, w - 70 - 28, more ? h - 34 - 18 : h - 34);
	_more.frame = NSMakeRect(70, h - 25, w - 70 - 34, 16);
	_close.frame = NSMakeRect(w - 32, 2, 30, 30);
	_percent.frame = NSMakeRect(w - 16 - 64, 20, 64, 18);
	_step.frame = NSMakeRect(70, 42, w - 70 - 16, 17);
	_detail.frame = NSMakeRect(70, 61, w - 70 - 16, 16);
	_track.frame = NSMakeRect(0, h - 4, w, 4);
	_fill.frame = NSMakeRect(0, 0, round(w * _at), 4);
	if (w != _shineWidth) [self startShine];
}
- (void)startShine	// across the bar every 1.8 s; seen where it's yellow
{
	[_shine removeAllAnimations];
	const CGFloat w = _shineWidth = _track.bounds.size.width, band = 100;
	_shine.frame = CGRectMake(-band, 0, band, _track.bounds.size.height);
	if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion || _track.hidden || w <= 0) return;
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
- (void)setProgressShown:(BOOL)on
{
	if (_track.hidden == !on) return;
	for (NSView *v in @[_percent, _step, _detail, _track]) v.hidden = !on;
	for (NSView *v in @[_body, _close]) v.hidden = on;	// nothing to close: the import can't be stopped
	if (on) _more.hidden = YES;
	_at = 0;
	[self place];
	[self startShine];
}
- (NSRect)offscreen { NSRect r = self.home; r.origin.x = self.superview.bounds.size.width + 20; return r; }
- (void)slideIn
{
	_shown = YES;
	self.frame = [self offscreen];
	self.hidden = NO;
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
		ctx.duration = 0.3;
		ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
		self.animator.frame = self.home;
	}];
}
- (void)showTitle:(NSString *)title body:(NSString *)body sticky:(BOOL)sticky
{
	[self setProgressShown:NO];
	_title.stringValue = title ?: @"";
	_body.stringValue = body ?: @"";
	_body.toolTip = body;
	_fullBody = [body copy];
	_sticky = sticky;
	[self place];
	const NSUInteger generation = ++_generation;
	if (!_shown) [self slideIn];
	else self.frame = self.home;
	if (!sticky)
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			if (generation == self->_generation) [self hide];
		});
}
- (void)showProgress:(double)at title:(NSString *)title step:(NSString *)step detail:(NSString *)detail
{
	[self setProgressShown:YES];
	_title.stringValue = title ?: @"";
	_step.stringValue = step ?: @"";
	_step.toolTip = step;
	_detail.stringValue = detail ?: @"";
	_percent.stringValue = [NSString stringWithFormat:@"%d%%", (int)(at * 100)];
	_sticky = YES;
	++_generation;	// a passing notice's timer leaves it be
	if (!_shown) [self slideIn];	// (shown: left where it is, sliding in or not)
	if (at == _at) return;
	_at = at;
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
		ctx.duration = 0.2;
		ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
		self->_fill.animator.frame = NSMakeRect(0, 0, round(self->_track.bounds.size.width * at), self->_track.bounds.size.height);
	}];
}
- (void)rehome { if (_shown) self.frame = self.home; }
- (void)hide
{
	if (!_shown) return;
	_shown = NO;
	const NSUInteger generation = _generation;	// a notice shown while this one slides out stays
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
		ctx.duration = 0.22;
		self.animator.frame = [self offscreen];
	} completionHandler:^{
		if (generation == self->_generation && !self->_shown) self.hidden = YES;
	}];
}
- (void)hideIfPassing { if (!_sticky) [self hide]; }
- (void)mouseDown:(NSEvent *)e {}	// not through to the page behind
- (void)mouseUp:(NSEvent *)e	// 2026-10-29, the user: "After error when mods import - cannot open the message to read it fully"
{
	if (!_shown || !_track.hidden || !_fullBody.length) return;
	++_generation;	// it stays while it's read
	_sticky = YES;
	if (self.onOpen) self.onOpen(_title.stringValue, _fullBody);
}
- (void)resetCursorRects { if (_track.hidden && _fullBody.length) [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
@end

// A notice's whole message over the launcher (2026-10-29, as the iOS launcher's MPLMessage): its title, every line
// (selectable, scrolling), COPY and CLOSE; a click outside the card or Esc closes it
@interface MPLMessage : MPLFlipped
+ (MPLMessage *)showTitle:(NSString *)title body:(NSString *)body in:(NSView *)host;
@end
@implementation MPLMessage
{
	NSView *_card;
	NSImageView *_icon;
	NSTextField *_title;
	NSScrollView *_scroll;
	NSTextView *_text;
	MPLButton *_copy, *_close;
	NSString *_body;
}
+ (MPLMessage *)showTitle:(NSString *)title body:(NSString *)body in:(NSView *)host
{
	MPLMessage *m = [[MPLMessage alloc] initWithFrame:host.bounds];
	m->_body = [body copy];
	m->_title.stringValue = title ?: @"";
	NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
	para.paragraphSpacing = 6;
	[m->_text.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:body ?: @"" attributes:@{
		NSFontAttributeName: Font(13, NSFontWeightRegular), NSForegroundColorAttributeName: Hex(0xD8D8D8), NSParagraphStyleAttributeName: para }]];
	m.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	[host addSubview:m];
	[m layout];
	[m.window makeFirstResponder:m];
	return m;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = Hex(0x000000, 0.6).CGColor;
	_card = [MPLFlipped new];
	_card.wantsLayer = YES;
	_card.layer.backgroundColor = Hex(0x1C1C1C).CGColor;
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = Hex(0, 0.6);
	shadow.shadowBlurRadius = 16;
	_card.shadow = shadow;
	_icon = [NSImageView imageViewWithImage:RockstarMark(36)];
	_title = WrapLabel(Font(16, NSFontWeightBold), NSColor.whiteColor, 2);
	_text = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 400, 10)];
	_text.editable = NO;
	_text.selectable = YES;
	_text.drawsBackground = NO;
	_text.textContainerInset = NSMakeSize(0, 2);
	_text.textContainer.lineFragmentPadding = 0;
	_text.textContainer.widthTracksTextView = YES;
	_text.verticallyResizable = YES;
	_text.autoresizingMask = NSViewWidthSizable;
	_text.selectedTextAttributes = @{NSBackgroundColorAttributeName: Hex(kYellow, 0.35)};
	_scroll = [NSScrollView new];
	_scroll.drawsBackground = NO;
	_scroll.borderType = NSNoBorder;
	_scroll.hasVerticalScroller = YES;
	_scroll.autohidesScrollers = YES;
	_scroll.scrollerKnobStyle = NSScrollerKnobStyleLight;
	_scroll.documentView = _text;
	_copy = [MPLButton text:@"COPY" size:12 color:NSColor.whiteColor fill:Hex(0xFFFFFF, 0.12) border:nil target:self action:@selector(copyText)];
	_copy.toolTip = @"Copy the message";
	_close = [MPLButton text:@"CLOSE" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(close)];
	_close.keyEquivalent = @"\r";
	for (NSView *v in @[_icon, _title, _scroll, _copy, _close]) [_card addSubview:v];
	[self addSubview:_card];
	return self;
}
- (void)layout
{
	[super layout];
	const NSRect b = self.bounds;
	const CGFloat w = fmin(600, b.size.width - 48), pad = 24;
	const CGFloat titleH = LabelHeight(_title, w - pad * 2 - 50);
	[_text.layoutManager ensureLayoutForTextContainer:_text.textContainer];
	_text.frame = NSMakeRect(0, 0, w - pad * 2, 10);
	[_text.layoutManager ensureLayoutForTextContainer:_text.textContainer];
	const CGFloat textH = ceil([_text.layoutManager usedRectForTextContainer:_text.textContainer].size.height) + 6;
	const CGFloat head = pad + fmax(36, titleH) + 14, foot = 14 + 36 + pad;
	const CGFloat h = fmin(b.size.height - 48, head + textH + foot);
	_card.frame = NSMakeRect(round((b.size.width - w) / 2), round((b.size.height - h) / 2), w, h);
	_icon.frame = NSMakeRect(pad, pad, 36, 36);
	_title.frame = NSMakeRect(pad + 50, pad + (titleH < 36 ? (36 - titleH) / 2 : 0), w - pad * 2 - 50, titleH);
	_scroll.frame = NSMakeRect(pad, head, w - pad * 2, h - head - foot);
	_text.frame = NSMakeRect(0, 0, _scroll.contentSize.width, fmax(textH, _scroll.contentSize.height));
	_close.frame = NSMakeRect(w - pad - 110, h - pad - 36, 110, 36);
	_copy.frame = NSMakeRect(w - pad - 110 - 12 - 96, h - pad - 36, 96, 36);
}
- (void)copyText
{
	[NSPasteboard.generalPasteboard clearContents];
	[NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"%@\n%@", _title.stringValue, _body ?: @""] forType:NSPasteboardTypeString];
	_copy.attributedTitle = Spaced(@"COPIED", Font(12, NSFontWeightHeavy), Hex(kYellow), 1);
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self layout]; }	// the window resized: the card centred again
- (void)close { [self removeFromSuperview]; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)e
{
	if (e.keyCode == 53) [self close];	// Esc
	else [super keyDown:e];
}
- (void)cancelOperation:(id)sender { [self close]; }
- (void)mouseDown:(NSEvent *)e
{
	if (!NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], _card.frame)) [self close];
}
- (void)scrollWheel:(NSEvent *)e {}	// not through to the page behind
@end

// The first-start reminder (2026-11-10; launcher.mm's FreeNoteDue), as the iOS launcher's MPLFreeNote: the sealed title and note,
// the project's page with GitHub's mark (a click on its line opens it too), OPEN PAGE and OK (Return or Enter; Esc does the same).
// A click beside the card does nothing, and no key gets past it to the launcher (Enter there is Play).
@interface MPLFreeNote : MPLFlipped
+ (MPLFreeNote *)showIn:(NSView *)host;
@end
@implementation MPLFreeNote
{
	NSView *_card;
	NSTextField *_title, *_note, *_page;
	NSImageView *_mark;
	MPLButton *_open, *_ok;
	NSString *_link;
}
+ (MPLFreeNote *)showIn:(NSView *)host
{
	MPLFreeNote *m = [[MPLFreeNote alloc] initWithFrame:host.bounds];
	m.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	[host addSubview:m];
	[m layout];
	[m.window makeFirstResponder:m];
	return m;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = Hex(0x000000, 0.7).CGColor;
	_link = GithubLink();
	_card = [MPLFlipped new];
	_card.wantsLayer = YES;
	_card.layer.backgroundColor = Hex(0x1C1C1C).CGColor;
	NSShadow *shadow = [NSShadow new];
	shadow.shadowColor = Hex(0, 0.6);
	shadow.shadowBlurRadius = 16;
	_card.shadow = shadow;
	_title = WrapLabel(Font(19, NSFontWeightBold), NSColor.whiteColor, 0);
	_title.stringValue = compat_FnPart(1);
	_note = WrapLabel(Font(14, NSFontWeightRegular), Hex(0xD8D8D8), 0);
	_note.stringValue = compat_FnPart(0);
	for (NSView *v in @[_title, _note]) [_card addSubview:v];
	if (_link)
	{
		_mark = [NSImageView imageViewWithImage:GithubMark(26, NSColor.whiteColor) ?: [NSImage new]];
		_page = WrapLabel(Font(12, NSFontWeightRegular), Hex(kGrey), 0);
		NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:[compat_FnPart(2) stringByAppendingString:@"\n"]
			attributes:@{NSFontAttributeName: Font(12, NSFontWeightRegular), NSForegroundColorAttributeName: Hex(kGrey)}];
		[a appendAttributedString:[[NSAttributedString alloc] initWithString:FreeNoteAddress(_link)
			attributes:@{NSFontAttributeName: Font(15, NSFontWeightSemibold), NSForegroundColorAttributeName: Hex(kYellow)}]];
		_page.attributedStringValue = a;
		_page.toolTip = _link;
		[_page addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(openPage)]];
		_open = [MPLButton text:@"OPEN PAGE" size:12 color:NSColor.whiteColor fill:Hex(0xFFFFFF, 0.12) border:nil target:self action:@selector(openPage)];
		for (NSView *v in @[_mark, _page, _open]) [_card addSubview:v];
	}
	_ok = [MPLButton text:@"OK" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(close)];
	_ok.keyEquivalent = @"\r";
	[_card addSubview:_ok];
	[self addSubview:_card];
	return self;
}
- (void)layout
{
	[super layout];
	const NSRect b = self.bounds;
	const CGFloat w = fmin(560, b.size.width - 48), pad = 26, inner = w - pad * 2;
	const CGFloat titleH = LabelHeight(_title, inner), noteH = LabelHeight(_note, inner);
	CGFloat y = pad;
	_title.frame = NSMakeRect(pad, y, inner, titleH);
	y += titleH + 10;
	_note.frame = NSMakeRect(pad, y, inner, noteH);
	y += noteH;
	if (_page)
	{
		const CGFloat pageH = fmax(30, LabelHeight(_page, inner - 40));
		y += 18;
		_mark.frame = NSMakeRect(pad, y + round((pageH - 26) / 2), 26, 26);
		_page.frame = NSMakeRect(pad + 40, y, inner - 40, pageH);
		y += pageH;
	}
	y += 22;
	_ok.frame = NSMakeRect(w - pad - 110, y, 110, 36);
	_open.frame = NSMakeRect(w - pad - 110 - 12 - 130, y, 130, 36);
	y += 36 + pad;
	_card.frame = NSMakeRect(round((b.size.width - w) / 2), round((b.size.height - y) / 2), w, y);
	[self.window invalidateCursorRectsForView:self];
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self layout]; }	// the window resized: the card centred again
- (void)resetCursorRects
{
	if (_page) [self addCursorRect:[self convertRect:_page.bounds fromView:_page] cursor:NSCursor.pointingHandCursor];
}
- (void)openPage
{
	if (_link) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:_link]];
	[self close];
}
- (void)close
{
	if (!self.superview) return;
	FreeNoteSeen();
	[self removeFromSuperview];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)e
{
	if (e.keyCode == kVK_Escape || e.keyCode == kVK_Return || e.keyCode == kVK_ANSI_KeypadEnter) [self close];
}
- (void)cancelOperation:(id)sender { [self close]; }
- (void)mouseDown:(NSEvent *)e {}	// not through to the page behind
- (void)scrollWheel:(NSEvent *)e {}
@end

// A scroll view over a flipped document, transparent; sideways ones scroll with the wheel too
@interface MPLScroll : NSScrollView
@property (nonatomic) BOOL sideways;
@property (nonatomic, readonly) MPLFlipped *content;
@end
@implementation MPLScroll
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	_content = [MPLFlipped new];
	self.documentView = _content;
	self.drawsBackground = NO;
	self.hasVerticalScroller = YES;
	self.scrollerStyle = NSScrollerStyleOverlay;
	self.scrollerKnobStyle = NSScrollerKnobStyleLight;
	self.autohidesScrollers = YES;
	self.horizontalScrollElasticity = NSScrollElasticityNone;
	return self;
}
- (void)scrollWheel:(NSEvent *)e
{
	if (self.sideways && !e.hasPreciseScrollingDeltas && e.scrollingDeltaX == 0 && e.scrollingDeltaY != 0)
	{
		NSClipView *clip = self.contentView;
		NSPoint p = clip.bounds.origin;
		p.x = fmax(0, fmin(_content.frame.size.width - clip.bounds.size.width, p.x - e.scrollingDeltaY * 12));
		[clip scrollToPoint:p];
		[self reflectScrolledClipView:clip];
		return;
	}
	[super scrollWheel:e];
}
- (void)scrollToTop { [self.contentView scrollToPoint:NSZeroPoint]; [self reflectScrolledClipView:self.contentView]; }
@end

// ---------------------------------------------------------------- the window
@interface MPLWindow : NSWindow
@property (nonatomic, copy) BOOL (^onKey)(NSEvent *e);
@end
@implementation MPLWindow
- (void)keyDown:(NSEvent *)e
{
	if (self.onKey && self.onKey(e)) return;
	[super keyDown:e];
}
- (BOOL)performKeyEquivalent:(NSEvent *)e
{
	if (self.onKey && (e.modifierFlags & NSEventModifierFlagCommand) && self.onKey(e)) return YES;
	return [super performKeyEquivalent:e];
}
@end

@class MPLauncherMac;
// While the launcher is up before the game: Quit and the close button end the app (the game's own quit, its
// delegate's, needs the game running); after Exit Game: quitting is the launcher's Quit the game
@interface MPLAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (nonatomic, weak) MPLauncherMac *launcher;
@end

@interface MPLauncherMac : MPLFlipped
- (instancetype)initWithPlay:(void (^)(void))onPlay quit:(void (^)(void))onQuit;
- (void)quitTapped;
- (void)playTapped;
- (BOOL)key:(NSEvent *)e;
@property (nonatomic, readonly) BOOL resume;
@end

@implementation MPLAppDelegate
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app
{
	MPLauncherMac *l = self.launcher;
	if (l.resume) { [l quitTapped]; return NSTerminateCancel; }
	fprintf(stderr, "[launcher] quit\n");
	fflush(NULL);
	_exit(0);	// nothing has started yet: no game to close
}
- (BOOL)windowShouldClose:(NSWindow *)w
{
	MPLauncherMac *l = self.launcher;
	if (l.resume) [l playTapped];	// the red button after Exit Game: back to the game, as CONTINUE
	else { fprintf(stderr, "[launcher] closed\n"); fflush(NULL); _exit(0); }
	return NO;
}
@end

static void LauncherReplaced(MPLauncherMac *now);	// below: the window's launcher after a language pick
static NSView *LauncherShown(void);	// below: the window's launcher now

@implementation MPLauncherMac
{
	void (^_onPlay)(void);
	void (^_onQuit)(void);	// the launcher after Exit Game: the game waits behind it (resume mode)
	MPLauncherConfig *_config;
	MPLauncherConfig *_configV, *_config6;	// 2026-11-05: GTA V's and GTA VI's own (game batch 133b); _config is the shown game's
	NSInteger _gameShown;		// the sidebar's pick, which the tabs, the avatar and the accent follow: 0 GTA V, 1 GTA Online, 2 GTA VI
	NSInteger _tab, _category;
	BOOL _launching, _sidebarOpen;
	BOOL _quietScan;	// made again for a language pick (2026-10-31): the scan's notice was the first launcher's
	CGSize _heroSize;

	NSView *_hero, *_heroDim, *_sidebar, *_gameBar;
	NSImageView *_rstar, *_gameIcon, *_avatar;
	NSTextField *_gameTitle;
	NSButton *_sidebarButton;
	NSButton *_discordButton;	// 2026-11-03: the community's Discord (CommunityLink), above the sidebar button
	NSTextField *_discordTitle;
	NSButton *_githubButton;	// 2026-11-08: GitHub (GithubLink), above Discord
	NSTextField *_githubTitle;
	NSArray<NSButton *> *_tabs;

	MPLFlipped *_games, *_data, *_settings, *_mods;
	NSImageView *_logo;
	MPLPlayButton *_play;
	NSButton *_bench, *_next;
	MPLScroll *_tileScroll;
	NSArray<MPLTile *> *_tiles;

	NSArray<NSButton *> *_categoryButtons;
	NSTextField *_settingsHeader, *_panelTitle, *_panelDetail;
	MPLButton *_undo, *_shareSettings;
	MPLButton *_languageFolder;	// 2026-11-02: in Import / Export's place on Language
	MPLButton *_gta6Folder;		// 2026-11-08: and on GTA VI
	MPLScroll *_rows;

	NSTextField *_dataTitle, *_dataSubtitle;
	MPLButton *_files, *_importSave;
	NSButton *_savesBack;
	MPLScroll *_cards;
	NSDictionary *_scan;	// ready, archives, bytes, phone
	BOOL _showSaves;

	NSTextField *_modsTitle, *_modsSubtitle;
	MPLButton *_modsFolder, *_importMod;
	MPLScroll *_modsScroll;
	NSView *_modsTags;		// 2026-11-02: the tags over the list (ModTags), the one picked in _modsTag (nil: all)
	NSString *_modsTag;

	MPLToast *_toast;
	MPLMessage *__weak _message;	// 2026-10-29: a notice's whole message, while it's open
	BOOL _importing;		// IMPORT MOD at work (2026-10-28): the notice shows how far, IMPORT MOD and Play wait
	NSTimer *_importTimer;	// ... and reads how far ten times a second

	// GTA Online (2026-10-29): the sidebar's second game
	MPLFlipped *_online;
	NSImageView *_onlineIcon, *_onlineLogo;
	NSTextField *_onlineTitle, *_onlineWho, *_onlineNote, *_joinTitle, *_joinStatus;
	MPLPlayButton *_onlinePlay;
	NSButton *_onlineEdit;
	NSButton *_realOnline;	// batch 159: Rockstar's GTA Online (its own scripts) instead of the sandbox
	NSArray<MPLModeCard *> *_modeCards;
	NSInteger _onlineMode;		// kOnlineFreeRoam, kOnlineHost, kOnlineJoin
	MPLFlipped *_joinBox;
	MPLButton *_pasteInvite, *_enterCode;
	MPLScroll *_nearbyScroll;	// 2026-11-03: the rows, scrolled when they're more than the box has room for
	BOOL _nearbyFlash;
	NSMutableArray<NSButton *> *_nearbyRows;
	std::vector<OnlineNearby> _nearbyShown;
	std::string _joinInvite;	// the session Join plays into (a nearby one or a pasted invite)
	NSString *_joinLabel;
	NSTimer *_nearbyTimer;
	NSInteger _heroKind;		// the picture drawn: 0 GTA V's, 1 GTA Online's, 2 GTA VI's
	NSTextField *__weak _serverDetail;	// 2026-10-31: Settings › GTA Online's server row, kept current every second
	NSTimer *_serverTimer;

	// Grand Theft Auto VI (2026-11-05, game batch 133): the sidebar's third game; its page as GAMES since 2026-11-06 (the
	// presets on its own pictures, a BETA line under Play; its install, folder, start save and HUD switches: Settings › GTA VI)
	MPLFlipped *_gta6;
	NSImageView *_gta6Icon, *_gta6Logo;
	NSTextField *_gta6Title, *_gta6BetaWords;
	MPLFlipped *_gta6Beta;
	MPLBadge *_gta6BetaTag;
	MPLPlayButton *_gta6Play;
	MPLScroll *_gta6TileScroll;
	NSArray<MPLTile *> *_gta6Tiles;
	NSButton *_gta6Next;
	NSDictionary *_gta6Status;
	BOOL _gta6Launch;			// this Play starts GTA VI (MACPORT_GTA6)
}
- (instancetype)initWithPlay:(void (^)(void))onPlay quit:(void (^)(void))onQuit
{
	return [self initWithPlay:onPlay quit:onQuit config:nil];
}
// config: the settings of the launcher this one replaces (a language pick), its changes not yet saved with them
- (instancetype)initWithPlay:(void (^)(void))onPlay quit:(void (^)(void))onQuit config:(MPLauncherConfig *)config
{
	if (!(self = [super initWithFrame:NSMakeRect(0, 0, 1180, 680)])) return nil;
	_onPlay = [onPlay copy];
	_onQuit = [onQuit copy];
	_config = _configV = config ?: [MPLauncherConfig new];
	_quietScan = config != nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = NSColor.blackColor.CGColor;

	_hero = [NSView new];
	_hero.wantsLayer = YES;
	_hero.layer.contentsGravity = kCAGravityResizeAspectFill;
	_hero.layer.masksToBounds = YES;
	_heroDim = [NSView new];
	_heroDim.wantsLayer = YES;
	_heroDim.layer.backgroundColor = NSColor.blackColor.CGColor;
	_heroDim.alphaValue = 0;
	[self addSubview:_hero];
	[self addSubview:_heroDim];

	_games = [MPLFlipped new];
	_data = [MPLFlipped new];
	_settings = [MPLFlipped new];
	_mods = [MPLFlipped new];
	_online = [MPLFlipped new];
	_gta6 = [MPLFlipped new];
	for (NSView *p in @[_games, _data, _settings, _mods, _online, _gta6]) [self addSubview:p];
	[self buildGames];
	[self buildData];
	[self buildSettings];
	[self buildMods];
	[self buildOnline];
	[self buildGta6];

	// the sidebar over the pages (it opens over them); the window's traffic lights sit at its top
	_sidebar = [MPLFlipped new];
	_sidebar.wantsLayer = YES;
	_sidebar.layer.backgroundColor = NSColor.blackColor.CGColor;
	_sidebar.layer.masksToBounds = YES;
	_rstar = [NSImageView imageViewWithImage:RockstarMark(36)];
	_rstar.toolTip = @"Launcher";
	_gameIcon = [NSImageView imageViewWithImage:GameIcon()];
	_gameIcon.imageScaling = NSImageScaleProportionallyUpOrDown;
	_gameIcon.wantsLayer = YES;
	_gameIcon.layer.cornerRadius = 8;
	_gameIcon.layer.masksToBounds = YES;
	_gameIcon.toolTip = @"Grand Theft Auto V";
	[_gameIcon addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showGames)]];
	_gameBar = [NSView new];
	_gameBar.wantsLayer = YES;
	_gameBar.layer.backgroundColor = Hex(kYellow).CGColor;
	_gameTitle = Label(Font(14, NSFontWeightSemibold), NSColor.whiteColor);
	_gameTitle.stringValue = @"Grand Theft Auto V";
	_gameTitle.alphaValue = 0;
	_sidebarButton = [NSButton buttonWithImage:Symbol(@"sidebar.left", 17, NSFontWeightRegular, Hex(0xA0A0A0)) target:self action:@selector(toggleSidebar)];
	_sidebarButton.bordered = NO;
	_sidebarButton.toolTip = @"Sidebar";
	// 2026-10-29: made as the app icon above is (tools/make_online_art.swift), so the two logos are the same size
	_onlineIcon = [NSImageView imageViewWithImage:BundleImage(@"launcher-online-icon-mac.png") ?: GameIcon()];
	_onlineIcon.imageScaling = NSImageScaleProportionallyUpOrDown;
	_onlineIcon.wantsLayer = YES;
	_onlineIcon.layer.cornerRadius = 8;
	_onlineIcon.layer.masksToBounds = YES;
	_onlineIcon.toolTip = @"Grand Theft Auto Online";
	[_onlineIcon addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showOnline)]];
	_onlineTitle = Label(Font(14, NSFontWeightSemibold), NSColor.whiteColor);
	_onlineTitle.stringValue = @"Grand Theft Auto Online";	// 2026-11-08
	_onlineTitle.alphaValue = 0;
	// 2026-11-05: the third game, Grand Theft Auto VI (tools/make_gta6_art.swift: its logo in macOS's icon grid)
	_gta6Icon = [NSImageView imageViewWithImage:BundleImage(@"launcher-gta6-icon-mac.png") ?: GameIcon()];
	_gta6Icon.imageScaling = NSImageScaleProportionallyUpOrDown;
	_gta6Icon.wantsLayer = YES;
	_gta6Icon.layer.cornerRadius = 8;
	_gta6Icon.layer.masksToBounds = YES;
	_gta6Icon.toolTip = @"Grand Theft Auto VI";
	[_gta6Icon addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showGta6)]];
	_gta6Title = Label(Font(14, NSFontWeightSemibold), NSColor.whiteColor);
	_gta6Title.stringValue = @"Grand Theft Auto VI";
	_gta6Title.alphaValue = 0;
	_discordButton = [NSButton buttonWithImage:DiscordMark(21, Hex(0xA0A0A0)) ?: Symbol(@"bubble.left.and.bubble.right.fill", 17, NSFontWeightRegular, Hex(0xA0A0A0))
	                                     target:self action:@selector(openDiscord)];
	_discordButton.bordered = NO;
	_discordButton.toolTip = @"Discord";
	_discordButton.hidden = !CommunityLink();
	_discordTitle = Label(Font(14, NSFontWeightSemibold), NSColor.whiteColor);
	_discordTitle.stringValue = @"Discord";
	_discordTitle.alphaValue = 0;
	_discordTitle.hidden = _discordButton.hidden;
	_githubButton = [NSButton buttonWithImage:GithubMark(21, Hex(0xA0A0A0)) ?: [NSImage new] target:self action:@selector(openGithub)];	// 2026-11-08
	_githubButton.bordered = NO;
	_githubButton.toolTip = @"GitHub";
	_githubButton.hidden = !GithubLink();
	_githubTitle = Label(Font(14, NSFontWeightSemibold), NSColor.whiteColor);
	_githubTitle.stringValue = @"GitHub";
	_githubTitle.alphaValue = 0;
	_githubTitle.hidden = _githubButton.hidden;
	for (NSView *s in @[_rstar, _gameIcon, _onlineIcon, _gta6Icon, _gameBar, _gameTitle, _onlineTitle, _gta6Title, _githubButton, _githubTitle, _discordButton, _discordTitle, _sidebarButton]) [_sidebar addSubview:s];
	[self addSubview:_sidebar];

	NSMutableArray *tabs = [NSMutableArray array];
	for (NSNumber *n in @[@(kTabGames), @(kTabMods), @(kTabData), @(kTabSettings)])
	{
		NSButton *b = [NSButton buttonWithTitle:@"" target:self action:@selector(tabTapped:)];
		b.bordered = NO;
		b.tag = n.integerValue;
		b.toolTip = [NSString stringWithFormat:@"%@ (⌘%lu)", TabTitle(b.tag).capitalizedString, (unsigned long)tabs.count + 1];
		[tabs addObject:b];
		[self addSubview:b];
	}
	_tabs = tabs;
	_avatar = [NSImageView imageViewWithImage:GameIcon()];
	_avatar.imageScaling = NSImageScaleProportionallyUpOrDown;
	_avatar.wantsLayer = YES;
	_avatar.layer.borderColor = Hex(0xFFFFFF, 0.8).CGColor;
	_avatar.layer.borderWidth = 1;
	_avatar.layer.masksToBounds = YES;
	[_avatar addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showData)]];
	[self addSubview:_avatar];

	_toast = [MPLToast new];
	__weak MPLauncherMac *weakSelf = self;
	_toast.onOpen = ^(NSString *title, NSString *body) { [weakSelf showMessage:title body:body]; };	// 2026-10-29
	[self addSubview:_toast];

	[self selectTab:kTabGames animated:NO];
	[self refreshPresets];
	[self scan];
	return self;
}
- (BOOL)resume { return _onQuit != nil; }
- (void)viewDidEndLiveResize
{
	[super viewDidEndLiveResize];
	_heroSize = CGSizeZero;	// drawn again at the new size (during the drag the old one is stretched)
	[self layoutAll];
}
- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	[self layoutAll];
}

// ------------------------------------------------ layout
- (void)layoutAll
{
	const CGFloat W = self.bounds.size.width, H = self.bounds.size.height, side = 78;
	const CGRect content = CGRectMake(side, 0, W - side, H);
	_hero.frame = content;
	_heroDim.frame = content;
	const BOOL online = _tab == kTabOnline, gta6 = _gameShown == 2;	// GTA VI's picture behind its Data and Settings too
	const NSInteger heroKind = online ? 1 : gta6 ? 2 : 0;
	if (!self.inLiveResize && (!CGSizeEqualToSize(_heroSize, content.size) || _heroKind != heroKind) && content.size.width > 0)
	{
		_heroSize = content.size;
		_heroKind = heroKind;
		_hero.layer.contents = online ? OnlineHeroArt(content.size) : gta6 ? Gta6HeroArt(content.size) : HeroArt(content.size);
	}
	_sidebar.frame = NSMakeRect(0, 0, _sidebarOpen ? side + 190 : side, H);
	const CGFloat top = 22;
	_rstar.frame = NSMakeRect((side - 36) / 2, top + 30, 36, 36);
	_gameIcon.frame = NSMakeRect((side - 38) / 2, top + 104, 38, 38);
	_onlineIcon.frame = NSMakeRect((side - 38) / 2, top + 156, 38, 38);
	_gta6Icon.frame = NSMakeRect((side - 38) / 2, top + 208, 38, 38);
	_gameBar.frame = NSMakeRect(3, top + (_gameShown == 1 ? 162 : _gameShown == 2 ? 214 : 110), 3, 26);
	_gameTitle.frame = NSMakeRect(side - 4, top + 113, 180, 20);
	_onlineTitle.frame = NSMakeRect(side - 4, top + 165, 180, 20);
	_gta6Title.frame = NSMakeRect(side - 4, top + 217, 180, 20);
	_sidebarButton.frame = NSMakeRect((side - 40) / 2, H - 14 - 40, 40, 40);
	_discordButton.frame = NSOffsetRect(_sidebarButton.frame, 0, -46);
	_discordTitle.frame = NSMakeRect(side - 4, NSMinY(_discordButton.frame) + 10, 180, 20);
	_githubButton.frame = NSOffsetRect(_discordButton.frame, 0, -46);	// 2026-11-08
	_githubTitle.frame = NSMakeRect(side - 4, NSMinY(_githubButton.frame) + 10, 180, 20);

	const CGFloat right = W - 22;
	_avatar.frame = NSMakeRect(right - 32, top - 4, 32, 32);
	_avatar.layer.cornerRadius = 16;
	CGFloat x = right - 32 - 26;
	for (NSButton *t in _tabs.reverseObjectEnumerator)
	{
		if (t.hidden) continue;	// GTA VI has no MODS
		const CGFloat w = t.attributedTitle.size.width + 10;
		t.frame = NSMakeRect(x - w, top - 8, w, 40);
		x -= w + 22;
	}
	_games.frame = content;
	_online.frame = content;
	_gta6.frame = content;
	[self layoutOnline:content.size];
	[self layoutGta6:content.size];
	const CGRect page = CGRectMake(side, top + 50, W - side - 6, H - top - 50 - 14);
	_data.frame = page;
	_settings.frame = page;
	_mods.frame = page;
	[self layoutGames:content.size];
	[self layoutData];
	[self layoutSettings];
	[self layoutMods];

	const CGSize ts = CGSizeMake(360, 100);
	_toast.home = NSMakeRect(W - 16 - ts.width, H - 16 - ts.height, ts.width, ts.height);
	[_toast setFrameSize:ts];
	[_toast rehome];
}
// A notice's whole message (2026-10-29): MPLMessage over the launcher
- (void)showMessage:(NSString *)title body:(NSString *)body
{
	[_message close];
	_message = [MPLMessage showTitle:title body:body in:self];
}
- (void)toggleSidebar
{
	_sidebarOpen = !_sidebarOpen;
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
		ctx.duration = 0.25;
		ctx.allowsImplicitAnimation = YES;
		self->_gameTitle.animator.alphaValue = self->_sidebarOpen ? 1 : 0;
		self->_onlineTitle.animator.alphaValue = self->_sidebarOpen ? 1 : 0;
		self->_gta6Title.animator.alphaValue = self->_sidebarOpen ? 1 : 0;
		self->_discordTitle.animator.alphaValue = self->_sidebarOpen ? 1 : 0;
		self->_githubTitle.animator.alphaValue = self->_sidebarOpen ? 1 : 0;	// 2026-11-08
		self->_sidebar.animator.frame = NSMakeRect(0, 0, self->_sidebarOpen ? 78 + 190 : 78, self.bounds.size.height);
	}];
}

- (void)openDiscord
{
	if (NSString *link = CommunityLink())
		[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:link]];
}
- (void)openGithub	// 2026-11-08
{
	if (NSString *link = GithubLink())
		[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:link]];
}

// ------------------------------------------------ tabs
- (void)tabTapped:(NSButton *)b { [self selectTab:b.tag animated:YES]; }	// GAMES while GTA VI is shown: its page (selectTab)
- (void)showGames { [self showGame:0]; [self selectTab:kTabGames animated:YES]; }
- (void)showOnline { [self showGame:1]; [self selectTab:kTabOnline animated:YES]; }
// 2026-11-05 (game batch 133b): the sidebar's pick, as launcher.mm's (iOS) showGame: GTA VI's own Settings and Data, no MODS, the
// round picture and the accent its own; a change not yet saved is saved as the game changes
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
	_avatar.image = (game == 2 ? BundleImage(@"launcher-gta6-icon.png") : game == 1 ? BundleImage(@"launcher-online-icon.png") : nil) ?: GameIcon();	// the square ones: a circle crops them
	_avatar.toolTip = game == 2 ? @"Grand Theft Auto VI" : game == 1 ? @"GTA Online" : @"Grand Theft Auto V";
	_gameBar.layer.backgroundColor = Hex(kYellow).CGColor;
	for (NSButton *t in _tabs) t.hidden = gta6 && t.tag == kTabMods;	// its mods are its install, no MODS page
	[self layoutAll];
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
	// 2026-11-05: the page and the game agree: GAMES while GTA VI is shown is its page (no MODS there), Online's GAMES is GTA V's,
	// GTA VI's page or Online's picks that game
	if ((tab == kTabGames || tab == kTabMods) && _gameShown == 2) tab = kTabGta6;
	else if (tab == kTabGames && _gameShown == 1) [self showGame:0];
	if (tab == kTabGta6 && _gameShown != 2) [self showGame:2];
	if (tab == kTabOnline && _gameShown != 1) [self showGame:1];
	_tab = tab;
	for (NSButton *t in _tabs)
		t.attributedTitle = Spaced(TabTitle(t.tag), Font(15, NSFontWeightBold), t.tag == tab || (t.tag == kTabGames && tab == kTabGta6) ? NSColor.whiteColor : Hex(0xFFFFFF, 0.62), 1.4);
	if (tab == kTabData)
	{
		_showSaves = NO;	// the DATA tab (again) shows the cards
		[self reloadData];
	}
	if (tab == kTabMods) [self reloadMods];
	if (tab != kTabGames) [_toast hideIfPassing];
	if (tab == kTabSettings && _onQuit) [self settingsLocked];	// shown, but read-only (below)
	if (tab == kTabOnline) [self reloadOnline];
	if (tab == kTabGta6) [self reloadGta6];
	online_browse(tab == kTabOnline);	// nearby sessions, while the Online page shows
	NSDictionary<NSNumber *, NSView *> *pages = @{@(kTabGames): _games, @(kTabData): _data, @(kTabSettings): _settings, @(kTabMods): _mods,
	                                              @(kTabOnline): _online, @(kTabGta6): _gta6};
	for (NSNumber *k in pages) pages[k].hidden = NO;
	void (^apply)(void) = ^{
		for (NSNumber *k in pages) (animated ? pages[k].animator : pages[k]).alphaValue = k.integerValue == tab;
		(animated ? self->_heroDim.animator : self->_heroDim).alphaValue = tab == kTabGames || tab == kTabOnline || tab == kTabGta6 ? 0 : 0.84;
	};
	if (animated)
		[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) { ctx.duration = 0.2; apply(); }
		                    completionHandler:^{ for (NSNumber *k in pages) pages[k].hidden = self->_tab != k.integerValue; }];
	else
	{
		apply();
		for (NSNumber *k in pages) pages[k].hidden = tab != k.integerValue;
	}
	_rows.alphaValue = _onQuit ? 0.45 : 1;	// resume mode: read-only, see settingsLocked
	[self layoutAll];
	[self.window makeFirstResponder:self];
}
- (BOOL)acceptsFirstResponder { return YES; }

// ------------------------------------------------ keys
- (BOOL)key:(NSEvent *)e
{
	if ([self.window.firstResponder isKindOfClass:NSTextView.class]) return NO;	// typing in a field
	const BOOL cmd = (e.modifierFlags & NSEventModifierFlagCommand) != 0;
	if (cmd)
	{
		NSString *c = e.charactersIgnoringModifiers;
		if (c.length == 1 && [c characterAtIndex:0] >= '1' && [c characterAtIndex:0] <= '4')
		{
			[self selectTab:_tabs[[c characterAtIndex:0] - '1'].tag animated:YES];
			return YES;
		}
		return NO;
	}
	switch (e.keyCode)
	{
	case kVK_Return: case kVK_ANSI_KeypadEnter:
		if (_tab == kTabOnline) { [self onlinePlayTapped]; return YES; }
		if (_tab == kTabGta6) { [self gta6PlayTapped]; return YES; }
		if (_tab != kTabGames) return NO;
		[self playTapped];
		return YES;
	case kVK_Escape:
		if (_tab == kTabData && _showSaves) [self hideSaves];
		else if (_sidebarOpen) [self toggleSidebar];
		else if (_tab != kTabGames && _tab != kTabOnline && _tab != kTabGta6) [self selectTab:kTabGames animated:YES];
		else [_toast hide];
		return YES;
	default:
		return NO;
	}
}

// ------------------------------------------------ GAMES
- (void)buildGames
{
	_logo = [NSImageView imageViewWithImage:LogoImage()];
	_logo.imageScaling = NSImageScaleProportionallyUpOrDown;
	[_games addSubview:_logo];
	_play = [MPLPlayButton new];
	[_play setTitle:_onQuit ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	_play.target = self;
	_play.action = @selector(playTapped);
	_play.toolTip = _onQuit ? @"Back to the game (Return)" : @"Start the game (Return)";
	[_games addSubview:_play];
	// after Exit Game (resume mode) the link under Play quits instead: the game is still loaded
	_bench = [NSButton buttonWithTitle:@"" target:self action:_onQuit ? @selector(quitTapped) : @selector(benchmarkTapped)];
	_bench.bordered = NO;
	NSMutableAttributedString *link = [Spaced(_onQuit ? @"Quit the game " : @"Run the benchmark ", Font(13, NSFontWeightMedium), NSColor.whiteColor, 0) mutableCopy];
	NSTextAttachment *arrow = [NSTextAttachment new];
	arrow.image = Symbol(_onQuit ? @"xmark.square" : @"arrow.up.forward.square", 11, NSFontWeightRegular, NSColor.whiteColor);
	[link appendAttributedString:[NSAttributedString attributedStringWithAttachment:arrow]];
	_bench.attributedTitle = link;
	_bench.toolTip = _onQuit ? @"Closes Grand Theft Auto V" : @"Starts the game's built-in benchmark once, with these settings";
	[_games addSubview:_bench];

	_tileScroll = [MPLScroll new];
	_tileScroll.sideways = YES;
	_tileScroll.hasVerticalScroller = NO;
	_tileScroll.hasHorizontalScroller = NO;
	_tileScroll.verticalScrollElasticity = NSScrollElasticityNone;
	NSMutableArray *tiles = [NSMutableArray array];
	for (NSDictionary *p in Presets())
	{
		MPLTile *t = [[MPLTile alloc] initWithPreset:p];
		t.target = self;
		t.action = @selector(tileTapped:);
		t.toolTip = PresetCaption(p);
		[_tileScroll.content addSubview:t];
		[tiles addObject:t];
	}
	_tiles = tiles;
	[_games addSubview:_tileScroll];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tilesScrolled) name:NSViewBoundsDidChangeNotification object:_tileScroll.contentView];
	_tileScroll.contentView.postsBoundsChangedNotifications = YES;

	_next = [NSButton buttonWithImage:Symbol(@"chevron.right", 15, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(nextTiles)];
	_next.bordered = NO;
	_next.wantsLayer = YES;
	_next.layer.backgroundColor = Hex(0x111111, 0.85).CGColor;
	_next.layer.cornerRadius = 19;
	_next.layer.borderColor = Hex(0xFFFFFF, 0.25).CGColor;
	_next.layer.borderWidth = 1;
	_next.toolTip = @"More presets";
	[_games addSubview:_next];
}
// The GAMES page's places, which the GTA Online page takes as well (2026-10-29, the user: the two pages alike): the
// logo's box (by the GTA V logo's proportions), Play, the link under it, and the cards' left edge, top and height
struct MPLGamePlaces { CGRect logo, play, link; CGFloat cardsX, cardTop, cardH; };
- (MPLGamePlaces)gamePlaces:(CGSize)size
{
	const CGFloat W = size.width, H = size.height;
	const CGSize logoSize = _logo.image.size;
	const CGFloat logoW = fmin(300, W * 0.27), logoH = logoW * logoSize.height / fmax(1, logoSize.width);
	const CGFloat btnW = logoW * 0.9, btnH = 54;
	const CGFloat block = logoH + 22 + btnH + 6 + 30;
	const CGFloat y = fmax(64, (H - block) / 2 + 14);
	MPLGamePlaces p;
	p.logo = NSMakeRect(40, y, logoW, logoH);
	p.play = NSMakeRect(40 + (logoW - btnW) / 2, y + logoH + 22, btnW, btnH);
	p.link = NSMakeRect(p.play.origin.x - 10, NSMaxY(p.play) + 8, btnW + 20, 26);
	p.cardsX = 40 + logoW + 44;
	p.cardH = fmin(300, H * 0.46);
	p.cardTop = fmax(80, (H - p.cardH) / 2 - 2);
	return p;
}
- (void)layoutGames:(CGSize)size
{
	const CGFloat W = size.width;
	const MPLGamePlaces p = [self gamePlaces:size];
	_logo.frame = p.logo;
	_play.frame = p.play;
	_bench.frame = p.link;

	const CGFloat tilesX = p.cardsX, tileH = p.cardH, tileTop = p.cardTop;
	_tileScroll.frame = NSMakeRect(tilesX, tileTop - 6, W - tilesX, tileH + 12);
	CGFloat x = 0;
	for (MPLTile *t in _tiles)
	{
		const CGFloat w = [t.preset[@"wide"] boolValue] ? tileH * 1.28 : tileH * 0.80;
		t.frame = NSMakeRect(x, 6, w, tileH);
		x += w + 14;
	}
	_tileScroll.content.frame = NSMakeRect(0, 0, x + 20, tileH + 12);
	_next.frame = NSMakeRect(W - 28 - 19, tileTop + (tileH - 32) / 2 - 19, 38, 38);
	[self tilesScrolled];
}
- (void)tilesScrolled	// GAMES's row and GTA VI's (2026-11-06): each arrow goes at its row's end
{
	for (NSArray *row in @[@[_tileScroll ?: NSNull.null, _next ?: NSNull.null], @[_gta6TileScroll ?: NSNull.null, _gta6Next ?: NSNull.null]])
	{
		if (row[0] == NSNull.null || row[1] == NSNull.null) continue;
		MPLScroll *scroll = row[0];
		NSClipView *clip = scroll.contentView;
		((NSButton *)row[1]).hidden = clip.bounds.origin.x + clip.bounds.size.width >= scroll.content.frame.size.width - 4;
	}
}
- (void)nextTiles { [self nextTilesIn:_tileScroll tiles:_tiles]; }
- (void)nextTilesIn:(MPLScroll *)scroll tiles:(NSArray<MPLTile *> *)tiles
{
	NSClipView *clip = scroll.contentView;
	const CGFloat maxX = fmax(0, scroll.content.frame.size.width - clip.bounds.size.width);
	CGFloat target = maxX;
	for (MPLTile *t in tiles)	// the first card that isn't fully in view
		if (NSMaxX(t.frame) > clip.bounds.origin.x + clip.bounds.size.width - 40) { target = fmin(maxX, t.frame.origin.x); break; }
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
		ctx.duration = 0.3;
		clip.animator.boundsOrigin = NSMakePoint(target, 0);
	} completionHandler:^{ [scroll reflectScrolledClipView:clip]; [self tilesScrolled]; }];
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
	NSArray<NSString *> *capped = p[@"capped"];
	NSString *kept = capped.count ? [NSString stringWithFormat:@" Kept to this Mac's memory: %@.", [capped componentsJoinedByString:@", "]] : @"";
	[_toast showTitle:[NSString stringWithFormat:@"%@ selected", p[@"name"]]
	             body:[NSString stringWithFormat:@"Made for this %@ (%@ GPU class, %d GB of memory).%@ %@", DeviceName(), GpuClassName(GpuClass()), RamGB(), kept, note]
	           sticky:NO];
}
- (void)refreshPresets	// the card whose values all match lights up; none matching is Custom. GTA VI's page has the same
{						// cards (2026-11-06): both rows follow the shown game's settings (_config)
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
				if (s.available && !SameValue(s.value, PresetValue(t.preset, key))) { all = NO; break; }
			}
			if (all && !match) match = t;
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
		fprintf(stderr, "[launcher] continue\n");
		void (^onPlay)(void) = _onPlay;
		_onPlay = nil;
		_onQuit = nil;
		if (onPlay) onPlay();
		return;
	}
	if (_scan && ![_scan[@"ready"] boolValue])
	{
		[_toast showTitle:@"No game data" body:@"The data folder has no common.rpf any more. Start the game again to pick the GTAV folder." sticky:YES];
		return;
	}
	_launching = YES;
	[_play setTitle:benchmark ? @"BENCHMARK" : @"LAUNCHING" symbol:nil busy:YES];
	Gta6SetLaunch(_gta6Launch);	// 2026-11-05 (game batch 133): GTA VI's Play, or GTA V's (and GTA Online's) without its mods
	if (_gta6Launch) fprintf(stderr, "[launcher] Grand Theft Auto VI\n");
	NSString *failed = [_config saveWithBenchmark:benchmark];
	if (failed) fprintf(stderr, "[launcher] not saved: %s\n", failed.UTF8String);
	macwin_set_metal_hud([_config[@"metalhud"].value isEqualToString:@"1"]);
	fprintf(stderr, "[launcher] %s\n", benchmark ? "benchmark" : "play");
	void (^onPlay)(void) = _onPlay;
	_onPlay = nil;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (onPlay) onPlay(); });	// the spinner shows first
}

// ------------------------------------------------ GTA ONLINE (2026-10-29, game batch 99)
// The sandbox: the Online character, no story, the trainer; alone, hosting a session (this Mac is its server) or joining
// one (nearby on the network, or an invite pasted). Play starts the game in that mode (compat_SetOnlineMode).
- (void)buildOnline
{
	_onlineLogo = [NSImageView imageViewWithImage:BundleImage(@"launcher-online-logo.png") ?: LogoImage()];
	_onlineLogo.imageScaling = NSImageScaleProportionallyUpOrDown;
	_onlineWho = WrapLabel(Font(13, NSFontWeightSemibold), NSColor.whiteColor, 2);
	_onlineWho.alignment = NSTextAlignmentCenter;	// under Play, where the GAMES page has its link
	NSShadow *legible = [NSShadow new];
	legible.shadowColor = Hex(0, 0.9);
	legible.shadowBlurRadius = 4;
	_onlineWho.shadow = legible;
	_onlinePlay = [MPLPlayButton new];
	_onlinePlay.target = self;
	_onlinePlay.action = @selector(onlinePlayTapped);
	_onlineEdit = [NSButton buttonWithTitle:@"" target:self action:@selector(editCharacterTapped)];
	_onlineEdit.bordered = NO;
	NSMutableAttributedString *link = [Spaced(@"Edit your character ", Font(13, NSFontWeightMedium), NSColor.whiteColor, 0) mutableCopy];
	NSTextAttachment *arrow = [NSTextAttachment new];
	arrow.image = Symbol(@"person.crop.circle", 12, NSFontWeightRegular, NSColor.whiteColor);
	[link appendAttributedString:[NSAttributedString attributedStringWithAttachment:arrow]];
	_onlineEdit.attributedTitle = link;
	_onlineEdit.toolTip = @"Starts the game in the character creator";
	for (NSView *v in @[_onlineLogo, _onlineWho, _onlinePlay, _onlineEdit]) [_online addSubview:v];

	// the pictures are landscape: Free Roam's from its top (its corner has a logo of its own), the others centred
	NSMutableArray *cards = [NSMutableArray array];
	NSArray *specs = @[@[@[@"launcher-online-freeroam.jpg", @0.31, @0.0, @1.4], @"Free Roam: just you"],
	                   @[@[@"launcher-online-host.jpg", @0.5, @0.4, @1.0], @"Host a session: friends join you"],
	                   @[@[@"launcher-online-join.jpg", @0.5, @0.4, @1.0], @"Join a session"]];
	for (NSArray *spec in specs)
	{
		MPLModeCard *c = [[MPLModeCard alloc] initWithArt:spec[0] title:spec[1]];
		c.tag = kOnlineFreeRoam + (NSInteger)cards.count;
		c.target = self;
		c.action = @selector(modeTapped:);
		[_online addSubview:c];
		[cards addObject:c];
	}
	_modeCards = cards;
	_onlineNote = WrapLabel(Font(12.5, NSFontWeightRegular), Hex(0xFFFFFF, 0.9), 4);
	_onlineNote.drawsBackground = YES;
	_onlineNote.backgroundColor = Hex(0x0E0E0E, 0.82);
	[_online addSubview:_onlineNote];
	// batch 159: Rockstar's GTA Online's switch (RealOnlineOn), a checkbox under the cards
	_realOnline = [NSButton buttonWithTitle:@"" target:self action:@selector(realOnlineTapped)];
	_realOnline.bordered = NO;
	_realOnline.wantsLayer = YES;
	_realOnline.layer.backgroundColor = Hex(0x0E0E0E, 0.82).CGColor;
	_realOnline.layer.cornerRadius = 7;
	_realOnline.toolTip = @"GTA Online's own scripts instead of the sandbox";
	[_online addSubview:_realOnline];
	_realOnline.hidden = YES;	// batch 162: the only GTA Online now, no switch

	_joinBox = [MPLFlipped new];
	_joinBox.wantsLayer = YES;
	_joinBox.layer.backgroundColor = Hex(0x0E0E0E, 0.86).CGColor;
	_joinBox.layer.cornerRadius = 8;
	_joinTitle = Label(Font(11, NSFontWeightHeavy), Hex(0xFFFFFF, 0.6));
	_joinTitle.attributedStringValue = Spaced(@"NEARBY SESSIONS", Font(11, NSFontWeightHeavy), Hex(0xFFFFFF, 0.6), 1.2);
	_joinStatus = WrapLabel(Font(12, NSFontWeightRegular), Hex(0xFFFFFF, 0.8), 3);
	_pasteInvite = [MPLButton text:@"PASTE INVITE" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(pasteInviteTapped)];
	_pasteInvite.toolTip = @"A session code or an invite a friend sent you, copied (⌘V works too)";
	// batch 103: the host's session code, typed
	_enterCode = [MPLButton text:@"ENTER CODE" size:12 color:NSColor.whiteColor fill:Hex(0xFFFFFF, 0.12) border:nil target:self action:@selector(enterCodeTapped)];
	_enterCode.toolTip = @"The code a friend's GTA Online page shows, like K7Q2-M9XD-4PWA";
	// 2026-11-03 (testers: "When there are many rooms ... we can't see the content at the bottom"): the sessions scroll
	_nearbyScroll = [MPLScroll new];
	for (NSView *v in @[_joinTitle, _nearbyScroll, _joinStatus, _pasteInvite, _enterCode]) [_joinBox addSubview:v];
	[_online addSubview:_joinBox];
	_nearbyRows = [NSMutableArray array];
	_onlineMode = kOnlineFreeRoam;
}

- (void)reloadOnline
{
	NSString *name = OnlineCharacterName();
	const BOOL real = RealOnlineOn();	// batch 159
	_onlineWho.stringValue = real ? @"GTA Online's own character: made in its creator the first time."
	                       : name ? [NSString stringWithFormat:@"Playing as %@", name]
	                              : @"First time: you'll create your character first.";
	_onlineEdit.hidden = name == nil || real;
	NSMutableAttributedString *box = [NSMutableAttributedString new];
	NSTextAttachment *tick = [NSTextAttachment new];
	tick.image = Symbol(real ? @"checkmark.square.fill" : @"square", 14, NSFontWeightSemibold, NSColor.whiteColor);
	[box appendAttributedString:[NSAttributedString attributedStringWithAttachment:tick]];
	[box appendAttributedString:Spaced([@"  " stringByAppendingString:RealOnlineTitle()], Font(13, NSFontWeightSemibold), NSColor.whiteColor, 0)];
	_realOnline.attributedTitle = box;
	const BOOL storyRunning = _onQuit && compat_OnlineMode() == 0 && !compat_OnlineFreemode();
	[_onlinePlay setTitle:_onQuit && !storyRunning ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	_onlinePlay.dimmed = storyRunning;
	for (MPLModeCard *c in _modeCards) c.selected = c.tag == _onlineMode;
	NSString *note = nil;	// Join has none: its sessions box says what to do, in the room under the cards
	if (storyRunning)
		note = @"Story mode is running. Quit the game (the GTA V page, under Continue), start it again, then Play here.";
	else if (real)
		note = RealOnlineNote(_onlineMode, DeviceWord());
	else if (_onlineMode == kOnlineFreeRoam)
		note = @"Your Online character in an open Los Santos: no story, the trainer for everything (⌘T or F4), and GTA Online's races, deathmatches, survivals and contact missions from its Jobs page. Open your session to friends any time.";
	else if (_onlineMode == kOnlineHost && !online_server().empty())	// 2026-10-31
		note = [NSString stringWithFormat:@"This Mac runs the session. Friends join with your session code: the trainer's GTA Online page (⌘T) shows it and copies the invite. Your community server (Settings › GTA Online) finds you at once and connects players whose networks can't reach you%@. Up to 32 players.",
		        online_listed() ? @"; its list shows your session" : @""];
	else if (_onlineMode == kOnlineHost)
		note = @"This Mac runs the session, no servers in between. Friends anywhere join with your session code: the trainer's GTA Online page (⌘T) shows it and copies the invite. On the same network they also see it under Join. Up to 32 players.";
	_onlineNote.stringValue = note ?: @"";
	_onlineNote.hidden = note == nil;
	_joinBox.hidden = _onlineMode != kOnlineJoin;
	if (_onlineMode == kOnlineJoin && !_nearbyTimer)
		_nearbyTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(reloadNearby) userInfo:nil repeats:YES];
	if (_onlineMode != kOnlineJoin) { [_nearbyTimer invalidate]; _nearbyTimer = nil; }
	[self reloadNearby];
	[self layoutOnline:_online.bounds.size];
}

- (void)reloadNearby
{
	if (_tab != kTabOnline || _onlineMode != kOnlineJoin) return;
	std::vector<OnlineNearby> found = online_nearby();
	AddServerSessions(found);	// 2026-10-31: the community server's public ones
	bool same = found.size() == _nearbyShown.size();
	for (size_t i = 0; same && i < found.size(); i++) same = found[i].invite == _nearbyShown[i].invite && found[i].players == _nearbyShown[i].players;
	if (!same || !_nearbyRows.count)
	{
		_nearbyShown = found;
		for (NSButton *b in _nearbyRows) [b removeFromSuperview];
		[_nearbyRows removeAllObjects];
		for (size_t i = 0; i < found.size(); i++)
		{
			const OnlineNearby &n = found[i];
			NSButton *b = [NSButton buttonWithTitle:@"" target:self action:@selector(nearbyTapped:)];
			b.bordered = NO;
			b.tag = (NSInteger)i;
			b.alignment = NSTextAlignmentLeft;
			b.wantsLayer = YES;
			b.layer.cornerRadius = 6;
			NSMutableAttributedString *t = [Spaced([NSString stringWithFormat:@"%@'s session  ", U8(n.host)], Font(13, NSFontWeightBold), NSColor.whiteColor, 0) mutableCopy];
			[t appendAttributedString:Spaced(NearbyDetail(n), Font(11.5, NSFontWeightRegular), Hex(0xFFFFFF, 0.7), 0)];
			b.attributedTitle = t;
			[_nearbyScroll.content addSubview:b];
			[_nearbyRows addObject:b];
		}
		_nearbyFlash = YES;	// layoutOnline shows the scroller once when they don't all fit
	}
	for (NSButton *b in _nearbyRows)
		b.layer.backgroundColor = (_nearbyShown[(size_t)b.tag].invite == _joinInvite ? Hex(kYellow, 0.28) : Hex(0xFFFFFF, 0.07)).CGColor;
	_joinStatus.stringValue = [(!_joinInvite.empty() ? [NSString stringWithFormat:@"Play joins %@.", _joinLabel ?: @"the session"]
	                           : found.empty() ? @"Looking for sessions on this network… none yet. A friend anywhere else: Enter Code, or Paste Invite with what they sent."
	                                           : @"Pick one, then Play. A friend elsewhere: Enter Code or Paste Invite.") stringByAppendingString:ServerJoinNote()];
	_joinTitle.attributedStringValue = Spaced(online_server().empty() ? @"NEARBY SESSIONS" : @"SESSIONS", Font(11, NSFontWeightHeavy), Hex(0xFFFFFF, 0.6), 1.2);
	[self layoutOnline:_online.bounds.size];
}

- (void)modeTapped:(MPLModeCard *)card
{
	_onlineMode = card.tag;
	_nearbyFlash = YES;
	[self reloadOnline];
}
- (void)nearbyTapped:(NSButton *)b
{
	const OnlineNearby n = _nearbyShown[(size_t)b.tag];
	NSString *label = [NSString stringWithFormat:@"%@'s session", U8(n.host)];
	online_set_join_password("");
	if (n.locked)	// 2026-11-01: a session with a password: asked for first
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = label;
		ask.informativeText = @"This session has a password: the host gives it to the players they invite.";
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
		field.placeholderString = @"Password";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"OK"];
		[ask addButtonWithTitle:@"Cancel"];
		ask.window.initialFirstResponder = field;
		if ([ask runModal] != NSAlertFirstButtonReturn)
			return;
		online_set_join_password(field.stringValue.UTF8String ?: "");
	}
	_joinInvite = n.invite;
	_joinLabel = label;
	[self reloadNearby];
}
- (void)pasteInviteTapped
{
	NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
	const std::string invite = online_extract_invite(text.UTF8String);
	if (invite.empty())
	{
		[_toast showTitle:@"No code or invite on the clipboard" body:@"Copy the session code or the whole message a friend sent from their trainer's GTA Online page, then Paste Invite." sticky:NO];
		return;
	}
	online_set_join_password("");	// 2026-11-01: a session with a password: Enter Code has its field
	_joinInvite = invite;
	NSRange from = [text rangeOfString:@"Join "], s = [text rangeOfString:@"'s GTA V s"];	// batch 99's: "... sandbox session"
	const std::string code = p2p_target_code(invite);
	_joinLabel = from.location == 0 && s.location != NSNotFound ? [NSString stringWithFormat:@"%@'s session", [text substringWithRange:NSMakeRange(5, s.location - 5)]]
	           : !code.empty() ? [NSString stringWithFormat:@"session %s", code.c_str()] : @"the invited session";
	[self reloadNearby];
}
// Batch 103: the host's code, typed
- (void)enterCodeTapped
{
	NSAlert *ask = [NSAlert new];
	ask.messageText = @"Join with a code";
	ask.informativeText = @"The code your friend's GTA Online page shows (the trainer, ⌘T), like K7Q2-M9XD-4PWA.";
	NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 30, 240, 24)];
	field.placeholderString = @"XXXX-XXXX-XXXX";
	NSTextField *password = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];	// 2026-11-01
	password.placeholderString = @"Password (if the session has one)";
	NSView *fields = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 240, 54)];
	[fields addSubview:field];
	[fields addSubview:password];
	field.nextKeyView = password;
	ask.accessoryView = fields;
	[ask addButtonWithTitle:@"Join"];
	[ask addButtonWithTitle:@"Cancel"];
	ask.window.initialFirstResponder = field;
	if ([ask runModal] != NSAlertFirstButtonReturn)
		return;
	online_set_join_password(password.stringValue.UTF8String ?: "");
	const std::string target = p2p_read_target(field.stringValue.UTF8String);
	if (target.empty())
	{
		if (field.stringValue.length)
			[_toast showTitle:@"That isn't a session code" body:@"A code has 12 letters and digits, like K7Q2-M9XD-4PWA: the host's trainer shows it on its GTA Online page." sticky:NO];
		return;
	}
	_joinInvite = target;
	_joinLabel = [NSString stringWithFormat:@"session %s", p2p_target_code(target).c_str()];
	[self reloadNearby];
}
- (void)paste:(id)sender { if (_tab == kTabOnline && _onlineMode == kOnlineJoin) [self pasteInviteTapped]; }

- (void)onlinePlayTapped
{
	if (_onQuit)
	{
		if (compat_OnlineMode() == 0 && !compat_OnlineFreemode())
		{
			[_toast showTitle:@"Story mode is running" body:@"GTA Online starts with the game: quit it (the GTA V page, Quit the game), start it again, then Play here." sticky:NO];
			return;
		}
		[self launch:NO];	// back to the running sandbox
		return;
	}
	if (_onlineMode == kOnlineJoin && _joinInvite.empty())
	{
		[_toast showTitle:@"Pick a session first" body:@"One found on this network, or Paste Invite with an invite a friend sent you." sticky:NO];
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
	fprintf(stderr, "[launcher] GTA Online%s: %s%s\n", real ? " (Rockstar's own scripts)" : "", mode == kOnlineHost ? "host" : mode == kOnlineJoin ? "join" : "free roam", creator ? " (creator first)" : "");
	[_onlinePlay setTitle:@"LAUNCHING" symbol:nil busy:YES];
	[self launch:NO];
}

// The GAMES page's places (gamePlaces): its logo's box, Play, its link's place under Play, its cards' row at its cards'
// height (the portrait ones' size, the three in view); the cards rise from there only if what goes under them wouldn't fit
- (void)layoutOnline:(CGSize)size
{
	const CGFloat W = size.width, H = size.height;
	const MPLGamePlaces p = [self gamePlaces:size];
	// the logo's letters as big as the GTA V logo's ("grand" spans 0.729 of that one's width, 0.775 of this one's),
	// centred on its box
	const CGSize ls = _onlineLogo.image.size;
	const CGFloat logoW = p.logo.size.width * 0.729 / 0.775, logoH = logoW * ls.height / fmax(1, ls.width);
	_onlineLogo.frame = NSMakeRect(NSMidX(p.logo) - logoW / 2, NSMidY(p.logo) - logoH / 2, logoW, logoH);
	_onlinePlay.frame = p.play;
	// who plays (the first time: that the creator comes first), then the link to the creator
	_onlineWho.frame = NSMakeRect(p.link.origin.x, p.link.origin.y + 4, p.link.size.width, LabelHeight(_onlineWho, p.link.size.width));
	_onlineEdit.frame = NSMakeRect(p.link.origin.x, NSMaxY(_onlineWho.frame), p.link.size.width, 26);

	const CGFloat gap = 14;
	const CGFloat cardW = fmin(p.cardH * 0.80, (W - p.cardsX - 30 - 2 * gap) / 3), rowW = 3 * cardW + 2 * gap;
	const BOOL join = _onlineMode == kOnlineJoin;
	const CGFloat noteH = _onlineNote.hidden ? 0 : LabelHeight(_onlineNote, rowW);
	const CGFloat statusH = online_server().empty() ? 32 : 48;	// 2026-10-31: a line on the community server under it
	const CGFloat rowH = 34, boxH = 40 + (CGFloat)_nearbyRows.count * (rowH + 6) + statusH + 8;
	const BOOL showSwitch = !_realOnline.hidden;	// batch 159: Rockstar's GTA Online's switch, under the cards (batch 162: gone)
	const CGFloat switchH = showSwitch ? 30 : 0;
	const CGFloat toNote = showSwitch ? 14 + switchH : 4;	// from the cards to where the note's 10 points start
	const CGFloat below = toNote + (noteH > 0 ? 10 + noteH : 0) + (join ? 10 + boxH : 0);
	// 2026-11-03: Join's cards give up height (to 60%, their width stays) for its sessions before those scroll
	const CGFloat cardH = join ? fmax(p.cardH * 0.6, fmin(p.cardH, H - 16 - 80 - below)) : p.cardH;
	const CGFloat top = fmax(80, fmin(p.cardTop, H - 16 - below - cardH));
	CGFloat x = p.cardsX;
	for (MPLModeCard *c in _modeCards) { c.frame = NSMakeRect(x, top, cardW, cardH); x += cardW + gap; }
	_realOnline.frame = NSMakeRect(p.cardsX, top + cardH + 14, fmin(rowW, ceil(_realOnline.attributedTitle.size.width) + 28), switchH);
	const CGFloat afterCards = top + cardH + toNote;
	_onlineNote.frame = NSMakeRect(p.cardsX, afterCards + 10, rowW, noteH);
	const CGFloat boxY = noteH > 0 ? NSMaxY(_onlineNote.frame) + 10 : afterCards + 10;
	_joinBox.frame = NSMakeRect(p.cardsX, boxY, rowW, fmax(80, fmin(H - boxY - 16, boxH)));
	_pasteInvite.frame = NSMakeRect(rowW - 14 - 150, 6, 150, 28);
	_enterCode.frame = NSMakeRect(NSMinX(_pasteInvite.frame) - 8 - 140, 6, 140, 28);
	_joinTitle.frame = NSMakeRect(14, 12, fmin(220, NSMinX(_enterCode.frame) - 22), 16);
	// 2026-11-03: the rows in their scroll view between the title and the status line, all in view when they fit
	const CGFloat scrollH = fmax(0, _joinBox.frame.size.height - 38 - statusH - 8);
	_nearbyScroll.frame = NSMakeRect(0, 38, rowW, scrollH);
	CGFloat ry = 2;
	for (NSButton *b in _nearbyRows) { b.frame = NSMakeRect(10, ry, rowW - 20, rowH); ry += rowH + 6; }
	_nearbyScroll.content.frame = NSMakeRect(0, 0, rowW, fmax(ry, scrollH));
	_joinStatus.frame = NSMakeRect(14, NSMaxY(_nearbyScroll.frame) + 2, rowW - 28, statusH);
	if (join && _nearbyFlash && !_joinBox.hidden)
	{
		_nearbyFlash = NO;
		if (ry > scrollH + 1)	// more than the box shows: the scroller, so it's clear the list goes on
			[_nearbyScroll flashScrollers];
	}
}

// ------------------------------------------------ GRAND THEFT AUTO VI (2026-11-05, game batch 133)
// As on iOS (launcher.mm's): the logo, Play (Install while nothing is), a line on what's installed and the folder's link
// where the GAMES page has its own; three cards with the user's artwork (Story, Install / Update, Settings) and the box
// under them. The folder is in the game's data folder (Finder shows it); Remove puts the installed copy in the Trash.
- (void)showGta6 { [self showGame:2]; [self selectTab:kTabGta6 animated:YES]; }
- (void)buildGta6
{
	_gta6Logo = [NSImageView imageViewWithImage:BundleImage(@"launcher-gta6-logo.png") ?: LogoImage()];
	_gta6Logo.imageScaling = NSImageScaleProportionallyUpOrDown;
	_gta6Play = [MPLPlayButton new];
	_gta6Play.target = self;
	_gta6Play.action = @selector(gta6PlayTapped);
	// under Play, where GAMES has the benchmark link (2026-11-06, the user: "instead of the current notes and open the gta vi
	// folder, add like a BETA - work in progress"): a pink BETA tag and the words
	_gta6Beta = [MPLFlipped new];
	_gta6BetaTag = Badge(@"BETA", Hex(kGta6Pink));
	_gta6BetaTag.text = Spaced(@"BETA", Font(10, NSFontWeightHeavy), NSColor.blackColor, 1.2);
	_gta6BetaTag.wantsLayer = YES;
	_gta6BetaTag.layer.cornerRadius = 3;
	_gta6BetaTag.layer.masksToBounds = YES;
	_gta6BetaWords = Label(Font(13, NSFontWeightMedium), NSColor.whiteColor);
	_gta6BetaWords.stringValue = @"Work in progress";
	NSShadow *legible = [NSShadow new];
	legible.shadowColor = Hex(0, 0.9);
	legible.shadowBlurRadius = 4;
	_gta6BetaWords.shadow = legible;
	_gta6Beta.toolTip = @"Grand Theft Auto VI is a beta: work in progress";
	for (NSView *v in @[_gta6BetaTag, _gta6BetaWords]) [_gta6Beta addSubview:v];
	for (NSView *v in @[_gta6Logo, _gta6Play, _gta6Beta]) [_gta6 addSubview:v];

	// GAMES's cards in GAMES's places (2026-11-06, the user: "the same kind of cards (performance etc.) as in gta 5 page ... those
	// cards will have the same placement"): the presets, for GTA VI's own settings while it's shown, on its own pictures
	_gta6TileScroll = [MPLScroll new];
	_gta6TileScroll.sideways = YES;
	_gta6TileScroll.hasVerticalScroller = NO;
	_gta6TileScroll.hasHorizontalScroller = NO;
	_gta6TileScroll.verticalScrollElasticity = NSScrollElasticityNone;
	NSMutableArray *tiles = [NSMutableArray array];
	for (NSDictionary *p in Gta6Presets())
	{
		MPLTile *t = [[MPLTile alloc] initWithPreset:p];
		t.target = self;
		t.action = @selector(tileTapped:);
		t.toolTip = PresetCaption(p);
		[_gta6TileScroll.content addSubview:t];
		[tiles addObject:t];
	}
	_gta6Tiles = tiles;
	[_gta6 addSubview:_gta6TileScroll];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tilesScrolled) name:NSViewBoundsDidChangeNotification object:_gta6TileScroll.contentView];
	_gta6TileScroll.contentView.postsBoundsChangedNotifications = YES;
	_gta6Next = [NSButton buttonWithImage:Symbol(@"chevron.right", 15, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(gta6NextTiles)];
	_gta6Next.bordered = NO;
	_gta6Next.wantsLayer = YES;
	_gta6Next.layer.backgroundColor = Hex(0x111111, 0.85).CGColor;
	_gta6Next.layer.cornerRadius = 19;
	_gta6Next.layer.borderColor = Hex(0xFFFFFF, 0.25).CGColor;
	_gta6Next.layer.borderWidth = 1;
	_gta6Next.toolTip = @"More presets";
	[_gta6 addSubview:_gta6Next];
}

- (void)reloadGta6
{
	NSDictionary *st = Gta6Status();
	_gta6Status = st;
	const bool installed = [st[@"installed"] boolValue];
	const BOOL otherRunning = _onQuit && !Gta6Running();
	// the button: INSTALL while nothing is installed, UPDATE once the folder has a new or changed download, else Play (Continue
	// while GTA VI waits). Install again, the folder, Remove and the HUD's switches: Settings › GTA VI
	const BOOL install = !_onQuit && Gta6WantsInstall(st);
	if (_importing) [_gta6Play setTitle:@"INSTALLING" symbol:nil busy:YES];
	else if (install) [_gta6Play setTitle:installed ? @"UPDATE" : @"INSTALL" symbol:@"arrow.down.circle.fill" busy:NO];
	else [_gta6Play setTitle:_onQuit && !otherRunning ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	_gta6Play.dimmed = otherRunning;	// 2026-11-06: INSTALL with an empty folder asks for the file
	[self refreshPresets];
	[self layoutGta6:_gta6.bounds.size];
}

// GAMES's places (gamePlaces), cards and arrow
- (void)layoutGta6:(CGSize)size
{
	const CGFloat W = size.width;
	const MPLGamePlaces p = [self gamePlaces:size];
	_gta6Logo.frame = p.logo;	// fitted: this logo is nearly square, so it keeps to the box's height
	_gta6Play.frame = p.play;
	_gta6Beta.frame = p.link;	// BETA and the words, centred in the link's place
	const CGFloat tagW = ceil(_gta6BetaTag.text.size.width) + 12, tagH = 17, gap = 8;
	const CGFloat wordsW = fmin(ceil([_gta6BetaWords.cell cellSizeForBounds:NSMakeRect(0, 0, 1000, 30)].width) + 2, p.link.size.width - tagW - gap);
	const CGFloat x0 = fmax(0, (p.link.size.width - tagW - gap - wordsW) / 2);
	_gta6BetaTag.frame = NSMakeRect(x0, (p.link.size.height - tagH) / 2, tagW, tagH);
	_gta6BetaWords.frame = NSMakeRect(x0 + tagW + gap, (p.link.size.height - 18) / 2, wordsW, 18);

	const CGFloat tilesX = p.cardsX, tileH = p.cardH, tileTop = p.cardTop;
	_gta6TileScroll.frame = NSMakeRect(tilesX, tileTop - 6, W - tilesX, tileH + 12);
	CGFloat x = 0;
	for (MPLTile *t in _gta6Tiles)
	{
		const CGFloat w = [t.preset[@"wide"] boolValue] ? tileH * 1.28 : tileH * 0.80;
		t.frame = NSMakeRect(x, 6, w, tileH);
		x += w + 14;
	}
	_gta6TileScroll.content.frame = NSMakeRect(0, 0, x + 20, tileH + 12);
	_gta6Next.frame = NSMakeRect(W - 28 - 19, tileTop + (tileH - 32) / 2 - 19, 38, 38);
	[self tilesScrolled];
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
			[_toast showTitle:@"GTA V is running" body:@"GTA VI starts with the game: quit it (the GTA V page, Quit the game), start it again, then Play here." sticky:NO];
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
		[_toast showTitle:@"GTA VI without its scripts" body:@"GTA VI has no ScriptHook of its own, so the HUD and the other script mods won't run; packs and archives do. Put GTAV-ScriptHook-Pack-Mac.zip in its folder and Install again." sticky:YES];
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
	if (!downloads.count)	// 2026-11-06: nothing in the folder yet: the file (GTA-VI-Modpack.zip, or the downloads), copied in
	{
		const char *testPick = getenv("MACPORT_LAUNCHER_TEST_GTA6_PICK");
		NSArray<NSURL *> *urls = testPick ? @[[NSURL fileURLWithPath:@(testPick)]]
		                                  : [self pick:@[] multiple:YES prompt:@"Install" message:@"GTA-VI-Modpack.zip, or the GTA VI mod downloads"];
		if (!urls.count) return;
		NSFileManager *fm = NSFileManager.defaultManager;
		[fm createDirectoryAtPath:Gta6Dir() withIntermediateDirectories:YES attributes:nil error:nil];
		NSMutableArray<NSString *> *bad = [NSMutableArray array];
		for (NSURL *url in urls)
		{
			NSString *name = url.lastPathComponent, *dst = [Gta6Dir() stringByAppendingPathComponent:name ?: @""];
			[fm removeItemAtPath:dst error:nil];
			if (!name.length || !Gta6IsDownload(name) || ![fm copyItemAtPath:url.path toPath:dst error:nil]) [bad addObject:name ?: @"?"];
		}
		if (bad.count)
			[_toast showTitle:@"Not a GTA VI download" body:[NSString stringWithFormat:@"%@: INSTALL takes GTA-VI-Modpack.zip, or mod downloads (.oiv, .zip, .rar, .7z, .rpf, .dll).",
			                                                [bad componentsJoinedByString:@", "]] sticky:YES];
		downloads = Gta6Downloads();
		[self reloadGta6];
		if (!downloads.count) return;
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
- (void)gta6OpenFolder
{
	[NSFileManager.defaultManager createDirectoryAtPath:Gta6Dir() withIntermediateDirectories:YES attributes:nil error:nil];
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:Gta6Dir() isDirectory:YES]];
}
- (void)gta6RemoveTapped
{
	if (_importing || _launching) return;
	if (_onQuit) { [_toast showTitle:@"The game is running" body:@"Quit it first: its mods are in use." sticky:NO]; return; }
	NSAlert *a = [NSAlert new];
	a.messageText = @"Remove GTA VI?";
	a.informativeText = @"Moves what Install put in GTA VI › Installed to the Trash, with the mods' settings and saves there. The downloads in the GTA VI folder stay, so Install brings it back.";
	[a addButtonWithTitle:@"Remove"];
	[a addButtonWithTitle:@"Cancel"];
	a.buttons[0].hasDestructiveAction = YES;
	if ([a runModal] != NSAlertFirstButtonReturn) return;
	NSError *err = nil;
	if (![NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:Gta6Root()] resultingItemURL:nil error:&err])
		[_toast showTitle:@"Not removed" body:err.localizedDescription ?: @"" sticky:NO];
	[self reloadGta6];
	[self reloadRows];
}
- (void)gta6ShowSettings	// its Data's GTA VI card: Settings › GTA VI
{
	NSInteger i = 0;
	for (NSUInteger k = 0; k < _config.categories.count; k++)
		if ([_config.categories[k][@"title"] isEqualToString:@"GTA VI"]) i = (NSInteger)k;
	[self showSettingsCategory:i];
}
- (void)gta6OptionToggled:(MPLToggle *)t
{
	for (NSDictionary *o in Gta6Options())
		if ([o[@"title"] isEqualToString:t.identifier]) Gta6OptionSet(o, t.on);
	if (_onQuit && Gta6Running()) [_toast showTitle:@"Saved" body:@"It applies when GTA VI starts again." sticky:NO];
}

// ------------------------------------------------ DATA
- (void)buildData
{
	_dataTitle = Label(Font(26, NSFontWeightBold), NSColor.whiteColor);
	_dataTitle.stringValue = @"Grand Theft Auto V";
	_dataSubtitle = Label(Font(14, NSFontWeightRegular), Hex(kGrey));
	_savesBack = [NSButton buttonWithImage:Symbol(@"chevron.left", 19, NSFontWeightSemibold, NSColor.whiteColor) target:self action:@selector(hideSaves)];
	_savesBack.bordered = NO;
	_savesBack.toolTip = @"Back (Escape)";
	_savesBack.hidden = YES;
	_files = [MPLButton text:@"SHOW IN FINDER" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(openFiles)];
	_importSave = [MPLButton text:@"IMPORT SAVE" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(importSave)];
	_importSave.toolTip = @"Adds a GTA V save file (SGTA5…) to one of the game's save slots";
	_cards = [MPLScroll new];
	for (NSView *v in @[_dataTitle, _dataSubtitle, _savesBack, _files, _importSave, _cards]) [_data addSubview:v];
}
- (void)layoutData
{
	const CGFloat W = _data.bounds.size.width, H = _data.bounds.size.height;
	const CGFloat tx = _showSaves ? 58 : 26;
	_savesBack.frame = NSMakeRect(16, 2, 36, 50);
	_dataTitle.frame = NSMakeRect(tx, 0, W - 360 - tx, 32);
	_dataSubtitle.frame = NSMakeRect(tx, 34, W - 360 - tx, 20);
	_files.frame = NSMakeRect(W - 26 - 150, 8, 150, 38);
	_importSave.frame = NSMakeRect(W - 26 - 150 - 12 - 140, 8, 140, 38);
	_cards.frame = NSMakeRect(0, 66, W, H - 66);
	MPLFlipped *content = _cards.content;
	if (_showSaves)
	{
		const CGFloat rw = W - 52, rh = 58, x = 110;
		CGFloat y = 0;
		for (NSView *row in content.subviews)
		{
			row.frame = NSMakeRect(26, y, rw, rh);
			NSTextField *date = [row viewWithTag:3];
			[row viewWithTag:1].frame = NSMakeRect(0, (rh - 15) / 2, x - 8, 15);
			[row viewWithTag:2].frame = date.stringValue.length ? NSMakeRect(x, 9, rw - x, 20) : NSMakeRect(x, (rh - 20) / 2, rw - x, 20);
			date.frame = NSMakeRect(x, 31, rw - x, 17);
			[row viewWithTag:4].frame = NSMakeRect(0, rh - 1, rw, 1);
			y += rh;
		}
		content.frame = NSMakeRect(0, 0, W, y + 10);
		return;
	}
	const CGFloat gap = 12, cw = (W - 52 - gap) / 2, ch = 124;
	NSInteger i = 0;
	for (NSView *card in content.subviews)
	{
		card.frame = NSMakeRect(26 + (i % 2) * (cw + gap), (i / 2) * (ch + gap), cw, ch);
		[card viewWithTag:5].frame = NSMakeRect(16, 12, cw - 50, 15);
		[card viewWithTag:6].frame = NSMakeRect(16, 30, cw - 32, 26);
		NSTextField *lines = [card viewWithTag:7];
		lines.frame = NSMakeRect(16, 62, cw - 32, fmin(56, LabelHeight(lines, cw - 32)));
		[card viewWithTag:8].frame = NSMakeRect(cw - 30, 12, 16, 16);	// a card that opens something: its chevron
		i++;
	}
	content.frame = NSMakeRect(0, 0, W, ((i + 1) / 2) * (ch + gap));
}
- (NSView *)card:(NSString *)title value:(NSString *)value lines:(NSArray<NSString *> *)lines accent:(BOOL)accent
{
	MPLFlipped *c = [MPLFlipped new];
	c.wantsLayer = YES;
	c.layer.backgroundColor = Hex(0x141414, 0.95).CGColor;
	c.layer.cornerRadius = 7;
	c.layer.borderColor = Hex(0xFFFFFF, 0.06).CGColor;
	c.layer.borderWidth = 1;
	NSTextField *t = Label(Font(11, NSFontWeightHeavy), Hex(kGrey));
	t.attributedStringValue = Spaced(title, Font(11, NSFontWeightHeavy), Hex(kGrey), 1.4);
	t.tag = 5;
	NSTextField *v = Label(Font(21, NSFontWeightBold), accent ? Hex(kYellow) : NSColor.whiteColor);
	v.stringValue = value ?: @"";
	v.tag = 6;
	NSTextField *l = WrapLabel(Font(13, NSFontWeightRegular), Hex(0xBDBDBD), 3);
	l.stringValue = [lines componentsJoinedByString:@"\n"];
	l.tag = 7;
	for (NSView *s in @[t, v, l]) [c addSubview:s];
	return c;
}
- (void)reloadData
{
	MPLFlipped *content = _cards.content;
	for (NSView *v in content.subviews.copy) [v removeFromSuperview];
	// 2026-11-05 (game batch 133b): GTA VI's Data is its own. Its saves went on 2026-11-06 (the user: "remove the copy gta v saves
	// button in the data section, as well as the saves tab"; GTA VI starts on the 100% save, Gta6StartSave): no saves card,
	// list, COPY GTA V SAVES or IMPORT SAVE while it's shown
	const bool gta6 = s_launcherGta6;
	if (gta6) _showSaves = NO;
	_importSave.hidden = gta6;
	_savesBack.hidden = !_showSaves;
	if (_showSaves) { [self reloadSaves]; return; }
	_dataTitle.stringValue = gta6 ? @"Grand Theft Auto VI" : @"Grand Theft Auto V";
	_dataSubtitle.stringValue = gta6 ? @"Its install and this Mac" : @"Game data, this Mac and your saves";
	NSDictionary *scan = _scan;
	const BOOL noOct18 = [scan[@"oct18"] intValue] == 0 && scan[@"oct18"];	// 2026-10-31: the October 18 patch missing
	NSString *status = !scan ? @"Scanning…" : ![scan[@"ready"] boolValue] ? @"Not found" : noOct18 ? @"October 18 patch missing" : @"Ready";
	NSMutableArray *lines = [NSMutableArray array];
	if (scan) [lines addObject:[NSString stringWithFormat:@"%@ archives · %@%@", scan[@"archives"], ByteText([scan[@"bytes"] unsignedLongLongValue]),
	                            [scan[@"phone"] boolValue] ? @" · the phone's set (converted textures)" : @""]];
	if (noOct18) [lines addObject:@"Get it where you got the game: Paleto Bay and Trevor's missions crash without it"];
	[lines addObject:[GameDir() stringByAbbreviatingWithTildeInPath]];
	if (!gta6) [content addSubview:[self card:@"GAME DATA" value:status lines:lines accent:scan && (![scan[@"ready"] boolValue] || noOct18)]];
	else
	{
		NSDictionary *st = Gta6Status();
		NSArray *dl = st[@"downloads"];
		NSView *install = [self card:@"GTA VI" value:[st[@"installed"] boolValue] ? ([st[@"upToDate"] boolValue] ? @"Installed" : @"The folder changed") : @"Not installed"
		                       lines:@[Gta6Summary(st),
		                               [NSString stringWithFormat:@"%lu installation file%@ · ScriptHook: %@", (unsigned long)dl.count, dl.count == 1 ? @"" : @"s",
		                                [st[@"hook"] isEqualToString:@"on"] ? @"its own" : @"none"],
		                               [Gta6Dir() stringByAbbreviatingWithTildeInPath]]
		                      accent:![st[@"installed"] boolValue] || [st[@"hook"] isEqualToString:@"none"]];
		NSImageView *chevron = [NSImageView imageViewWithImage:Symbol(@"chevron.right", 13, NSFontWeightSemibold, Hex(kGrey))];
		chevron.tag = 8;
		[install addSubview:chevron];
		[install addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(gta6ShowSettings)]];
		install.toolTip = @"Settings › GTA VI: its install, folder and HUD settings";
		[content addSubview:install];
	}
	id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
	[content addSubview:[self card:@"THIS MAC" value:[NSString stringWithFormat:@"%@ · %@", DeviceName(), ChipName()] lines:@[
		[NSString stringWithFormat:@"%d GB of memory · macOS %@", RamGB(), [NSProcessInfo.processInfo.operatingSystemVersionString stringByReplacingOccurrencesOfString:@"Version " withString:@""]],
		[NSString stringWithFormat:@"Presets for the %@ GPU class and the %d GB%@ memory tier", GpuClassName(GpuClass()), RamTier(), RamTier() == 12 ? @"+" : @""],
		[NSString stringWithFormat:@"%@%@", gpu.name ?: @"GPU", GpuSamplesBC() ? @" · reads BC textures" : @""]] accent:NO]];
	NSNumber *free = nil;
	[[NSURL fileURLWithPath:GameDir()] getResourceValue:&free forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
	[content addSubview:[self card:@"STORAGE & POWER" value:free ? [NSString stringWithFormat:@"%@ free", ByteText(free.unsignedLongLongValue)] : @"—" lines:@[
		[NSString stringWithFormat:@"Thermal state: %@", ThermalName()],
		NSProcessInfo.processInfo.lowPowerModeEnabled ? @"Low Power Mode is on: the game runs slower" : @"Low Power Mode is off"]
		accent:NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious]];
	if (!gta6)	// the saves: GTA V's only (2026-11-06)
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
		[sl addObject:@"Click to see every slot"];
		[sl addObject:@"IMPORT SAVE adds a PC save (SGTA5…)"];
		NSView *saves = [self card:@"SAVES" value:used ? [NSString stringWithFormat:@"%d of %d slots", used, kSaveSlots] : @"No saves yet" lines:sl accent:NO];
		NSImageView *chevron = [NSImageView imageViewWithImage:Symbol(@"chevron.right", 13, NSFontWeightSemibold, Hex(kGrey))];
		chevron.tag = 8;
		[saves addSubview:chevron];
		[saves addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(showSaves)]];
		saves.toolTip = @"Lists the save slots";
		[content addSubview:saves];
	}
	// 2026-10-31: the Logs folder (Documents › Rockstar Games › GTA V › Logs), for a report: a click shows it in Finder
	NSString *where = [LogsDir() stringByAbbreviatingWithTildeInPath];
	if ([where hasPrefix:@"~/"]) where = [where substringFromIndex:2];
	NSView *logs = [self card:@"LOGS" value:CrashReportText() lines:@[@"run.log: the game's log · run.prev, prev2, prev3: the three before",
		[where stringByReplacingOccurrencesOfString:@"/" withString:@" › "], @"Click to show the folder in Finder, to send it with a report"] accent:NO];
	NSImageView *logsChevron = [NSImageView imageViewWithImage:Symbol(@"chevron.right", 13, NSFontWeightSemibold, Hex(kGrey))];
	logsChevron.tag = 8;
	[logs addSubview:logsChevron];
	[logs addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(openLogs)]];
	logs.toolTip = @"Shows the Logs folder in Finder";
	[content addSubview:logs];
	[self layoutData];
}
- (void)openLogs { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:LogsDir() isDirectory:YES]]; }
- (void)showSaves { _showSaves = YES; [self reloadData]; [_cards scrollToTop]; }
- (void)hideSaves { _showSaves = NO; [self reloadData]; [_cards scrollToTop]; }
- (void)reloadSaves	// the 15 slots and the autosave, as the game's Load Game menu has them
{
	_dataTitle.stringValue = @"Saves";
	NSString *where = [SaveDir() stringByAbbreviatingWithTildeInPath];
	if ([where hasPrefix:@"~/"]) where = [where substringFromIndex:2];
	_dataSubtitle.stringValue = [where stringByReplacingOccurrencesOfString:@"/" withString:@" › "];
	NSArray *slots = SaveSlots();
	for (int i = 0; i < kSaveSlots; i++)
	{
		id s = slots[i];
		const BOOL empty = s == NSNull.null;
		NSArray<NSString *> *parts = empty ? @[@"Empty", @""] : TitleParts(s[@"title"]);
		if (i == kAutosaveSlot && [parts[0] hasPrefix:@"(Autosave) "]) parts = @[[parts[0] substringFromIndex:11], parts[1]];
		MPLFlipped *row = [MPLFlipped new];
		NSTextField *slot = Label(Font(11, NSFontWeightHeavy), Hex(kGrey));
		slot.attributedStringValue = Spaced(SlotName(i).uppercaseString, Font(11, NSFontWeightHeavy), Hex(kGrey), 1.4);
		slot.tag = 1;
		NSTextField *title = Label(Font(15, NSFontWeightSemibold), empty ? Hex(0xFFFFFF, 0.3) : NSColor.whiteColor);
		title.stringValue = parts[0];
		title.tag = 2;
		NSTextField *date = Label(Font(12.5, NSFontWeightRegular), Hex(kGrey));
		date.stringValue = parts[1];
		date.tag = 3;
		NSTextField *line = Label(Font(1, NSFontWeightRegular), NSColor.clearColor);	// a hairline (tags need a control)
		line.drawsBackground = YES;
		line.backgroundColor = Hex(0xFFFFFF, 0.08);
		line.tag = 4;
		for (NSView *v in @[slot, title, date, line]) [row addSubview:v];
		[_cards.content addSubview:row];
	}
	[self layoutData];
}
// ---- importing a save: one file goes to the slot picked for it, several to their own slots (by name) or the free
// ones; a slot's old save is kept in Replaced saves
- (NSArray<NSURL *> *)pick:(NSArray<UTType *> *)types multiple:(BOOL)multiple prompt:(NSString *)prompt message:(NSString *)message
{
	NSOpenPanel *panel = [NSOpenPanel openPanel];
	panel.canChooseFiles = YES;
	panel.canChooseDirectories = NO;
	panel.allowsMultipleSelection = multiple;
	if (types.count) panel.allowedContentTypes = types;
	panel.prompt = prompt;
	panel.message = message;
	return [panel runModal] == NSModalResponseOK ? panel.URLs : @[];
}
- (void)importSave
{
	NSArray<NSURL *> *urls = [self pick:@[] multiple:YES prompt:@"Import" message:@"GTA V saves: files named like SGTA50000 (about 520 KB)"];
	if (!urls.count) return;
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
	NSAlert *a = [NSAlert new];
	a.messageText = [NSString stringWithFormat:@"Import %lu saves?", (unsigned long)plan.count];
	a.informativeText = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n\nA replaced save is kept in Rockstar Games › GTA V › Replaced saves."];
	[a addButtonWithTitle:@"Import"];
	[a addButtonWithTitle:@"Cancel"];
	if ([a runModal] == NSAlertFirstButtonReturn) [self importPlan:plan rejected:rejected];
}
- (void)pickSlotFor:(NSDictionary *)save rejected:(NSArray<NSString *> *)rejected	// its own slot (by name) and the free ones first
{
	NSArray *slots = SaveSlots();
	const int own = SlotFromName(save[@"name"]);
	NSMutableArray<NSNumber *> *order = [NSMutableArray array];
	if (own >= 0) [order addObject:@(own)];
	for (int i = 0; i < kSaveSlots; i++) if (i != own && slots[i] == NSNull.null) [order addObject:@(i)];
	for (int i = 0; i < kSaveSlots; i++) if (i != own && slots[i] != NSNull.null) [order addObject:@(i)];
	NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 360, 26) pullsDown:NO];
	for (NSNumber *n in order)
	{
		const int slot = n.intValue;
		id old = slots[slot];
		[popup addItemWithTitle:old == NSNull.null ? [NSString stringWithFormat:@"%@ · empty", SlotName(slot)]
		                                           : [NSString stringWithFormat:@"%@ · replaces %@", SlotName(slot), old[@"title"]]];
		popup.lastItem.tag = slot;
	}
	NSAlert *a = [NSAlert new];
	a.messageText = [NSString stringWithFormat:@"Import “%@”", save[@"title"]];
	a.informativeText = @"Pick its slot. A save already there is kept in Rockstar Games › GTA V › Replaced saves.";
	a.accessoryView = popup;
	[a addButtonWithTitle:@"Import"];
	[a addButtonWithTitle:@"Cancel"];
	if ([a runModal] == NSAlertFirstButtonReturn)
		[self importPlan:@[@{@"save": save, @"slot": @(popup.selectedItem.tag)}] rejected:rejected];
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
- (void)openFiles { [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:GameDir()]]]; }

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
		// the phone's set (paths.cpp PhoneData: its update2.rpf's size)
		const BOOL phone = [[fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:@"update/update2.rpf"] error:nil] fileSize] == 277832704ull;
		// 2026-10-31: the October 18 patch; a GTAV_patch folder still to apply (paths.cpp's two places) is left to the start
		BOOL isDir = NO, patches = NO;
		for (NSString *p in @[[dir.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"GTAV_patch"], [DocsDir() stringByAppendingPathComponent:@"GTAV_patch"]])
			patches |= [fm fileExistsAtPath:p isDirectory:&isDir] && isDir;
		const int oct18 = ready && !patches ? CheckOct18Patch() : -1;
		if (CmdMSAA() > 0)	// 2026-10-31 (game batch 113)
			fprintf(stderr, "[launcher] MSAA: on, %dx from commandline.txt's -multiSample (purple lines or crashes on Apple GPUs)\n", CmdMSAA());
		dispatch_async(dispatch_get_main_queue(), ^{
			self->_scan = @{@"ready": @(ready), @"archives": @(archives), @"bytes": @(bytes), @"phone": @(phone), @"oct18": @(oct18)};
			if (self->_tab == kTabData) [self reloadData];
			if (self->_onQuit) return;	// back from the game (Exit Game): it is running, no news there
			NSString *title = @"Rockstar Games Launcher";
			if (!ready)
			{
				[self->_play setTitle:@"NO GAME DATA" symbol:@"exclamationmark.triangle.fill" busy:NO];
				self->_play.dimmed = YES;
				if (!self->_quietScan) [self->_toast showTitle:title body:@"Scan Complete! No titles were found: the data folder has no common.rpf." sticky:YES];
			}
			else if (self->_quietScan) return;	// a launcher made again for a language pick: the first one said it
			else if (oct18 == 0)
				[self->_toast showTitle:title body:Oct18Warning() sticky:YES];
			else
				[self->_toast showTitle:title body:[NSString stringWithFormat:@"Scan Complete! Grand Theft Auto V is ready (%lu archives, %@). In the game, ⌘T or F4 opens the trainer.",
				                                    (unsigned long)archives, ByteText(bytes)] sticky:NO];
		});
	});
}

// ------------------------------------------------ MODS
- (void)buildMods
{
	_modsTitle = Label(Font(26, NSFontWeightBold), NSColor.whiteColor);
	_modsTitle.stringValue = @"Mods";
	_modsSubtitle = Label(Font(14, NSFontWeightRegular), Hex(kGrey));
	_modsSubtitle.stringValue = @"They load from the mods folder; the game's own files stay as they are.";
	_importMod = [MPLButton text:@"IMPORT MOD" size:12 color:NSColor.blackColor fill:NSColor.whiteColor border:nil target:self action:@selector(importMod)];
	_importMod.toolTip = @"Adds a mod as it was downloaded: its .zip, .rar, .7z or .oiv, or its dlc.rpf";
	_modsFolder = [MPLButton text:@"MODS FOLDER" size:12 color:NSColor.whiteColor fill:Hex(0xFFFFFF, 0.12) border:nil target:self action:@selector(openModsFolder)];
	_modsScroll = [MPLScroll new];
	_modsTags = [MPLFlipped new];
	for (NSView *v in @[_modsTitle, _modsSubtitle, _importMod, _modsFolder, _modsTags, _modsScroll]) [_mods addSubview:v];
	[self reloadMods];
}
// 2026-11-02 (the user's list: "filtering through mods section in launcher (tags)"): a tag clicked: its mods alone
- (void)modsTagClicked:(NSButton *)b
{
	_modsTag = b.tag == 0 ? nil : kModTagOrder[b.tag - 1];
	[self reloadMods];
}
- (void)openModsFolder
{
	[NSFileManager.defaultManager createDirectoryAtPath:ModsDir() withIntermediateDirectories:YES attributes:nil error:nil];
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:ModsDir() isDirectory:YES]];
}
- (void)importMod
{
	if (_importing) return;
	NSArray<NSURL *> *urls = [self pick:@[] multiple:YES prompt:@"Import"
	                            message:@"A mod as it was downloaded: its .zip, .rar, .7z or .oiv, or its dlc.rpf (several at once is fine)"];
	NSMutableArray<NSString *> *paths = [NSMutableArray array], *names = [NSMutableArray array];
	for (NSURL *url in urls) { [paths addObject:url.path]; [names addObject:url.lastPathComponent ?: @"?"]; }
	[self importPaths:paths names:names];
}
- (void)importPaths:(NSArray<NSString *> *)paths names:(NSArray<NSString *> *)names
{
	if (_importing || !paths.count) return;
	ImportProgressStart(names);
	[self setImporting:YES];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSMutableArray<NSString *> *done = [NSMutableArray array], *problems = [NSMutableArray array];
		ImportModFiles(paths, names, done, problems);
		dispatch_async(dispatch_get_main_queue(), ^{
			[self setImporting:NO];
			[self reloadMods];
			NSMutableArray *lines = [done mutableCopy];
			if ([[done componentsJoinedByString:@"\n"] containsString:@" vehicle"])	// InstallPack's lines: an add-on car came in
				[lines addObject:@"In the game: trainer (⌘T) › Spawn a vehicle › Add-on cars."];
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
	_importMod.waiting = on;
	_play.enabled = !on;
	if (on) [_play setTitle:@"IMPORTING" symbol:nil busy:YES];
	else if (_scan && ![_scan[@"ready"] boolValue]) [_play setTitle:@"NO GAME DATA" symbol:@"exclamationmark.triangle.fill" busy:NO];
	else [_play setTitle:_onQuit ? @"CONTINUE" : @"PLAY" symbol:@"play.fill" busy:NO];
	[_importTimer invalidate];
	_importTimer = nil;
	if (!on) return;
	[self importTick];
	__weak MPLauncherMac *me = self;
	_importTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *) { [me importTick]; }];
	[NSRunLoop.mainRunLoop addTimer:_importTimer forMode:NSRunLoopCommonModes];	// the launcher's modal loop too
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
- (void)modToggled:(MPLToggle *)t	// a mod's switch: the game skips a name starting with '_'
{
	NSString *name = t.identifier;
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
- (void)modRemoveTapped:(NSButton *)b
{
	NSString *name = b.identifier;
	NSString *path = [ModsDir() stringByAppendingPathComponent:name];
	NSString *title = b.toolTip.length > 7 ? [b.toolTip substringFromIndex:7] : name;	// "Remove <title>"
	NSAlert *a = [NSAlert new];
	a.messageText = [NSString stringWithFormat:@"Remove %@?", title];
	a.informativeText = [NSString stringWithFormat:@"Moves mods/%@ to the Trash. To keep it but not load it, switch it off instead.", name];
	[a addButtonWithTitle:@"Remove"];
	[a addButtonWithTitle:@"Cancel"];
	a.buttons[0].hasDestructiveAction = YES;
	if ([a runModal] != NSAlertFirstButtonReturn) return;
	NSError *err = nil;
	if (![NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:nil error:&err])
		[_toast showTitle:@"Not removed" body:err.localizedDescription ?: @"" sticky:NO];
	else
		[_toast showTitle:@"Removed" body:[NSString stringWithFormat:@"%@ is in the Trash.", title] sticky:NO];
	[self reloadMods];
}
- (NSTextField *)section:(NSString *)title	// a caption over rows (tag 20)
{
	NSTextField *l = Label(Font(11, NSFontWeightHeavy), Hex(kGrey));
	l.attributedStringValue = Spaced(title, Font(11, NSFontWeightHeavy), Hex(kGrey), 1.4);
	l.tag = 20;
	return l;
}
// one mod in the folder (tag 21): its name, what it holds, size and state; the switch renames it, the bin trashes it
- (NSView *)installedRow:(NSDictionary *)mod
{
	const bool addon = [mod[@"kind"] isEqualToString:@"addon"], on = [mod[@"on"] boolValue];
	const int maps = [mod[@"maps"] intValue];
	NSMutableArray *models = [NSMutableArray array], *people = [NSMutableArray array];
	for (NSDictionary *v in mod[@"vehicles"]) if ([v isKindOfClass:NSDictionary.class] && v[@"model"]) [models addObject:v[@"model"]];
	for (NSDictionary *p in mod[@"peds"]) if ([p isKindOfClass:NSDictionary.class] && p[@"model"]) [people addObject:p[@"model"]];
	MPLFlipped *r = [MPLFlipped new];
	r.identifier = @"21";
	r.wantsLayer = YES;
	r.layer.backgroundColor = Hex(0x141414, 0.95).CGColor;
	r.layer.cornerRadius = 7;
	NSString *language = mod[@"language"];
	NSArray *clothes = [mod[@"clothes"] isKindOfClass:NSArray.class] ? mod[@"clothes"] : @[];	// 2026-10-30: a pack of clothes
	NSDictionary *placed = [mod[@"placements"] isKindOfClass:NSDictionary.class] ? mod[@"placements"] : nil;	// 2026-10-30
	NSImageView *icon = [NSImageView imageViewWithImage:Symbol([mod[@"kind"] isEqualToString:@"native"] ? @"speedometer" : placed ? @"mappin.and.ellipse" : maps ? @"map.fill" : people.count && !models.count ? @"person.fill"
	                                                           : clothes.count && !models.count ? @"tshirt.fill" : addon && models.count ? @"car.fill"
	                                                           : language.length ? @"character.bubble.fill" : @"shippingbox.fill",
	                                                           18, NSFontWeightSemibold, Hex(kYellow))];
	icon.tag = 1;
	NSTextField *n = Label(Font(15, NSFontWeightSemibold), NSColor.whiteColor);
	n.stringValue = mod[@"title"] ?: @"";
	n.tag = 2;
	NSTextField *d = Label(Font(12, NSFontWeightRegular), Hex(0xBDBDBD));
	d.stringValue = ModSummary(mod);
	d.tag = 3;
	MPLToggle *t = [[MPLToggle alloc] initWithFrame:NSMakeRect(0, 0, 48, 28)];
	t.on = on;
	t.tag = 4;
	t.identifier = mod[@"name"];
	t.toolTip = [NSString stringWithFormat:@"Load %@", n.stringValue];
	t.target = self;
	t.action = @selector(modToggled:);
	NSButton *bin = [NSButton buttonWithImage:Symbol(@"trash", 15, NSFontWeightSemibold, Hex(0xFFFFFF, 0.6)) target:self action:@selector(modRemoveTapped:)];
	bin.bordered = NO;
	bin.tag = 5;
	bin.identifier = mod[@"name"];
	bin.toolTip = [NSString stringWithFormat:@"Remove %@", n.stringValue];
	for (NSView *v in @[icon, n, d, t, bin]) [r addSubview:v];
	MPLModClick *click = [[MPLModClick alloc] initWithTarget:self action:@selector(modRowClicked:)];	// 2026-10-30: all of it
	click.modName = mod[@"name"];
	click.delaysPrimaryMouseButtonEvents = NO;	// the switch and the bin keep their clicks
	[r addGestureRecognizer:click];
	return r;
}
- (NSView *)catalogCard:(NSDictionary *)mod	// a kind of mod that works (tag 22), with its category
{
	static NSDictionary<NSString *, NSNumber *> *tints = @{@"Vehicles": @0xE0782E, @"Characters": @0xC2261B, @"World": @0x1F6F6A,
	                                                       @"Gameplay": @0x6A4BC4};
	MPLFlipped *c = [MPLFlipped new];
	c.identifier = @"22";
	c.wantsLayer = YES;
	c.layer.backgroundColor = Hex(0x141414, 0.95).CGColor;
	c.layer.cornerRadius = 7;
	c.layer.borderColor = Hex(0xFFFFFF, 0.06).CGColor;
	c.layer.borderWidth = 1;
	NSImageView *tile = [NSImageView imageViewWithImage:Symbol(mod[@"symbol"], 19, NSFontWeightSemibold, NSColor.whiteColor)];
	tile.wantsLayer = YES;
	tile.layer.backgroundColor = Hex([tints[mod[@"category"]] unsignedIntValue] ?: 0x3C3C3C).CGColor;
	tile.layer.cornerRadius = 9;
	tile.tag = 1;
	NSTextField *n = Label(Font(15, NSFontWeightSemibold), NSColor.whiteColor);
	n.stringValue = mod[@"name"];
	n.tag = 3;
	NSTextField *d = WrapLabel(Font(12, NSFontWeightRegular), Hex(0xBDBDBD), 2);
	d.stringValue = mod[@"detail"];
	d.tag = 4;
	NSTextField *chip = Label(Font(10, NSFontWeightHeavy), Hex(0xFFFFFF, 0.75));
	chip.attributedStringValue = Spaced([mod[@"category"] uppercaseString], Font(10, NSFontWeightHeavy), Hex(0xFFFFFF, 0.75), 1);
	chip.alignment = NSTextAlignmentCenter;
	chip.drawsBackground = YES;
	chip.backgroundColor = Hex(0x2A2A2A);
	chip.wantsLayer = YES;
	chip.layer.cornerRadius = 4;
	chip.layer.masksToBounds = YES;
	chip.tag = 5;
	NSTextField *st = Label(Font(11.5, NSFontWeightSemibold), Hex(0x3FB950));
	st.stringValue = [NSString stringWithFormat:@"● Works with the mods folder · %@", mod[@"size"]];
	st.tag = 6;
	for (NSView *v in @[tile, n, d, chip, st]) [c addSubview:v];
	MPLModClick *click = [[MPLModClick alloc] initWithTarget:self action:@selector(catalogCardClicked:)];	// 2026-10-30
	click.modName = mod[@"name"];
	[c addGestureRecognizer:click];
	return c;
}
// 2026-10-30: a mod's row or a catalogue card clicked: everything about it (ModDetails), the row's line cut off
- (void)modRowClicked:(MPLModClick *)g
{
	NSView *row = g.view;
	for (NSView *v = [row hitTest:[g locationInView:row.superview]]; v && v != row; v = v.superview)
		if ([v isKindOfClass:NSControl.class]) return;	// the switch or the bin
	[self showModDetails:g.modName];
}
- (void)showModDetails:(NSString *)name
{
	for (NSDictionary *m in InstalledMods())
		if ([m[@"name"] isEqualToString:name]) [self showMessage:m[@"title"] body:ModDetails(m)];
}
- (void)catalogCardClicked:(MPLModClick *)g
{
	for (NSDictionary *m in ModCatalog())
		if ([m[@"name"] isEqualToString:g.modName])
			[self showMessage:m[@"name"] body:[NSString stringWithFormat:@"%@\n\nUsual size: %@. Works with the mods folder: IMPORT MOD above takes the download.", m[@"detail"], m[@"size"]]];
}
- (void)reloadMods
{
	MPLFlipped *content = _modsScroll.content;
	for (NSView *v in content.subviews.copy) [v removeFromSuperview];
	NSArray<NSDictionary *> *installed = InstalledMods();
	// 2026-11-02: the tags the mods here have (launcher.mm ModTags), the picked one's mods alone
	NSMutableSet<NSString *> *present = [NSMutableSet set];
	for (NSDictionary *m in installed) [present addObjectsFromArray:ModTags(m, false)];
	for (NSDictionary *m in ModCatalog()) [present addObjectsFromArray:ModTags(m, true)];
	if (_modsTag && ![present containsObject:_modsTag]) _modsTag = nil;
	for (NSView *v in _modsTags.subviews.copy) [v removeFromSuperview];
	for (NSInteger i = 0; i <= (NSInteger)kModTagOrder.count; i++)
	{
		NSString *tag = i ? kModTagOrder[i - 1] : nil;
		if (tag && ![present containsObject:tag]) continue;
		const bool on = tag ? [tag isEqualToString:_modsTag ?: @""] : !_modsTag;
		MPLButton *b = [MPLButton text:(tag ?: @"All").uppercaseString size:11 color:on ? NSColor.blackColor : NSColor.whiteColor
		                          fill:on ? NSColor.whiteColor : Hex(0xFFFFFF, 0.12) border:nil target:self action:@selector(modsTagClicked:)];
		b.tag = i;
		[_modsTags addSubview:b];
	}
	NSArray<NSDictionary *> *shown = [installed filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *m, NSDictionary *) {
		return !self->_modsTag || [ModTags(m, false) containsObject:self->_modsTag];
	}]];
	NSArray<NSDictionary *> *cards = [ModCatalog() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *m, NSDictionary *) {
		return !self->_modsTag || [ModTags(m, true) containsObject:self->_modsTag];
	}]];
	[content addSubview:[self section:_modsTag ? [NSString stringWithFormat:@"IN YOUR MODS FOLDER · %lu OF %lu", (unsigned long)shown.count, (unsigned long)installed.count]
	                                           : [NSString stringWithFormat:@"IN YOUR MODS FOLDER · %lu", (unsigned long)installed.count]]];
	for (NSDictionary *m in shown) [content addSubview:[self installedRow:m]];
	if (!shown.count)
	{
		NSTextField *empty = WrapLabel(Font(13, NSFontWeightRegular), Hex(0xBDBDBD), 2);
		empty.stringValue = installed.count ? @"None with this tag." : @"No mods yet. IMPORT MOD takes a mod as it's downloaded: its .zip, .rar, .7z or .oiv, or its dlc.rpf.";
		empty.tag = 23;
		[content addSubview:empty];
	}
	if (cards.count)
	{
		[content addSubview:[self section:@"MODS THAT WORK"]];
		for (NSDictionary *m in cards) [content addSubview:[self catalogCard:m]];
	}
	[self layoutMods];
}
- (void)layoutMods
{
	const CGFloat W = _mods.bounds.size.width, H = _mods.bounds.size.height;
	if (W <= 0) return;
	_modsTitle.frame = NSMakeRect(26, 0, W - 360, 32);
	_modsSubtitle.frame = NSMakeRect(26, 34, W - 360, 20);
	_modsFolder.frame = NSMakeRect(W - 26 - 150, 8, 150, 38);
	_importMod.frame = NSMakeRect(W - 26 - 150 - 12 - 140, 8, 140, 38);
	CGFloat tx = 26;	// 2026-11-02: the tags' row
	for (NSView *b in _modsTags.subviews)
	{
		const CGFloat bw = b.fittingSize.width + 20;
		b.frame = NSMakeRect(tx, 0, bw, 28);
		tx += bw + 8;
	}
	_modsTags.frame = NSMakeRect(0, 64, W, 30);
	_modsScroll.frame = NSMakeRect(0, 102, W, H - 102);
	const CGFloat gap = 12, inner = W - 52;
	const int columns = inner > 1000 ? 3 : 2;
	const CGFloat cw = (inner - gap * (columns - 1)) / columns, ch = 130, rh = 58;
	CGFloat y = 0;
	int col = 0;
	for (NSView *v in _modsScroll.content.subviews)
	{
		const NSInteger kind = [v isKindOfClass:NSTextField.class] ? ((NSTextField *)v).tag : v.identifier.integerValue;
		if (kind != 22 && col) { y += ch + gap; col = 0; }	// a row of cards ends before anything else
		switch (kind)
		{
		case 20: v.frame = NSMakeRect(26, y + (y > 0 ? 10 : 0), inner, 16); y += (y > 0 ? 10 : 0) + 28; break;
		case 23: v.frame = NSMakeRect(26, y, inner, 38); y += 46; break;
		case 21:
			v.frame = NSMakeRect(26, y, inner, rh);
			[v viewWithTag:1].frame = NSMakeRect(16, (rh - 26) / 2, 26, 26);
			[v viewWithTag:2].frame = NSMakeRect(54, 9, inner - 180, 20);
			[v viewWithTag:3].frame = NSMakeRect(54, 31, inner - 180, 17);
			[v viewWithTag:4].frame = NSMakeRect(inner - 16 - 48, (rh - 28) / 2, 48, 28);
			[v viewWithTag:5].frame = NSMakeRect(inner - 16 - 48 - 12 - 36, (rh - 36) / 2, 36, 36);
			y += rh + 8;
			break;
		case 22:
		{
			v.frame = NSMakeRect(26 + col * (cw + gap), y, cw, ch);
			[v viewWithTag:1].frame = NSMakeRect(14, 14, 40, 40);
			[v viewWithTag:3].frame = NSMakeRect(66, 12, cw - 66 - 14, 20);
			NSTextField *chip = [v viewWithTag:5];
			chip.frame = NSMakeRect(66, 36, chip.attributedStringValue.size.width + 14, 17);
			[v viewWithTag:4].frame = NSMakeRect(14, 62, cw - 28, 34);
			[v viewWithTag:6].frame = NSMakeRect(14, ch - 26, cw - 28, 17);
			if (++col == columns) { y += ch + gap; col = 0; }
			break;
		}
		}
	}
	if (col) y += ch + gap;
	_modsScroll.content.frame = NSMakeRect(0, 0, W, y + 10);
}

// ------------------------------------------------ SETTINGS
- (void)buildSettings
{
	_settingsHeader = Label(Font(11, NSFontWeightHeavy), Hex(kGrey));
	_settingsHeader.attributedStringValue = Spaced(@"GAME SETTINGS", Font(11, NSFontWeightHeavy), Hex(kGrey), 1.6);
	[_settings addSubview:_settingsHeader];
	NSMutableArray *buttons = [NSMutableArray array];
	for (NSDictionary *c in _config.categories)
	{
		NSButton *b = [NSButton buttonWithTitle:@"" target:self action:@selector(categoryTapped:)];
		b.bordered = NO;
		b.alignment = NSTextAlignmentLeft;
		b.tag = (NSInteger)buttons.count;
		b.wantsLayer = YES;
		NSView *bar = [NSView new];
		bar.wantsLayer = YES;
		bar.layer.backgroundColor = Hex(kYellow).CGColor;
		bar.identifier = @"bar";
		[b addSubview:bar];
		[_settings addSubview:b];
		[buttons addObject:b];
	}
	_categoryButtons = buttons;
	_panelTitle = Label(Font(24, NSFontWeightBold), NSColor.whiteColor);
	_panelDetail = Label(Font(13.5, NSFontWeightRegular), Hex(kGrey));
	_undo = [MPLButton text:@"UNDO CHANGES" size:11.5 color:NSColor.whiteColor fill:NSColor.clearColor border:Hex(0xFFFFFF, 0.5) target:self action:@selector(undoTapped)];
	_shareSettings = [MPLButton text:@"IMPORT / EXPORT" size:11.5 color:NSColor.whiteColor fill:NSColor.clearColor border:Hex(0xFFFFFF, 0.5) target:self action:@selector(shareMenu:)];
	_shareSettings.toolTip = @"Import or export the Display, Graphics, Advanced Graphics and Performance settings";
	// 2026-11-02 evening (the user: "the languages folder should not act as a setting but rather as a button at the top
	// of the section (just like setting import etc.)")
	_languageFolder = [MPLButton text:@"LANGUAGES FOLDER" size:11.5 color:NSColor.whiteColor fill:NSColor.clearColor border:Hex(0xFFFFFF, 0.5) target:self action:@selector(openLanguageFolder)];
	_languageFolder.toolTip = LanguageFolderDetail();
	_languageFolder.hidden = YES;
	// 2026-11-08 (the user: "move the ... GTA VI - Files button to the top of the section (like import/export buttons are etc)")
	_gta6Folder = [MPLButton text:@"SHOW IN FINDER" size:11.5 color:NSColor.whiteColor fill:NSColor.clearColor border:Hex(0xFFFFFF, 0.5) target:self action:@selector(gta6OpenFolder)];
	_gta6Folder.hidden = YES;
	_rows = [MPLScroll new];
	for (NSView *v in @[_panelTitle, _panelDetail, _undo, _shareSettings, _languageFolder, _gta6Folder, _rows]) [_settings addSubview:v];
	[self reloadRows];
}
- (void)categoryTapped:(NSButton *)b
{
	_category = b.tag;
	[self reloadRows];
	[_rows scrollToTop];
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
	const CGFloat listX = 26, listW = fmin(210, W * 0.24);
	_settingsHeader.frame = NSMakeRect(listX, 4, listW, 16);
	CGFloat cy = 30;
	for (NSButton *b in _categoryButtons)
	{
		if (b.hidden) continue;	// 2026-11-05: GTA VI's settings have no GTA Online
		b.frame = NSMakeRect(listX - 14, cy, listW + 14, 40);
		cy += 44;
		for (NSView *v in b.subviews) if ([v.identifier isEqualToString:@"bar"]) v.frame = NSMakeRect(0, 9, 3, 22);
	}
	const CGFloat px = listX + listW + 18, pw = W - px - 16;
	// Import / Export (the graphics pages), the languages folder (Language) or GTA VI's folder at the right, Undo left of it
	const CGFloat topW = !_shareSettings.hidden || !_gta6Folder.hidden ? 160 : !_languageFolder.hidden ? 180 : 0, shareW = topW ? topW + 10 : 0;
	_panelTitle.frame = NSMakeRect(px, 0, pw - 150 - shareW, 30);
	_panelDetail.frame = NSMakeRect(px, 32, pw - 150 - shareW, 20);
	_shareSettings.frame = NSMakeRect(px + pw - 160, 6, 160, 36);
	_languageFolder.frame = NSMakeRect(px + pw - 180, 6, 180, 36);
	_gta6Folder.frame = NSMakeRect(px + pw - 160, 6, 160, 36);
	_undo.frame = NSMakeRect(px + pw - shareW - 144, 6, 144, 36);
	_rows.frame = NSMakeRect(px, 62, pw, H - 62);
	[self layoutRows];
}
- (void)reloadRows
{
	if (!_rows) return;
	// 2026-11-05 (game batch 133b): GTA VI's own settings: no GTA Online category, its accent on the picked one
	if (Gta6HidesCategory(_config.categories[_category][@"title"])) _category = 0;	// GTA VI's: no GTA Online; GTA V's: no GTA VI (2026-11-06)
	for (NSButton *b in _categoryButtons)
	{
		const BOOL sel = b.tag == _category;
		b.hidden = Gta6HidesCategory(_config.categories[b.tag][@"title"]);
		NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
		p.alignment = NSTextAlignmentLeft;
		p.firstLineHeadIndent = p.headIndent = 14;
		NSMutableAttributedString *t = [Spaced(_config.categories[b.tag][@"title"], Font(16, sel ? NSFontWeightBold : NSFontWeightMedium),
		                                       sel ? NSColor.whiteColor : Hex(kGrey), 0) mutableCopy];
		[t addAttribute:NSParagraphStyleAttributeName value:p range:NSMakeRange(0, t.length)];
		b.attributedTitle = t;
		for (NSView *v in b.subviews) if ([v.identifier isEqualToString:@"bar"]) { v.hidden = !sel; v.layer.backgroundColor = Hex(kYellow).CGColor; }
	}
	NSDictionary *c = _config.categories[_category];
	_panelTitle.stringValue = c[@"title"];
	_panelDetail.stringValue = c[@"detail"];
	const BOOL graphicsPage = [GraphicsPages() containsObject:c[@"title"]];
	_shareSettings.hidden = !graphicsPage;
	_languageFolder.hidden = ![c[@"title"] isEqualToString:@"Language"];
	_gta6Folder.hidden = ![c[@"title"] isEqualToString:@"GTA VI"];
	MPLFlipped *content = _rows.content;
	for (NSView *v in content.subviews.copy) [v removeFromSuperview];
	__weak MPLauncherMac *weakSelf = self;
	if ([c[@"title"] isEqualToString:@"Display"] && CmdMSAA() > 0)	// 2026-10-31 (game batch 113): first, in yellow
	{
		MPLButton *off = [self rowButton:@"TURN OFF" action:@selector(msaaOffTapped)];
		off.layer.borderColor = Hex(kYellow).CGColor;
		NSView *row = [self row:[NSString stringWithFormat:@"MSAA Is On (%d×)", CmdMSAA()] detail:kMSAAWarning control:off];
		((NSTextField *)[row viewWithTag:1]).textColor = Hex(kYellow);
		[content addSubview:row];
	}
	for (MPLSetting *s in c[@"items"])
	{
		NSView *control;
		if (s.toggle)
		{
			MPLToggle *t = [[MPLToggle alloc] initWithFrame:NSMakeRect(0, 0, 52, 30)];
			t.on = [s.value isEqualToString:s.values[1]];
			t.enabled = s.available && !_onQuit;
			t.target = self;
			t.action = @selector(rowToggled:);
			t.identifier = s.key;
			control = t;
		}
		else
		{
			MPLStepper *st = [[MPLStepper alloc] initWithFrame:NSMakeRect(0, 0, 250, 36)];
			st.setting = s;
			st.locked = _onQuit != nil;
			st.changed = ^{ [weakSelf settingChanged]; };
			[st refresh];
			control = st;
		}
		[content addSubview:[self row:s.title detail:s.available ? s.detail : [s.detail stringByAppendingString:@" Start the game once to make its settings file."] control:control]];
	}
	if ([c[@"title"] isEqualToString:@"Audio"])	// Self Radio's tracks (game batch 86)
	{
		const NSUInteger tracks = MusicTrackCount();
		[content addSubview:[self row:@"Self Radio Music"
		                      detail:[NSString stringWithFormat:@"%@. Your own MP3, M4A, AAC, WAV, FLAC, ALAC or AIFF files (10 s or longer). Apple Music and Spotify songs are protected.",
		                              tracks ? [NSString stringWithFormat:@"%lu %@", (unsigned long)tracks, tracks == 1 ? @"track" : @"tracks"] : @"No tracks yet"]
		                     control:[self rowButton:@"IMPORT" action:@selector(importMusic)]]];
		[content addSubview:[self row:@"The Music Folder"
		                      detail:@"Documents › Rockstar Games › GTA V › User Music. The game finds new tracks when it starts (or: Settings › Audio › Perform Quick Scan)."
		                     control:[self rowButton:@"OPEN" action:@selector(openMusicFolder)]]];
	}
	[_serverTimer invalidate];
	_serverTimer = nil;
	if ([c[@"title"] isEqualToString:@"GTA Online"])	// 2026-10-31: a community server (tools/online_server)
	{
		NSView *server = [self row:@"Community Server" detail:ServerRowDetail()
		                   control:[self rowButton:online_server().empty() ? @"ADD" : @"CHANGE" action:@selector(editServerTapped)]];
		_serverDetail = [server viewWithTag:2];
		[content addSubview:server];
		if (!online_server().empty())	// 2026-11-12: its join password
			[content addSubview:[self row:@"Server Password" detail:ServerPasswordRowDetail()
			                      control:[self rowButton:online_server_password().empty() ? @"SET" : @"CHANGE" action:@selector(editServerPasswordTapped)]]];
		// 2026-11-02 evening (the user: "GTA Online launcher setting section is design wise inconsistent w the rest - on/off
		// switches are done differently on the previous pages"): the yellow switches, not ON / OFF buttons
		MPLToggle *list = [[MPLToggle alloc] initWithFrame:NSMakeRect(0, 0, 52, 30)];
		list.on = online_listed();
		list.target = self;
		list.action = @selector(listedTapped);
		[content addSubview:[self row:@"List Hosted Sessions" detail:ListedRowDetail() control:list]];
		MPLButton *pw = [self rowButton:online_password().empty() ? @"SET" : @"CHANGE" action:@selector(editPasswordTapped)];	// 2026-11-01
		[content addSubview:[self row:@"Session Password" detail:PasswordRowDetail() control:pw]];
		MPLToggle *mic = [[MPLToggle alloc] initWithFrame:NSMakeRect(0, 0, 52, 30)];	// 2026-11-01
		mic.on = compat_VoiceMicOn() != 0;
		mic.target = self;
		mic.action = @selector(micTapped);
		[content addSubview:[self row:@"Voice Chat Microphone" detail:MicRowDetail() control:mic]];
		// 2026-11-03 (game batch 124): Talk Mode and Voice Range, dropdowns as Language's
		[content addSubview:[self row:@"Talk Mode" detail:TalkModeDetail(compat_VoiceTalkMode())
		                     control:[self dropdownButton:TalkModeTitle(compat_VoiceTalkMode()) action:@selector(talkModeMenu:)]]];
		[content addSubview:[self row:@"Voice Range" detail:VoiceRangeDetail(compat_VoiceRange())
		                     control:[self dropdownButton:VoiceRangeTitle(compat_VoiceRange()) action:@selector(voiceRangeMenu:)]]];
		[content addSubview:[self row:@"Run a Server" detail:@"A spare PC (Windows, Mac, Linux) runs one for your group: the GTAV Online Server folder in the release."
		                     control:[self rowButton:@"HOW" action:@selector(runServerTapped)]]];
		if (!online_server().empty())
			_serverTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshServerRow) userInfo:nil repeats:YES];
	}
	if ([c[@"title"] isEqualToString:@"GTA VI"])	// 2026-11-06: what GTA VI's page had in its box
	{
		NSDictionary *st = Gta6Status();
		const bool installed = [st[@"installed"] boolValue];
		[content addSubview:[self row:@"Install" detail:Gta6InstallDetail(st)
		                     control:[self rowButton:!installed ? @"INSTALL" : [st[@"upToDate"] boolValue] ? @"INSTALL AGAIN" : @"UPDATE" action:@selector(gta6Install)]]];
		_gta6Folder.toolTip = Gta6FolderDetail(st);	// 2026-11-08: the row it had is the button at the top now
		if (installed)
		{
			for (NSDictionary *o in Gta6Options())	// the HUD's heavy parts, in the mod's own files: they apply when GTA VI starts
			{
				const int state = Gta6OptionState(o);
				if (state < 0) continue;
				MPLToggle *t = [[MPLToggle alloc] initWithFrame:NSMakeRect(0, 0, 52, 30)];
				t.on = state == 1;
				t.identifier = o[@"title"];
				t.target = self;
				t.action = @selector(gta6OptionToggled:);
				[content addSubview:[self row:o[@"title"] detail:o[@"detail"] control:t]];
			}
			[content addSubview:[self row:@"Remove GTA VI" detail:kGta6RemoveDetail control:[self rowButton:@"REMOVE" action:@selector(gta6RemoveTapped)]]];
		}
	}
	if ([c[@"title"] isEqualToString:@"Language"])	// 2026-10-31: the pick applies at once (useLanguage:)
	{
		// 2026-11-02 evening: one row, a dropdown of Automatic, English and each translation (languageMenu:); the folder is
		// the button at the top
		NSDictionary *current = LanguageRows().firstObject;
		for (NSDictionary *r in LanguageRows()) if ([r[@"inUse"] boolValue]) current = r;
		[content addSubview:[self row:@"Language" detail:current[@"detail"] control:[self dropdownButton:current[@"title"] action:@selector(languageMenu:)]]];
	}
	_undo.hidden = !_config.anyDirty;
	[self layoutSettings];
}
- (void)rowToggled:(MPLToggle *)t
{
	MPLSetting *s = _config[t.identifier];
	s.index = t.on ? 1 : 0;
	[self settingChanged];
}
// 2026-11-02 evening: a choice from a menu (the action pops it up), in the stepper's box (Settings › Language; 2026-11-03
// GTA Online's Talk Mode and Voice Range)
- (MPLButton *)dropdownButton:(NSString *)text action:(SEL)action
{
	MPLButton *pick = [MPLButton text:@"" size:13.5 color:NSColor.whiteColor fill:Hex(0x1A1A1A, 0.9) border:nil target:self action:action];
	NSMutableAttributedString *title = [Spaced(text, Font(13.5, NSFontWeightBold), NSColor.whiteColor, 0) mutableCopy];	// the stepper's value
	NSTextAttachment *chevron = [NSTextAttachment new];	// in the title, not a view over the button (it would take the clicks)
	chevron.image = Symbol(@"chevron.up.chevron.down", 11, NSFontWeightBold, Hex(kGrey));
	chevron.bounds = NSMakeRect(0, -2, chevron.image.size.width, chevron.image.size.height);
	[title appendAttributedString:[[NSAttributedString alloc] initWithString:@"   "]];
	[title appendAttributedString:[NSAttributedString attributedStringWithAttachment:chevron]];
	pick.attributedTitle = title;
	pick.frame = NSMakeRect(0, 0, 250, 36);
	return pick;
}
- (MPLButton *)rowButton:(NSString *)text action:(SEL)action
{
	MPLButton *b = [MPLButton text:text size:11.5 color:NSColor.whiteColor fill:NSColor.clearColor border:Hex(0xFFFFFF, 0.5) target:self action:action];
	b.frame = NSMakeRect(0, 0, 124, 34);
	return b;
}
// A settings row (tags: 1 title, 2 detail, 3 line, 4 control)
- (NSView *)row:(NSString *)titleText detail:(NSString *)detailText control:(NSView *)control
{
	MPLFlipped *row = [MPLFlipped new];
	NSTextField *title = Label(Font(15.5, NSFontWeightSemibold), NSColor.whiteColor);
	title.stringValue = titleText ?: @"";
	title.tag = 1;
	NSTextField *detail = WrapLabel(Font(13, NSFontWeightRegular), Hex(kGrey), 2);
	detail.stringValue = detailText ?: @"";
	detail.toolTip = detailText;
	detail.tag = 2;
	NSTextField *line = Label(Font(1, NSFontWeightRegular), NSColor.clearColor);
	line.drawsBackground = YES;
	line.backgroundColor = Hex(0xFFFFFF, 0.08);
	line.tag = 3;
	control.identifier = control.identifier ?: @"control";
	for (NSView *v in @[title, detail, line, control]) [row addSubview:v];
	return row;
}
- (void)layoutRows
{
	const CGFloat W = _rows.bounds.size.width;
	CGFloat y = 0;
	for (NSView *row in _rows.content.subviews)
	{
		NSView *control = row.subviews.lastObject;
		const CGFloat cw = control.bounds.size.width, textW = W - cw - 28;
		NSTextField *detail = [row viewWithTag:2];
		const CGFloat dh = fmin(LabelHeight(detail, textW), 36);
		const CGFloat h = fmax(64, 14 + 20 + 3 + dh + 14);
		row.frame = NSMakeRect(0, y, W, h);
		[row viewWithTag:1].frame = NSMakeRect(0, 14, textW, 20);
		detail.frame = NSMakeRect(0, 37, textW, dh);
		control.frame = NSMakeRect(W - cw - 6, (h - control.bounds.size.height) / 2, cw, control.bounds.size.height);
		[row viewWithTag:3].frame = NSMakeRect(0, h - 1, W, 1);
		y += h;
	}
	_rows.content.frame = NSMakeRect(0, 0, W, y + 10);
}
- (void)settingChanged
{
	for (NSView *row in _rows.content.subviews)
	{
		NSView *control = row.subviews.lastObject;
		if ([control isKindOfClass:MPLStepper.class]) [(MPLStepper *)control refresh];
	}
	_undo.hidden = !_config.anyDirty;
	[self refreshPresets];
}
// ---- Self Radio's tracks: copies of the picked files in User Music; the game's scan does the rest
- (void)importMusic
{
	NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObject:UTTypeAudio];
	for (NSString *ext in MusicExtensions()) if (UTType *t = [UTType typeWithFilenameExtension:ext]) [types addObject:t];
	NSArray<NSURL *> *urls = [self pick:types multiple:YES prompt:@"Import" message:@"Your own music for Self Radio (copied into User Music)"];
	if (!urls.count) return;
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:MusicDir() withIntermediateDirectories:YES attributes:nil error:nil];
	NSUInteger done = 0;
	NSMutableArray<NSString *> *failed = [NSMutableArray array];
	for (NSURL *url in urls)
	{
		NSString *name = url.lastPathComponent ?: @"Track";
		if (![MusicExtensions() containsObject:name.pathExtension.lowercaseString]) { [failed addObject:[name stringByAppendingString:@" (not a format the game plays)"]]; continue; }
		NSString *dest = [MusicDir() stringByAppendingPathComponent:name];
		for (int i = 2; [fm fileExistsAtPath:dest]; i++)
			dest = [MusicDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@", name.stringByDeletingPathExtension, i, name.pathExtension]];
		if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:nil]) done++;	// copies: the Mac's originals stay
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
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:MusicDir() isDirectory:YES]];
}
// ---- Settings › Display's TURN OFF (2026-10-31, game batch 113): -multiSample out of commandline.txt
- (void)msaaOffTapped
{
	const bool ok = CmdMSAAOff();
	fprintf(stderr, "[launcher] MSAA: %s\n", ok ? "-multiSample taken out of commandline.txt" : "couldn't write commandline.txt");
	[_toast showTitle:ok ? @"MSAA is off" : @"MSAA is still on"
	             body:ok ? @"commandline.txt doesn't turn it on any more: the game starts without it." : [NSString stringWithFormat:@"commandline.txt couldn't be written (%@).", CmdPath()]
	           sticky:!ok];
	[self reloadRows];
}
// ---- Settings › GTA Online (2026-10-31): the community server
- (void)refreshServerRow
{
	if (!_serverDetail || _tab != kTabSettings) { [_serverTimer invalidate]; _serverTimer = nil; return; }
	NSString *text = ServerRowDetail();
	if ([text isEqualToString:_serverDetail.stringValue]) return;
	_serverDetail.stringValue = text;
	_serverDetail.toolTip = text;
	[self layoutSettings];	// one line while it looked the server up, two now perhaps
}
- (void)editServerTapped
{
	NSAlert *ask = [NSAlert new];
	ask.messageText = @"Community Server";
	ask.informativeText = @"The address your group's server shows when it starts, like 203.0.113.7 or myserver.example.net (with :port if it isn't 7788).";
	NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
	field.stringValue = @(online_server().c_str());
	field.placeholderString = @"address or address:port";
	ask.accessoryView = field;
	[ask addButtonWithTitle:@"Save"];
	[ask addButtonWithTitle:@"Cancel"];
	if (!online_server().empty()) [ask addButtonWithTitle:@"Remove"];
	ask.window.initialFirstResponder = field;
	const NSModalResponse r = [ask runModal];
	if (r != NSAlertFirstButtonReturn && r != NSAlertThirdButtonReturn) return;
	const std::string spec = r == NSAlertThirdButtonReturn ? "" : ServerSpecFrom(field.stringValue);
	online_set_server(spec);
	fprintf(stderr, "[launcher] community server: %s\n", spec.empty() ? "none" : "set");
	[self reloadRows];
}
- (void)editServerPasswordTapped	// 2026-11-12
{
	NSAlert *ask = [NSAlert new];
	ask.messageText = @"Server Password";
	ask.informativeText = @"The join password the server's owner gave you. Case counts.";
	NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
	field.stringValue = @(online_server_password().c_str());
	field.placeholderString = @"Password";
	ask.accessoryView = field;
	[ask addButtonWithTitle:@"Save"];
	[ask addButtonWithTitle:@"Cancel"];
	if (!online_server_password().empty()) [ask addButtonWithTitle:@"Remove"];
	ask.window.initialFirstResponder = field;
	const NSModalResponse r = [ask runModal];
	if (r != NSAlertFirstButtonReturn && r != NSAlertThirdButtonReturn) return;
	online_set_server_password(r == NSAlertThirdButtonReturn ? "" : (field.stringValue.UTF8String ?: ""));
	fprintf(stderr, "[launcher] server password: %s\n", online_server_password().empty() ? "none" : "set");
	[self reloadRows];
}
- (void)listedTapped
{
	online_set_listed(!online_listed());
	[self reloadRows];
}
- (void)micTapped	// 2026-11-01: macOS asks for the microphone when voice chat first opens it
{
	[NSUserDefaults.standardUserDefaults setBool:!compat_VoiceMicOn() forKey:@"voiceMic"];
	fprintf(stderr, "[launcher] voice chat microphone: %s\n", compat_VoiceMicOn() ? "on" : "off");
	[self reloadRows];
}
- (void)editPasswordTapped	// 2026-11-01
{
	NSAlert *ask = [NSAlert new];
	ask.messageText = @"Session Password";
	ask.informativeText = @"Players joining your sessions type it. Give it to the friends you invite.";
	NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
	field.stringValue = @(online_password().c_str());
	field.placeholderString = @"Password";
	ask.accessoryView = field;
	[ask addButtonWithTitle:@"Save"];
	[ask addButtonWithTitle:@"Cancel"];
	if (!online_password().empty()) [ask addButtonWithTitle:@"Remove"];
	ask.window.initialFirstResponder = field;
	const NSModalResponse r = [ask runModal];
	if (r != NSAlertFirstButtonReturn && r != NSAlertThirdButtonReturn) return;
	online_set_password(r == NSAlertThirdButtonReturn ? "" : (field.stringValue.UTF8String ?: ""));
	fprintf(stderr, "[launcher] session password: %s\n", online_password().empty() ? "none" : "set");
	[self reloadRows];
}
- (void)runServerTapped { [_toast showTitle:@"Run a Server" body:RunServerHelp() sticky:YES]; }
// ---- Settings › Language (2026-10-31): the pick, then the window's launcher made again in it (the views shown keep
// the text they were given): the same Play, Quit and settings (changes not yet saved stay), on this page
- (void)openLanguageFolder
{
	compat_L10nPrepareFolder();
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:compat_L10nFolder() isDirectory:YES]];
}
// 2026-11-02 evening: the Language row's dropdown, under it; the pick ticked, each one's detail as its tooltip
- (void)languageMenu:(NSButton *)sender
{
	NSMenu *m = [[NSMenu alloc] initWithTitle:@"Language"];
	NSMenuItem *note = [[NSMenuItem alloc] initWithTitle:kLanguageMenuNote action:nil keyEquivalent:@""];
	note.enabled = NO;
	[m addItem:note];
	[m addItem:NSMenuItem.separatorItem];
	for (NSDictionary *r in LanguageRows())
	{
		NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:r[@"title"] action:@selector(languagePicked:) keyEquivalent:@""];
		i.target = self;
		i.representedObject = r[@"choice"];
		i.toolTip = r[@"detail"];
		i.state = [r[@"inUse"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
		[m addItem:i];
	}
	m.autoenablesItems = NO;
	[m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}
// 2026-11-03 (game batch 124): GTA Online's Talk Mode and Voice Range
- (void)talkModeMenu:(NSButton *)sender
{
	NSMenu *m = [[NSMenu alloc] initWithTitle:@"Talk Mode"];
	NSMenuItem *note = [[NSMenuItem alloc] initWithTitle:kTalkModeMenuNote action:nil keyEquivalent:@""];
	note.enabled = NO;
	[m addItem:note];
	[m addItem:NSMenuItem.separatorItem];
	for (int mode : { (int)VOICE_TALK_PUSH, (int)VOICE_TALK_TOGGLE })
	{
		NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:TalkModeTitle(mode) action:@selector(talkModePicked:) keyEquivalent:@""];
		i.target = self;
		i.tag = mode;
		i.toolTip = TalkModeDetail(mode);
		i.state = mode == compat_VoiceTalkMode() ? NSControlStateValueOn : NSControlStateValueOff;
		[m addItem:i];
	}
	m.autoenablesItems = NO;
	[m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}
- (void)talkModePicked:(NSMenuItem *)i
{
	voice_set_talk_mode((int)i.tag);
	[self reloadRows];
}
- (void)voiceRangeMenu:(NSButton *)sender
{
	NSMenu *m = [[NSMenu alloc] initWithTitle:@"Voice Range"];
	NSMenuItem *note = [[NSMenuItem alloc] initWithTitle:kVoiceRangeMenuNote action:nil keyEquivalent:@""];
	note.enabled = NO;
	[m addItem:note];
	[m addItem:NSMenuItem.separatorItem];
	for (int metres : kVoiceRanges)
	{
		NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:VoiceRangeTitle(metres) action:@selector(voiceRangePicked:) keyEquivalent:@""];
		i.target = self;
		i.tag = metres;
		i.state = metres == compat_VoiceRange() ? NSControlStateValueOn : NSControlStateValueOff;
		[m addItem:i];
	}
	m.autoenablesItems = NO;
	[m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}
- (void)voiceRangePicked:(NSMenuItem *)i
{
	voice_set_range((int)i.tag);
	[self reloadRows];
}
- (void)languagePicked:(NSMenuItem *)i
{
	[self useLanguage:i.representedObject];
}
- (void)useLanguage:(NSString *)choice
{
	if (_launching || _importing) return;
	compat_L10nChoose(choice);
	if (!self.window) { [self reloadRows]; return; }
	MPLauncherMac *now = [[MPLauncherMac alloc] initWithPlay:_onPlay quit:_onQuit config:_config];
	[NSNotificationCenter.defaultCenter removeObserver:self];
	LauncherReplaced(now);
	[now showSettingsCategory:_category];
	fprintf(stderr, "[launcher] language: %s\n", (compat_L10nInUse() ?: @"English").UTF8String);
}
// ---- graphics settings: MPLauncherConfig graphicsExport / graphicsImport, from a menu under the button
- (void)shareMenu:(NSButton *)sender
{
	NSMenu *m = [[NSMenu alloc] initWithTitle:@"Display, Graphics, Advanced Graphics and Performance"];
	[m addItemWithTitle:@"Export as a File…" action:@selector(exportFile) keyEquivalent:@""].target = self;
	[m addItemWithTitle:@"Copy as Text" action:@selector(exportText) keyEquivalent:@""].target = self;
	[m addItem:NSMenuItem.separatorItem];
	[m addItemWithTitle:@"Import a File…" action:@selector(importFile) keyEquivalent:@""].target = self;
	[m addItemWithTitle:@"Paste Settings" action:@selector(importText) keyEquivalent:@""].target = self;
	if (_onQuit) for (NSMenuItem *i in m.itemArray) if (i.action == @selector(importFile) || i.action == @selector(importText)) i.enabled = NO;
	m.autoenablesItems = NO;
	[m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}
- (void)exportText
{
	NSData *json = [_config graphicsExport];
	if (!json) return;
	[NSPasteboard.generalPasteboard clearContents];
	[NSPasteboard.generalPasteboard setString:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] forType:NSPasteboardTypeString];
	[_toast showTitle:@"Settings copied" body:@"Paste them in a message. On the other device: Settings › Import / Export › Paste settings." sticky:NO];
}
- (void)exportFile
{
	NSData *json = [_config graphicsExport];
	if (!json) return;
	NSSavePanel *panel = [NSSavePanel savePanel];
	panel.nameFieldStringValue = [NSString stringWithFormat:@"GTA V graphics settings (%@ %@).json", DeviceName(), ChipName()];
	panel.allowedContentTypes = @[UTTypeJSON];
	if ([panel runModal] != NSModalResponseOK || !panel.URL) return;
	if ([json writeToURL:panel.URL atomically:YES])
		[_toast showTitle:@"Settings exported" body:panel.URL.lastPathComponent sticky:NO];
	else
		[_toast showTitle:@"Not exported" body:@"That file couldn't be written." sticky:NO];
}
- (void)importText
{
	if ([self settingsLocked]) return;
	NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
	if (!text.length) { [_toast showTitle:@"Not imported" body:@"The clipboard has no text. Copy the settings first (Import / Export › Copy as text)." sticky:NO]; return; }
	[self importGraphicsData:[text dataUsingEncoding:NSUTF8StringEncoding]];
}
- (void)importFile
{
	if ([self settingsLocked]) return;
	NSURL *url = [self pick:@[UTTypeJSON, UTTypePlainText] multiple:NO prompt:@"Import" message:@"A GTA V graphics settings file (.json)"].firstObject;
	if (!url) return;
	NSData *data = [NSData dataWithContentsOfURL:url];
	if (!data) { [_toast showTitle:@"Not imported" body:@"That file couldn't be read." sticky:NO]; return; }
	[self importGraphicsData:data];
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

// ---- the test (MACPORT_LAUNCHER_TEST=<dir>): every page as <dir>/<name>.png, a preset picked and taken back, then Play
// (nothing changed: nothing written), or quit with MACPORT_LAUNCHER_TEST_PLAY=0
- (void)runTest:(NSString *)dir
{
	[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	NSMutableArray<void (^)(void)> *steps = [NSMutableArray array];
	__block NSUInteger at = 0;
	__weak MPLauncherMac *me = self;
	void (^shot)(NSString *) = ^(NSString *name) { SnapshotView(me, [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]]); };
	if (FreeNoteForced())	// 2026-11-10: MACPORT_FREE_NOTE=1: the first-start reminder first (taken away without counting as seen)
	{
		__block MPLFreeNote *note = nil;
		[steps addObject:^{ note = [MPLFreeNote showIn:me]; }];
		[steps addObject:^{ shot(@"free_note"); }];
		[steps addObject:^{ [note removeFromSuperview]; note = nil; }];
	}
	[steps addObject:^{ shot(@"games"); }];
	[steps addObject:^{ [me selectTab:kTabOnline animated:NO]; }];	// 2026-10-29: GTA Online, then its Join card
	[steps addObject:^{ shot(@"online"); }];
	[steps addObject:^{ MPLauncherMac *l = me; [l modeTapped:l->_modeCards[2]]; }];
	if (!online_server().empty())	// 2026-10-31: until the community server's list came (8 s at most)
	{
		__block int waits = 0;
		[steps addObject:^{ MPLauncherMac *l = me; if (p2p_server_sessions().empty() && waits++ < 16) { at--; return; } [l reloadNearby]; }];
	}
	[steps addObject:^{ shot(@"online_join"); }];
	if (getenv("MACPORT_LAUNCHER_TEST_JOIN"))	// the first nearby session, then Play into it
	{
		[steps addObject:^{ MPLauncherMac *l = me; if (l->_nearbyRows.count) [l nearbyTapped:l->_nearbyRows[0]]; }];
		[steps addObject:^{ shot(@"online_join_picked"); }];
		[steps addObject:^{ [me onlinePlayTapped]; }];
		[steps addObject:^{ at = steps.count; }];	// the game starts: the rest of the test is skipped
	}
	if (const char *real = getenv("MACPORT_LAUNCHER_TEST_REALONLINE"))	// batch 159: Rockstar's own GTA Online switched on (alone,
	{																	// then Join), then back as it was; "play": Play into it
		__block id before = nil;
		void (^restore)(void) = ^{
			if (before) [NSUserDefaults.standardUserDefaults setObject:before forKey:kRealOnlineKey];
			else [NSUserDefaults.standardUserDefaults removeObjectForKey:kRealOnlineKey];
		};
		[steps addObject:^{
			before = [NSUserDefaults.standardUserDefaults objectForKey:kRealOnlineKey];
			MPLauncherMac *l = me;
			[l modeTapped:l->_modeCards[0]];
			if (!RealOnlineOn()) [l realOnlineTapped];
		}];
		[steps addObject:^{ shot(@"online_real"); }];
		[steps addObject:^{ MPLauncherMac *l = me; [l modeTapped:l->_modeCards[2]]; }];
		[steps addObject:^{ shot(@"online_real_join"); }];
		[steps addObject:^{ MPLauncherMac *l = me; [l modeTapped:l->_modeCards[0]]; }];
		if (!strcmp(real, "play"))
		{
			[steps addObject:^{ [me onlinePlayTapped]; restore(); at = steps.count; }];	// launchOnline read the switch already
		}
		[steps addObject:^{ restore(); [me reloadOnline]; }];
		[steps addObject:^{ shot(@"online_real_off"); }];
	}
	[steps addObject:^{ MPLauncherMac *l = me; [l modeTapped:l->_modeCards[0]]; }];
	if (const char *gta6 = getenv("MACPORT_LAUNCHER_TEST_GTA6"))	// 2026-11-05 (game batch 133): the GTA VI page, its INSTALL from the
	{															// folder, its cards; "play": then Play into GTA VI
		const bool play = !strcmp(gta6, "play");
		[steps addObject:^{ [me selectTab:kTabGta6 animated:NO]; }];
		[steps addObject:^{ shot(@"gta6"); }];
		[steps addObject:^{ MPLauncherMac *l = me; if (Gta6WantsInstall(Gta6Status())) [l gta6Install]; }];	// 2026-11-06: Play's INSTALL / UPDATE
		[steps addObject:^{ shot(@"gta6_installing"); }];
		[steps addObject:^{
			MPLauncherMac *l = me;
			if (l->_importing) { at--; return; }	// this step again until it's done
			fprintf(stderr, "[launcher] test: GTA VI: %s\n", Gta6Summary(Gta6Status()).UTF8String);
		}];
		[steps addObject:^{ MPLauncherMac *l = me; [l->_toast hide]; [l reloadGta6]; }];
		[steps addObject:^{ shot(@"gta6_installed"); }];
		[steps addObject:^{
			MPLauncherMac *l = me;
			NSClipView *clip = l->_gta6TileScroll.contentView;
			[clip scrollToPoint:NSMakePoint(fmax(0, l->_gta6TileScroll.content.frame.size.width - clip.bounds.size.width), 0)];
			[l->_gta6TileScroll reflectScrolledClipView:clip];
			[l tilesScrolled];
		}];
		[steps addObject:^{ shot(@"gta6_cards_end"); }];
		[steps addObject:^{ MPLauncherMac *l = me; [l->_gta6TileScroll.contentView scrollToPoint:NSZeroPoint]; [l->_gta6TileScroll reflectScrolledClipView:l->_gta6TileScroll.contentView]; }];
		// batch 133b: its own Data and Settings, no MODS; 2026-11-06: no saves there, Settings › GTA VI has the install's rows
		[steps addObject:^{ [me selectTab:kTabData animated:NO]; }];
		[steps addObject:^{
			MPLauncherMac *l = me;
			bool modsShown = false;
			for (NSButton *t in l->_tabs) modsShown |= t.tag == kTabMods && !t.hidden;
			fprintf(stderr, "[launcher] test: GTA VI's data %s, MODS tab %s, IMPORT SAVE %s, settings from %s\n", UserDir().lastPathComponent.UTF8String,
			        modsShown ? "shown" : "hidden", l->_importSave.hidden ? "hidden" : "shown", XmlPath().UTF8String);
			[l reloadData];
		}];
		[steps addObject:^{ shot(@"gta6_data"); }];
		[steps addObject:^{ [me gta6ShowSettings]; }];
		[steps addObject:^{ shot(@"gta6_settings"); }];
		[steps addObject:^{ [me showSettingsCategory:0]; }];
		[steps addObject:^{ shot(@"gta6_settings_page"); }];
		[steps addObject:^{ [me selectTab:kTabGta6 animated:NO]; }];
		if (play)
		{
			[steps addObject:^{ [me gta6PlayTapped]; }];
			[steps addObject:^{ at = steps.count; }];	// the game starts: the rest of the test is skipped
		}
	}
	[steps addObject:^{ [me selectTab:kTabMods animated:NO]; }];
	[steps addObject:^{ shot(@"mods"); }];
	if (const char *import = getenv("MACPORT_LAUNCHER_TEST_IMPORT"))	// 2026-10-28: IMPORT MOD on that file: the notice and Play
	{																	// while it works, the bar's values in import_progress.txt
		NSString *path = @(import);
		NSMutableString *log = [NSMutableString string];
		__block NSTimer *sampler = nil;
		[steps addObject:^{
			[me importPaths:@[path] names:@[path.lastPathComponent]];
			sampler = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *) {
				NSString *step = nil;
				uint64_t total = 0;
				int file = 0, files = 0;
				const double now = ImportProgressNow(&step, &total, &file, &files);
				[log appendFormat:@"%.4f %d/%d %llu %@\n", now, file, files, (unsigned long long)total, step];
			}];
			[NSRunLoop.mainRunLoop addTimer:sampler forMode:NSRunLoopCommonModes];
		}];
		[steps addObject:^{ shot(@"mods_importing"); }];
		[steps addObject:^{ [me selectTab:kTabGames animated:NO]; }];
		[steps addObject:^{ shot(@"games_importing"); }];
		[steps addObject:^{
			MPLauncherMac *l = me;
			if (l->_importing) { at--; return; }	// this step again until it's done
			[sampler invalidate];
			[log writeToFile:[dir stringByAppendingPathComponent:@"import_progress.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
			[l selectTab:kTabMods animated:NO];
		}];
		[steps addObject:^{ shot(@"mods_imported"); }];
	}
	if (const char *notice = getenv("MACPORT_LAUNCHER_TEST_NOTICE"))	// 2026-10-29: a long message in the notice, then clicked
	{																	// open (its sheet as message.png) and closed
		NSString *text = [NSString stringWithContentsOfFile:@(notice) encoding:NSUTF8StringEncoding error:nil] ?: @"Not imported\nNo text";
		const NSRange nl = [text rangeOfString:@"\n"];
		[steps addObject:^{
			MPLauncherMac *l = me;
			[l->_toast showTitle:nl.location == NSNotFound ? text : [text substringToIndex:nl.location]
			                body:nl.location == NSNotFound ? @"" : [text substringFromIndex:nl.location + 1] sticky:YES];
		}];
		[steps addObject:^{ shot(@"notice_long"); }];
		[steps addObject:^{ MPLauncherMac *l = me; [l->_toast mouseUp:[NSEvent new]]; }];
		[steps addObject:^{ MPLauncherMac *l = me; fprintf(stderr, "[launcher] test: the message %s\n", l->_message ? "is up" : "didn't open"); }];
		[steps addObject:^{ shot(@"message"); }];
		[steps addObject:^{ MPLauncherMac *l = me; [l->_message close]; [l->_toast hide]; }];
	}
	[steps addObject:^{	// 2026-10-30: the last mod's row clicked: everything about it (mods_details.png)
		MPLauncherMac *l = me;
		NSString *name = nil;
		for (NSView *row in l->_modsScroll.content.subviews)
			for (NSGestureRecognizer *g in row.gestureRecognizers)
				if ([row.identifier isEqualToString:@"21"] && [g isKindOfClass:MPLModClick.class]) name = ((MPLModClick *)g).modName;
		if (name) [l showModDetails:name];
		fprintf(stderr, "[launcher] test: %s's details %s\n", name.UTF8String ?: "no mod", l->_message ? "open" : "not open");
	}];
	[steps addObject:^{ shot(@"mods_details"); }];
	[steps addObject:^{ MPLauncherMac *l = me; [l->_message close]; }];
	[steps addObject:^{ [me selectTab:kTabData animated:NO]; }];
	[steps addObject:^{ shot(@"data"); }];
	[steps addObject:^{ [me showSaves]; }];
	[steps addObject:^{ shot(@"saves"); }];
	for (NSUInteger i = 0; i < _config.categories.count; i++)
	{
		NSString *name = [[[_config.categories[i][@"title"] lowercaseString] stringByReplacingOccurrencesOfString:@" " withString:@"_"]
		                     stringByReplacingOccurrencesOfString:@"&" withString:@"and"];
		[steps addObject:^{ [me showSettingsCategory:(NSInteger)i]; }];
		[steps addObject:^{ shot([@"settings_" stringByAppendingString:name]); }];
	}
	if (getenv("MACPORT_LAUNCHER_TEST_MSAA"))	// 2026-10-31 (game batch 113): Display's TURN OFF, then the page again
	{
		[steps addObject:^{ [me showSettingsCategory:0]; [me msaaOffTapped]; }];
		[steps addObject:^{ shot(@"settings_display_msaa_off"); }];
	}
	[steps addObject:^{ MPLauncherMac *l = me; [l selectTab:kTabGames animated:NO]; [l tileTapped:l->_tiles[1]]; }];	// Balanced
	[steps addObject:^{ shot(@"games_preset"); }];
	[steps addObject:^{
		MPLauncherMac *l = me;
		NSMutableString *dirty = [NSMutableString string];
		for (MPLSetting *x in l->_config.all) if (x.dirty) [dirty appendFormat:@" %@=%@", x.key, x.value];
		fprintf(stderr, "[launcher] test: Balanced changes%s\n", dirty.UTF8String);
		[l undoTapped];
		fprintf(stderr, "[launcher] test: after undo, %s\n", l->_config.anyDirty ? "still changed" : "nothing changed");
	}];
	if (const char *language = getenv("MACPORT_LAUNCHER_TEST_LANGUAGE"))	// 2026-10-31: that pick (compat_L10nChoose's), the
	{																		// window's new launcher on Settings › Language, then quits
		NSString *choice = @(language);
		[steps addObject:^{ MPLauncherMac *l = me; [l showSettingsCategory:(NSInteger)l->_config.categories.count - 1]; [l useLanguage:choice]; }];
		[steps addObject:^{
			SnapshotView(LauncherShown(), [dir stringByAppendingPathComponent:@"language_picked.png"]);
			fprintf(stderr, "[launcher] test: language %s, the window's launcher %s\n", (compat_L10nInUse() ?: @"English").UTF8String,
			        LauncherShown() == me ? "the same" : "made again");
			fflush(NULL);
			_exit(0);
		}];
	}
	[steps addObject:^{
		const char *play = getenv("MACPORT_LAUNCHER_TEST_PLAY");
		if (play && !atoi(play)) { fprintf(stderr, "[launcher] test: done\n"); fflush(NULL); _exit(0); }
		[me playTapped];
	}];
	__block void (^next)(void);
	next = ^{
		if (at >= steps.count) return;
		steps[at++]();
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), next);
	};
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), next);
}
@end

// ---------------------------------------------------------------- the window and the entry points
static MPLWindow *s_window;
static MPLAppDelegate *s_appDelegate;
static id<NSApplicationDelegate> s_gameDelegate;	// macwin's, put back when the launcher goes
static NSView *LauncherShown(void) { return s_window.contentView; }
static void LauncherReplaced(MPLauncherMac *now)
{
	if (!s_window) return;
	s_window.contentView = now;
	s_window.initialFirstResponder = now;
	__weak MPLauncherMac *weak = now;
	s_window.onKey = ^BOOL(NSEvent *e) { return [weak key:e]; };
	[s_window makeFirstResponder:now];
	s_appDelegate.launcher = now;
}

static MPLWindow *LauncherWindow(MPLauncherMac *launcher)
{
	NSRect screen = NSScreen.mainScreen.visibleFrame;
	const CGFloat w = fmin(1240, screen.size.width * 0.86), h = fmin(720, screen.size.height * 0.86);
	MPLWindow *win = [[MPLWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
	                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
	                                                        NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
	                                                backing:NSBackingStoreBuffered defer:NO];
	win.title = @"Rockstar Games Launcher";
	win.titlebarAppearsTransparent = YES;
	win.titleVisibility = NSWindowTitleHidden;
	win.backgroundColor = NSColor.blackColor;
	win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	win.contentMinSize = NSMakeSize(980, 580);
	win.releasedWhenClosed = NO;
	win.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
	win.contentView = launcher;
	win.initialFirstResponder = launcher;
	__weak MPLauncherMac *weak = launcher;
	win.onKey = ^BOOL(NSEvent *e) { return [weak key:e]; };
	[win center];
	s_appDelegate = [MPLAppDelegate new];
	s_appDelegate.launcher = launcher;
	win.delegate = s_appDelegate;
	s_gameDelegate = NSApp.delegate;
	NSApp.delegate = s_appDelegate;
	return win;
}
static void CloseLauncherWindow()
{
	[s_window orderOut:nil];
	s_window.delegate = nil;
	s_window.contentView = [NSView new];	// lets the launcher go
	s_window = nil;
	if (s_gameDelegate) NSApp.delegate = s_gameDelegate;
	s_gameDelegate = nil;
}

extern "C" bool macwin_launcher_wanted(void)
{
	UndoBenchmarkOptions();
	[NSFileManager.defaultManager createDirectoryAtPath:MusicDir() withIntermediateDirectories:YES attributes:nil error:nil];	// Self Radio's
	compat_L10nPrepareFolder();	// launcherlang, with the texts to translate
	if (const char *env = getenv("MACPORT_LAUNCHER")) if (*env) return atoi(env) != 0;
	if (NSEvent.modifierFlags & NSEventModifierFlagOption) return true;	// held while the game opens
	if (getppid() != 1) return false;	// a start from a shell (scripts, tests): only with MACPORT_LAUNCHER=1
	return true;	// 2026-10-29: every start from Finder or the Dock (no Show Launcher at Start any more: a "showLauncher" set off is ignored)
}

// Before the game thread starts (main thread): the window until Play, which has written the options by then
extern "C" void macwin_launcher_run(void)
{
	__block BOOL played = NO;
	MPLauncherMac *launcher = [[MPLauncherMac alloc] initWithPlay:^{
		played = YES;
		[NSApp stopModal];
		[NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
		                                windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
	} quit:nil];
	s_window = LauncherWindow(launcher);
	[s_window makeKeyAndOrderFront:nil];
	[NSApp activateIgnoringOtherApps:YES];
	fprintf(stderr, "[launcher] shown\n");
	if (const char *test = getenv("MACPORT_LAUNCHER_TEST")) [launcher runTest:@(test)];
	else if (FreeNoteDue()) [MPLFreeNote showIn:launcher];	// 2026-11-10: the first-start reminder
	while (!played) [NSApp runModalForWindow:s_window];	// a stopModal from a sheet or an alert doesn't end it
	CloseLauncherWindow();
}

// Exit Game in the pause menu (game batch 98, its update thread): the launcher over the waiting game until CONTINUE (0)
// or Quit the game (1), as on iOS (user32_uikit.mm). Not modal: the game's window calls (its render thread's) still
// go through the main queue meanwhile.
extern "C" __attribute__((visibility("default"))) int compat_ReturnToLauncher(void)
{
	if ([NSThread isMainThread]) return 1;	// it would wait on itself
	if (const char *env = getenv("MACPORT_LAUNCHER")) if (*env && !atoi(env)) return 1;	// scripted runs quit as the PC does
	__block int result = 1;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_main_queue(), ^{
		if (macwin_trainer_open()) macwin_trainer_toggle();
		NSWindow *game = ((__bridge NSView *)macwin_main_view()).window;
		void (^finish)(int) = ^(int r) {
			dispatch_async(dispatch_get_main_queue(), ^{	// after the click that got here has finished with the window
				CloseLauncherWindow();
				[game makeKeyAndOrderFront:nil];
				result = r;
				dispatch_semaphore_signal(done);
			});
		};
		MPLauncherMac *launcher = [[MPLauncherMac alloc] initWithPlay:^{ finish(0); } quit:^{ finish(1); }];
		s_window = LauncherWindow(launcher);
		s_window.level = NSFloatingWindowLevel;	// over a full-screen game's window
		[s_window makeKeyAndOrderFront:nil];
		[NSApp activateIgnoringOtherApps:YES];
		fprintf(stderr, "[launcher] shown after Exit Game (the game waits)\n");
	});
	dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
	return result;
}
