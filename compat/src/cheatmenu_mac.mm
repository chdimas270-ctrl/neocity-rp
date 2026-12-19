// The trainer on the Mac (2026-10-28, the user: "macOS build - add trainer and launcher from iOS build"), included at the
// end of cheatmenu.mm: the iOS menu's pages, switches and commands (kPages, PageSections, the game's own vehicle,
// interior and character lists) in a panel over the left of the game window.
// - Opened and closed with Command-T (the app menu's Trainer) or F4, or a controller's View button while the pause menu
//   is up (macpad.mm, as on iOS). Escape goes back a page, and closes it on the first.
// - While it shows, the keyboard and the mouse are its: user32_cocoa.mm keeps them from the game and frees the cursor
//   (macwin_overlay_input), and a controller drives it (the d-pad or left stick, A, B, LB / RB a section at a time,
//   View or Menu close it) while the game reads that pad as idle.
// - The game takes what's picked on its update thread (cheat.cpp; batch 98 on the Mac): at once while it runs, after
//   its pause menu otherwise.
#import <Carbon/Carbon.h>	// kVK_* key codes
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#include "macwin.h"

static const uint32_t kCMYellow = 0xFCAF17;	// Rockstar's yellow, as the launcher's
static NSColor *CMHex(uint32_t rgb, CGFloat alpha = 1)
{
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}
static NSTextField *CMLabel(NSFont *font, NSColor *color)
{
	NSTextField *l = [NSTextField labelWithString:@""];
	l.font = font;
	l.textColor = color;
	l.lineBreakMode = NSLineBreakByTruncatingTail;
	l.drawsBackground = NO;
	return l;
}
// An SF Symbol drawn in one colour
static NSImage *CMSymbol(NSString *name, CGFloat size, NSFontWeight weight, NSColor *color)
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
static NSAttributedString *CMSpaced(NSString *text, NSFont *font, NSColor *color, CGFloat kern)
{
	return [[NSAttributedString alloc] initWithString:text ?: @"" attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: color,
	                                                                         NSKernAttributeName: @(kern)}];
}

// ---------------------------------------------------------------- a switch, as the launcher's (yellow when on)
@interface CMMacToggle : NSControl
@property (nonatomic) BOOL on;
@property (nonatomic) unsigned long long bit;
@end
@implementation CMMacToggle
{
	CALayer *_track, *_knob;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	_track = [CALayer layer];
	_track.frame = NSMakeRect(0, 0, frame.size.width, frame.size.height);
	_track.cornerRadius = frame.size.height / 2;
	_knob = [CALayer layer];
	_knob.backgroundColor = NSColor.whiteColor.CGColor;
	_knob.frame = NSInsetRect(NSMakeRect(0, 0, frame.size.height, frame.size.height), 3, 3);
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
	_track.backgroundColor = (on ? CMHex(kCMYellow) : CMHex(0x3A3A3A)).CGColor;
	CGRect k = _knob.frame;
	k.origin.x = on ? self.bounds.size.width - k.size.width - 3 : 3;
	_knob.frame = k;
}
- (void)mouseDown:(NSEvent *)e {}
- (void)mouseUp:(NSEvent *)e
{
	if (!NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) return;
	self.on = !self.on;
	[self sendAction:self.action to:self.target];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
@end

// ---------------------------------------------------------------- the table's lines
enum { CM_HEADER, CM_ROW, CM_FOOTER };
@interface CMMacLine : NSObject
@property (nonatomic) int kind;
@property (nonatomic, strong) CMRow *row;
@property (nonatomic, copy) NSString *text;
@end
@implementation CMMacLine
@end

// A row's contents, laid out from the top
@interface CMMacCell : NSView
@end
@implementation CMMacCell
- (BOOL)isFlipped { return YES; }
@end

// The selected row: lighter, with the launcher's yellow bar on its left
@interface CMMacRowView : NSTableRowView
@end
@implementation CMMacRowView
- (void)drawSelectionInRect:(NSRect)dirty
{
	const NSRect r = NSInsetRect(self.bounds, 6, 1);
	[CMHex(0xFFFFFF, 0.11) setFill];
	[[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] fill];
	[CMHex(kCMYellow) setFill];
	NSRectFill(NSMakeRect(r.origin.x, r.origin.y + 7, 3, r.size.height - 14));
}
- (NSBackgroundStyle)interiorBackgroundStyle { return NSBackgroundStyleNormal; }	// keeps the labels' own colours
@end

@class CMMacPanel;
@interface CMMacTable : NSTableView
@property (nonatomic, weak) CMMacPanel *panel;
@end

@interface CMMacPanel : NSView <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
- (void)openPage:(int)page;
- (void)openRoot;	// the first page, the pages under it forgotten
- (void)refreshOnlinePage;
- (BOOL)tableKey:(NSEvent *)e;
- (NSMenu *)menuForRow:(NSInteger)i;	// 2026-11-01
- (void)focusTable;
- (void)padTick;
- (void)activateRow:(NSInteger)i;
- (void)goBack;
// the test (MACPORT_TRAINER_UI_TEST)
- (NSInteger)testRowWhere:(BOOL (^)(CMRow *r))match;
- (void)testSearch:(NSString *)q;
- (void)testActivateSelected;
@end

@implementation CMMacTable
- (void)keyDown:(NSEvent *)e
{
	if (![self.panel tableKey:e]) [super keyDown:e];
}
- (NSMenu *)menuForEvent:(NSEvent *)e	// 2026-11-01: a row's right-click menu (Add to Favourites)
{
	const NSInteger row = [self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
	if (row >= 0) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
	return [self.panel menuForRow:row];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
@end

static const CGFloat kCMWidth = 384;	// the panel

@implementation CMMacPanel
{
	NSMutableArray<NSNumber *> *_stack;			// the pages opened, the first at 0
	NSMutableArray<NSNumber *> *_selections;	// the row each page below the top had selected
	NSArray<CMSection *> *_all;					// the page's sections
	NSArray<CMMacLine *> *_lines;				// what the table shows (a search leaves some out)
	NSButton *_back, *_close;
	NSTextField *_title, *_hint;
	NSSearchField *_search;
	NSScrollView *_scroll;
	CMMacTable *_table;
	NSTimer *_padTimer;
	uint32_t _padHeld;							// buttons held at the last tick (a press counts on its way down)
	int _padRepeatDir;							// the direction held (1-4), repeating
	CFAbsoluteTime _padRepeatAt;
	NSUInteger _hintGeneration;
}
- (instancetype)initWithFrame:(NSRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.wantsLayer = YES;
	self.layer.backgroundColor = CMHex(0x101010, 0.93).CGColor;
	self.layer.cornerRadius = 10;
	self.layer.borderColor = CMHex(0xFFFFFF, 0.09).CGColor;
	self.layer.borderWidth = 1;
	self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	self.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
	_stack = [NSMutableArray array];
	_selections = [NSMutableArray array];

	_back = [NSButton buttonWithImage:CMSymbol(@"chevron.left", 15, NSFontWeightSemibold, NSColor.whiteColor) target:self action:@selector(goBack)];
	_back.bordered = NO;
	_back.toolTip = @"Back (Escape)";
	_close = [NSButton buttonWithImage:CMSymbol(@"xmark", 12, NSFontWeightBold, CMHex(0xFFFFFF, 0.7)) target:self action:@selector(closePanel)];
	_close.bordered = NO;
	_close.toolTip = @"Close (Command-T or F4)";
	_title = CMLabel([NSFont systemFontOfSize:17 weight:NSFontWeightBold], NSColor.whiteColor);
	_search = [NSSearchField new];
	_search.delegate = self;
	_search.font = [NSFont systemFontOfSize:13];
	_search.focusRingType = NSFocusRingTypeNone;
	_hint = CMLabel([NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium], CMHex(0xFFFFFF, 0.45));
	_hint.alignment = NSTextAlignmentCenter;

	_table = [CMMacTable new];
	_table.panel = self;
	NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"c"];
	col.resizingMask = NSTableColumnAutoresizingMask;
	[_table addTableColumn:col];
	_table.headerView = nil;
	_table.style = NSTableViewStylePlain;
	_table.backgroundColor = NSColor.clearColor;
	_table.intercellSpacing = NSMakeSize(0, 0);
	_table.focusRingType = NSFocusRingTypeNone;
	_table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	_table.allowsEmptySelection = YES;
	_table.dataSource = self;
	_table.delegate = self;
	_table.target = self;
	_table.action = @selector(rowClicked:);
	_scroll = [NSScrollView new];
	_scroll.documentView = _table;
	_scroll.drawsBackground = NO;
	_scroll.hasVerticalScroller = YES;
	_scroll.scrollerStyle = NSScrollerStyleOverlay;
	_scroll.autohidesScrollers = YES;
	for (NSView *v in @[_back, _close, _title, _search, _scroll, _hint]) [self addSubview:v];
	return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
// the game's view below gets no clicks through the panel
- (void)mouseDown:(NSEvent *)e {}
- (void)scrollWheel:(NSEvent *)e {}

- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	[self layoutPanel];
}
- (void)layoutPanel
{
	const CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
	const BOOL root = _stack.count <= 1;
	_back.hidden = root;
	_back.frame = NSMakeRect(10, 14, 30, 30);
	_title.frame = NSMakeRect(root ? 20 : 42, 16, W - (root ? 20 : 42) - 46, 24);
	_close.frame = NSMakeRect(W - 40, 14, 30, 30);
	CGFloat y = 52;
	if (!_search.hidden)
	{
		_search.frame = NSMakeRect(16, y, W - 32, 26);
		y += 34;
	}
	_hint.frame = NSMakeRect(12, H - 26, W - 24, 16);
	_scroll.frame = NSMakeRect(0, y, W, H - y - 32);
	[_table sizeLastColumnToFit];
}

// ---- pages
- (void)openRoot
{
	[_stack removeAllObjects];
	[_selections removeAllObjects];
	[self openPage:PAGE_ROOT];
}
// 2026-10-29: the Online page follows the session (the game reports it once a second), the Upgrades pages the vehicle
- (void)refreshOnlinePage
{
	static std::string s_last, s_lastMods;
	const int page = _stack.lastObject.intValue;
	if (IsModsPage(page) || IsClothesPage(page) || IsArmouryPage(page))	// 2026-10-30: the Clothes pages follow the character, the Attachments ones the weapon
	{
		os_unfair_lock_lock(&s_lock);
		const std::string mods = IsClothesPage(page) ? s_clothes : IsArmouryPage(page) ? s_weapon : s_vehmods;
		os_unfair_lock_unlock(&s_lock);
		if (mods == s_lastMods) return;
		s_lastMods = mods;
		[self showTop:_table.selectedRow];
		return;
	}
	if (page == PAGE_GUARDS || IsSquadPage(page))	// batch 157: the bodyguards as the game reports them
	{
		static std::string s_lastGuards;
		const std::string guards = GuardsText();
		if (guards == s_lastGuards) return;
		s_lastGuards = guards;
		[self showTop:_table.selectedRow];
		return;
	}
	if (page != PAGE_ONLINE) return;
	const std::string now = online_session_info();
	if (now == s_last) return;
	s_last = now;
	[self showTop:_table.selectedRow];
}
- (void)openPage:(int)page
{
	if (_stack.count) [_selections addObject:@(_table.selectedRow)];
	[_stack addObject:@(page)];
	[self showTop:-1];
}
- (void)showTop:(NSInteger)select
{
	const int page = _stack.lastObject.intValue;
	_all = PageSections(page);
	_title.stringValue = PageTitle(page);
	NSUInteger counted = 0;
	for (CMSection *s in _all) counted += s.counted ? s.rows.count : 0;
	_search.hidden = counted == 0 && page != PAGE_GUARDS;	// the game's whole lists (vehicles, interiors): a search field over the page (batch 157: bodyguards)
	_search.stringValue = @"";
	_search.placeholderString = page == PAGE_SPAWN ? [NSString stringWithFormat:@"Search %lu vehicles", (unsigned long)counted] :
	                            page == PAGE_SKINS ? [NSString stringWithFormat:@"Search %lu characters", (unsigned long)counted] :
	                            page == PAGE_GUARDS ? @"Search bodyguards and mods" : @"Search places";	// batch 157
	[self rebuild:nil];
	[self layoutPanel];
	[self setIdleHint];
	if (select < 0) select = [self firstSelectable:0 step:1];
	if (select >= 0 && select < (NSInteger)_lines.count)
	{
		[_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)select] byExtendingSelection:NO];
		[_table scrollRowToVisible:select];
	}
	else [_table scrollRowToVisible:0];
}
- (void)rebuild:(NSString *)query
{
	NSMutableArray<CMMacLine *> *lines = [NSMutableArray array];
	for (CMSection *s in _all)
	{
		NSArray<CMRow *> *rows = s.rows;
		if (query.length)
			rows = [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CMRow *r, NSDictionary *) {
				return [r.find ?: r.title rangeOfString:query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound;
			}]];
		if (!rows.count) continue;
		NSString *header = s.counted ? [NSString stringWithFormat:@"%@ (%lu)", s.name, (unsigned long)rows.count] : s.name;
		if (header.length)
		{
			CMMacLine *l = [CMMacLine new];
			l.kind = CM_HEADER;
			l.text = header.uppercaseString;
			[lines addObject:l];
		}
		for (CMRow *r in rows)
		{
			CMMacLine *l = [CMMacLine new];
			l.kind = CM_ROW;
			l.row = r;
			[lines addObject:l];
		}
		if (s.footer.length && !query.length)
		{
			CMMacLine *l = [CMMacLine new];
			l.kind = CM_FOOTER;
			l.text = s.footer;
			[lines addObject:l];
		}
	}
	_lines = lines;
	[_table reloadData];
}
- (void)goBack
{
	if (_stack.count <= 1) { [self closePanel]; return; }
	[_stack removeLastObject];
	NSInteger select = _selections.lastObject.integerValue;
	[_selections removeLastObject];
	[self showTop:select];
	[self focusTable];
}
- (void)closePanel { macwin_trainer_toggle(); }
- (void)focusTable
{
	[self.window makeFirstResponder:_table];
	if (_table.selectedRow < 0)
	{
		const NSInteger r = [self firstSelectable:0 step:1];
		if (r >= 0) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
	}
}
- (NSInteger)firstSelectable:(NSInteger)from step:(NSInteger)step
{
	for (NSInteger i = from; i >= 0 && i < (NSInteger)_lines.count; i += step)
		if (_lines[(NSUInteger)i].kind == CM_ROW) return i;
	return -1;
}

// ---- the hint line at the bottom: the keys, or what was just sent
- (void)setIdleHint
{
	_hint.stringValue = @"⌘T or F4 closes · ↑↓ choose · ↩ pick · ←→ switch · esc back";
	_hint.textColor = CMHex(0xFFFFFF, 0.45);
}
- (void)flashHint:(NSString *)text
{
	_hint.stringValue = text;
	_hint.textColor = CMHex(kCMYellow, 0.95);
	const NSUInteger generation = ++_hintGeneration;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		if (generation == self->_hintGeneration) [self setIdleHint];
	});
}

// ---- doing what a row says
- (void)setToggle:(unsigned long long)bit on:(BOOL)on
{
	SetSwitch(bit, on);	// cheatmenu.mm: kept for story mode's next start
}
- (void)toggled:(CMMacToggle *)t
{
	[self setToggle:t.bit on:t.on];
	[self flashHint:t.on ? @"Switched on" : @"Switched off"];
}
- (CMMacToggle *)toggleAt:(NSInteger)row
{
	NSView *cell = [_table viewAtColumn:0 row:row makeIfNecessary:NO];
	for (NSView *v in cell.subviews) if ([v isKindOfClass:CMMacToggle.class]) return (CMMacToggle *)v;
	return nil;
}
- (void)activateRow:(NSInteger)i
{
	if (i < 0 || i >= (NSInteger)_lines.count || _lines[(NSUInteger)i].kind != CM_ROW) return;
	CMRow *item = _lines[(NSUInteger)i].row;
	if (item.kind == ITEM_TOGGLE)
	{
		const BOOL on = !(compat_TrainerToggles() & item.bit);
		[self setToggle:item.bit on:on];
		[self toggleAt:i].on = on;
		[self flashHint:[NSString stringWithFormat:@"%@: %@", item.title, on ? @"on" : @"off"]];
		return;
	}
	if (item.kind == ITEM_PAGE)
	{
		[self openPage:item.page];
		[self focusTable];
		return;
	}
	if (!item.code.length) return;
	if (JobUiAction(item.code))	// 2026-10-29: the Jobs page's settings
	{
		[self showTop:i];
		return;
	}
	if ([item.code isEqualToString:@"ui:joincode"])	// batch 103: a code typed in (the row shows only outside a session)
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = @"Join with a code";
		ask.informativeText = @"The code your friend's GTA Online page shows, like K7Q2-M9XD-4PWA.";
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
		if ([ask runModal] == NSAlertFirstButtonReturn)
			if (NSString *note = OnlineJoinTyped(field.stringValue, password.stringValue))
				[self flashHint:note];
		[self focusTable];
		return;
	}
	if ([item.code isEqualToString:@"ui:chat"])	// 2026-11-01: a message to everyone in the session (T opens the game's box too)
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = @"Chat";
		ask.informativeText = @"To everyone in the session";
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
		field.placeholderString = @"Message";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"Send"];
		[ask addButtonWithTitle:@"Cancel"];
		ask.window.initialFirstResponder = field;
		if ([ask runModal] == NSAlertFirstButtonReturn)
		{
			compat_OnlineSendChat(field.stringValue.UTF8String ?: "");
			[self flashHint:@"Sent: the game's chat box shows it"];
		}
		[self focusTable];
		return;
	}
	if ([item.code isEqualToString:@"ui:password"])	// 2026-11-01: this player's sessions' password
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = @"Session password";
		ask.informativeText = @"Players joining your sessions type it. Give it to the friends you invite.";
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
		field.stringValue = @(online_password().c_str());
		field.placeholderString = @"Password";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"Save"];
		[ask addButtonWithTitle:@"Cancel"];
		if (!online_password().empty()) [ask addButtonWithTitle:@"Remove"];
		ask.window.initialFirstResponder = field;
		const NSModalResponse r = [ask runModal];
		if (r == NSAlertFirstButtonReturn || r == NSAlertThirdButtonReturn)
		{
			online_set_password(r == NSAlertThirdButtonReturn ? "" : (field.stringValue.UTF8String ?: ""));
			[self showTop:i];	// the row's new text
			[self flashHint:online_password().empty() ? @"No session password: anyone with your code joins" : @"Session password set"];
		}
		[self focusTable];
		return;
	}
	if ([item.code isEqualToString:@"ui:rename"])	// game batch 170: the name others see (GTA Online's own scripts)
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = @"Your name";
		ask.informativeText = @"Over your character and in the players' lists: 3 to 16 letters.";
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
		field.stringValue = @(online_profile_name().c_str());
		field.placeholderString = @"Name";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"Save"];
		[ask addButtonWithTitle:@"Cancel"];
		ask.window.initialFirstResponder = field;
		if ([ask runModal] == NSAlertFirstButtonReturn)
		{
			const int r = compat_OnlineSetName(online_fit_name(field.stringValue).UTF8String ?: "");
			[self showTop:i];	// the row's new text
			[self flashHint:r == 0 ? @"A name needs 3 letters at least" : r == 1 ? @"That's your name already"
			               : [NSString stringWithFormat:@"Your name: %s", online_profile_name().c_str()]];
		}
		[self focusTable];
		return;
	}
	if ([item.code isEqualToString:@"ui:guardmodel"])	// 2026-11-13 (game batch 153): a bodyguard by its model name
	{
		NSAlert *ask = [NSAlert new];
		ask.messageText = @"A bodyguard by model name";
		ask.informativeText = @"The character's model, as the Skins page lists it (an add-on's, or one a mod replaced)";
		NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
		field.placeholderString = @"a_f_y_beach_01";
		ask.accessoryView = field;
		[ask addButtonWithTitle:@"Hire"];
		[ask addButtonWithTitle:@"Cancel"];
		ask.window.initialFirstResponder = field;
		if ([ask runModal] == NSAlertFirstButtonReturn)
			if (NSString *note = GuardModelTyped(field.stringValue ?: @"")) [self flashHint:note];
		[self focusTable];
		return;
	}
	if ([item.code hasPrefix:@"ui:place "])	// 2026-11-13 (game batch 153): a saved place: go there, rename or delete it
	{
		NSString *ident = [item.code substringFromIndex:9];
		if (NSDictionary *place = PlaceWithId(ident))
		{
			NSAlert *menu = [NSAlert new];
			menu.messageText = place[@"name"];
			[menu addButtonWithTitle:@"Go There"];
			[menu addButtonWithTitle:@"Cancel"];
			[menu addButtonWithTitle:@"Rename"];
			[menu addButtonWithTitle:@"Delete"];
			const NSModalResponse r = [menu runModal];
			if (r == NSAlertFirstButtonReturn)
			{
				PlaceGo(place);
				[self flashHint:place[@"name"]];
			}
			else if (r == NSAlertThirdButtonReturn)
			{
				NSAlert *ask = [NSAlert new];
				ask.messageText = @"Rename the place";
				NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
				field.stringValue = place[@"name"];
				ask.accessoryView = field;
				[ask addButtonWithTitle:@"Save"];
				[ask addButtonWithTitle:@"Cancel"];
				ask.window.initialFirstResponder = field;
				NSString *typed = [ask runModal] == NSAlertFirstButtonReturn ? [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : nil;
				if (typed.length) PlaceChange(ident, typed);
			}
			else if (r == NSAlertThirdButtonReturn + 1)
			{
				PlaceChange(ident, nil);
				[self flashHint:[NSString stringWithFormat:@"Deleted: %@", place[@"name"]]];
			}
		}
		[self showTop:i];
		[self focusTable];
		return;
	}
	if ([item.code isEqualToString:@"ui:presetsave"] || [item.code hasPrefix:@"ui:preset "])	// 2026-11-05 (game batch 135)
	{
		const VMInfo v = VehicleMods();
		NSString *(^askName)(NSString *, NSString *) = ^NSString *(NSString *title, NSString *start) {
			NSAlert *ask = [NSAlert new];
			ask.messageText = title;
			NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
			field.stringValue = start;
			ask.accessoryView = field;
			[ask addButtonWithTitle:@"Save"];
			[ask addButtonWithTitle:@"Cancel"];
			ask.window.initialFirstResponder = field;
			if ([ask runModal] != NSAlertFirstButtonReturn) return nil;
			NSString *typed = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
			return typed.length ? typed : start;
		};
		if ([item.code isEqualToString:@"ui:presetsave"])
		{
			if (v.preset.empty()) [self flashHint:@"Get in a vehicle first"];
			else if (NSString *name = askName(@"Save as a preset", PresetDefaultName(v)))
			{
				PresetSave(v, name);
				[self flashHint:[NSString stringWithFormat:@"Saved: %@", name]];
			}
			[self showTop:i];
			[self focusTable];
			return;
		}
		NSString *ident = [item.code substringFromIndex:10];
		NSDictionary *preset = PresetWithId(ident);
		if (preset)
		{
			const bool spawn = [preset[@"spawn"] boolValue];
			NSAlert *menu = [NSAlert new];
			menu.messageText = preset[@"name"];
			menu.informativeText = [NSString stringWithFormat:@"A preset for the %@", preset[@"vehicle"]];
			[menu addButtonWithTitle:@"Put It On"];
			[menu addButtonWithTitle:@"Cancel"];
			[menu addButtonWithTitle:spawn ? @"Stop on Spawned Cars" : @"On Every Spawned One"];
			[menu addButtonWithTitle:@"Rename"];
			[menu addButtonWithTitle:@"Delete"];
			const NSModalResponse r = [menu runModal];
			if (r == NSAlertFirstButtonReturn)
			{
				PresetPutOn(preset);
				[self flashHint:[NSString stringWithFormat:@"%@: on", preset[@"name"]]];
			}
			else if (r == NSAlertThirdButtonReturn)
			{
				PresetSetSpawn(ident, !spawn);
				[self flashHint:spawn ? @"Spawned cars come stock again"
				                      : [NSString stringWithFormat:@"Every %@ the spawner makes gets %@", preset[@"vehicle"], preset[@"name"]]];
			}
			else if (r == NSAlertThirdButtonReturn + 1)
			{
				if (NSString *name = askName(@"Rename the preset", preset[@"name"])) PresetRename(ident, name);
			}
			else if (r == NSAlertThirdButtonReturn + 2)
			{
				PresetDelete(ident);
				[self flashHint:[NSString stringWithFormat:@"Deleted: %@", preset[@"name"]]];
			}
		}
		[self showTop:i];
		[self focusTable];
		return;
	}
	NSString *note = nil;
	if (OnlineUiAction(item.code, &note))	// 2026-10-29: the Online page's own rows (the clipboard)
	{
		if (note) [self flashHint:note];
		const int page = _stack.lastObject.intValue;
		if (page == PAGE_OUTFITS || page == PAGE_NAMECOLOUR || page == PAGE_WEAPONRULES)	// 2026-11-02 (game batch 121): the worn mark, the picked colour's (batch 153: the weapons' ticks)
			[self showTop:i];
		return;
	}
	if (IsOutfitCode(item.code))	// 2026-11-02 (game batch 121): Next / Previous go on from it
	{
		s_outfitWorn = OutfitIndex(item.code);
		os_unfair_lock_lock(&s_lock);
		s_commands.push_back(item.code.UTF8String);
		os_unfair_lock_unlock(&s_lock);
		[self showTop:i];
		[self flashHint:[NSString stringWithFormat:@"%@ on", item.title]];
		return;
	}
	os_unfair_lock_lock(&s_lock);
	if (item.kind == ITEM_CHEAT) s_cheats.push_back(item.code.UTF8String);
	else s_commands.push_back(item.code.UTF8String);
	os_unfair_lock_unlock(&s_lock);
	NoteRecent(item.code);	// 2026-11-02: the Recently used section
	fprintf(stderr, "[trainer] %s: %s\n", item.kind == ITEM_CHEAT ? "cheat" : "command", item.code.UTF8String);
	[self flashHint:[NSString stringWithFormat:@"Sent: %@", item.title]];
	if (ModPicked(item.code))	// 2026-10-29: an Upgrades pick shows as fitted at once
	{
		[self showTop:i];
		return;
	}
	// a checkmark for a moment: it's queued
	NSView *cell = [_table viewAtColumn:0 row:i makeIfNecessary:NO];
	NSImageView *mark = [cell viewWithTag:7];
	mark.hidden = NO;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ mark.hidden = YES; });
}
- (void)rowClicked:(id)sender
{
	const NSInteger row = _table.clickedRow;
	if (row < 0) return;
	// a click on the switch itself already flipped it (toggled:)
	CMMacToggle *t = [self toggleAt:row];
	if (t && NSPointInRect([t convertPoint:NSApp.currentEvent.locationInWindow fromView:nil], t.bounds)) return;
	[self activateRow:row];
}
- (void)step:(NSInteger)d	// the next / previous row, over headers and footers
{
	NSInteger from = _table.selectedRow;
	const NSInteger r = from < 0 ? [self firstSelectable:0 step:1] : [self firstSelectable:from + d step:d];
	if (r < 0) return;
	[_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
	[_table scrollRowToVisible:r];
}
- (void)stepSection:(NSInteger)d	// the first row of the next / previous section
{
	NSInteger i = _table.selectedRow < 0 ? 0 : _table.selectedRow;
	// to this section's header, then on to the next one's
	while (i >= 0 && i < (NSInteger)_lines.count && _lines[(NSUInteger)i].kind != CM_HEADER) i += d > 0 ? 1 : -1;
	if (d < 0 && i >= 0)	// back over this section's header to the previous one's
		for (i--; i >= 0 && _lines[(NSUInteger)i].kind != CM_HEADER; i--) {}
	const NSInteger r = i < 0 ? [self firstSelectable:0 step:1] : [self firstSelectable:i step:1];
	if (r < 0) return;
	[_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
	[_table scrollRowToVisible:r];
}
- (void)sideways:(NSInteger)d	// left / right: a switch off / on, else back / into a page
{
	const NSInteger i = _table.selectedRow;
	CMRow *item = i >= 0 && i < (NSInteger)_lines.count ? _lines[(NSUInteger)i].row : nil;
	if (item.kind == ITEM_TOGGLE)
	{
		const BOOL on = d > 0;
		if (((compat_TrainerToggles() & item.bit) != 0) != on) [self activateRow:i];
	}
	else if (d < 0) [self goBack];
	else if (item.kind == ITEM_PAGE) [self activateRow:i];
}
// 2026-11-01: a row starred or not (Skins, Spawn a vehicle), the page again where it was
- (void)toggleFavourite:(NSInteger)i
{
	if (i < 0 || i >= (NSInteger)_lines.count) return;
	CMRow *item = _lines[(NSUInteger)i].row;
	if (!item || !ToggleFavourite(item.code)) return;
	[self showTop:i];
	[self flashHint:IsFavourite(item.code) ? [NSString stringWithFormat:@"%@ is a favourite", [item.title stringByReplacingOccurrencesOfString:@"★ " withString:@""]]
	                                      : @"Not a favourite any more"];
}
- (NSMenu *)menuForRow:(NSInteger)i
{
	if (i >= 0 && i < (NSInteger)_lines.count && IsOutfitCode(_lines[(NSUInteger)i].row.code))	// 2026-11-02 (game batch 121)
	{
		NSMenu *m = [NSMenu new];
		NSMenuItem *it = [m addItemWithTitle:@"Remove from Outfits" action:@selector(outfitMenuPicked:) keyEquivalent:@""];
		it.target = self;
		it.tag = i;
		return m;
	}
	if (i < 0 || i >= (NSInteger)_lines.count || !FavouriteCode(_lines[(NSUInteger)i].row.code)) return nil;
	NSMenu *m = [NSMenu new];
	NSMenuItem *it = [m addItemWithTitle:IsFavourite(_lines[(NSUInteger)i].row.code) ? @"Remove from Favourites" : @"Add to Favourites"
	                              action:@selector(favouriteMenuPicked:) keyEquivalent:@""];
	it.target = self;
	it.tag = i;
	return m;
}
- (void)favouriteMenuPicked:(NSMenuItem *)it { [self toggleFavourite:it.tag]; }
- (void)outfitMenuPicked:(NSMenuItem *)it	// 2026-11-02 (game batch 121): a saved outfit off the list
{
	if (it.tag < 0 || it.tag >= (NSInteger)_lines.count) return;
	CMRow *item = _lines[(NSUInteger)it.tag].row;
	const int i = OutfitIndex(item.code);
	if (i < 0) return;
	online_remove_outfit((size_t)i);
	if (s_outfitWorn >= i) s_outfitWorn = s_outfitWorn == i ? -1 : s_outfitWorn - 1;
	[self showTop:it.tag];
	[self flashHint:[NSString stringWithFormat:@"%@ is off the list", item.title]];
}
- (BOOL)tableKey:(NSEvent *)e
{
	switch (e.keyCode)
	{
	case kVK_Return: case kVK_ANSI_KeypadEnter: case kVK_Space: [self activateRow:_table.selectedRow]; return YES;
	case kVK_UpArrow: [self step:-1]; return YES;
	case kVK_DownArrow: [self step:1]; return YES;
	case kVK_LeftArrow: [self sideways:-1]; return YES;
	case kVK_RightArrow: [self sideways:1]; return YES;
	case kVK_Escape: case kVK_Delete: [self goBack]; return YES;
	case kVK_PageUp: case kVK_PageDown: [self stepSection:e.keyCode == kVK_PageDown ? 1 : -1]; return YES;
	case kVK_ANSI_D:	// 2026-11-01: ⌘D stars the row (Skins, Spawn a vehicle), as a browser's bookmark
		if (e.modifierFlags & NSEventModifierFlagCommand) { [self toggleFavourite:_table.selectedRow]; return YES; }
		break;
	default: break;
	}
	// typing on a page with a search field searches
	NSString *chars = e.characters;
	if (!_search.hidden && chars.length && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) &&
	    [chars rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location != NSNotFound)
	{
		[self.window makeFirstResponder:_search];
		[_search.currentEditor insertText:chars];
		return YES;
	}
	return NO;
}

// ---- the search field
- (void)controlTextDidChange:(NSNotification *)n
{
	NSString *q = [_search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	[self rebuild:q];
	const NSInteger r = [self firstSelectable:0 step:1];
	if (r >= 0) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
	[_table scrollRowToVisible:0];
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel
{
	if (sel == @selector(moveDown:) || sel == @selector(insertTab:)) { [self focusTable]; return YES; }
	if (sel == @selector(insertNewline:))	// the first match
	{
		[self focusTable];
		[self activateRow:_table.selectedRow];
		return YES;
	}
	if (sel == @selector(cancelOperation:))
	{
		if (_search.stringValue.length) { _search.stringValue = @""; [self controlTextDidChange:nil]; }
		else [self goBack];
		return YES;
	}
	return NO;
}

// ---- the table
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_lines.count; }
- (CGFloat)textHeight:(NSString *)text font:(NSFont *)font width:(CGFloat)w
{
	return ceil([text boundingRectWithSize:NSMakeSize(w, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
	                            attributes:@{NSFontAttributeName: font}].size.height);
}
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)i
{
	CMMacLine *l = _lines[(NSUInteger)i];
	if (l.kind == CM_HEADER) return i == 0 ? 26 : 34;
	if (l.kind == CM_FOOTER) return [self textHeight:l.text font:[NSFont systemFontOfSize:11] width:kCMWidth - 44] + 10;
	return l.row.detail.length ? 44 : 32;
}
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)i { return _lines[(NSUInteger)i].kind == CM_ROW; }
- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)i { return [CMMacRowView new]; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)i
{
	CMMacLine *l = _lines[(NSUInteger)i];
	const CGFloat W = kCMWidth, h = [self tableView:t heightOfRow:i];
	NSView *cell = [[CMMacCell alloc] initWithFrame:NSMakeRect(0, 0, W, h)];
	if (l.kind == CM_HEADER)
	{
		NSTextField *head = CMLabel([NSFont systemFontOfSize:10 weight:NSFontWeightHeavy], CMHex(0x9A9A9A));
		head.attributedStringValue = CMSpaced(l.text, [NSFont systemFontOfSize:10 weight:NSFontWeightHeavy], CMHex(0x9A9A9A), 1.2);
		head.frame = NSMakeRect(22, h - 20, W - 44, 14);
		[cell addSubview:head];
		return cell;
	}
	if (l.kind == CM_FOOTER)
	{
		NSTextField *foot = [NSTextField wrappingLabelWithString:l.text];
		foot.font = [NSFont systemFontOfSize:11];
		foot.textColor = CMHex(0xFFFFFF, 0.42);
		foot.frame = NSMakeRect(22, 2, W - 44, h - 6);
		[cell addSubview:foot];
		return cell;
	}
	CMRow *item = l.row;
	CGFloat x = 22;
	if (item.symbol)	// the first page's icons
	{
		NSImageView *icon = [NSImageView imageViewWithImage:CMSymbol(item.symbol, 14, NSFontWeightSemibold, CMHex(kCMYellow))];
		icon.frame = NSMakeRect(20, (h - 24) / 2, 24, 24);
		[cell addSubview:icon];
		x = 54;
	}
	const BOOL detail = item.detail.length > 0;
	const CGFloat textW = W - 22 - (item.kind == ITEM_TOGGLE ? 54 : 28) - x;	// up to the switch, the chevron or the checkmark
	NSTextField *title = CMLabel([NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold], NSColor.whiteColor);
	title.stringValue = item.title ?: @"";
	title.frame = NSMakeRect(x, detail ? 6 : (h - 18) / 2, textW, 18);
	[cell addSubview:title];
	if (detail)
	{
		NSTextField *d = CMLabel([NSFont systemFontOfSize:11], CMHex(0xFFFFFF, 0.5));
		d.stringValue = item.detail;
		d.frame = NSMakeRect(x, 24, textW, 15);
		[cell addSubview:d];
	}
	if (item.kind == ITEM_TOGGLE)
	{
		CMMacToggle *sw = [[CMMacToggle alloc] initWithFrame:NSMakeRect(W - 22 - 44, (h - 24) / 2, 44, 24)];
		sw.on = (compat_TrainerToggles() & item.bit) != 0;
		sw.bit = item.bit;
		sw.target = self;
		sw.action = @selector(toggled:);
		[cell addSubview:sw];
	}
	else if (item.kind == ITEM_PAGE)
	{
		NSImageView *chev = [NSImageView imageViewWithImage:CMSymbol(@"chevron.right", 11, NSFontWeightSemibold, CMHex(0xFFFFFF, 0.4))];
		chev.frame = NSMakeRect(W - 22 - 16, (h - 16) / 2, 16, 16);
		[cell addSubview:chev];
	}
	NSImageView *mark = [NSImageView imageViewWithImage:CMSymbol(@"checkmark", 12, NSFontWeightBold, CMHex(kCMYellow))];
	mark.frame = NSMakeRect(W - 22 - 18, (h - 18) / 2, 18, 18);
	mark.tag = 7;
	mark.hidden = YES;
	[cell addSubview:mark];
	return cell;
}

// ---- the test's ways in (MACPORT_TRAINER_UI_TEST)
- (NSInteger)testRowWhere:(BOOL (^)(CMRow *r))match
{
	for (NSUInteger i = 0; i < _lines.count; i++)
		if (_lines[i].kind == CM_ROW && match(_lines[i].row)) return (NSInteger)i;
	return -1;
}
- (void)testSearch:(NSString *)q
{
	_search.stringValue = q;
	[self controlTextDidChange:nil];
}
- (void)testActivateSelected { [self activateRow:_table.selectedRow]; }

// ---- a game controller (2026-10-24 on iOS, padfocus.mm): polled while the panel shows
- (void)viewDidMoveToWindow
{
	[super viewDidMoveToWindow];
	[_padTimer invalidate];
	_padTimer = nil;
	if (!self.window) return;
	_padHeld = ~0u;	// what's held as it opens (View that opened it) counts only once pressed again
	_padTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 target:self selector:@selector(padTick) userInfo:nil repeats:YES];
	[NSRunLoop.currentRunLoop addTimer:_padTimer forMode:NSRunLoopCommonModes];
}
- (void)padTick
{
	GCExtendedGamepad *g = nil;
	for (GCController *c in GCController.controllers)
		if ((g = c.extendedGamepad)) break;
	if (!g) { _padHeld = 0; return; }
	enum { U = 1, D = 2, L = 4, R = 8, A = 16, B = 32, LB = 64, RB = 128, VIEW = 256, MENU = 512, Y = 1024 };
	const float sx = g.leftThumbstick.xAxis.value, sy = g.leftThumbstick.yAxis.value;
	uint32_t now = 0;
	if (g.dpad.up.pressed || sy > 0.6f) now |= U;
	if (g.dpad.down.pressed || sy < -0.6f) now |= D;
	if (g.dpad.left.pressed || sx < -0.6f) now |= L;
	if (g.dpad.right.pressed || sx > 0.6f) now |= R;
	if (g.buttonA.pressed) now |= A;
	if (g.buttonB.pressed) now |= B;
	if (g.buttonY.pressed) now |= Y;
	if (g.leftShoulder.pressed) now |= LB;
	if (g.rightShoulder.pressed) now |= RB;
	if (g.buttonOptions.pressed) now |= VIEW;
	if (g.buttonMenu.pressed) now |= MENU;
	if (_padHeld == ~0u) { _padHeld = now; return; }
	const uint32_t down = now & ~_padHeld;	// a button held since the panel opened counts once it's let go and pressed again
	_padHeld = now;
	if (down & (VIEW | MENU)) { [self closePanel]; return; }
	if (down & B) { [self goBack]; return; }
	if (down & A) [self activateRow:_table.selectedRow];
	if (down & Y) [self toggleFavourite:_table.selectedRow];	// 2026-11-01
	if (down & LB) [self stepSection:-1];
	if (down & RB) [self stepSection:1];
	// the d-pad / stick: once, then repeating while held
	const int dir = (now & U) ? 1 : (now & D) ? 2 : (now & L) ? 3 : (now & R) ? 4 : 0;
	const CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
	if (!dir) { _padRepeatDir = 0; return; }
	if (dir != _padRepeatDir) { _padRepeatDir = dir; _padRepeatAt = t + 0.38; }
	else if (t < _padRepeatAt || dir >= 3) return;	// sideways doesn't repeat (a switch flips once)
	else _padRepeatAt = t + 0.075;
	if (dir <= 2) [self step:dir == 1 ? -1 : 1];
	else [self sideways:dir == 3 ? -1 : 1];
}
@end

// ---------------------------------------------------------------- open / close
static CMMacPanel *s_panel;	// made the first time; over the game's view while it shows
static bool s_padMuted;	// the game reads the pad as idle: the panel has it, or a button pressed there is still held
extern "C" bool macwin_trainer_open(void) { return s_panel.superview != nil; }
extern "C" bool macwin_trainer_holds_pad(void) { return s_padMuted; }

static void CMMacReleasePadWhenIdle()
{
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
		if (macwin_trainer_open()) return;
		GCExtendedGamepad *g = nil;
		for (GCController *c in GCController.controllers)
			if ((g = c.extendedGamepad)) break;
		const bool held = g && (g.buttonA.pressed || g.buttonB.pressed || g.buttonOptions.pressed || g.buttonMenu.pressed ||
		                        g.leftShoulder.pressed || g.rightShoulder.pressed || g.dpad.left.pressed || g.dpad.right.pressed ||
		                        g.dpad.up.pressed || g.dpad.down.pressed);
		if (held) CMMacReleasePadWhenIdle();
		else s_padMuted = false;
	});
}

extern "C" void macwin_trainer_toggle(void)
{
	if (![NSThread isMainThread])
	{
		dispatch_async(dispatch_get_main_queue(), ^{ macwin_trainer_toggle(); });
		return;
	}
	if (macwin_trainer_open())
	{
		NSWindow *window = s_panel.window;
		NSView *game = s_panel.superview;
		[s_panel removeFromSuperview];
		[window makeFirstResponder:game];
		macwin_overlay_input(false);
		CMMacReleasePadWhenIdle();
		fprintf(stderr, "[trainer] closed\n");
		return;
	}
	NSView *game = (__bridge NSView *)macwin_main_view();
	if (!game) return;	// no game window yet (the launcher)
	// not over the character creator (F4, Command-T, the pad's View): it has the input, and this one's closing would give
	// the game the mouse, its cursor hidden, with the creator still up (2026-10-29)
	if (macwin_creator_open()) return;
	if (!s_panel) s_panel = [[CMMacPanel alloc] initWithFrame:NSMakeRect(0, 0, kCMWidth, 600)];
	const NSRect b = game.bounds;
	const CGFloat margin = b.size.height > 560 ? 22 : 10;
	s_panel.frame = NSMakeRect(margin, margin, kCMWidth, fmax(300, b.size.height - 2 * margin));
	[game addSubview:s_panel];
	[s_panel openRoot];	// from the first page each time, as on iOS
	static NSTimer *s_onlineTimer;
	if (!s_onlineTimer)
		s_onlineTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *) {
			if (macwin_trainer_open()) [s_panel refreshOnlinePage];
		}];
	s_padMuted = true;
	macwin_overlay_input(true);
	[s_panel focusTable];
	fprintf(stderr, "[trainer] open\n");
}

static void CMMacTest(NSString *dir);	// below
// The first few times the player gets into the world (the game sends its lists then): a note about the key, for 6 s
static void CMMacWorldReady(void)
{
	if (const char *test = getenv("MACPORT_TRAINER_UI_TEST"))
	{
		NSString *dir = @(test);
		dispatch_async(dispatch_get_main_queue(), ^{ CMMacTest(dir); });
		return;
	}
	dispatch_async(dispatch_get_main_queue(), ^{
		NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
		const NSInteger shown = [d integerForKey:@"trainerHintShown"];
		if (shown >= 3 || getenv("MACPORT_TRAINER_TEST")) return;
		NSView *game = (__bridge NSView *)macwin_main_view();
		if (!game) return;
		[d setInteger:shown + 1 forKey:@"trainerHintShown"];
		NSTextField *note = CMLabel([NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.whiteColor);
		NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
		[text appendAttributedString:CMSpaced(@"TRAINER  ", [NSFont systemFontOfSize:11 weight:NSFontWeightHeavy], CMHex(kCMYellow), 1.2)];
		[text appendAttributedString:CMSpaced(@"⌘T or F4 opens it (a controller: View in the pause menu)",
		                                      [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium], NSColor.whiteColor, 0)];
		note.attributedStringValue = text;
		[note sizeToFit];
		NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(22, 22, note.frame.size.width + 28, 34)];
		box.wantsLayer = YES;
		box.layer.backgroundColor = CMHex(0x101010, 0.85).CGColor;
		box.layer.cornerRadius = 8;
		note.frame = NSMakeRect(14, (34 - note.frame.size.height) / 2, note.frame.size.width, note.frame.size.height);
		[box addSubview:note];
		[game addSubview:box];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			[NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
				ctx.duration = 0.4;
				box.animator.alphaValue = 0;
			} completionHandler:^{ [box removeFromSuperview]; }];
		});
	});
}

// ---------------------------------------------------------------- the test
// MACPORT_TRAINER_UI_TEST=<dir> (2026-10-28): once the world is up, the panel driven as a player would (the rows'
// own code): the first page, Player with God mode switched on and Heal and armour, Teleport, Spawn searched for "adder"
// and its first row spawned, each page as <dir>/trainer_<name>.png (the panel alone), then closed
static void CMMacSnapshot(NSView *v, NSString *path)
{
	[v displayIfNeeded];
	[CATransaction flush];
	const NSSize size = v.bounds.size;
	const CGFloat scale = v.window.backingScaleFactor ?: 2;
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef c = CGBitmapContextCreate(NULL, (size_t)(size.width * scale), (size_t)(size.height * scale), 8, 0, space, kCGImageAlphaPremultipliedLast);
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
	fprintf(stderr, "[trainer] test: %s\n", path.lastPathComponent.UTF8String);
}
static void CMMacTest(NSString *dir)
{
	[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	NSMutableArray<void (^)(void)> *steps = [NSMutableArray array];
	void (^shot)(NSString *) = ^(NSString *name) { CMMacSnapshot(s_panel, [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"trainer_%@.png", name]]); };
	void (^open)(int) = ^(int page) { [s_panel activateRow:[s_panel testRowWhere:^BOOL(CMRow *r) { return r.kind == ITEM_PAGE && r.page == page; }]]; };
	void (^run)(NSString *) = ^(NSString *code) { [s_panel activateRow:[s_panel testRowWhere:^BOOL(CMRow *r) { return [r.code isEqualToString:code]; }]]; };
	[steps addObject:^{ macwin_trainer_toggle(); }];
	[steps addObject:^{ shot(@"root"); }];
	if (compat_OnlineMode() != 0)	// 2026-10-29: the sandbox's Online page, and its invite
	{
		[steps addObject:^{ open(PAGE_ONLINE); }];
		[steps addObject:^{ shot(@"online"); }];
		// what Copy the invite copies, logged (batch 103: the test no longer copies it: the clipboard is the player's)
		[steps addObject:^{ fprintf(stderr, "[trainer] test: the invite: %s\n", online_invite_message().c_str()); }];
		[steps addObject:^{ [s_panel goBack]; }];
	}
	[steps addObject:^{ open(PAGE_PLAYER); }];
	[steps addObject:^{ [s_panel activateRow:[s_panel testRowWhere:^BOOL(CMRow *r) { return r.kind == ITEM_TOGGLE && r.bit == TR_GOD; }]]; }];
	[steps addObject:^{ run(@"heal"); }];
	[steps addObject:^{ shot(@"player"); }];
	// 2026-10-30: the Clothes pages (game batch 104): the character's slots, its top's items, another one picked
	[steps addObject:^{
		const CLInfo v = ClothesInfo();
		int items = 0;
		std::string packs;
		for (const CLSlot &s : v.slots)
			for (const CLItem &i : s.items)
			{
				items++;
				if (!i.pack.empty() && packs.find("[" + i.pack + "]") == std::string::npos) packs += "[" + i.pack + "]";
			}
		fprintf(stderr, "[trainer] test: clothes of %s (%s): %zu slots, %d items, packs %s\n", v.name.c_str(), v.model.c_str(), v.slots.size(), items, packs.empty() ? "none" : packs.c_str());
		for (const CLSlot &s : v.slots)	// each pack's first item, by slot
		{
			std::string last = "\x01";
			for (const CLItem &i : s.items)
				if (i.pack != last)
				{
					fprintf(stderr, "[trainer] test: clothes: %s %d: from %d, %s\n", s.prop ? "prop" : "comp", s.id, i.index, i.pack.empty() ? "its own" : i.pack.c_str());
					last = i.pack;
				}
		}
		open(PAGE_CLOTHES);
	}];
	[steps addObject:^{ shot(@"clothes"); }];
	[steps addObject:^{ open(PAGE_CLOTHSLOT + (ClothesInfo().online ? 11 : 3)); }];
	[steps addObject:^{ shot(@"clothes_top"); }];
	[steps addObject:^{
		NSString *prefix = [NSString stringWithFormat:@"wear %d ", ClothesInfo().online ? 11 : 3];
		[s_panel activateRow:[s_panel testRowWhere:^BOOL(CMRow *r) { return [r.code hasPrefix:prefix] && ![r.symbol isEqualToString:@"checkmark.circle.fill"]; }]];
	}];
	[steps addObject:^{ shot(@"clothes_top_picked"); }];
	[steps addObject:^{ [s_panel goBack]; }];
	[steps addObject:^{ [s_panel goBack]; }];
	[steps addObject:^{ open(PAGE_TELEPORT); }];
	[steps addObject:^{ shot(@"teleport"); }];
	[steps addObject:^{ [s_panel goBack]; }];
	[steps addObject:^{ open(PAGE_SPAWN); }];
	[steps addObject:^{ shot(@"spawn"); }];
	[steps addObject:^{ [s_panel testSearch:@"adder"]; }];
	[steps addObject:^{ shot(@"spawn_search"); }];
	[steps addObject:^{ [s_panel focusTable]; [s_panel testActivateSelected]; }];
	[steps addObject:^{ shot(@"spawn_sent"); }];
	// 2026-10-29: the Upgrades page of the car just spawned (the game describes it once the player's in), an engine part and
	// a colour picked from their pages; in the sandbox the Jobs pages too
	for (int i = 0; i < 5; i++) [steps addObject:^{}];	// the car's model loads, the player gets in
	[steps addObject:^{ [s_panel openRoot]; open(PAGE_VEHICLE); }];
	[steps addObject:^{ open(PAGE_MODS); }];
	[steps addObject:^{ shot(@"upgrades"); }];
	[steps addObject:^{ open(PAGE_MODSLOT + 11); }];
	[steps addObject:^{ shot(@"upgrades_engine"); }];
	[steps addObject:^{ run(@"vmod 11 2"); }];
	[steps addObject:^{ shot(@"upgrades_engine_picked"); }];
	[steps addObject:^{ [s_panel goBack]; open(PAGE_MODPAINT1); }];
	[steps addObject:^{ run(@"vpaint 1 28"); }];
	[steps addObject:^{ shot(@"upgrades_paint"); }];
	[steps addObject:^{ [s_panel goBack]; }];
	[steps addObject:^{}];
	[steps addObject:^{ shot(@"upgrades_after"); }];
	if (compat_OnlineMode() != 0)
	{
		[steps addObject:^{ [s_panel openRoot]; open(PAGE_ONLINE); }];
		[steps addObject:^{ shot(@"online"); }];	// 2026-10-31: its Passive mode row (game batch 107)
		[steps addObject:^{ open(PAGE_JOBS); }];
		[steps addObject:^{ shot(@"jobs"); }];
		[steps addObject:^{ open(PAGE_JOBLIST + 0); }];
		[steps addObject:^{ shot(@"jobs_races"); }];
		[steps addObject:^{ [s_panel goBack]; open(PAGE_JOBLIST + 3); }];
		[steps addObject:^{ shot(@"jobs_missions"); }];
		[steps addObject:^{ [s_panel goBack]; open(PAGE_JOBLIST + 4); }];	// 2026-10-31: the heists
		[steps addObject:^{ shot(@"jobs_heists"); }];
	}
	[steps addObject:^{
		fprintf(stderr, "[trainer] test: switches 0x%llx, %s\n", compat_TrainerToggles(), macwin_trainer_holds_pad() ? "pad held" : "pad free");
		macwin_trainer_toggle();
	}];
	__block NSUInteger at = 0;
	__block void (^next)(void);
	next = ^{
		if (at >= steps.count) return;
		steps[at++]();
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), next);
	};
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), next);
}

// cheat.cpp (batch 98, every frame on the game's update thread): the pause menu is up, where a controller's View opens
// the trainer (macpad.mm)
static std::atomic<bool> s_pauseMenu;
extern "C" __attribute__((visibility("default"))) void compat_TrainerSetPauseMenu(bool active) { s_pauseMenu = active; }
extern "C" bool macwin_trainer_pause_menu(void) { return s_pauseMenu; }

#include "creator_mac.mm"	// 2026-10-29: the GTA Online character creator, a panel like this one
