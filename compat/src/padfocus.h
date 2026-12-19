// Game controllers in the UIKit screens (2026-10-24): the launcher and the trainer take the d-pad / left stick, A, B,
// the shoulders and Menu, polled from GameController while one of them holds the pad. While one does, the game reads a
// neutral pad (macpad.mm), so a press there doesn't also reach the pause menu behind it.
#pragma once
#include <stdbool.h>

#ifdef __OBJC__
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, MPPadButton) {
	MPPadUp, MPPadDown, MPPadLeft, MPPadRight,	// the d-pad or the left stick; held, they repeat
	MPPadA, MPPadB, MPPadX, MPPadY, MPPadLB, MPPadRB, MPPadLT, MPPadRT, MPPadMenu, MPPadOptions,
	MPPadButtonCount
};

@protocol MPPadTarget <NSObject>
- (void)padPressed:(MPPadButton)button;
@optional
- (void)padTick;	// every frame while on top (a focus ring follows scrolling)
@end

// The screen on top gets the presses: push it when it shows, pop it when it goes (the trainer over the launcher). A
// button already held when a screen is pushed counts only once it's pressed again.
void MPPadPush(id<MPPadTarget> target);
void MPPadPop(id<MPPadTarget> target);
// a press as if from a controller (the harnesses)
void MPPadInject(MPPadButton button);
// the SF Symbol of a connected controller's button (its own glyph: View, Share...), nil without one
NSString *MPPadSymbol(MPPadButton button);

// A view that is one stop (its subviews aren't): MPLStepper, which left / right step
@protocol MPPadFocusUnit
- (BOOL)padIsFocusUnit;
@end

// A focus ring that the d-pad moves between a view's controls: enabled UIControls (not menu buttons, which only touch
// can open) and views given an action. A view answering padIsFocusUnit YES is one stop; its subviews aren't.
@interface MPPadFocus : NSObject
- (instancetype)initWithRoot:(UIView *)root;
@property (nonatomic, weak, readonly) UIView *focused;
- (NSArray<UIView *> *)candidates;
- (void)focus:(UIView *)view;		// scrolls it into view
- (BOOL)moveBy:(CGPoint)direction;	// (±1, 0) or (0, ±1): the nearest stop that way
- (void)activate;					// presses the focused stop
- (void)update;						// follows scrolling and animations; drops a stop that went away
- (void)hide;
@end
void MPPadSetAction(UIView *view, void (^action)(void));
#endif

#ifdef __cplusplus
extern "C" {
#endif
// a UIKit screen holds the pad (macpad.mm reads it on the game's threads)
bool padfocus_holds_pad(void);
#ifdef __cplusplus
}
#endif
