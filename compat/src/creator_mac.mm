// The character creator on the Mac (2026-10-29, game batch 99), included at the end of cheatmenu_mac.mm: a panel over
// the left of the game window, the game's camera on the character to its right. The pages and rows are
// creator_model.h's (the same as iOS); a change goes to the game at once (online_creator_set) and shows on the
// character the next frame. The first time (no character yet) there is no Cancel: Save & Play takes the player into
// the world. While it shows the keyboard and the mouse are its (macwin_overlay_input).
#include "creator_model.h"

static const CGFloat kCRWidth = 400;

// Over the whole game view while the creator shows, as iOS's CRShield: the panel on the left; a drag on the rest turns
// the character, and no click goes on to the game's view (2026-10-29: one there opened the trainer over the creator, and
// closing that gave the game the mouse, its cursor hidden, with the creator still up)
@interface CRMacShield : NSView
@end
@implementation CRMacShield
{
	CGFloat _lastX;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e { _lastX = [self convertPoint:e.locationInWindow fromView:nil].x; }
- (void)mouseDragged:(NSEvent *)e
{
	const CGFloat x = [self convertPoint:e.locationInWindow fromView:nil].x;
	online_creator_view(-1, (float)(x - _lastX) * 0.6f);
	_lastX = x;
}
- (void)rightMouseDown:(NSEvent *)e {}
- (void)otherMouseDown:(NSEvent *)e {}
@end

// A row's view: the title and its control, laid out from the top
@interface CRMacRow : NSView
@property (nonatomic) int index;
@end
@implementation CRMacRow
- (BOOL)isFlipped { return YES; }
@end

@interface CRMacPanel : NSView <NSTextFieldDelegate>
- (void)reloadFromGame:(BOOL)firstTime;
- (void)testShot:(NSString *)path;
- (void)testPage:(NSInteger)page;
- (void)testRandom;
- (void)testSave;
@end

@implementation CRMacPanel
{
	MacportOnlineChar _c;
	BOOL _first;
	std::vector<CRPage> _pages;
	NSInteger _page;
	NSTextField *_kicker, *_title, *_hint;
	NSArray<NSButton *> *_tabs, *_views;
	NSScrollView *_scroll;
	NSView *_doc;
	NSTextField *_name;
	NSButton *_random, *_cancel, *_save, *_turnL, *_turnR;
	NSTimer *_refresh;
	NSInteger _view;
}

- (BOOL)isFlipped { return YES; }
// a click on the panel between its controls (its background, a title, the list's empty end) stops here, as on the
// trainer's panel: AppKit would hand it on to the shield (a turn) and, before the shield, to the game's view
- (void)mouseDown:(NSEvent *)e {}
- (void)rightMouseDown:(NSEvent *)e {}

- (NSButton *)pill:(NSString *)text action:(SEL)action primary:(BOOL)primary
{
	NSButton *b = [NSButton buttonWithTitle:text target:self action:action];
	b.bordered = NO;
	b.wantsLayer = YES;
	b.layer.cornerRadius = 6;
	b.layer.backgroundColor = (primary ? CMHex(kCMYellow) : CMHex(0xFFFFFF, 0.1)).CGColor;
	b.attributedTitle = CMSpaced(text, [NSFont systemFontOfSize:12 weight:NSFontWeightBold], primary ? NSColor.blackColor : NSColor.whiteColor, 0.8);
	return b;
}

- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = CMHex(0x0B0B0B, 0.92).CGColor;
	self.layer.cornerRadius = 12;
	self.layer.borderColor = CMHex(0xFFFFFF, 0.08).CGColor;
	self.layer.borderWidth = 1;

	_kicker = CMLabel([NSFont systemFontOfSize:11 weight:NSFontWeightHeavy], CMHex(kCMYellow));
	_title = CMLabel([NSFont systemFontOfSize:20 weight:NSFontWeightBold], NSColor.whiteColor);
	_hint = CMLabel([NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular], CMHex(0xA8A8A8));
	_hint.lineBreakMode = NSLineBreakByWordWrapping;
	_hint.maximumNumberOfLines = 2;
	for (NSView *v in @[_kicker, _title, _hint]) [self addSubview:v];

	NSMutableArray *tabs = [NSMutableArray array];
	for (NSString *t in @[@"HERITAGE", @"FEATURES", @"APPEARANCE", @"APPAREL"])
	{
		NSButton *b = [NSButton buttonWithTitle:t target:self action:@selector(tabClicked:)];
		b.bordered = NO;
		b.tag = (NSInteger)tabs.count;
		[tabs addObject:b];
		[self addSubview:b];
	}
	_tabs = tabs;

	NSMutableArray *views = [NSMutableArray array];
	for (NSString *t in @[@"BODY", @"FACE", @"TORSO"])
	{
		NSButton *b = [NSButton buttonWithTitle:t target:self action:@selector(viewClicked:)];
		b.bordered = NO;
		b.tag = (NSInteger)views.count;
		[views addObject:b];
		[self addSubview:b];
	}
	_views = views;
	_turnL = [NSButton buttonWithImage:CMSymbol(@"arrow.counterclockwise", 13, NSFontWeightSemibold, NSColor.whiteColor) target:self action:@selector(turnLeft)];
	_turnR = [NSButton buttonWithImage:CMSymbol(@"arrow.clockwise", 13, NSFontWeightSemibold, NSColor.whiteColor) target:self action:@selector(turnRight)];
	for (NSButton *b in @[_turnL, _turnR]) { b.bordered = NO; b.toolTip = @"Turn the character"; [self addSubview:b]; }

	_scroll = [NSScrollView new];
	_scroll.drawsBackground = NO;
	_scroll.hasVerticalScroller = YES;
	_scroll.scrollerStyle = NSScrollerStyleOverlay;
	_doc = [CRMacRow new];
	_scroll.documentView = _doc;
	[self addSubview:_scroll];

	_name = [NSTextField textFieldWithString:@""];
	_name.placeholderString = @"Name (others see it in sessions)";
	_name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
	_name.textColor = NSColor.whiteColor;
	_name.backgroundColor = CMHex(0xFFFFFF, 0.08);
	_name.drawsBackground = YES;
	_name.bezeled = NO;
	_name.focusRingType = NSFocusRingTypeNone;
	_name.delegate = self;
	[self addSubview:_name];

	_random = [self pill:@"RANDOM" action:@selector(randomize) primary:NO];
	_cancel = [self pill:@"CANCEL" action:@selector(cancel) primary:NO];
	_save = [self pill:@"SAVE & PLAY" action:@selector(save) primary:YES];
	for (NSButton *b in @[_random, _cancel, _save]) [self addSubview:b];
	return self;
}

- (void)reloadFromGame:(BOOL)firstTime
{
	bool first = false;
	online_creator_get(&_c, &first);
	_first = first || firstTime;
	_pages = CreatorPages(_c.female);
	if (_page >= (NSInteger)_pages.size()) _page = 0;
	_kicker.attributedStringValue = CMSpaced(@"GTA ONLINE", _kicker.font, CMHex(kCMYellow), 1.6);
	_title.stringValue = _first ? @"Create your character" : @"Edit your character";
	_hint.stringValue = _first ? @"Pick the parents first: the face starts from their mix. Everything here can be changed later in the trainer's Online page."
	                           : @"Changes show on the character as you make them. Cancel puts the saved look back.";
	_name.stringValue = @(_c.name);
	[_save setAttributedTitle:CMSpaced(_first ? @"SAVE & PLAY" : @"SAVE", [NSFont systemFontOfSize:12 weight:NSFontWeightBold], NSColor.blackColor, 0.8)];
	_cancel.hidden = _first;
	[self styleButtons];
	[self buildRows];
	[self layoutAll];
	if (!_refresh)
		_refresh = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(refreshValues) userInfo:nil repeats:YES];
}

- (void)styleButtons
{
	for (NSButton *b in _tabs)
	{
		const BOOL on = b.tag == _page;
		b.attributedTitle = CMSpaced(b.title, [NSFont systemFontOfSize:10.5 weight:NSFontWeightHeavy], on ? NSColor.blackColor : CMHex(0xCFCFCF), 1.0);
		b.wantsLayer = YES;
		b.layer.cornerRadius = 5;
		b.layer.backgroundColor = (on ? CMHex(kCMYellow) : CMHex(0xFFFFFF, 0.07)).CGColor;
	}
	for (NSButton *b in _views)
	{
		const BOOL on = b.tag == _view;
		b.attributedTitle = CMSpaced(b.title, [NSFont systemFontOfSize:10 weight:NSFontWeightBold], on ? NSColor.whiteColor : CMHex(0x8A8A8A), 0.8);
		b.wantsLayer = YES;
		b.layer.cornerRadius = 4;
		b.layer.backgroundColor = (on ? CMHex(0xFFFFFF, 0.16) : NSColor.clearColor).CGColor;
	}
}

// ---- the rows ----
- (void)buildRows
{
	for (NSView *v in [_doc.subviews copy]) [v removeFromSuperview];
	const CRPage &page = _pages[(size_t)_page];
	CGFloat y = 4;
	const CGFloat w = kCRWidth - 36;
	for (size_t i = 0; i < page.rows.size(); i++)
	{
		const CRRow &r = page.rows[i];
		CRMacRow *row = [[CRMacRow alloc] initWithFrame:NSMakeRect(0, y, w, r.kind == CR_SLIDER ? 52 : r.wide ? 52 : 34)];
		row.index = (int)i;
		NSTextField *title = CMLabel([NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium], NSColor.whiteColor);
		title.stringValue = @(r.title.c_str());
		if (r.kind == CR_SEX)
		{
			title.frame = NSMakeRect(4, 8, 120, 18);
			[row addSubview:title];
			for (int s = 0; s < 2; s++)
			{
				NSButton *b = [NSButton buttonWithTitle:s ? @"FEMALE" : @"MALE" target:self action:@selector(sexClicked:)];
				b.bordered = NO;
				b.tag = s;
				b.wantsLayer = YES;
				b.layer.cornerRadius = 5;
				const BOOL on = r.get(_c) == s;
				b.layer.backgroundColor = (on ? CMHex(kCMYellow) : CMHex(0xFFFFFF, 0.08)).CGColor;
				b.attributedTitle = CMSpaced(b.title, [NSFont systemFontOfSize:10.5 weight:NSFontWeightHeavy], on ? NSColor.blackColor : NSColor.whiteColor, 0.8);
				b.frame = NSMakeRect(w - 2 * 96 + s * 96, 4, 90, 26);
				[row addSubview:b];
			}
		}
		else if (r.kind == CR_STEP && r.wide)
		{
			// batch 100, a name: the title and its place on top, the name across the row under them (a click lists them all)
			title.frame = NSMakeRect(4, 3, w - 104, 18);
			[row addSubview:title];
			NSTextField *place = CMLabel([NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium], CMHex(0x8A8A8A));
			place.alignment = NSTextAlignmentRight;
			place.tag = 102;
			place.frame = NSMakeRect(w - 100, 5, 96, 14);
			NSButton *left = [NSButton buttonWithImage:CMSymbol(@"chevron.left", 12, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(stepLeft:)];
			NSButton *right = [NSButton buttonWithImage:CMSymbol(@"chevron.right", 12, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(stepRight:)];
			for (NSButton *b in @[left, right]) { b.bordered = NO; b.tag = (NSInteger)i; [row addSubview:b]; }
			NSButton *value = [NSButton buttonWithTitle:@"" target:self action:@selector(showChoices:)];
			value.bordered = NO;
			value.wantsLayer = YES;
			value.layer.cornerRadius = 5;
			value.layer.backgroundColor = CMHex(0xFFFFFF, 0.06).CGColor;
			value.tag = 100;
			value.toolTip = [NSString stringWithFormat:@"All the %@ choices", title.stringValue.lowercaseString];
			left.frame = NSMakeRect(0, 24, 24, 24);
			value.frame = NSMakeRect(28, 24, w - 56, 24);
			right.frame = NSMakeRect(w - 24, 24, 24, 24);
			[row addSubview:value];
			[row addSubview:place];
		}
		else if (r.kind == CR_STEP)
		{
			title.frame = NSMakeRect(4, 8, 150, 18);
			[row addSubview:title];
			NSButton *left = [NSButton buttonWithImage:CMSymbol(@"chevron.left", 12, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(stepLeft:)];
			NSButton *right = [NSButton buttonWithImage:CMSymbol(@"chevron.right", 12, NSFontWeightBold, NSColor.whiteColor) target:self action:@selector(stepRight:)];
			NSTextField *value = CMLabel([NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightSemibold], CMHex(0xE8E8E8));
			value.alignment = NSTextAlignmentCenter;
			value.tag = 100;
			for (NSButton *b in @[left, right]) { b.bordered = NO; b.tag = (NSInteger)i; [row addSubview:b]; }
			left.frame = NSMakeRect(w - 190, 5, 24, 24);
			value.frame = NSMakeRect(w - 166, 8, 142, 18);
			right.frame = NSMakeRect(w - 24, 5, 24, 24);
			[row addSubview:value];
		}
		else
		{
			title.frame = NSMakeRect(4, 2, w - 8, 18);
			[row addSubview:title];
			NSSlider *s = [NSSlider sliderWithValue:r.getF(_c) minValue:r.minF maxValue:r.maxF target:self action:@selector(slid:)];
			s.tag = (NSInteger)i;
			s.continuous = YES;
			s.trackFillColor = CMHex(kCMYellow);
			s.frame = NSMakeRect(60, 24, w - 120, 20);
			NSTextField *l = CMLabel([NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular], CMHex(0x9A9A9A));
			NSTextField *rr = CMLabel([NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular], CMHex(0x9A9A9A));
			l.stringValue = @(r.leftText.c_str());
			rr.stringValue = @(r.rightText.c_str());
			rr.alignment = NSTextAlignmentRight;
			l.frame = NSMakeRect(4, 27, 54, 14);
			rr.frame = NSMakeRect(w - 58, 27, 54, 14);
			for (NSView *v in @[s, l, rr]) [row addSubview:v];
		}
		[_doc addSubview:row];
		y += row.frame.size.height + 2;
	}
	_doc.frame = NSMakeRect(0, 0, w, y + 6);
	[self refreshValues];
	[_scroll.contentView scrollToPoint:NSZeroPoint];
	[_scroll reflectScrolledClipView:_scroll.contentView];
}

- (void)refreshValues
{
	if (!self.window) return;
	const CRPage &page = _pages[(size_t)_page];
	for (CRMacRow *row in _doc.subviews)
	{
		const CRRow &r = page.rows[(size_t)row.index];
		if (r.kind != CR_STEP) continue;
		const int hi = r.hi(_c), lo = r.lo(_c), v = r.get(_c);
		NSString *text = hi < lo ? @"—" : @(r.label(_c, v).c_str());
		if (r.wide)
		{
			NSButton *value = [row viewWithTag:100];
			NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
			para.alignment = NSTextAlignmentCenter;
			para.lineBreakMode = NSLineBreakByTruncatingTail;
			value.attributedTitle = [[NSAttributedString alloc] initWithString:text attributes:@{
				NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold],
				NSForegroundColorAttributeName: CMHex(0xF2F2F2), NSParagraphStyleAttributeName: para }];
			((NSTextField *)[row viewWithTag:102]).stringValue = hi < lo || v < 0 ? @"" : [NSString stringWithFormat:@"%d of %d", v + 1, hi + 1];
		}
		else
			((NSTextField *)[row viewWithTag:100]).stringValue = text;
		for (NSView *b in row.subviews)
			if ([b isKindOfClass:NSButton.class]) ((NSButton *)b).enabled = hi > lo;
	}
}

- (void)changed
{
	online_creator_set(&_c);
	[self refreshValues];
}
- (void)step:(NSInteger)i by:(int)d
{
	const CRRow &r = _pages[(size_t)_page].rows[(size_t)i];
	const int lo = r.lo(_c), hi = r.hi(_c);
	if (hi < lo) return;
	int v = r.get(_c) + d;
	if (v > hi) v = lo;	// round and round, as GTA Online's
	if (v < lo) v = hi;
	r.set(_c, v);
	[self changed];
}
// batch 100: a name row's list, its sections (the packs) as submenus when there are several
- (void)showChoices:(NSButton *)b
{
	if (NSMenu *menu = [self choicesMenu:((CRMacRow *)b.superview).index])
		[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(b.bounds) + 2) inView:b];
}
- (NSMenu *)choicesMenu:(NSInteger)index
{
	const CRRow &r = _pages[(size_t)_page].rows[(size_t)index];
	if (!r.choices)
		return nil;
	const std::vector<CRChoice> choices = r.choices(_c);
	const int current = r.get(_c);
	size_t sections = 0;
	std::string last = "\x01";
	for (const CRChoice &ch : choices)
		if (!ch.section.empty() && ch.section != last) { sections++; last = ch.section; }
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
	menu.autoenablesItems = NO;
	NSMenu *into = menu;
	NSMenuItem *head = nil;
	last = "\x01";
	for (const CRChoice &ch : choices)
	{
		if (sections > 1 && ch.section != last)
		{
			last = ch.section;
			into = menu;
			head = nil;
			if (!ch.section.empty())
			{
				head = [menu addItemWithTitle:@(ch.section.c_str()) action:nil keyEquivalent:@""];
				into = [[NSMenu alloc] initWithTitle:@(ch.section.c_str())];
				into.autoenablesItems = NO;
				head.submenu = into;
			}
		}
		NSMenuItem *item = [into addItemWithTitle:@(ch.title.c_str()) action:@selector(choicePicked:) keyEquivalent:@""];
		item.target = self;
		item.tag = ch.value;
		item.representedObject = @(index);
		if (ch.value == current)
		{
			item.state = NSControlStateValueOn;
			head.state = NSControlStateValueOn;
		}
	}
	return menu;
}
- (void)choicePicked:(NSMenuItem *)item
{
	const CRRow &r = _pages[(size_t)_page].rows[(size_t)[item.representedObject integerValue]];
	r.set(_c, (int)item.tag);
	[self changed];
}
- (void)stepLeft:(NSButton *)b { [self step:b.tag by:-1]; }
- (void)stepRight:(NSButton *)b { [self step:b.tag by:1]; }
- (void)slid:(NSSlider *)s
{
	_pages[(size_t)_page].rows[(size_t)s.tag].setF(_c, (float)s.doubleValue);
	[self changed];
}
- (void)sexClicked:(NSButton *)b
{
	if ((int)b.tag == _c.female) return;
	_c.female = (int)b.tag;
	online_creator_set(&_c);	// the game loads the other model and opens the creator again with its default look
}
- (void)tabClicked:(NSButton *)b
{
	_page = b.tag;
	[self styleButtons];
	[self buildRows];
}
- (void)viewClicked:(NSButton *)b
{
	_view = b.tag;
	online_creator_view((int)_view, 0.0f);
	[self styleButtons];
}
- (void)turnLeft { online_creator_view(-1, -30.0f); }
- (void)turnRight { online_creator_view(-1, 30.0f); }
// 2026-11-07: no longer than others see it (the game's 16 bytes), cut once the input method has composed what's typed
- (void)controlTextDidChange:(NSNotification *)n
{
	NSText *editor = [self.window fieldEditor:NO forObject:_name];
	const BOOL composing = [editor isKindOfClass:NSTextView.class] && ((NSTextView *)editor).hasMarkedText;
	NSString *text = _name.stringValue ?: @"", *fit = online_fit_name(text);
	if (!composing && fit.length != text.length) _name.stringValue = fit;
	strlcpy(_c.name, fit.UTF8String ?: "", sizeof(_c.name));
	online_creator_set(&_c);
}
- (void)randomize
{
	CreatorRandomize(_c);
	[self changed];
	[self buildRows];
}
- (void)close:(BOOL)save
{
	[_refresh invalidate];
	_refresh = nil;
	if (save)
	{
		NSString *name = online_fit_name([_name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
		if (strlen(name.UTF8String ?: "") < 3)	// 2026-11-07: the game's 3 bytes (a Chinese name of 2 characters is 6)
		{
			_name.placeholderString = @"A name of 3 letters or more";
			[self.window makeFirstResponder:_name];
			_refresh = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(refreshValues) userInfo:nil repeats:YES];
			return;
		}
		strlcpy(_c.name, name.UTF8String, sizeof(_c.name));
		online_creator_set(&_c);
	}
	NSWindow *window = self.window;
	NSView *shield = self.superview, *game = shield.superview;	// the panel stays in its shield
	[shield removeFromSuperview];
	[window makeFirstResponder:game];
	macwin_overlay_input(false);
	// after the last change is in: the game takes the working copy on its next frame, then the decision
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ online_creator_finish(save); });
	fprintf(stderr, "[creator] %s\n", save ? "saved" : "cancelled");
}
- (void)save { [self close:YES]; }
- (void)cancel { if (!_first) [self close:NO]; }
- (void)keyDown:(NSEvent *)e
{
	if (e.keyCode == kVK_Escape) [self cancel];
	else if (e.keyCode == kVK_Return && self.window.firstResponder != _name.currentEditor) [self save];
	else [super keyDown:e];
}
- (BOOL)acceptsFirstResponder { return YES; }

- (void)layoutAll
{
	const CGFloat W = kCRWidth, H = self.bounds.size.height;
	_kicker.frame = NSMakeRect(18, 16, 200, 14);
	_title.frame = NSMakeRect(18, 32, W - 36, 26);
	_hint.frame = NSMakeRect(18, 60, W - 36, 30);
	CGFloat x = 18;
	const CGFloat tabW = (W - 36 - 3 * 6) / 4;
	for (NSButton *b in _tabs) { b.frame = NSMakeRect(x, 96, tabW, 26); x += tabW + 6; }
	x = 18;
	for (NSButton *b in _views) { b.frame = NSMakeRect(x, 130, 58, 20); x += 62; }
	_turnL.frame = NSMakeRect(W - 18 - 56, 128, 24, 24);
	_turnR.frame = NSMakeRect(W - 18 - 26, 128, 24, 24);
	const CGFloat footer = 96;
	_scroll.frame = NSMakeRect(18, 160, W - 36 + 10, H - 160 - footer);
	_name.frame = NSMakeRect(18, H - footer + 12, W - 36, 26);
	_random.frame = NSMakeRect(18, H - 46, 92, 30);
	_cancel.frame = NSMakeRect(W - 18 - 132 - 8 - 92, H - 46, 92, 30);
	_save.frame = NSMakeRect(W - 18 - 132, H - 46, 132, 30);
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self layoutAll]; }

// ---- the test (MACPORT_CREATOR_UI_TEST) ----
- (void)testShot:(NSString *)path { CMMacSnapshot(self, path); }
- (void)testPage:(NSInteger)page { _page = page; [self styleButtons]; [self buildRows]; }
- (void)testRandom { [self randomize]; }
// batch 100: the row titled so stepped n times, and its list told (how many, its sections, the first few)
- (void)testStep:(NSString *)title by:(int)n
{
	const CRPage &page = _pages[(size_t)_page];
	for (size_t i = 0; i < page.rows.size(); i++)
		if (page.rows[i].title == title.UTF8String)
		{
			for (int k = 0; k < n; k++)
				[self step:(NSInteger)i by:1];
			const CRRow &r = page.rows[i];
			if (!r.choices)
				return;
			const std::vector<CRChoice> choices = r.choices(_c);
			std::string sections, first;
			for (size_t k = 0; k < choices.size(); k++)
			{
				if (!choices[k].section.empty() && (k == 0 || choices[k].section != choices[k - 1].section))
					sections += (sections.empty() ? "" : ", ") + choices[k].section;
				if (k < 6)
					first += (first.empty() ? "" : " | ") + choices[k].title;
			}
			fprintf(stderr, "[creator] test: %s now \"%s\", %zu choices (%s): %s\n", title.UTF8String, r.label(_c, r.get(_c)).c_str(),
			        choices.size(), sections.c_str(), first.c_str());
			NSMenu *menu = [self choicesMenu:(NSInteger)i];
			NSMutableString *items = [NSMutableString string];
			for (NSMenuItem *m in menu.itemArray)
				[items appendFormat:@" %@%@%@", m.state == NSControlStateValueOn ? @"*" : @"", m.title, m.submenu ? [NSString stringWithFormat:@"(%ld)", (long)m.submenu.numberOfItems] : @""];
			fprintf(stderr, "[creator] test: its menu:%s\n", items.UTF8String);
		}
}
- (void)testSave { _name.stringValue = _name.stringValue.length >= 3 ? _name.stringValue : @"Tester"; [self save]; }
@end

static CRMacPanel *s_creator;
static CRMacShield *s_crShield;	// the panel's superview, over the game's view while the creator shows
extern "C" bool macwin_creator_open(void) { return s_crShield.superview != nil; }

// MACPORT_CREATOR_UI_TEST: a mouse event at p in v, posted so it goes the way the player's do (the game's event loop,
// then AppKit's hit-testing)
static void CRMacTestMouse(NSEventType type, NSView *v, NSPoint p)
{
	const bool up = type == NSEventTypeLeftMouseUp || type == NSEventTypeRightMouseUp;
	[NSApp postEvent:[NSEvent mouseEventWithType:type location:[v convertPoint:p toView:nil] modifierFlags:0
	                                   timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:v.window.windowNumber
	                                     context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1] atStart:NO];
}

static void CRMacOpen(bool firstTime)
{
	NSView *game = (__bridge NSView *)macwin_main_view();
	if (!game) return;
	if (macwin_trainer_open()) macwin_trainer_toggle();	// one panel at a time
	if (!s_creator)
	{
		s_crShield = [CRMacShield new];
		s_crShield.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
		s_creator = [[CRMacPanel alloc] initWithFrame:NSMakeRect(0, 0, kCRWidth, 600)];
		[s_crShield addSubview:s_creator];
	}
	const NSRect b = game.bounds;
	const CGFloat margin = b.size.height > 560 ? 22 : 10;
	s_crShield.frame = b;
	s_creator.frame = NSMakeRect(margin, margin, kCRWidth, fmax(420, b.size.height - 2 * margin));
	if (!s_crShield.superview) [game addSubview:s_crShield];
	[s_creator reloadFromGame:firstTime];
	online_creator_panel((float)((NSMaxX(s_creator.frame) + 10) / fmax(1.0, b.size.width)));
	macwin_overlay_input(true);
	[game.window makeFirstResponder:s_creator];
	fprintf(stderr, "[creator] open (%s)\n", firstTime ? "first character" : "edit");

	// MACPORT_CREATOR_UI_TEST=<dir>: each page as creator_<page>.png, a random look; clicks between the panel's controls
	// and beside it and F4 (no trainer, the creator keeps the input); a drag beside it (a quarter turn); then Save
	static bool s_tested;
	if (const char *test = getenv("MACPORT_CREATOR_UI_TEST"))
		if (!s_tested)
		{
			s_tested = true;
			NSString *dir = @(test);
			[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
			NSArray<NSString *> *names = @[@"heritage", @"features", @"appearance", @"apparel"];
			NSMutableArray<void (^)(void)> *steps = [NSMutableArray array];
			NSMutableIndexSet *shots = [NSMutableIndexSet indexSet];	// steps after which there's time for a screenshot (5 s)
			for (NSInteger p = 0; p < 4; p++)
			{
				[steps addObject:^{ [s_creator testPage:p]; }];
				[steps addObject:^{ [s_creator testShot:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"creator_%@.png", names[(NSUInteger)p]]]]; }];
			}
			// batch 100: the clothes by name: three tops on, pants and a hat, the list of tops
			[steps addObject:^{ [s_creator testPage:3]; [s_creator testStep:@"Top" by:3]; [s_creator testStep:@"Top design" by:2];
				[s_creator testStep:@"Pants" by:1]; [s_creator testStep:@"Hat" by:3]; [s_creator testStep:@"Shoes" by:0];
				[s_creator testStep:@"Bag" by:2]; }];	// 2026-10-29: the bags
			[steps addObject:^{ [s_creator testShot:[dir stringByAppendingPathComponent:@"creator_apparel_named.png"]]; }];
			[steps addObject:^{ fprintf(stderr, "[creator] test: named clothes on, ready for a screenshot\n"); }];
			[shots addIndex:steps.count - 1];
			[steps addObject:^{ [s_creator testPage:0]; [s_creator testRandom]; }];
			[steps addObject:^{ [s_creator testShot:[dir stringByAppendingPathComponent:@"creator_random.png"]]; }];
			[steps addObject:^{ fprintf(stderr, "[creator] test: look ready for a screenshot\n"); }];
			[shots addIndex:steps.count - 1];
			[steps addObject:^{
				const NSPoint panel = NSMakePoint(kCRWidth - 24, 22), beside = NSMakePoint(NSMaxX(s_creator.frame) + 160, NSMidY(s_creator.frame));
				for (NSEventType t : { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp }) CRMacTestMouse(t, s_creator, panel);
				for (NSEventType t : { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp, NSEventTypeRightMouseDown, NSEventTypeRightMouseUp })
					CRMacTestMouse(t, s_crShield, beside);
				macwin_trainer_toggle();	// F4, Command-T
			}];
			[steps addObject:^{
				fprintf(stderr, "[creator] test: clicks on the panel and beside it, F4: trainer %s, creator %s\n",
				        macwin_trainer_open() ? "OPEN" : "shut", macwin_creator_open() ? "up" : "GONE");
			}];
			[steps addObject:^{
				NSPoint p = NSMakePoint(NSMaxX(s_creator.frame) + 120, NSMidY(s_creator.frame));
				CRMacTestMouse(NSEventTypeLeftMouseDown, s_crShield, p);
				for (int i = 0; i < 15; i++) { p.x += 10; CRMacTestMouse(NSEventTypeLeftMouseDragged, s_crShield, p); }
				CRMacTestMouse(NSEventTypeLeftMouseUp, s_crShield, p);
			}];
			[steps addObject:^{ fprintf(stderr, "[creator] test: dragged 150 pt (a quarter turn), ready for a screenshot\n"); }];
			[shots addIndex:steps.count - 1];
			[steps addObject:^{ [s_creator testSave]; }];
			__block NSUInteger at = 0;
			__block void (^next)(void);
			next = ^{
				if (at >= steps.count) return;
				const NSUInteger i = at++;
				steps[i]();
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ([shots containsIndex:i] ? 5000 : 700) * NSEC_PER_MSEC), dispatch_get_main_queue(), next);
			};
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), next);
		}
}

__attribute__((constructor)) static void CRMacInstall(void) { online_set_creator_hook(CRMacOpen); }
