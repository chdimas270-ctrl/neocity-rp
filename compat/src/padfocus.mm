// Game controllers in the UIKit screens (padfocus.h, 2026-10-24): one poll a frame (CADisplayLink) of the first
// controller with an extended gamepad, presses to the screen on top, a focus ring for screens of plain controls.
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <atomic>
#include <math.h>

#include "padfocus.h"

static std::atomic<bool> s_holds{false};
extern "C" bool padfocus_holds_pad(void) { return s_holds.load(std::memory_order_relaxed); }

static GCExtendedGamepad *Gamepad()
{
	for (GCController *c in GCController.controllers)
		if (c.extendedGamepad) return c.extendedGamepad;
	return nil;
}

static uint32_t Buttons(GCExtendedGamepad *g)
{
	if (!g) return 0;
	const float x = g.leftThumbstick.xAxis.value, y = g.leftThumbstick.yAxis.value;	// up is positive
	uint32_t b = 0;
	if (g.dpad.up.pressed || y > 0.55f) b |= 1u << MPPadUp;
	if (g.dpad.down.pressed || y < -0.55f) b |= 1u << MPPadDown;
	if (g.dpad.left.pressed || x < -0.55f) b |= 1u << MPPadLeft;
	if (g.dpad.right.pressed || x > 0.55f) b |= 1u << MPPadRight;
	if (g.buttonA.pressed) b |= 1u << MPPadA;
	if (g.buttonB.pressed) b |= 1u << MPPadB;
	if (g.buttonX.pressed) b |= 1u << MPPadX;
	if (g.buttonY.pressed) b |= 1u << MPPadY;
	if (g.leftShoulder.pressed) b |= 1u << MPPadLB;
	if (g.rightShoulder.pressed) b |= 1u << MPPadRB;
	if (g.leftTrigger.value > 0.5f) b |= 1u << MPPadLT;
	if (g.rightTrigger.value > 0.5f) b |= 1u << MPPadRT;
	if (g.buttonMenu.pressed) b |= 1u << MPPadMenu;
	if (g.buttonOptions.pressed) b |= 1u << MPPadOptions;
	return b;
}

// ---------------------------------------------------------------- the poll and the screens
@interface MPPadPoller : NSObject
@end
@implementation MPPadPoller
{
	@public
	NSPointerArray *_targets;	// weak, bottom to top
	CADisplayLink *_link;
	uint32_t _held;				// last frame's buttons
	bool _resync;				// a screen came: what's held now isn't a press for it
	double _repeatAt[4];
	double _drainUntil;			// the last screen went: the game waits for the buttons' release (the B that closed it)
}
- (id<MPPadTarget>)top
{
	[_targets compact];
	for (NSInteger i = (NSInteger)_targets.count - 1; i >= 0; i--)
		if (id t = (__bridge id)[_targets pointerAtIndex:i]) return t;
	return nil;
}
- (void)tick:(CADisplayLink *)link
{
	id<MPPadTarget> top = [self top];
	const uint32_t now = Buttons(Gamepad());
	if (!top)	// the game gets the pad once nothing is held (at most 2 s on)
	{
		if (!now || CACurrentMediaTime() > _drainUntil) [self stop];
		return;
	}
	if (_resync) { _held = now; _resync = false; }
	const uint32_t pressed = now & ~_held;
	_held = now;
	const double t = CACurrentMediaTime();
	for (int i = 0; i < MPPadButtonCount; i++)
	{
		if (pressed & (1u << i))
		{
			if (i <= MPPadRight) _repeatAt[i] = t + 0.42;
			[top padPressed:(MPPadButton)i];
			if ([self top] != top) return;	// the press changed screens: the new one starts from what's held
		}
		else if (i <= MPPadRight && (now & (1u << i)) && t >= _repeatAt[i])
		{
			_repeatAt[i] = t + 0.11;
			[top padPressed:(MPPadButton)i];
		}
	}
	if ([top respondsToSelector:@selector(padTick)]) [top padTick];
}
- (void)start
{
	s_holds = true;
	if (_link) return;
	_link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
	[_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)stop
{
	s_holds = false;
	[_link invalidate];
	_link = nil;
}
@end

static MPPadPoller *Poller()
{
	static MPPadPoller *p = ^{
		MPPadPoller *x = [MPPadPoller new];
		x->_targets = [NSPointerArray weakObjectsPointerArray];
		return x;
	}();
	return p;
}

void MPPadPush(id<MPPadTarget> target)
{
	MPPadPoller *p = Poller();
	MPPadPop(target);
	[p->_targets addPointer:(__bridge void *)target];
	p->_resync = true;
	[p start];
}

void MPPadPop(id<MPPadTarget> target)
{
	MPPadPoller *p = Poller();
	for (NSInteger i = (NSInteger)p->_targets.count - 1; i >= 0; i--)
		if ((__bridge id)[p->_targets pointerAtIndex:i] == target) [p->_targets removePointerAtIndex:i];
	p->_resync = true;
	if (![p top]) p->_drainUntil = CACurrentMediaTime() + 2;	// tick: stops once the buttons are up
}

void MPPadInject(MPPadButton button)
{
	if (id<MPPadTarget> top = [Poller() top]) [top padPressed:button];
}

NSString *MPPadSymbol(MPPadButton button)
{
	GCExtendedGamepad *g = Gamepad();
	if (!g) return nil;
	GCControllerButtonInput *b = nil;
	switch (button)
	{
	case MPPadA: b = g.buttonA; break;
	case MPPadB: b = g.buttonB; break;
	case MPPadX: b = g.buttonX; break;
	case MPPadY: b = g.buttonY; break;
	case MPPadLB: b = g.leftShoulder; break;
	case MPPadRB: b = g.rightShoulder; break;
	case MPPadLT: b = g.leftTrigger; break;
	case MPPadRT: b = g.rightTrigger; break;
	case MPPadMenu: b = g.buttonMenu; break;
	case MPPadOptions: b = g.buttonOptions; break;
	default: return nil;
	}
	return b.sfSymbolsName;
}

// ---------------------------------------------------------------- the focus ring
static char kActionKey;
void MPPadSetAction(UIView *view, void (^action)(void)) { objc_setAssociatedObject(view, &kActionKey, action, OBJC_ASSOCIATION_COPY_NONATOMIC); }

static bool IsUnit(UIView *v) { return [v respondsToSelector:@selector(padIsFocusUnit)] && [(id<MPPadFocusUnit>)v padIsFocusUnit]; }
static bool IsStop(UIView *v)
{
	if (objc_getAssociatedObject(v, &kActionKey) || IsUnit(v)) return true;
	if (![v isKindOfClass:UIControl.class] || !((UIControl *)v).enabled) return false;
	if ([v isKindOfClass:UIButton.class] && ((UIButton *)v).showsMenuAsPrimaryAction) return false;	// touch opens those
	return true;
}

@implementation MPPadFocus
{
	__weak UIView *_root;
	__weak UIView *_focused;
	UIView *_ring;
}
- (instancetype)initWithRoot:(UIView *)root
{
	if (!(self = [super init])) return nil;
	_root = root;
	_ring = [UIView new];
	_ring.userInteractionEnabled = NO;
	_ring.layer.borderColor = UIColor.whiteColor.CGColor;
	_ring.layer.borderWidth = 2.5;
	_ring.layer.cornerRadius = 8;
	_ring.layer.shadowColor = UIColor.blackColor.CGColor;
	_ring.layer.shadowOpacity = 0.7;
	_ring.layer.shadowRadius = 5;
	_ring.layer.shadowOffset = CGSizeZero;
	_ring.hidden = YES;
	return self;
}
- (UIView *)focused { return _focused; }
static void Collect(UIView *v, UIView *root, NSMutableArray<UIView *> *out)
{
	if (v.hidden || v.alpha < 0.01 || !v.userInteractionEnabled) return;
	if (v != root && IsStop(v))
	{
		if (v.bounds.size.width > 2 && v.bounds.size.height > 2) [out addObject:v];
		return;	// a control's insides aren't stops of their own
	}
	for (UIView *s in v.subviews) Collect(s, root, out);
}
- (NSArray<UIView *> *)candidates
{
	NSMutableArray<UIView *> *out = [NSMutableArray array];
	if (UIView *root = _root) Collect(root, root, out);
	[out removeObject:_ring];
	return out;
}
- (CGRect)rectOf:(UIView *)v { return [v convertRect:v.bounds toView:_root]; }
- (void)focus:(UIView *)view
{
	_focused = view;
	for (UIView *s = view.superview; s && s != _root; s = s.superview)	// the nearest scroll view shows it
		if ([s isKindOfClass:UIScrollView.class])
		{
			[(UIScrollView *)s scrollRectToVisible:CGRectInset([view convertRect:view.bounds toView:s], -12, -16) animated:YES];
			break;
		}
	[self update];
}
- (BOOL)moveBy:(CGPoint)d
{
	UIView *from = _focused;
	NSArray<UIView *> *all = [self candidates];
	if (!from || ![all containsObject:from]) return NO;
	const CGRect f = [self rectOf:from];
	const CGPoint c = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
	UIView *best = nil;
	CGFloat bestScore = INFINITY;
	for (UIView *v in all)
	{
		if (v == from) continue;
		const CGRect r = [self rectOf:v];
		const CGPoint p = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
		const CGFloat along = (p.x - c.x) * d.x + (p.y - c.y) * d.y;
		if (along <= 4) continue;	// not that way
		if ((d.x != 0 ? fabs(p.y - c.y) : fabs(p.x - c.x)) > along * 2) continue;	// too far off it (a corner's avatar)
		// the gap that way, and how far apart they are across it (0 when they overlap there)
		const CGFloat gap = d.x > 0 ? CGRectGetMinX(r) - CGRectGetMaxX(f) : d.x < 0 ? CGRectGetMinX(f) - CGRectGetMaxX(r)
		                  : d.y > 0 ? CGRectGetMinY(r) - CGRectGetMaxY(f) : CGRectGetMinY(f) - CGRectGetMaxY(r);
		const CGFloat across = d.x != 0 ? MAX(0, MAX(CGRectGetMinY(r), CGRectGetMinY(f)) - MIN(CGRectGetMaxY(r), CGRectGetMaxY(f)))
		                                : MAX(0, MAX(CGRectGetMinX(r), CGRectGetMinX(f)) - MIN(CGRectGetMaxX(r), CGRectGetMaxX(f)));
		const CGFloat off = d.x != 0 ? fabs(p.y - c.y) : fabs(p.x - c.x);
		const CGFloat score = MAX(gap, 0) + across * 3 + off * 0.15;
		if (score < bestScore) { bestScore = score; best = v; }
	}
	if (!best) return NO;
	[self focus:best];
	return YES;
}
- (void)activate
{
	UIView *v = _focused;
	if (!v) return;
	[UIView animateWithDuration:0.07 animations:^{ self->_ring.transform = CGAffineTransformMakeScale(0.95, 0.95); }
	                 completion:^(BOOL) { [UIView animateWithDuration:0.1 animations:^{ self->_ring.transform = CGAffineTransformIdentity; }]; }];
	if (void (^action)(void) = objc_getAssociatedObject(v, &kActionKey)) action();
	else if ([v isKindOfClass:UIControl.class]) [(UIControl *)v sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)update
{
	UIView *root = _root, *v = _focused;
	bool shown = v && root && v.window;
	for (UIView *u = v; shown && u && u != root; u = u.superview)
		if (u.hidden || u.alpha < 0.01) shown = false;
	if (!shown)
	{
		_ring.hidden = YES;
		return;
	}
	if (_ring.superview != root) [root addSubview:_ring];
	else if (root.subviews.lastObject != _ring) [root bringSubviewToFront:_ring];
	const CGAffineTransform t = _ring.transform;
	_ring.transform = CGAffineTransformIdentity;
	_ring.frame = CGRectInset([self rectOf:v], -4, -4);
	_ring.transform = t;
	_ring.layer.cornerRadius = MIN(v.layer.cornerRadius + 4, _ring.bounds.size.height / 2);
	_ring.hidden = NO;
}
- (void)hide
{
	_focused = nil;
	_ring.hidden = YES;
}
@end
