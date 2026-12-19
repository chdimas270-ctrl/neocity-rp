// The character creator on iOS (2026-10-29, game batch 99), included at the end of cheatmenu.mm: a panel over the
// left of the game, the game's camera on the character to its right (the Mac's is creator_mac.mm; the pages and rows
// are creator_model.h's). A drag on the character's side of the screen turns it. The touch controls hide meanwhile.
#include "creator_model.h"
#include "touchpad.h"

static UIColor *CRHex(uint32_t rgb, CGFloat alpha = 1)
{
	return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}
static const uint32_t kCRYellow = 0xFCAF17;	// Rockstar's, as the launcher's
static NSAttributedString *CRSpaced(NSString *text, UIFont *font, UIColor *color, CGFloat kern)
{
	return [[NSAttributedString alloc] initWithString:text ?: @"" attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSKernAttributeName: @(kern)}];
}
static UILabel *CRLabel(UIFont *font, UIColor *color)
{
	UILabel *l = [UILabel new];
	l.font = font;
	l.textColor = color;
	return l;
}

// Over the whole game: the panel on the left, the rest turns the character
@interface CRShield : UIView
@end
@implementation CRShield
{
	CGPoint _last;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e
{
	_last = [touches.anyObject locationInView:self];
	[self endEditing:YES];	// 2026-10-31: a touch beside the name puts the keyboard away
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e
{
	const CGPoint p = [touches.anyObject locationInView:self];
	online_creator_view(-1, (float)(p.x - _last.x) * 0.6f);
	_last = p;
}
@end

@interface CRPanel : UIView <UITextFieldDelegate>
- (void)reloadFromGame:(BOOL)firstTime;
@end

@implementation CRPanel
{
	MacportOnlineChar _c;
	BOOL _first;
	std::vector<CRPage> _pages;
	NSInteger _page, _view;
	UILabel *_kicker, *_title;
	NSArray<UIButton *> *_tabs, *_views;
	UIButton *_turnL, *_turnR, *_random, *_cancel, *_save;
	UIScrollView *_scroll;
	UITextField *_name;
	CGRect _keyboard;	// 2026-10-31: the on-screen keyboard, in the screen's coordinates (CGRectNull: none)
	NSTimer *_refresh;
	NSMutableArray<UIView *> *_rows;
}

- (UIButton *)pill:(NSString *)text action:(SEL)action primary:(BOOL)primary
{
	UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
	b.layer.cornerRadius = 7;
	b.backgroundColor = primary ? CRHex(kCRYellow) : CRHex(0xFFFFFF, 0.1);
	[b setAttributedTitle:CRSpaced(text, [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold], primary ? UIColor.blackColor : UIColor.whiteColor, 0.8) forState:UIControlStateNormal];
	[b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
	return b;
}

- (instancetype)initWithFrame:(CGRect)frame
{
	if (!(self = [super initWithFrame:frame])) return nil;
	self.backgroundColor = CRHex(0x0B0B0B, 0.93);
	self.layer.cornerRadius = 14;
	self.layer.borderColor = CRHex(0xFFFFFF, 0.08).CGColor;
	self.layer.borderWidth = 1;
	_kicker = CRLabel([UIFont systemFontOfSize:11 weight:UIFontWeightHeavy], CRHex(kCRYellow));
	_title = CRLabel([UIFont systemFontOfSize:19 weight:UIFontWeightBold], UIColor.whiteColor);
	[self addSubview:_kicker];
	[self addSubview:_title];

	NSMutableArray *tabs = [NSMutableArray array];
	for (NSString *t in @[@"HERITAGE", @"FEATURES", @"LOOK", @"APPAREL"])
	{
		UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
		b.tag = (NSInteger)tabs.count;
		b.layer.cornerRadius = 6;
		b.accessibilityLabel = t.capitalizedString;
		[b setTitle:t forState:UIControlStateNormal];
		[b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
		[tabs addObject:b];
		[self addSubview:b];
	}
	_tabs = tabs;
	NSMutableArray *views = [NSMutableArray array];
	for (NSString *t in @[@"BODY", @"FACE", @"TORSO"])
	{
		UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
		b.tag = (NSInteger)views.count;
		b.layer.cornerRadius = 5;
		[b setTitle:t forState:UIControlStateNormal];
		[b addTarget:self action:@selector(viewTapped:) forControlEvents:UIControlEventTouchUpInside];
		[views addObject:b];
		[self addSubview:b];
	}
	_views = views;
	_turnL = [UIButton buttonWithType:UIButtonTypeSystem];
	_turnR = [UIButton buttonWithType:UIButtonTypeSystem];
	[_turnL setImage:[UIImage systemImageNamed:@"arrow.counterclockwise"] forState:UIControlStateNormal];
	[_turnR setImage:[UIImage systemImageNamed:@"arrow.clockwise"] forState:UIControlStateNormal];
	_turnL.tintColor = _turnR.tintColor = UIColor.whiteColor;
	_turnL.accessibilityLabel = @"Turn left";
	_turnR.accessibilityLabel = @"Turn right";
	[_turnL addTarget:self action:@selector(turnLeft) forControlEvents:UIControlEventTouchUpInside];
	[_turnR addTarget:self action:@selector(turnRight) forControlEvents:UIControlEventTouchUpInside];
	[self addSubview:_turnL];
	[self addSubview:_turnR];

	_scroll = [UIScrollView new];
	_scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
	_scroll.alwaysBounceVertical = YES;
	[self addSubview:_scroll];
	_rows = [NSMutableArray array];

	_name = [UITextField new];
	_name.textColor = UIColor.whiteColor;
	_name.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
	_name.backgroundColor = CRHex(0xFFFFFF, 0.08);
	_name.layer.cornerRadius = 6;
	_name.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
	_name.leftViewMode = UITextFieldViewModeAlways;
	_name.attributedPlaceholder = CRSpaced(@"Name (others see it in sessions)", _name.font, CRHex(0x8A8A8A), 0);
	_name.autocorrectionType = UITextAutocorrectionTypeNo;
	_name.returnKeyType = UIReturnKeyDone;
	_name.delegate = self;
	[_name addTarget:self action:@selector(nameChanged) forControlEvents:UIControlEventEditingChanged];
	[self addSubview:_name];
	_keyboard = CGRectNull;
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillHideNotification object:nil];
	_random = [self pill:@"RANDOM" action:@selector(randomize) primary:NO];
	_cancel = [self pill:@"CANCEL" action:@selector(cancel) primary:NO];
	_save = [self pill:@"SAVE & PLAY" action:@selector(save) primary:YES];
	for (UIButton *b in @[_random, _cancel, _save]) [self addSubview:b];
	return self;
}

- (void)reloadFromGame:(BOOL)firstTime
{
	bool first = false;
	online_creator_get(&_c, &first);
	_first = first || firstTime;
	_pages = CreatorPages(_c.female);
	if (_page >= (NSInteger)_pages.size()) _page = 0;
	_kicker.attributedText = CRSpaced(@"GTA ONLINE", _kicker.font, CRHex(kCRYellow), 1.6);
	_title.text = _first ? @"Create your character" : @"Edit your character";
	_name.text = @(_c.name);
	[_save setAttributedTitle:CRSpaced(_first ? @"SAVE & PLAY" : @"SAVE", [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold], UIColor.blackColor, 0.8) forState:UIControlStateNormal];
	_cancel.hidden = _first;
	[self styleButtons];
	[self buildRows];
	[self setNeedsLayout];
	if (!_refresh)
		_refresh = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(refreshValues) userInfo:nil repeats:YES];
}

- (void)styleButtons
{
	for (UIButton *b in _tabs)
	{
		const BOOL on = b.tag == _page;
		[b setAttributedTitle:CRSpaced([b titleForState:UIControlStateNormal], [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy],
		                               on ? UIColor.blackColor : CRHex(0xCFCFCF), 1.0) forState:UIControlStateNormal];
		b.backgroundColor = on ? CRHex(kCRYellow) : CRHex(0xFFFFFF, 0.07);
	}
	for (UIButton *b in _views)
	{
		const BOOL on = b.tag == _view;
		[b setAttributedTitle:CRSpaced([b titleForState:UIControlStateNormal], [UIFont systemFontOfSize:10 weight:UIFontWeightBold],
		                               on ? UIColor.whiteColor : CRHex(0x8A8A8A), 0.8) forState:UIControlStateNormal];
		b.backgroundColor = on ? CRHex(0xFFFFFF, 0.16) : UIColor.clearColor;
	}
}

- (void)buildRows
{
	for (UIView *v in _rows) [v removeFromSuperview];
	[_rows removeAllObjects];
	const CRPage &page = _pages[(size_t)_page];
	for (size_t i = 0; i < page.rows.size(); i++)
	{
		const CRRow &r = page.rows[i];
		UIView *row = [UIView new];
		row.tag = (NSInteger)i;
		UILabel *title = CRLabel([UIFont systemFontOfSize:13 weight:UIFontWeightMedium], UIColor.whiteColor);
		title.text = @(r.title.c_str());
		title.tag = 101;
		[row addSubview:title];
		if (r.kind == CR_SEX)
			for (int s = 0; s < 2; s++)
			{
				UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
				b.tag = 200 + s;
				b.layer.cornerRadius = 6;
				[b addTarget:self action:@selector(sexTapped:) forControlEvents:UIControlEventTouchUpInside];
				[row addSubview:b];
			}
		else if (r.kind == CR_STEP)
		{
			UIButton *left = [UIButton buttonWithType:UIButtonTypeSystem], *right = [UIButton buttonWithType:UIButtonTypeSystem];
			[left setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
			[right setImage:[UIImage systemImageNamed:@"chevron.right"] forState:UIControlStateNormal];
			left.tintColor = right.tintColor = UIColor.whiteColor;
			left.tag = 300;
			right.tag = 301;
			left.accessibilityLabel = [NSString stringWithFormat:@"Previous %@", title.text];
			right.accessibilityLabel = [NSString stringWithFormat:@"Next %@", title.text];
			[left addTarget:self action:@selector(stepTapped:) forControlEvents:UIControlEventTouchUpInside];
			[right addTarget:self action:@selector(stepTapped:) forControlEvents:UIControlEventTouchUpInside];
			if (r.wide)
			{
				// batch 100, a name: across the row under its title, its place beside the title; a tap lists them all
				UIButton *value = [UIButton buttonWithType:UIButtonTypeCustom];
				value.tag = 100;
				value.backgroundColor = CRHex(0xFFFFFF, 0.06);
				value.layer.cornerRadius = 6;
				value.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
				value.showsMenuAsPrimaryAction = YES;
				value.accessibilityHint = @"Lists the choices";
				const NSInteger index = (NSInteger)i;
				__weak CRPanel *weak = self;
				value.menu = [UIMenu menuWithChildren:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
					completion([weak choiceElements:index] ?: @[]);
				}]]];
				UILabel *place = CRLabel([UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightMedium], CRHex(0x8A8A8A));
				place.textAlignment = NSTextAlignmentRight;
				place.tag = 102;
				for (UIView *v in @[left, right, value, place]) [row addSubview:v];
			}
			else
			{
				UILabel *value = CRLabel([UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold], CRHex(0xE8E8E8));
				value.textAlignment = NSTextAlignmentCenter;
				value.tag = 100;
				for (UIView *v in @[left, right, value]) [row addSubview:v];
			}
		}
		else
		{
			UISlider *s = [UISlider new];
			s.minimumValue = r.minF;
			s.maximumValue = r.maxF;
			s.value = r.getF(_c);
			s.minimumTrackTintColor = CRHex(kCRYellow);
			s.tag = 400;
			[s addTarget:self action:@selector(slid:) forControlEvents:UIControlEventValueChanged];
			UILabel *l = CRLabel([UIFont systemFontOfSize:10.5], CRHex(0x9A9A9A)), *rr = CRLabel([UIFont systemFontOfSize:10.5], CRHex(0x9A9A9A));
			l.text = @(r.leftText.c_str());
			rr.text = @(r.rightText.c_str());
			rr.textAlignment = NSTextAlignmentRight;
			l.tag = 401;
			rr.tag = 402;
			for (UIView *v in @[s, l, rr]) [row addSubview:v];
		}
		[_scroll addSubview:row];
		[_rows addObject:row];
	}
	[self refreshValues];
	[self layoutRows];
	_scroll.contentOffset = CGPointZero;
}

- (void)layoutRows
{
	if (_pages.empty()) return;
	const CGFloat w = _scroll.bounds.size.width;
	CGFloat y = 2;
	const CRPage &page = _pages[(size_t)_page];
	for (UIView *row in _rows)
	{
		const CRRow &r = page.rows[(size_t)row.tag];
		const CGFloat h = r.kind == CR_SLIDER || r.wide ? 64 : 40;
		row.frame = CGRectMake(0, y, w, h);
		UILabel *title = [row viewWithTag:101];
		if (r.kind == CR_SLIDER)
		{
			title.frame = CGRectMake(2, 2, w - 4, 18);
			[row viewWithTag:401].frame = CGRectMake(2, 30, 52, 16);
			[row viewWithTag:402].frame = CGRectMake(w - 54, 30, 52, 16);
			[row viewWithTag:400].frame = CGRectMake(56, 22, w - 112, 32);
		}
		else if (r.kind == CR_STEP && r.wide)
		{
			title.frame = CGRectMake(2, 3, w - 104, 18);
			[row viewWithTag:102].frame = CGRectMake(w - 100, 4, 98, 16);
			[row viewWithTag:300].frame = CGRectMake(0, 24, 36, 36);
			[row viewWithTag:100].frame = CGRectMake(40, 26, w - 80, 32);
			[row viewWithTag:301].frame = CGRectMake(w - 36, 24, 36, 36);
		}
		else if (r.kind == CR_STEP)
		{
			title.frame = CGRectMake(2, 11, w * 0.42, 18);
			[row viewWithTag:300].frame = CGRectMake(w - 186, 2, 36, 36);
			[row viewWithTag:100].frame = CGRectMake(w - 152, 11, 116, 18);
			[row viewWithTag:301].frame = CGRectMake(w - 38, 2, 36, 36);
		}
		else
		{
			title.frame = CGRectMake(2, 11, 80, 18);
			[row viewWithTag:200].frame = CGRectMake(w - 2 * 92, 5, 86, 30);
			[row viewWithTag:201].frame = CGRectMake(w - 92, 5, 86, 30);
		}
		y += h + 2;
	}
	_scroll.contentSize = CGSizeMake(w, y + 6);
}

- (void)refreshValues
{
	if (!self.superview || _pages.empty()) return;
	const CRPage &page = _pages[(size_t)_page];
	for (UIView *row in _rows)
	{
		const CRRow &r = page.rows[(size_t)row.tag];
		if (r.kind == CR_STEP)
		{
			const int hi = r.hi(_c), lo = r.lo(_c), v = r.get(_c);
			NSString *text = hi < lo ? @"—" : @(r.label(_c, v).c_str());
			if (r.wide)
			{
				UIButton *value = [row viewWithTag:100];
				[value setAttributedTitle:[[NSAttributedString alloc] initWithString:text attributes:@{
					NSFontAttributeName: [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: CRHex(0xF2F2F2) }]
					forState:UIControlStateNormal];
				value.enabled = hi > lo;
				((UILabel *)[row viewWithTag:102]).text = hi < lo || v < 0 ? @"" : [NSString stringWithFormat:@"%d of %d", v + 1, hi + 1];
			}
			else
				((UILabel *)[row viewWithTag:100]).text = text;
			((UIButton *)[row viewWithTag:300]).enabled = ((UIButton *)[row viewWithTag:301]).enabled = hi > lo;
		}
		else if (r.kind == CR_SEX)
			for (int s = 0; s < 2; s++)
			{
				UIButton *b = [row viewWithTag:200 + s];
				const BOOL on = r.get(_c) == s;
				b.backgroundColor = on ? CRHex(kCRYellow) : CRHex(0xFFFFFF, 0.08);
				[b setAttributedTitle:CRSpaced(s ? @"FEMALE" : @"MALE", [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy], on ? UIColor.blackColor : UIColor.whiteColor, 0.8)
				             forState:UIControlStateNormal];
			}
	}
}

- (void)changed { online_creator_set(&_c); [self refreshValues]; }
// batch 100: a name row's list for its menu, its sections (the packs) as submenus when there are several
- (NSArray<UIMenuElement *> *)choiceElements:(NSInteger)index
{
	if (_pages.empty() || index >= (NSInteger)_pages[(size_t)_page].rows.size())
		return nil;
	const CRRow &r = _pages[(size_t)_page].rows[(size_t)index];
	if (!r.choices)
		return nil;
	const std::vector<CRChoice> choices = r.choices(_c);
	const int current = r.get(_c);
	size_t sections = 0;
	std::string last = "\x01";
	for (const CRChoice &ch : choices)
		if (!ch.section.empty() && ch.section != last) { sections++; last = ch.section; }
	NSMutableArray<UIMenuElement *> *top = [NSMutableArray array], *into = top;
	NSString *sectionTitle = nil;
	BOOL sectionHasCurrent = NO;
	__weak CRPanel *weak = self;
	auto close = [&]() {	// a finished section: its submenu, checked when the current item is in it
		if (into != top)
			[top addObject:[UIMenu menuWithTitle:sectionTitle image:sectionHasCurrent ? [UIImage systemImageNamed:@"checkmark"] : nil
			                          identifier:nil options:0 children:into]];
	};
	last = "\x01";
	for (const CRChoice &ch : choices)
	{
		if (sections > 1 && ch.section != last)
		{
			close();
			last = ch.section;
			into = ch.section.empty() ? top : [NSMutableArray array];
			sectionTitle = @(ch.section.c_str());
			sectionHasCurrent = NO;
		}
		const int value = ch.value;
		UIAction *a = [UIAction actionWithTitle:@(ch.title.c_str()) image:nil identifier:nil handler:^(UIAction *) { [weak pick:value row:index]; }];
		if (value == current)
		{
			a.state = UIMenuElementStateOn;
			sectionHasCurrent = YES;
		}
		[into addObject:a];
	}
	close();
	return top;
}
- (void)pick:(int)value row:(NSInteger)index
{
	if (_pages.empty() || index >= (NSInteger)_pages[(size_t)_page].rows.size())
		return;
	_pages[(size_t)_page].rows[(size_t)index].set(_c, value);
	[self changed];
}
- (void)stepTapped:(UIButton *)b
{
	const CRRow &r = _pages[(size_t)_page].rows[(size_t)b.superview.tag];
	const int lo = r.lo(_c), hi = r.hi(_c);
	if (hi < lo) return;
	int v = r.get(_c) + (b.tag == 301 ? 1 : -1);
	if (v > hi) v = lo;
	if (v < lo) v = hi;
	r.set(_c, v);
	[self changed];
}
- (void)slid:(UISlider *)s
{
	_pages[(size_t)_page].rows[(size_t)s.superview.tag].setF(_c, s.value);
	[self changed];
}
- (void)sexTapped:(UIButton *)b
{
	const int female = (int)b.tag - 200;
	if (female == _c.female) return;
	_c.female = female;
	online_creator_set(&_c);	// the game loads the other model and opens the creator again
}
- (void)tabTapped:(UIButton *)b { _page = b.tag; [self styleButtons]; [self buildRows]; }
- (void)viewTapped:(UIButton *)b { _view = b.tag; online_creator_view((int)_view, 0.0f); [self styleButtons]; }
- (void)turnLeft { online_creator_view(-1, -30.0f); }
- (void)turnRight { online_creator_view(-1, 30.0f); }
// 2026-11-07: no longer than others see it (the game keeps 16 bytes: 16 letters, 5 Chinese characters; longer names were cut
// in the middle of a character), cut once the keyboard has composed what's typed (not during Chinese or Japanese input)
- (void)nameChanged
{
	if (!_name.markedTextRange)
	{
		NSString *text = _name.text ?: @"", *fit = online_fit_name(text);
		if (fit.length != text.length) _name.text = fit;
	}
	NSString *name = online_fit_name(_name.text ?: @"");
	strlcpy(_c.name, name.UTF8String ?: "", sizeof(_c.name));
	online_creator_set(&_c);
}
- (BOOL)textFieldShouldReturn:(UITextField *)t { [t resignFirstResponder]; return YES; }

// 2026-10-31 (the user: on a phone in landscape the keyboard took the whole space and hid the name being typed): while
// the name is typed the field rides just above the keyboard, larger and opaque over the rows, back in the footer after
- (void)keyboardWillChange:(NSNotification *)n
{
	_keyboard = [n.name isEqualToString:UIKeyboardWillHideNotification] ? CGRectNull : [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
	const UIViewAnimationOptions curve = (UIViewAnimationOptions)[n.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue] << 16;
	[UIView animateWithDuration:[n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] delay:0
	                    options:curve | UIViewAnimationOptionBeginFromCurrentState animations:^{ [self layoutName]; } completion:nil];
}
- (void)layoutName
{
	const CGFloat W = self.bounds.size.width, H = self.bounds.size.height, m = 14, footer = 84;
	CGRect frame = CGRectMake(m, H - footer + 6, W - 2 * m, 32);
	BOOL lifted = NO;
	if (_name.isFirstResponder && !CGRectIsNull(_keyboard) && self.window)
	{
		const CGRect kb = [self convertRect:_keyboard fromCoordinateSpace:self.window.screen.coordinateSpace];
		if (CGRectIntersectsRect(CGRectInset(frame, 0, -8), kb))	// a floating or hardware keyboard's bar may not cover it
		{
			lifted = YES;
			frame = CGRectMake(m, fmax(8, CGRectGetMinY(kb) - 10 - 42), W - 2 * m, 42);
		}
	}
	_name.frame = frame;
	_name.backgroundColor = lifted ? CRHex(0x1E1E1E) : CRHex(0xFFFFFF, 0.08);
	_name.layer.borderColor = CRHex(kCRYellow).CGColor;
	_name.layer.borderWidth = lifted ? 1.5 : 0;
	_name.font = [UIFont systemFontOfSize:lifted ? 17 : 14 weight:UIFontWeightMedium];
	if (lifted && self.subviews.lastObject != _name) [self bringSubviewToFront:_name];
}
- (void)randomize { CreatorRandomize(_c); [self changed]; [self buildRows]; }
- (void)close:(BOOL)save
{
	if (save)
	{
		NSString *name = online_fit_name([_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
		if (strlen(name.UTF8String ?: "") < 3)	// 2026-11-07: the game's 3 bytes (a Chinese name of 2 characters is 6)
		{
			_name.attributedPlaceholder = CRSpaced(@"A name of 3 letters or more", _name.font, CRHex(kCRYellow), 0);
			_name.text = @"";
			[_name becomeFirstResponder];
			return;
		}
		strlcpy(_c.name, name.UTF8String, sizeof(_c.name));
		online_creator_set(&_c);
	}
	[_refresh invalidate];
	_refresh = nil;
	[_name resignFirstResponder];
	UIView *shield = self.superview;
	[UIView animateWithDuration:0.25 animations:^{ shield.alpha = 0; } completion:^(BOOL) { [shield removeFromSuperview]; shield.alpha = 1; }];
	touchpad_set_suspended(false);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ online_creator_finish(save); });
	fprintf(stderr, "[creator] %s\n", save ? "saved" : "cancelled");
}
- (void)save { [self close:YES]; }
- (void)cancel { if (!_first) [self close:NO]; }

// tests (tools/creatorharness), as the Mac panel's: a page, a row stepped by its title, the name rows' menus told
- (void)testPage:(NSInteger)page { _page = page; [self styleButtons]; [self buildRows]; }
- (UITextField *)testName { return _name; }
- (void)testStep:(NSString *)title by:(int)n
{
	const CRPage &page = _pages[(size_t)_page];
	for (size_t i = 0; i < page.rows.size(); i++)
		if (page.rows[i].title == title.UTF8String)
			for (int k = 0; k < n; k++)
				[self pick:page.rows[i].get(_c) + 1 row:(NSInteger)i];
}
- (NSString *)testMenus
{
	NSMutableString *out = [NSMutableString string];
	const CRPage &page = _pages[(size_t)_page];
	for (size_t i = 0; i < page.rows.size(); i++)
	{
		if (!page.rows[i].wide)
			continue;
		[out appendFormat:@"%s:", page.rows[i].title.c_str()];
		for (UIMenuElement *e in [self choiceElements:(NSInteger)i])
			if ([e isKindOfClass:UIMenu.class])
				[out appendFormat:@" [%@%@ %lu]", e.image ? @"*" : @"", e.title, (unsigned long)((UIMenu *)e).children.count];
			else
				[out appendFormat:@" %@%@", ((UIAction *)e).state == UIMenuElementStateOn ? @"*" : @"", e.title];
		[out appendString:@"\n"];
	}
	return out;
}

- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGFloat W = self.bounds.size.width, H = self.bounds.size.height, m = 14;
	_kicker.frame = CGRectMake(m, 12, W - 2 * m, 14);
	_title.frame = CGRectMake(m, 27, W - 2 * m, 24);
	const CGFloat tabW = (W - 2 * m - 3 * 5) / 4;
	CGFloat x = m;
	for (UIButton *b in _tabs) { b.frame = CGRectMake(x, 56, tabW, 30); x += tabW + 5; }
	x = m;
	for (UIButton *b in _views) { b.frame = CGRectMake(x, 92, 58, 24); x += 61; }
	_turnL.frame = CGRectMake(W - m - 76, 88, 36, 32);
	_turnR.frame = CGRectMake(W - m - 36, 88, 36, 32);
	const CGFloat footer = 84;
	_scroll.frame = CGRectMake(m, 124, W - 2 * m, H - 124 - footer);
	[self layoutName];
	_random.frame = CGRectMake(m, H - 40, 84, 32);
	_save.frame = CGRectMake(W - m - 124, H - 40, 124, 32);
	_cancel.frame = CGRectMake(W - m - 124 - 8 - 84, H - 40, 84, 32);
	[self layoutRows];
}
@end

static CRShield *s_crShield;
static CRPanel *s_crPanel;

static void CRIosOpen(bool firstTime)
{
	UIView *host = touchpad_host_view();
	if (!host) return;
	if (!s_crShield)
	{
		s_crShield = [CRShield new];
		s_crPanel = [CRPanel new];
		[s_crShield addSubview:s_crPanel];
	}
	s_crShield.frame = host.bounds;
	s_crShield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	const UIEdgeInsets safe = host.safeAreaInsets;
	const CGFloat W = host.bounds.size.width, H = host.bounds.size.height;
	const CGFloat panelW = fmin(420, fmax(320, W * 0.44));
	s_crPanel.frame = CGRectMake(fmax(safe.left, 12), fmax(safe.top, 10), panelW, H - fmax(safe.top, 10) - fmax(safe.bottom, 10));
	if (!s_crShield.superview) [host addSubview:s_crShield];
	[host bringSubviewToFront:s_crShield];
	touchpad_set_suspended(true);
	[s_crPanel reloadFromGame:firstTime];
	online_creator_panel((float)(CGRectGetMaxX(s_crPanel.frame) / fmax(1.0, W)));
	fprintf(stderr, "[creator] open (%s)\n", firstTime ? "first character" : "edit");
}

__attribute__((constructor)) static void CRIosInstall(void) { online_set_creator_hook(CRIosOpen); }
