// Touch controls (iOS): an overlay over the game's view that acts as a gamepad. It is pad 0 for the XInput emulation
// (macpad.mm) while no real controller is connected, and shows the controls of the game's current context (on foot,
// in a vehicle, phone, menu, ...; the game reports it through compat_SetTouchContext). Buttons can be moved in an
// edit mode (from the pause menu or the launcher); positions are kept in the app's defaults and can be shared as a file.
#pragma once
#include <stdbool.h>

#include "macpad.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
	TOUCH_CONTEXT_HIDDEN = 0,	// loading, dead, no player: nothing on screen
	TOUCH_CONTEXT_ON_FOOT,
	TOUCH_CONTEXT_VEHICLE,		// cars, bikes, boats
	TOUCH_CONTEXT_AIRCRAFT,		// helicopters, planes
	TOUCH_CONTEXT_BICYCLE,
	TOUCH_CONTEXT_PHONE,
	TOUCH_CONTEXT_WHEEL,		// weapon, radio or character wheel open: a finger slides to pick a slot
	TOUCH_CONTEXT_MENU,			// pause menu: touches go to the game as the mouse, plus Back and Edit
	TOUCH_CONTEXT_CUTSCENE,
	TOUCH_CONTEXT_MENU_GRAPHICS,	// Settings > Graphics / Advanced Graphics: the menu's buttons plus Benchmark (Y) and Apply (X)
	TOUCH_CONTEXT_PASSENGER,	// in a vehicle, not driving: a taxi's fare menu (A, B), a friend driving, a turret seat
	TOUCH_CONTEXT_SCRIPT_MENU,	// a script switched the controls off and shows its own buttons: LS Customs, shops
	TOUCH_CONTEXT_CALIBRATION,	// the brightness screen (Settings > Display, and the first start's): darker, brighter, Accept
	TOUCH_CONTEXT_BROWSER,		// the in-game internet (the phone's app, a laptop): a tap clicks there, a drag scrolls the page
	TOUCH_CONTEXT_COUNT
};

// What the vehicle has (game batch 56), and the player's state (batch 61): buttons that only make sense with it
enum {
	TOUCH_FEATURE_ARM = 1 << 0,		// tow truck, forklift, container handler, digger: raised and lowered with the left stick's Y
	TOUCH_FEATURE_SUB = 1 << 1,		// submarine: ascend (X), descend (A)
	TOUCH_FEATURE_WEAPONS = 1 << 2,	// vehicle weapons: next weapon (X)
	TOUCH_FEATURE_SCOPE = 1 << 3,	// on foot, looking through a sniper scope: zoom with the left stick's Y
	TOUCH_FEATURE_WEAPON_WHEEL = 1 << 4,	// the wheel open is the weapon wheel: d-pad left / right cycle the slot's weapons
	TOUCH_FEATURE_DRIVING = 1 << 5,	// the phone is up while the player drives a car, bike or boat: Gas and Brake stay (batch 68)
	TOUCH_FEATURE_FLYING = 1 << 6,	// ... while flying: Throttle and Down stay
	TOUCH_FEATURE_STICK_GAME = 1 << 7,	// a minigame that reads stick positions runs (By the Book's torture, the yoga, the
										// tattoo; batch 69): only then do stick prompts turn the right side into a stick
	TOUCH_FEATURE_CAN_CANCEL = 1 << 8,	// the brightness screen goes back to the old value with Back (the pause menu's; batch 71)
	TOUCH_FEATURE_SCRIPT_WHEEL = 1 << 9,	// a script's own wheel (the GTA VI-Inspired HUD's; batch 132): its buttons on the right
	TOUCH_FEATURE_SCRIPT_CARDS = 1 << 10,	// ... its row of character cards: the holding finger's slide goes card by card
	// game batch 148: the buttons that show only when they do something
	TOUCH_FEATURE_ABILITY = 1 << 11,	// the player's special ability can be used here (Michael, Trevor on foot; Franklin driving)
	TOUCH_FEATURE_STICKY = 1 << 12,		// sticky bombs are out: Detonate
	TOUCH_FEATURE_VEHICLE_NEAR = 1 << 13,	// a vehicle close enough to get into: Enter
	TOUCH_FEATURE_GUN = 1 << 14,		// a gun that reloads is in the player's hands: B is Reload
	TOUCH_FEATURE_MELEE = 1 << 15,		// fists or a melee weapon: Attack is the punch, and there's no second button for it
	TOUCH_FEATURE_FLASHLIGHT = 1 << 16,	// 2026-11-13 (game batch 153): the gun in hand has a flashlight (the d-pad's right, while aiming)
	TOUCH_FEATURE_LEFT_STICK = 1 << 17,	// ... the player's own golf game runs: a left stick even where the controls are a script's
										// (game batch 180: also the Inside Track's betting console, whose cursor it moves)
	TOUCH_FEATURE_NEVER = 1u << 31,		// (not a feature: a button's `need` that only a prompt can show, see TC_PROMPT_SHOWS)
};

#ifdef __OBJC__
@class UIView;
@class UIImage;
void touchpad_attach(UIView *host);	// once, with the game's view (main thread)
// The launcher's Edit Touch Controls: the edit mode over `backdrop`, on top of `launcher` until Done, which then runs
// `done` (main thread)
void touchpad_edit_from_launcher(UIView *launcher, UIImage *backdrop, void (^done)(void));
// A layout for others: the share sheet with a JSON file (or the JSON copied as text); and back, from a file the player
// picks or from the clipboard. `source`: what an iPad's share popover points at.
void touchpad_share_layout(bool asText, UIView *source);
void touchpad_import_layout(bool fromClipboard);
// The vertical mode (user32_uikit.mm, 2026-10-22), in the overlay's coordinates: the area the controls go in (the
// layouts' edges are its edges, as the screen's are in landscape), the game's view (where a tap is the mouse and the
// browser's page is) and the enlarged minimap under it (a tap there pauses). All empty: landscape. Main thread.
void touchpad_set_portrait(CGRect controls, CGRect game, CGRect map);
// 2026-10-29: the controls hidden while a panel covers the game (the GTA Online creator); the game's view
void touchpad_set_suspended(bool suspended);
UIView *touchpad_host_view(void);
#endif

// The virtual pad's state; false while the overlay isn't in use (a real controller is connected).
bool touchpad_get(macpad_state *out);
// Whether a real controller is connected: the overlay hides itself while one is.
void touchpad_set_controller_present(bool present);
// 2026-10-25 (main thread): a hardware keyboard or a mouse is what the player uses (user32_uikit.mm); the overlay hides
// as for a controller, and pad 0 stays connected, idle. A touch on the screen makes it false again.
void touchpad_set_keyboard_in_use(bool inUse);
// 2026-10-24 (macpad.mm, any thread): the game's pause menu is up; open the trainer over the game.
bool touchpad_in_pause_menu(void);
void touchpad_open_trainer(void);

#ifdef __cplusplus
}
#endif
