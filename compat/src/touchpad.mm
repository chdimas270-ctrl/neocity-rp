// Touch controls (iOS), see touchpad.h. One UIView over the game's view: a floating left stick, a look area, and the
// buttons of the current context. Its state is a virtual gamepad that macpad.mm returns as pad 0 while no real
// controller is connected. Main thread only, except touchpad_get (game threads) and the context the game sends.
//
// The layout follows the GTA phone ports (and the user's VCS port, gtavcspc/UI/VCSTouchControls.cpp): two columns
// down the right-hand side with the most-pressed control nearest the corner, the left half the stick, the controls
// nobody presses in a hurry in the empty strip left of the minimap, and everything else the camera.
//
// On top of each layout (2026-10-17, game batch 56): the button prompts the game has on screen (instructional-button
// bars and help text, "Press → to turn on the TV."). A prompted button the layout has gets a cyan rim and the prompt's
// words above it; one it lacks appears in a row of its own with them. Each context also has one custom button that
// presses whatever the player picks for it in the edit mode, and the vehicle layouts have buttons for what the vehicle
// can do (a tow arm, a submarine's dive, weapons).
//
// 2026-10-21: the yoga's Auto pose (the sticks where the game's pose wants them), editing from the launcher over its art
// with stand-ins for the HUD, and sharing a layout (a JSON file or text, see LayoutDictionary). Game batch 71: the
// brightness screen's controls, and the in-game browser, where a tap is the mouse at the finger and a drag moves the page.
// 2026-10-26 (game batch 88): By the Book's tooth, a right stick to turn round while RT is held: the right stick in the
// left stick's place, and Auto rotate (see rotateMode).
#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>	// 2026-11-09: Gyroscope Steering
#include <math.h>
#include <os/lock.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <atomic>
#include <memory>
#include <vector>

#include "macwin.h"
#include "utf.h"	// 2026-11-05: compat::utf8_repair (the game's text)
#include "padfocus.h"
#include "touchpad.h"
#include "online.h"	// 2026-11-01: the pause menu's Chat in a session
#include "voice_audio.h"	// ... and voice chat's Talk

void cheatmenu_present(UIView *from);	// cheatmenu.mm
void cheatmenu_present_page(UIView *from, int page);	// batch 157: at a page (PAGE_INTERACT)
static const int kTrainerPageInteract = 17;	// cheatmenu.mm's PAGE_INTERACT

#include <dlfcn.h>
#include "modhost.h"	// 2026-11-10: modhost_loaded, for AddonSymbol
extern "C" void *compat_ModAddon(void);

// ---------------------------------------------------------------- the layouts
enum
{
	TC_TOGGLE = 1 << 0,			// a tap latches it, the next lets it go (aim); leaving the screen lets it go too
	TC_WHEN_AIMING = 1 << 1,	// only while this context's toggle is latched (the left-hand shoot button)
	TC_CUSTOM = 1 << 2,			// presses what the player picked for it in the edit mode; hidden until then
	TC_PROMPTS = 1 << 3,		// not a button: where the prompted buttons go (the edit mode moves it like one)
	TC_GROW_RIGHT = 1 << 4,		// TC_PROMPTS: the row grows to the right of it (else to the left)
	TC_ARROWS = 1 << 5,			// only with arrow steering (vehicles and bicycles: the stick gives way to ◀ ▶)
	TC_REPEAT = 1 << 6,			// held, it lets go and presses again (menus step once a press: the brightness arrows)
	TC_SOFTKEY = 1 << 7,		// the phone's left soft key (X): its icon and word follow the open app (game batch 73),
								// hidden while the app shows none
	TC_STANCE = 1 << 8,			// 2026-11-05 (game batch 135): Crouch or Prone ("crouch" / "prone"), no pad button: a tap
								// asks the game (compat_StanceTap), the rim lit while the player is that (compat_Stance)
	// 2026-11-08 (game batch 148, the user's list: buttons that show only when they do something; none of these hide in the edit mode):
	TC_PROMPT_SHOWS = 1 << 9,	// its need / unless don't hide it while the game prompts its control (and for kPromptLinger after)
	TC_WEAPON_FACE = 1 << 10,	// Attack and Reload: icon and word follow what's in the player's hands (see WeaponFace)
	TC_NOT_SANDBOX = 1 << 11,	// no use in the GTA Online sandbox or in GTA VI (which is built on it): Phone, Ability
	TC_NOT_ONLINE = 1 << 12,	// no use in GTA Online, but GTA VI has it: Switch (Jason and Lucia)
	TC_POWER = 1 << 13,			// 2026-11-09: a Super powers action ("toss" / "shockwave"): a tap runs it; shown with the trainer's Buttons on Screen
	TC_MENYOO = 1 << 14,		// 2026-11-10 (a tester): opens and closes Menyoo; only while Menyoo is running (MenyooState), its rim lit while the menu is open
	TC_TRAINER = 1 << 15,		// 2026-11-10 (the user): opens the trainer during play, as the pause menu's Trainer does
	TC_KEY = 1 << 16,			// 2026-11-13 (batch 153): presses a keyboard key for the mods (the edit mode's Keys menu; the same in every layout)
	// 2026-11-13 (game batch 153, a supporter's wishlist): shown with the trainer's own Buttons on Screen switches
	TC_GUARD = 1 << 17,			// a bodyguards' order ("guardfollow", "guardhold", "guardattack"): Bodyguards › Buttons on Screen
	TC_WAYPOINT = 1 << 18,		// to the waypoint: Teleport › Waypoint Button on Screen
	// batch 157 (the user's list: "Interaction menu (sp + mp)", "an inventory wheel (coffee, tablet, phone etc)")
	TC_INTERACT = 1 << 19,		// opens the trainer's Interaction page (game macport_interact.cpp; M, a pad's View held)
	TC_INVENTORY = 1 << 20,		// the inventory wheel: what the player holds (the trainer's In your hands)
};
extern "C" void compat_StanceTap(int which);	// input_state.cpp: 1 Crouch, 2 Prone
extern "C" void compat_TrainerQueueCommand(const char *command);	// cheatmenu.mm: 2026-11-09, what a trainer row would send
extern "C" int compat_Stance(void);				// ... what the game says the player is: 0 standing, 1 crouched, 2 prone
// TCDef.axis: holding the button pushes a stick axis all the way, + to the right / up, - to the left / down. AXIS_PAGE is
// no stick: held, it scrolls the browser's page (+ down, - up) through compat_TouchScrollTake.
enum { AXIS_LX = 1, AXIS_LY, AXIS_RX, AXIS_RY, AXIS_PAGE };

struct TCDef
{
	const char *id;			// key of its saved position and size
	const char *label;
	const char *symbol;		// SF Symbol, or "#" and a glyph: the text drawn big in its place ("#X": the pad's X)
	uint16_t buttons;		// MACPAD_* bits
	uint8_t trigger;		// 1 left, 2 right
	float x, y;				// default centre, points from the safe area's edges: x >= 0 from the left, < 0 from the
							// right; y >= 0 from the top, < 0 from the bottom (a thumb's reach is a distance, not a
							// fraction of the screen)
	float size;				// diameter, points
	uint32_t flags;			// TC_* (2026-11-05: TC_STANCE needed a ninth bit; 2026-11-13: TC_KEY a seventeenth)
	// Screens narrower than 16:9 (iPad): the game keeps its HUD in the corners at the screen height's scale instead of
	// in a 16:9 band, and the pause menu fills the width (measured on the Mac at 1024x768 and 1180x820, see
	// -minimapRect / -phoneRect / -narrow), so the controls placed around the HUD have a position of their own there:
	// tx, ty measured from `at`. AT_SAME (0, the default) keeps x, y.
	uint8_t at;
	float tx, ty;
	int8_t axis;			// AXIS_*, negative for the other direction
	uint32_t need;			// TOUCH_FEATURE_* bits the vehicle (or screen) must have for it to show
	uint32_t unless;		// TOUCH_FEATURE_* bits that hide it (a submarine's own use of the same button)
};
enum
{
	AT_SAME,
	AT_SAFE,		// as x, y
	AT_FRACTION,	// fractions of the screen (the pause menu scales with it)
	AT_MAP_BELOW,	// from the minimap's bottom-left corner
	AT_MAP_RIGHT,	// from the minimap's top-right corner
	AT_PHONE,		// x from the phone's left edge, y as AT_SAFE
	AT_PHONE_TOP,	// x from the phone's left edge, y from its top edge (negative: above it)
};

enum { LOOK_NONE, LOOK_CAMERA, LOOK_POINT };	// look area: right stick from the finger's speed, or its offset (wheels)

struct TCLayout
{
	const char *name;		// shown in the edit mode
	const TCDef *defs;
	int count;
	bool stick;
	int look;
	int promptsPerRow, promptsMax;	// the prompted buttons this context has room for
	float promptsRowStep;			// points from one row to the next (negative: upwards)
	bool promptCaptions;			// their words above them; else (menus: no room above) inside them, packed closer
};

// The right-hand columns (outer A under the thumb, B and C inside it) and rows, from the bottom-right corner.
#define COL_A -58
#define COL_B -146
#define COL_C -226
#define COL_D -304		// 2026-11-05: Crouch and Prone, left of Stealth and Cover (clear of the subtitles below)
#define ROW_1 -58
#define ROW_1B -70		// the inner column's lowest button, a little higher than the corner one
#define ROW_2 -150
#define ROW_3 -228
// The column in the empty strip between the screen's left edge and the minimap (top left, -minimapTopLeft), and the
// row right of the minimap (clear of the help text, which is top centre).
#define LEFT_X 34
#define LEFT_Y(n) (26 + 46 * (n))
#define MAP_ROW_X(n) (205 + 46 * (n))
#define MAP_ROW_Y 30
// While aiming: a second shoot button for the left thumb, above the stick.
#define LEFT_FIRE_X 124
#define LEFT_FIRE_Y 150
// Narrow screens: no room left of the minimap, so that column is a row under it; Pause and Radio stay right of it.
// Things above the stick go just above its area, which is capped at the thumb's reach (kStickZoneMax*).
#define MAP_BELOW_X(n) (20 + 46 * (n))
#define MAP_BELOW_Y 28
#define MAP_RIGHT_X(n) (28 + 46 * (n))
#define MAP_RIGHT_Y 22
#define ABOVE_STICK_Y -334

// 2026-11-08 (the user's list): Phone and Ability do nothing in the GTA Online sandbox; Switch nothing there either, but in GTA VI it's
// Jason and Lucia's. Ability also only where it works (Michael and Trevor on foot, Franklin driving).
#define LEFT_COLUMN \
	{ "phone", "Phone", "iphone", MACPAD_DPAD_UP, 0, LEFT_X, LEFT_Y(0), 40, 0, AT_MAP_BELOW, MAP_BELOW_X(0), MAP_BELOW_Y }, \
	{ "switch", "Switch", "person.2.fill", MACPAD_DPAD_DOWN, 0, LEFT_X, LEFT_Y(1), 40, TC_NOT_ONLINE, AT_MAP_BELOW, MAP_BELOW_X(1), MAP_BELOW_Y }, \
	{ "ability", "Ability", "bolt.fill", MACPAD_LEFT_THUMB | MACPAD_RIGHT_THUMB, 0, LEFT_X, LEFT_Y(2), 40, TC_NOT_SANDBOX, AT_MAP_BELOW, MAP_BELOW_X(2), MAP_BELOW_Y, 0, TOUCH_FEATURE_ABILITY }, \
	{ "view", "Camera", "video.fill", MACPAD_BACK, 0, LEFT_X, LEFT_Y(3), 40, 0, AT_MAP_BELOW, MAP_BELOW_X(3), MAP_BELOW_Y },
#define PAUSE { "pause", "Pause", "pause.fill", MACPAD_START, 0, MAP_ROW_X(0), MAP_ROW_Y, 40, 0, AT_MAP_RIGHT, MAP_RIGHT_X(0), MAP_RIGHT_Y },
// 2026-11-10 (the user: "bring the trainer button ingame too, instead of always needing to go into game menu"): under Pause in every playing layout
#define TRAINER { "trainer", "Trainer", "wand.and.stars", 0, 0, MAP_ROW_X(0), MAP_ROW_Y + 46, 40, TC_TRAINER, AT_MAP_RIGHT, MAP_RIGHT_X(2), MAP_RIGHT_Y },
// 2026-11-10 (a tester: Menyoo's menu was driven with Phone, Switch, Detonate and the right arrow): the menu's own button; the add-on shows its arrows while the menu is open
#define MENYOO { "menyoo", "Menyoo", "list.bullet.rectangle.fill", 0, 0, MAP_ROW_X(0), MAP_ROW_Y + 92, 40, TC_MENYOO, AT_MAP_RIGHT, MAP_RIGHT_X(3), MAP_RIGHT_Y },
// batch 157: the interaction menu and the inventory wheel, a row under Menyoo's place (the iPad's row right of the map)
#define INTERACT { "interact", "Interaction", "hand.wave.fill", 0, 0, MAP_ROW_X(0), MAP_ROW_Y + 138, 40, TC_INTERACT, AT_MAP_RIGHT, MAP_RIGHT_X(7), MAP_RIGHT_Y },
#define INVENTORY { "inventory", "Inventory", "bag.fill", 0, 0, MAP_ROW_X(1), MAP_ROW_Y + 138, 40, TC_INVENTORY, AT_MAP_RIGHT, MAP_RIGHT_X(8), MAP_RIGHT_Y },
// The custom button (top of the free middle by default) and the prompts' row (bottom, left of the right-hand columns)
#define CUSTOM_AT(x, y) { "custom", "Custom", "plus", 0, 0, x, y, 50, TC_CUSTOM },
#define CUSTOM CUSTOM_AT(-300, 170)
// 2026-11-13 (batch 153, a tester: "assign any keyboard key to an on-screen button ... Some mods require specific keys,
// such as F10"): four buttons that press a keyboard key for the mods, left of Custom; shown once the edit mode's Keys
// menu gives them one (TouchKeyVk), and only with an add-on that takes keys (iosSendKey)
#define KEYS \
	{ "key1", "Key 1", "#?", 0, 0, -356, 170, 44, TC_KEY }, \
	{ "key2", "Key 2", "#?", 0, 0, -408, 170, 44, TC_KEY }, \
	{ "key3", "Key 3", "#?", 0, 0, -460, 170, 44, TC_KEY }, \
	{ "key4", "Key 4", "#?", 0, 0, -512, 170, 44, TC_KEY },
#define PROMPTS_AT(x, y) { "prompts", "Prompts", "text.bubble.fill", 0, 0, x, y, 50, TC_PROMPTS },
#define PROMPTS PROMPTS_AT(-292, ROW_1)
#define TC_N(a) ((int)(sizeof(a) / sizeof(a[0])))

static const TCDef kHidden[] = {	// loading, dead (the mission-failed screen's Retry comes as a prompt)
	PROMPTS
};
static const TCDef kOnFoot[] = {
	// Sprint in the corner, as in the GTA phone ports, and Jump beside it; Attack above, Aim beside that
	{ "run", "Sprint", "figure.run", MACPAD_A, 0, COL_A, ROW_1, 74, 0 },	// the game's own: taps sprint, held runs
	{ "fire", "Attack", "scope", 0, 2, COL_A, ROW_2, 66, TC_WEAPON_FACE },	// fists or a melee weapon in hand: Punch (WeaponFace)
	{ "enter", "Enter", "car.fill", MACPAD_Y, 0, COL_A, ROW_3, 52, TC_PROMPT_SHOWS, AT_SAME, 0, 0, 0, TOUCH_FEATURE_VEHICLE_NEAR },	// a vehicle near enough to get into
	{ "jump", "Jump", "arrow.up", MACPAD_X, 0, COL_B, ROW_1B, 58, 0 },
	{ "aim", "Aim", "plus.viewfinder", 0, 1, COL_B, ROW_2, 58, TC_TOGGLE },
	{ "weapons", "Weapons", "circle.grid.cross.fill", MACPAD_LEFT_SHOULDER, 0, COL_B, ROW_3, 50, 0 },
	// B: 2026-11-08 Reload with a gun, Punch with what can't reload (grenades); gone with fists or a melee weapon, where Attack does the same
	{ "melee", "Reload", "arrow.triangle.2.circlepath", MACPAD_B, 0, COL_B, -300, 50, TC_WEAPON_FACE, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_MELEE },
	{ "cover", "Cover", "shield.lefthalf.filled", MACPAD_RIGHT_SHOULDER, 0, COL_C, -100, 50, 0 },
	// L3 is the game's stealth (a tap; held, a crouch: game batch 135). 2026-11-05 (the user's list): it was called Crouch;
	// the real crouch (the peds' crouched walk) and prone (the crawl) have buttons of their own beside it.
	{ "duck", "Stealth", "figure.walk", MACPAD_LEFT_THUMB, 0, COL_C, -176, 48, 0 },
	{ "use", "Use", "hand.point.up.left.fill", MACPAD_DPAD_RIGHT, 0, COL_C, -252, 48, TC_PROMPT_SHOWS, AT_SAME, 0, 0, 0, TOUCH_FEATURE_NEVER },	// only when the game asks for it
	// (an iPad's subtitles reach higher: a row up there)
	{ "crouch", "Crouch", "figure.hunting", 0, 0, COL_D, -176, 48, TC_STANCE, AT_SAFE, COL_D, -252 },
	{ "prone", "Prone", "figure.core.training", 0, 0, COL_D, -100, 48, TC_STANCE, AT_SAFE, COL_D, -176 },
	{ "fire2", "Shoot", "scope", 0, 2, LEFT_FIRE_X, LEFT_FIRE_Y, 64, TC_WHEN_AIMING, AT_SAFE, LEFT_FIRE_X, ABOVE_STICK_Y },
	// 2026-11-13 (game batch 153, a tester: "when a gun has a flashlight, the game recognizes right arrow button for turning it
	// on, but touch controls dont know about it"): the light's own d-pad right, beside the left-hand Shoot while aiming with one
	{ "flashlight", "Flashlight", "flashlight.on.fill", MACPAD_DPAD_RIGHT, 0, LEFT_FIRE_X + 76, LEFT_FIRE_Y, 48, TC_WHEN_AIMING, AT_SAFE, LEFT_FIRE_X + 76, ABOVE_STICK_Y, 0, TOUCH_FEATURE_FLASHLIGHT },
	// batch 157 (a tester: "adding the R3 button for aiming through scope"): R3 while aiming is the game's accurate aim
	// (INPUT_ACCURATE_AIM, camControlHelper::UpdateAccurateModeControl): the closer aim, a scoped gun's through its scope
	{ "aimzoom", "Zoom", "plus.magnifyingglass", MACPAD_RIGHT_THUMB, 0, LEFT_FIRE_X, LEFT_FIRE_Y + 74, 46, TC_WHEN_AIMING, AT_SAFE, LEFT_FIRE_X + 152, ABOVE_STICK_Y },
	// looking through a sniper scope: two fingers pinch the zoom (game batch 63; buttons pushing the stick walked too)
	// d-pad left, never prompted: detonates sticky bombs, throws a grenade
	// 2026-11-09 (a tester: "add a button to activate these abilities directly without having to go into the trainer menu every time"): off until the trainer's Buttons on Screen
	{ "shockwavefoot", "Shockwave", "dot.radiowaves.left.and.right", 0, 0, COL_D, -252, 48, TC_POWER },
	{ "toss", "Toss", "arrow.up.to.line", 0, 0, COL_A, -300, 48, TC_POWER },
	{ "detonate", "Detonate", "burst.fill", MACPAD_DPAD_LEFT, 0, MAP_ROW_X(1), MAP_ROW_Y, 40, TC_PROMPT_SHOWS, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y, 0, TOUCH_FEATURE_STICKY },	// sticky bombs out
	// 2026-11-13 (game batch 153, a supporter's wishlist: "touch command wheel Follow/Hold/Attack", "one-tap waypoint teleport"): off until the trainer's switches
	// (the orders a row under the waypoint, right of Menyoo's place: the top row further right is the help text's)
	{ "guardfollow", "Follow", "figure.walk.motion", 0, 0, MAP_ROW_X(1), MAP_ROW_Y + 92, 40, TC_GUARD, AT_MAP_RIGHT, MAP_RIGHT_X(4), MAP_RIGHT_Y },
	{ "guardhold", "Hold", "hand.raised.fill", 0, 0, MAP_ROW_X(2), MAP_ROW_Y + 92, 40, TC_GUARD, AT_MAP_RIGHT, MAP_RIGHT_X(5), MAP_RIGHT_Y },
	{ "guardattack", "Attack", "target", 0, 0, MAP_ROW_X(3), MAP_ROW_Y + 92, 40, TC_GUARD, AT_MAP_RIGHT, MAP_RIGHT_X(6), MAP_RIGHT_Y },
	{ "waypoint", "Waypoint", "mappin.and.ellipse", 0, 0, MAP_ROW_X(1), MAP_ROW_Y + 46, 40, TC_WAYPOINT, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y + 46 },
	LEFT_COLUMN
	PAUSE
	TRAINER
	MENYOO
	INTERACT
	INVENTORY
	CUSTOM
	KEYS
	PROMPTS
};
// Arrow steering (the launcher's Vehicle Steering, or the edit bar): ◀ ▶ where the stick was, pushing the left stick's X
// all the way; the stick is off in that context
#define STEER_ARROWS \
	{ "steerleft", "", "arrowtriangle.left.fill", 0, 0, 62, -86, 92, TC_ARROWS, AT_SAME, 0, 0, -AXIS_LX }, \
	{ "steerright", "", "arrowtriangle.right.fill", 0, 0, 174, -86, 92, TC_ARROWS, AT_SAME, 0, 0, AXIS_LX },
// B in any vehicle: the cinematic camera (missions prompt it as "toggle focus on the target", free roam never does).
// Under the radio: the row right of the minimap ends where the help text starts.
#define CINEMATIC { "cinematic", "Cinematic", "film.fill", MACPAD_B, 0, MAP_ROW_X(1), MAP_ROW_Y + 46, 40, 0, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y + 46 },
static const TCDef kVehicle[] = {
	{ "gas", "Gas", "arrowtriangle.up.fill", 0, 2, COL_A, ROW_1, 76, 0 },
	{ "brake", "Brake", "arrowtriangle.down.fill", 0, 1, COL_B, ROW_1B, 62, 0 },
	{ "handbrake", "Handbrake", "exclamationmark.octagon.fill", MACPAD_RIGHT_SHOULDER, 0, COL_A, ROW_2, 58, 0 },
	{ "horn", "Horn", "speaker.wave.3.fill", MACPAD_LEFT_THUMB, 0, COL_B, ROW_2, 50, 0 },
	{ "exit", "Exit", "door.left.hand.open", MACPAD_Y, 0, COL_A, ROW_3, 52, 0 },
	{ "aim", "Aim", "scope", MACPAD_LEFT_SHOULDER, 0, COL_B, ROW_3, 50, TC_TOGGLE },	// drive-by
	{ "lights", "Lights", "headlight.high.beam.fill", MACPAD_DPAD_RIGHT, 0, COL_C, -176, 44, 0 },	// held: detach a tow
	{ "shockwave", "Shockwave", "dot.radiowaves.left.and.right", 0, 0, COL_D, -176, 48, TC_POWER },	// 2026-11-09
	{ "toss", "Toss", "arrow.up.to.line", 0, 0, COL_D, -252, 48, TC_POWER },
	{ "fire2", "Shoot", "scope", MACPAD_RIGHT_SHOULDER, 0, LEFT_FIRE_X, LEFT_FIRE_Y, 64, TC_WHEN_AIMING, AT_SAFE, LEFT_FIRE_X, ABOVE_STICK_Y },
	{ "radio", "Radio", "radio.fill", MACPAD_DPAD_LEFT, 0, MAP_ROW_X(1), MAP_ROW_Y, 40, 0, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y },
	{ "waypoint", "Waypoint", "mappin.and.ellipse", 0, 0, MAP_ROW_X(1), MAP_ROW_Y + 92, 40, TC_WAYPOINT, AT_MAP_RIGHT, MAP_RIGHT_X(2), MAP_RIGHT_Y + 46 },	// 2026-11-13: under Cinematic
	// a tow truck's arm, a forklift's forks, the docks' container handler, a digger: the left stick's Y moves them
	{ "armup", "Raise", "arrow.up.to.line", 0, 0, COL_C, -252, 46, 0, AT_SAME, 0, 0, AXIS_LY, TOUCH_FEATURE_ARM },
	{ "armdown", "Lower", "arrow.down.to.line", 0, 0, COL_C, -100, 46, 0, AT_SAME, 0, 0, -AXIS_LY, TOUCH_FEATURE_ARM },
	// a submarine: X ascends, A dives
	{ "ascend", "Ascend", "arrow.up.circle.fill", MACPAD_X, 0, 100, 200, 54, 0, AT_SAFE, 100, ABOVE_STICK_Y, 0, TOUCH_FEATURE_SUB },
	{ "descend", "Dive", "arrow.down.circle.fill", MACPAD_A, 0, 180, 200, 54, 0, AT_SAFE, 180, ABOVE_STICK_Y, 0, TOUCH_FEATURE_SUB },
	// X: held, the weapon wheel (drive-by weapons, or an armed vehicle's), the finger sliding to a slot; tapped, an armed
	// vehicle's next weapon. A: duck (2026-10-18). Where an arm's Raise / Lower are, and on a submarine (Ascend X,
	// Dive A), they give way.
	{ "weapons", "Weapons", "circle.grid.cross.fill", MACPAD_X, 0, COL_C, -252, 46, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_ARM | TOUCH_FEATURE_SUB },
	{ "duck", "Duck", "figure.seated.seatbelt", MACPAD_A, 0, COL_C, -100, 46, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_ARM | TOUCH_FEATURE_SUB },
	CINEMATIC
	STEER_ARROWS
	LEFT_COLUMN
	PAUSE
	TRAINER
	MENYOO
	INTERACT
	CUSTOM
	KEYS
	PROMPTS
};
static const TCDef kAircraft[] = {
	{ "up", "Throttle", "arrowtriangle.up.fill", 0, 2, COL_A, ROW_1, 72, 0 },
	{ "down", "Down", "arrowtriangle.down.fill", 0, 1, COL_B, ROW_1B, 60, 0 },
	{ "fire", "Fire", "scope", MACPAD_A, 0, COL_B, ROW_2, 52, 0 },
	{ "exit", "Exit", "door.left.hand.open", MACPAD_Y, 0, COL_A, ROW_3, 52, 0 },
	{ "gear", "Gear", "gearshape.fill", MACPAD_LEFT_THUMB, 0, COL_B, ROW_3, 46, 0 },
	// d-pad right: the Cargobob's hook, bomb bay, countermeasures, vertical flight
	{ "special", "Hook / Bay", "link", MACPAD_DPAD_RIGHT, 0, COL_C, -176, 44, 0 },
	// the stick is pitch and roll: yaw is a pair on the left, above it
	{ "yawleft", "Yaw L", "arrow.counterclockwise", MACPAD_LEFT_SHOULDER, 0, 100, 200, 54, 0, AT_SAFE, 100, ABOVE_STICK_Y },
	{ "yawright", "Yaw R", "arrow.clockwise", MACPAD_RIGHT_SHOULDER, 0, 180, 200, 54, 0, AT_SAFE, 180, ABOVE_STICK_Y },
	// X tapped: the next of an armed aircraft's weapons (2026-11-02, the user: "can't change missiles or machine guns in
	// warplane/helicopter": the game cycles them on INPUT_VEH_SELECT_NEXT_WEAPON, the pad's X, in every vehicle; d-pad
	// left, its INPUT_VEH_FLY_SELECT_NEXT_WEAPON, is read by nothing)
	{ "weapon", "Weapon", "arrow.triangle.2.circlepath", MACPAD_X, 0, COL_C, -100, 46, 0 },
	// d-pad left: the radio
	{ "radio", "Radio", "radio.fill", MACPAD_DPAD_LEFT, 0, MAP_ROW_X(1), MAP_ROW_Y, 40, 0, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y },
	CINEMATIC
	LEFT_COLUMN
	PAUSE
	TRAINER
	MENYOO
	CUSTOM
	KEYS
	PROMPTS
};
static const TCDef kBicycle[] = {
	{ "pedal", "Pedal", "bicycle", MACPAD_A, 0, COL_A, ROW_1, 72, 0 },
	{ "brake", "Brake", "arrowtriangle.down.fill", 0, 1, COL_B, ROW_1B, 60, 0 },
	{ "exit", "Exit", "door.left.hand.open", MACPAD_Y, 0, COL_A, ROW_3, 52, 0 },
	CINEMATIC
	STEER_ARROWS
	LEFT_COLUMN
	PAUSE
	TRAINER
	MENYOO
	CUSTOM
	KEYS
	PROMPTS
};
// The phone is drawn bottom right, so its controls sit left of it; the stick and the camera still work. On a narrow
// screen the phone is relatively bigger and taller: the same arrangement from its left edge, low enough for the thumb.
// Driving or flying with the phone up (2026-10-20), the pedals stay, above the phone: where the vehicle's Exit and Aim
// are, since the phone covers their corner. Not on a bicycle: its pedal is A, the phone's Select.
#define PHONE_PEDAL(id, label, trigger, x, y, size, tx, ty, need) \
	{ id, label, trigger == 2 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill", 0, trigger, x, y, size, 0, AT_PHONE_TOP, tx, ty, 0, need },
static const TCDef kPhone[] = {
	PHONE_PEDAL("gas", "Gas", 2, COL_A, -228, 72, 150, -60, TOUCH_FEATURE_DRIVING)
	PHONE_PEDAL("brake", "Brake", 1, COL_B, -222, 60, 60, -52, TOUCH_FEATURE_DRIVING)
	PHONE_PEDAL("throttle", "Throttle", 2, COL_A, -228, 72, 150, -60, TOUCH_FEATURE_FLYING)
	PHONE_PEDAL("flydown", "Down", 1, COL_B, -222, 60, 60, -52, TOUCH_FEATURE_FLYING)	// not "down": the d-pad's id
	// arrow steering stays while driving with the phone up (2026-10-22: it had turned back into the stick)
	{ "steerleft", "", "arrowtriangle.left.fill", 0, 0, 62, -86, 92, TC_ARROWS, AT_SAME, 0, 0, -AXIS_LX, TOUCH_FEATURE_DRIVING },
	{ "steerright", "", "arrowtriangle.right.fill", 0, 0, 174, -86, 92, TC_ARROWS, AT_SAME, 0, 0, AXIS_LX, TOUCH_FEATURE_DRIVING },
	{ "up", "", "chevron.up", MACPAD_DPAD_UP, 0, -320, 203, 50, 0, AT_PHONE, -155, -182 },
	{ "down", "", "chevron.down", MACPAD_DPAD_DOWN, 0, -320, 307, 50, 0, AT_PHONE, -155, -78 },
	{ "left", "", "chevron.left", MACPAD_DPAD_LEFT, 0, -372, 255, 50, 0, AT_PHONE, -207, -130 },
	{ "right", "", "chevron.right", MACPAD_DPAD_RIGHT, 0, -268, 255, 50, 0, AT_PHONE, -103, -130 },
	{ "select", "Select", "checkmark", MACPAD_A, 0, -204, 300, 58, 0, AT_PHONE, -42, -85 },
	{ "back", "Back", "xmark", MACPAD_B, 0, -204, 214, 48, 0, AT_PHONE, -42, -170 },
	// X: INPUT_CELLPHONE_EXTRA_OPTION, the phone's left soft key. Since game batch 73 it looks like Select and Back: an icon
	// and the key's word as the open app sets it (SET_SOFT_KEYS: Next, Call, Enter No., Delete, the email's reply), the X
	// badge on its rim; hidden while the app has no left key. "Option" until the game says.
	{ "extra", "Option", "ellipsis", MACPAD_X, 0, -208, 132, 52, TC_SOFTKEY, AT_PHONE, -42, -255 },	// clear of Brake when driving
	PAUSE
	CUSTOM_AT(-420, 120)	// clear of the edit bar's top place
	PROMPTS_AT(-440, ROW_1)
};
// The pause menu fills the 16:9 band in the middle (on the iPhone 13 Pro its content is x 186..658 points), so these sit
// in the strips either side of it: the d-pad on the left, Select/Back on the right, the tab buttons level with the tabs.
// The rest of the screen is the mouse. Prompted buttons go in a row between the left tab button and the d-pad, their
// words inside them (46 points, three fit in the strip).
// On a narrow screen the menu fills the width (strips of 5% at 4:3) and its content ends at 82% of the height, above
// the button prompts at the bottom right: the d-pad is an inverted T in the bottom-left corner, Select/Back a row in
// the bottom-right one, the tab buttons over the menu's own tab arrows, the prompted buttons left of Select/Back.
#define MENU_BUTTONS \
	{ "up", "", "chevron.up", MACPAD_DPAD_UP, 0, 72, 168, 46, 0, AT_SAFE, 92, -102 }, \
	{ "down", "", "chevron.down", MACPAD_DPAD_DOWN, 0, 72, 262, 46, 0, AT_SAFE, 92, -50 }, \
	{ "left", "", "chevron.left", MACPAD_DPAD_LEFT, 0, 25, 215, 46, 0, AT_SAFE, 40, -50 }, \
	{ "right", "", "chevron.right", MACPAD_DPAD_RIGHT, 0, 119, 215, 46, 0, AT_SAFE, 144, -50 }, \
	{ "tableft", "Tab", "chevron.left.2", MACPAD_LEFT_SHOULDER, 0, 72, 74, 46, 0, AT_FRACTION, 0.025f, 0.185f }, \
	{ "tabright", "Tab", "chevron.right.2", MACPAD_RIGHT_SHOULDER, 0, -38, 74, 46, 0, AT_FRACTION, 0.975f, 0.185f }, \
	{ "select", "Select", "checkmark", MACPAD_A, 0, -38, 155, 48, 0, AT_SAFE, -40, -95 }, \
	{ "back", "Back", "xmark", MACPAD_B, 0, -38, 229, 48, 0, AT_SAFE, -96, -95 }, \
	{ "prompts", "Prompts", "text.bubble.fill", 0, 0, 23, 121, 46, TC_PROMPTS | TC_GROW_RIGHT, AT_SAFE, -264, -95 }, \
	CUSTOM_AT(-38, -40)
static const TCDef kMenu[] = {
	MENU_BUTTONS
};
// Settings > Graphics and Advanced Graphics (batch 52): the PC menu's Benchmark (Y) and Apply Changes (X) as well
static const TCDef kMenuGraphics[] = {
	MENU_BUTTONS
	{ "benchmark", "Benchmark", "speedometer", MACPAD_Y, 0, -38, 303, 48, 0, AT_SAFE, -208, -95 },
	{ "apply", "Apply", "checkmark.circle.fill", MACPAD_X, 0, -98, 266, 48, 0, AT_SAFE, -152, -95 },
};
static const TCDef kCutscene[] = {
	{ "skip", "Skip", "forward.end.fill", MACPAD_A, 0, COL_A, ROW_1, 60, 0 },
	PAUSE
	CUSTOM
	PROMPTS
};
// In a vehicle, not driving. A taxi's fare menu: A chooses, B goes back, the stick picks the destination; the trip's
// other choices (skip, hurry) come as prompts. Passengers aim with LT and shoot with RT.
static const TCDef kPassenger[] = {
	{ "select", "Select", "checkmark", MACPAD_A, 0, COL_A, ROW_1, 66, 0 },
	{ "back", "Back", "xmark", MACPAD_B, 0, COL_B, ROW_1B, 56, 0 },
	{ "aim", "Aim", "plus.viewfinder", 0, 1, COL_A, ROW_2, 58, TC_TOGGLE },
	{ "fire", "Shoot", "scope", 0, 2, COL_B, ROW_2, 58, TC_WHEN_AIMING },
	{ "exit", "Exit", "door.left.hand.open", MACPAD_Y, 0, COL_A, ROW_3, 52, 0 },
	{ "weapons", "Weapons", "circle.grid.cross.fill", MACPAD_X, 0, COL_B, ROW_3, 50, 0 },	// held: the weapon wheel
	{ "fire2", "Shoot", "scope", 0, 2, LEFT_FIRE_X, LEFT_FIRE_Y, 64, TC_WHEN_AIMING, AT_SAFE, LEFT_FIRE_X, ABOVE_STICK_Y },
	{ "radio", "Radio", "radio.fill", MACPAD_DPAD_LEFT, 0, MAP_ROW_X(1), MAP_ROW_Y, 40, 0, AT_MAP_RIGHT, MAP_RIGHT_X(1), MAP_RIGHT_Y },
	LEFT_COLUMN
	PAUSE
	TRAINER
	MENYOO
	CUSTOM
	KEYS
	PROMPTS
};
// The weapon wheel (2026-10-18): ◀ ▶ cycle the weapons in the highlighted slot (d-pad left / right), for the other
// thumb while one holds the wheel open and picks the slot
static const TCDef kWheel[] = {
	{ "slotprev", "Previous", "chevron.left", MACPAD_DPAD_LEFT, 0, 62, -86, 76, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_WEAPON_WHEEL },
	{ "slotnext", "Next", "chevron.right", MACPAD_DPAD_RIGHT, 0, 160, -86, 76, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_WEAPON_WHEEL },
	// A script's own wheels (game batch 132, the GTA VI-Inspired HUD's). One thumb holds the wheel's button, so these are under the
	// other. Its weapon wheel (Weapons is on the right): ◀ ▶ the weapons of a slot; Tab, Use, Back and More the Items tab (RB, A, B,
	// the right stick's click). Its character cards (Switch is on the left): ◀ ▶ along the row, as the holding finger's slide does.
	{ "wheelprev", "", "chevron.left", MACPAD_DPAD_LEFT, 0, 58, -70, 66, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheelnext", "", "chevron.right", MACPAD_DPAD_RIGHT, 0, 140, -70, 66, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheelback", "Back", "xmark", MACPAD_B, 0, 222, -70, 54, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheeltab", "Tab", "square.grid.2x2.fill", MACPAD_RIGHT_SHOULDER, 0, 58, -142, 56, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheeluse", "Use", "checkmark", MACPAD_A, 0, 140, -142, 56, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheelmore", "More", "ellipsis", MACPAD_RIGHT_THUMB, 0, 222, -142, 48, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	// the two quick items in the corner (LT and RT on a pad; the mod's FoodButton reads Aim and Attack)
	{ "wheellt", "Item", "pills.fill", 0, 1, 58, -212, 52, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "wheelrt", "Item", "cross.vial.fill", 0, 2, 140, -212, 52, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_WHEEL, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "cardprev", "", "chevron.left", MACPAD_DPAD_LEFT, 0, COL_B, ROW_2, 72, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_CARDS },
	{ "cardnext", "", "chevron.right", MACPAD_DPAD_RIGHT, 0, COL_A, ROW_2, 72, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_SCRIPT_CARDS },
};
// A script's own menu with the player's controls off (LS Customs, shops): a d-pad where the stick would be, Select and
// Back under the right thumb, the rest as prompts; dragging elsewhere turns the camera (shops rotate the view with it).
static const TCDef kScriptMenu[] = {
	// 2026-11-13 (game batch 153): the player's golf game is played with the left stick (stickOn): the arrows give way to it
	// (a d-pad the game prompts then comes in the prompts' row)
	{ "up", "", "chevron.up", MACPAD_DPAD_UP, 0, 95, -150, 48, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_LEFT_STICK },
	{ "down", "", "chevron.down", MACPAD_DPAD_DOWN, 0, 95, -54, 48, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_LEFT_STICK },
	{ "left", "", "chevron.left", MACPAD_DPAD_LEFT, 0, 47, -102, 48, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_LEFT_STICK },
	{ "right", "", "chevron.right", MACPAD_DPAD_RIGHT, 0, 143, -102, 48, 0, AT_SAME, 0, 0, 0, 0, TOUCH_FEATURE_LEFT_STICK },
	{ "select", "Select", "checkmark", MACPAD_A, 0, COL_A, ROW_1, 64, 0 },
	{ "back", "Back", "xmark", MACPAD_B, 0, COL_B, ROW_1B, 56, 0 },
	PAUSE
	CUSTOM
	PROMPTS
};
// The brightness screen (game batch 71): the Rockstar logo and its bar in the middle, the text above, the game's own
// buttons at the bottom right. Darker / Brighter push the left stick (the screen's "Adjust"; the game steps once a push,
// so held they push again, TC_REPEAT); Back only where the screen has it (from the pause menu: back to the old value).
// Touches elsewhere are the mouse (the movie's own arrows can be clicked).
static const TCDef kCalibration[] = {
	{ "darker", "Darker", "sun.min.fill", 0, 0, 70, -78, 72, TC_REPEAT, AT_SAME, 0, 0, -AXIS_LX },
	{ "brighter", "Brighter", "sun.max.fill", 0, 0, 170, -78, 72, TC_REPEAT, AT_SAME, 0, 0, AXIS_LX },
	{ "accept", "Accept", "checkmark", MACPAD_A, 0, COL_A, ROW_1, 72, 0 },
	{ "back", "Back", "xmark", MACPAD_B, 0, COL_B, ROW_1B, 56, 0, AT_SAME, 0, 0, 0, TOUCH_FEATURE_CAN_CANCEL },
};
// The in-game internet (game batch 71: the web_browser movie, from the phone or a laptop). The page is under the finger:
// a tap clicks where it lands (the browser's pointer jumps there), a drag moves the page with it and a flick runs on.
// The page fills the 16:9 band, so the buttons sit at its edges, low, where sites tend to have margins: Back (B: the page
// before; on the first page twice closes the browser) and Close (Y) on the left, Up / Down (held: the page scrolls) on
// the right.
static const TCDef kBrowser[] = {
	{ "back", "Back", "chevron.backward", MACPAD_B, 0, 30, -50, 50, 0 },
	{ "close", "Close", "xmark", MACPAD_Y, 0, 30, -122, 44, 0 },
	{ "pageup", "Up", "chevron.up", 0, 0, -30, -122, 46, 0, AT_SAME, 0, 0, -AXIS_PAGE },
	{ "pagedown", "Down", "chevron.down", 0, 0, -30, -50, 46, 0, AT_SAME, 0, 0, AXIS_PAGE },
	CUSTOM_AT(-30, 110)
};

static const TCLayout kLayouts[TOUCH_CONTEXT_COUNT] = {	// in TOUCH_CONTEXT_* order
	{ "", kHidden, TC_N(kHidden), false, LOOK_NONE, 3, 6, -76, true },
	{ "On foot", kOnFoot, TC_N(kOnFoot), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "Vehicle", kVehicle, TC_N(kVehicle), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "Aircraft", kAircraft, TC_N(kAircraft), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "Bicycle", kBicycle, TC_N(kBicycle), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "Phone", kPhone, TC_N(kPhone), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "", kWheel, TC_N(kWheel), false, LOOK_POINT, 0, 0, 0, false },
	{ "Menu", kMenu, TC_N(kMenu), false, LOOK_NONE, 3, 3, 0, false },
	{ "Cutscene", kCutscene, TC_N(kCutscene), false, LOOK_NONE, 3, 6, -76, true },
	{ "Graphics menu", kMenuGraphics, TC_N(kMenuGraphics), false, LOOK_NONE, 3, 3, 0, false },
	{ "Passenger / taxi", kPassenger, TC_N(kPassenger), true, LOOK_CAMERA, 3, 6, -76, true },
	{ "Script menu / shop", kScriptMenu, TC_N(kScriptMenu), false, LOOK_CAMERA, 3, 6, -76, true },
	{ "Brightness screen", kCalibration, TC_N(kCalibration), false, LOOK_NONE, 0, 0, 0, false },	// no prompts: all its buttons are here
	{ "Web browser", kBrowser, TC_N(kBrowser), false, LOOK_NONE, 0, 0, 0, false },	// the page takes the other touches
};
static const int kEditable[] = { TOUCH_CONTEXT_ON_FOOT, TOUCH_CONTEXT_VEHICLE, TOUCH_CONTEXT_AIRCRAFT,
								 TOUCH_CONTEXT_BICYCLE, TOUCH_CONTEXT_PASSENGER, TOUCH_CONTEXT_PHONE, TOUCH_CONTEXT_SCRIPT_MENU,
								 TOUCH_CONTEXT_CUTSCENE, TOUCH_CONTEXT_MENU, TOUCH_CONTEXT_MENU_GRAPHICS, TOUCH_CONTEXT_BROWSER,
								 TOUCH_CONTEXT_CALIBRATION };
static bool IsMenu(int context) { return context == TOUCH_CONTEXT_MENU || context == TOUCH_CONTEXT_MENU_GRAPHICS; }
// Steering with ◀ ▶ instead of the stick, in a car, on a motorbike or a bicycle (the launcher's Vehicle Steering)
static bool Steers(int context) { return context == TOUCH_CONTEXT_VEHICLE || context == TOUCH_CONTEXT_BICYCLE; }
static bool ArrowSteering() { return [NSUserDefaults.standardUserDefaults integerForKey:@"vehicleSteering"] == 1; }
// 2026-11-09 (the user's list: "gyroscope support while driving (toggle on/off)"): the launcher's Gyroscope Steering. The device
// turned like a steering wheel moves the left stick's X in cars, on motorbikes, bicycles and boats; a thumb on the stick or on
// ◀ ▶ takes over while it steers. From the gravity Core Motion fuses from the gyroscope and the accelerometer, so level is always
// the centre and there's nothing to calibrate.
static bool GyroSteering() { return [NSUserDefaults.standardUserDefaults boolForKey:@"gyroSteering"]; }
static const float kGyroCentreDegrees = 1.5f;	// still centred, so a steady hand drives straight
static const float kGyroFullDegrees = 30;		// full lock
static const float kGameStickDeadZone = 0.25f;	// ioValue::DEFAULT_DEAD_ZONE_VALUE: the game reads less of a stick as nothing
static std::atomic<float> s_gyroLX{0};			// the left stick's X the tilt asks for; 0 while it isn't steering
static CMMotionManager *s_motion;				// main thread
// Degrees turned clockwise from level, from gravity in the device's axes (Core Motion's: +x its right edge, +y its top edge,
// held upright), for the way the screen is turned
static float GyroWheelDegrees(double gx, double gy, UIInterfaceOrientation orientation)
{
	double a;
	switch (orientation)
	{
	case UIInterfaceOrientationLandscapeRight: a = atan2(-gy, -gx); break;	// its top edge points left, its right edge up
	case UIInterfaceOrientationLandscapeLeft: a = atan2(gy, gx); break;		// its top edge points right, its right edge down
	case UIInterfaceOrientationPortraitUpsideDown: a = atan2(-gx, gy); break;
	default: a = atan2(gx, -gy); break;
	}
	return (float)(a * 180 / M_PI);
}
// The left stick's X for that gravity. Lying nearly flat the direction means nothing, so it fades out there. What the game's dead
// zone takes off is added back: the first degree past the centre already steers.
static float GyroStick(double gx, double gy, UIInterfaceOrientation orientation)
{
	const float upright = (float)((hypot(gx, gy) - 0.10) / 0.15);
	if (upright <= 0) return 0;
	const float degrees = GyroWheelDegrees(gx, gy, orientation), turned = fabsf(degrees);
	if (turned <= kGyroCentreDegrees) return 0;
	const float x = MIN(1.0f, (turned - kGyroCentreDegrees) / (kGyroFullDegrees - kGyroCentreDegrees)) * MIN(1.0f, upright);
	return copysignf(kGameStickDeadZone + (1 - kGameStickDeadZone) * x, degrees);
}
// 2026-11-07 (the user's list: "static joystick toggle - the movement joystick on foot/steer, so then if its toggled off (not
// static, hide the joystick circle when not moving/using it)"): the launcher's Static Joystick. On: the stick stays where its
// ring is (always shown), a finger anywhere in its zone deflects it from there. Off (the default): it floats, centred where the
// finger lands, and nothing shows while no finger is on it.
static bool StaticStick() { return [NSUserDefaults.standardUserDefaults boolForKey:@"staticJoystick"]; }
// batch 157 (a tester: "an option to toggle sprinting with a single tap, or automatically sprint when pushing the movement
// joystick forward"): the launcher's Sprint, 0 held as before (the game's own: held runs, taps sprint faster), 1 a tap on
// Sprint latches it (as Aim does) until the next tap or a vehicle, 2 the stick pushed to its rim sprints (not while aiming)
static int SprintMode() { return (int)[NSUserDefaults.standardUserDefaults integerForKey:@"touchSprintMode"]; }

// batch 157 (a tester: "Touch button for the radio - it will have the radio stations logo instead of just the default radio
// icon"): the station the game plays (compat_TouchSetRadioStation, "" the radio off) and its logo from the app's atlas,
// ios/launcher/radio-logos.png (tools/make_radio_logos.swift: the game's own, 96-pixel cells, 6 a row, in this order)
static NSString *s_radioStation = @"";
static const char *const kRadioLogos[] = {
	"RADIO_01_CLASS_ROCK", "RADIO_02_POP", "RADIO_03_HIPHOP_NEW", "RADIO_04_PUNK", "RADIO_05_TALK_01", "RADIO_06_COUNTRY",
	"RADIO_07_DANCE_01", "RADIO_08_MEXICAN", "RADIO_09_HIPHOP_OLD", "RADIO_11_TALK_02", "RADIO_12_REGGAE", "RADIO_13_JAZZ",
	"RADIO_14_DANCE_02", "RADIO_15_MOTOWN", "RADIO_16_SILVERLAKE", "RADIO_17_FUNK", "RADIO_18_90S_ROCK", "RADIO_19_USER",
	"RADIO_20_THELAB", "RADIO_21_DLC_XM17", "RADIO_22_DLC_BATTLE_MIX1_RADIO", "RADIO_23_DLC_XM19_RADIO", "RADIO_27_DLC_PRHEI4",
	"RADIO_34_DLC_HEI4_KULT", "RADIO_35_DLC_HEI4_MLR", "RADIO_36_AUDIOPLAYER", "RADIO_37_MOTOMAMI",
};
static UIImage *RadioLogo(NSString *station)
{
	if (!station.length) return nil;
	static NSMutableDictionary<NSString *, UIImage *> *s_cut;
	static UIImage *s_atlas;
	if (!s_cut)
	{
		s_cut = [NSMutableDictionary dictionary];
		s_atlas = [UIImage imageWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"radio-logos" ofType:@"png"]];
	}
	if (UIImage *done = s_cut[station]) return done;
	int at = -1;
	for (int i = 0; i < (int)(sizeof(kRadioLogos) / sizeof(kRadioLogos[0])); i++)
		if (!strcasecmp(station.UTF8String, kRadioLogos[i])) at = i;
	CGImageRef atlas = s_atlas.CGImage;
	if (at < 0 || !atlas) return nil;	// a station from a mod: the radio's own icon
	const size_t cell = CGImageGetWidth(atlas) / 6;
	CGImageRef piece = CGImageCreateWithImageInRect(atlas, CGRectMake((at % 6) * cell, (at / 6) * cell, cell, cell));
	if (!piece) return nil;
	UIImage *logo = [UIImage imageWithCGImage:piece scale:2 orientation:UIImageOrientationUp];
	CGImageRelease(piece);
	s_cut[station] = logo;
	return logo;
}
// 2026-11-10 (a tester: "an option to remove the tags from touch controls (names and controller key)"): the launcher's HUD & Controls
static bool HideTags() { return [NSUserDefaults.standardUserDefaults boolForKey:@"touchHideTags"]; }
// 2026-11-10 (the user: "hide certain touch controls in the edit touch layout (e.g. crouch, prone, menyoo, trainer) that are not really mandatory"):
// what Edit controls can take off the screen, by name, so one that's in several layouts goes from all of them. A hidden control the game
// asks for still comes up as a prompted button (updatePrompts looks only at the buttons on screen).
static const char *const kOptionalControls[] = { "Crouch", "Prone", "Stealth", "Cover", "Ability", "Camera", "Trainer", "Menyoo", "Horn", "Lights", "Radio", "Cinematic", "Duck", "Gear", "Shockwave", "Toss",
	"Interaction", "Inventory" };	// batch 157
static bool CanHide(const TCDef *def)
{
	for (const char *name : kOptionalControls) if (!strcmp(def->label, name)) return true;
	return false;
}
static NSString *HideKey(const char *name) { return [NSString stringWithFormat:@"touchhide.%s", name]; }
static bool UserHidden(const TCDef *def) { return CanHide(def) && [NSUserDefaults.standardUserDefaults boolForKey:HideKey(def->label)]; }
static void SetUserHidden(const TCDef *def, bool hide)
{
	if (hide) [NSUserDefaults.standardUserDefaults setBool:YES forKey:HideKey(def->label)];
	else [NSUserDefaults.standardUserDefaults removeObjectForKey:HideKey(def->label)];
}
// 2026-11-10: a name in the ScriptHook add-on. It's opened RTLD_LOCAL (modhost.mm), so RTLD_DEFAULT can't see it and the Menyoo button never
// showed in the app; only its handle finds it. (The touch harness has no add-on: there RTLD_DEFAULT finds its stand-ins.)
static void *AddonSymbol(const char *name)
{
	void *addon = modhost_loaded() ? compat_ModAddon() : NULL;
	return dlsym(addon ? addon : RTLD_DEFAULT, name);
}
// 2026-11-10: the ScriptHook add-on (trainer.m), which loads after this: 0 Menyoo isn't running, 1 it is, 2 its menu is open. Looked up until found.
static int MenyooState()
{
	static int (*state)(void);
	if (!state) state = (int (*)(void))AddonSymbol("iosMenyooState");
	return state ? state() : 0;
}
static void MenyooToggle()
{
	if (void (*toggle)(void) = (void (*)(void))AddonSymbol("iosMenyooToggle")) toggle();
}
// 2026-11-13 (batch 153): the key buttons (TC_KEY). What they can press, as Windows virtual-key codes (what ScriptHook,
// .NET and .asi mods read), kept by name in the defaults (touchkey.<1-4>), and the add-on's iosSendKey that takes them
// (its keyboard handlers and GetAsyncKeyState: the game's own keyboard never sees them, so its prompts stay a pad's)
static const int kTouchKeySlots = 4;
static const char *const kTouchKeyGroups[] = { "Function keys", "Letters", "Numbers", "Numpad", "Other" };
static const struct { const char *name; uint8_t vk; const char *group; } kTouchKeys[] = {
	{ "F1", 0x70, "Function keys" }, { "F2", 0x71, "Function keys" }, { "F3", 0x72, "Function keys" }, { "F4", 0x73, "Function keys" },
	{ "F5", 0x74, "Function keys" }, { "F6", 0x75, "Function keys" }, { "F7", 0x76, "Function keys" }, { "F8", 0x77, "Function keys" },
	{ "F9", 0x78, "Function keys" }, { "F10", 0x79, "Function keys" }, { "F11", 0x7A, "Function keys" }, { "F12", 0x7B, "Function keys" },
	{ "A", 'A', "Letters" }, { "B", 'B', "Letters" }, { "C", 'C', "Letters" }, { "D", 'D', "Letters" }, { "E", 'E', "Letters" },
	{ "F", 'F', "Letters" }, { "G", 'G', "Letters" }, { "H", 'H', "Letters" }, { "I", 'I', "Letters" }, { "J", 'J', "Letters" },
	{ "K", 'K', "Letters" }, { "L", 'L', "Letters" }, { "M", 'M', "Letters" }, { "N", 'N', "Letters" }, { "O", 'O', "Letters" },
	{ "P", 'P', "Letters" }, { "Q", 'Q', "Letters" }, { "R", 'R', "Letters" }, { "S", 'S', "Letters" }, { "T", 'T', "Letters" },
	{ "U", 'U', "Letters" }, { "V", 'V', "Letters" }, { "W", 'W', "Letters" }, { "X", 'X', "Letters" }, { "Y", 'Y', "Letters" },
	{ "Z", 'Z', "Letters" },
	{ "0", '0', "Numbers" }, { "1", '1', "Numbers" }, { "2", '2', "Numbers" }, { "3", '3', "Numbers" }, { "4", '4', "Numbers" },
	{ "5", '5', "Numbers" }, { "6", '6', "Numbers" }, { "7", '7', "Numbers" }, { "8", '8', "Numbers" }, { "9", '9', "Numbers" },
	{ "Num 0", 0x60, "Numpad" }, { "Num 1", 0x61, "Numpad" }, { "Num 2", 0x62, "Numpad" }, { "Num 3", 0x63, "Numpad" },
	{ "Num 4", 0x64, "Numpad" }, { "Num 5", 0x65, "Numpad" }, { "Num 6", 0x66, "Numpad" }, { "Num 7", 0x67, "Numpad" },
	{ "Num 8", 0x68, "Numpad" }, { "Num 9", 0x69, "Numpad" }, { "Num *", 0x6A, "Numpad" }, { "Num +", 0x6B, "Numpad" },
	{ "Num -", 0x6D, "Numpad" }, { "Num .", 0x6E, "Numpad" }, { "Num /", 0x6F, "Numpad" },
	{ "Enter", 0x0D, "Other" }, { "Space", 0x20, "Other" }, { "Esc", 0x1B, "Other" }, { "Tab", 0x09, "Other" },
	{ "Backspace", 0x08, "Other" }, { "Shift", 0x10, "Other" }, { "Ctrl", 0x11, "Other" }, { "Alt", 0x12, "Other" },
	{ "Insert", 0x2D, "Other" }, { "Delete", 0x2E, "Other" }, { "Home", 0x24, "Other" }, { "End", 0x23, "Other" },
	{ "Page Up", 0x21, "Other" }, { "Page Down", 0x22, "Other" }, { "←", 0x25, "Other" }, { "↑", 0x26, "Other" },
	{ "→", 0x27, "Other" }, { "↓", 0x28, "Other" }, { "~", 0xC0, "Other" },
};
static NSString *TouchKeyDefault(int slot) { return [NSString stringWithFormat:@"touchkey.%d", slot]; }
static int TouchKeyIndex(int slot)	// into kTouchKeys, -1 for none
{
	NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:TouchKeyDefault(slot)];
	for (int i = 0; name && i < (int)(sizeof(kTouchKeys) / sizeof(kTouchKeys[0])); i++)
		if ([name isEqualToString:@(kTouchKeys[i].name)]) return i;
	return -1;
}
static int TouchKeyVk(int slot) { const int i = TouchKeyIndex(slot); return i >= 0 ? kTouchKeys[i].vk : 0; }
static const char *TouchKeyName(int slot) { const int i = TouchKeyIndex(slot); return i >= 0 ? kTouchKeys[i].name : NULL; }
static int TouchKeySlot(const TCDef *def) { return def && !strncmp(def->id, "key", 3) ? def->id[3] - '0' : 0; }	// "key2" -> 2
static void (*TouchKeySender())(int, int)	// looked up until found: the add-on loads after this
{
	static void (*send)(int, int);
	if (!send) send = (void (*)(int, int))AddonSymbol("iosSendKey");
	return send;
}
static void SendTouchKey(int vk, bool down)
{
	if (void (*send)(int, int) = TouchKeySender()) send(vk, down ? 1 : 0);
}
static bool PowerButtons() { return [NSUserDefaults.standardUserDefaults boolForKey:@"powerButtons"]; }	// 2026-11-09: the trainer's Super powers page
static bool GuardButtons() { return [NSUserDefaults.standardUserDefaults boolForKey:@"guardButtons"]; }	// 2026-11-13: its Bodyguards page
static bool WaypointButton() { return [NSUserDefaults.standardUserDefaults boolForKey:@"waypointButton"]; }	// 2026-11-13: its Teleport page
// 2026-11-01 (the user's list: "put a finger down (hold) on the screen to look in front (R3 functionality without a touch
// button)"): a finger held still on the look area holds R3, GTA's Look Behind (in vehicles; on foot it's the camera's own
// look behind too). The launcher's Hold to Look Behind: 0 in vehicles (the default: thumbs rest on the look area while
// aiming on foot), 1 everywhere, 2 off.
static const double kHoldLookSeconds = 0.35;
static const CGFloat kHoldLookSlop = 10;
static bool HoldToLookIn(int context, bool aiming)
{
	const NSInteger mode = [NSUserDefaults.standardUserDefaults integerForKey:@"holdToLook"];
	if (mode == 2) return false;
	const bool vehicle = context == TOUCH_CONTEXT_VEHICLE || context == TOUCH_CONTEXT_AIRCRAFT || context == TOUCH_CONTEXT_BICYCLE;
	// 2026-11-08 (the user's list: "R3 functionality via holding a finger works only in vehicle, it doesnt work onfoot"): on foot too,
	// unless aiming (a thumb rests on the look area then, the reason it was left out); the launcher's 1 is still "while aiming as well"
	return vehicle || (context == TOUCH_CONTEXT_ON_FOOT && (mode == 1 || !aiming));
}

// The vertical mode (touchpad_set_portrait): the controls' area, the game's view, the enlarged minimap; empty in landscape
static CGRect s_portraitControls, s_portraitGame, s_portraitMap;
// Its area is about the landscape one's height but half its width, so the controls placed from the left and from the
// right meet in a few places: those get their own (the same x, y rules, in that area). The phone's cluster moves right,
// clear of the stick (walking with the phone up); the prompts row starts at the top and grows right and down.
struct TCPortraitPlace { const char *id; float x, y, size; };	// size 0: its own
static const TCPortraitPlace kPortraitPlaces[] = {
	{ "pause", -30, MAP_ROW_Y }, { "detonate", -30, MAP_ROW_Y + 46 }, { "radio", -30, MAP_ROW_Y + 46 },
	{ "cinematic", -76, MAP_ROW_Y }, { "steerleft", 38, -70, 70 }, { "steerright", 110, -70, 70 }, { "prompts", 96, MAP_ROW_Y },
	// 2026-11-05: Crouch beside Use, clear of the stick; Prone in the gap left of Pause
	{ "crouch", 96, 119, 44 }, { "prone", -90, MAP_ROW_Y, 44 },
	{ "shockwavefoot", 172, 119, 44 },	// 2026-11-09: beside Crouch
};
static float PortraitSize(const TCDef *def)
{
	for (const TCPortraitPlace &pp : kPortraitPlaces)
		if (pp.size > 0 && !strcmp(pp.id, def->id)) return pp.size;
	return def->size;
}
static const float kPortraitPhoneShift = 130;

static const float kStickRadius = 60;			// points
static const CGFloat kSessionButtonSize = 54;	// 2026-11-03: Talk and Chat in a session (game batch 124)
static const float kStickZoneRight = 0.42f;		// the floating stick lives left of this, below the left column
static const float kStickZoneTop = 0.45f;
static const float kStickZoneMaxW = 340;		// ... and within a thumb's reach of the bottom-left corner (an iPad's
static const float kStickZoneMaxH = 300;		// fractions would reach half way up the screen), points
static const float kLookSpeedFull = 450;		// points per second of finger movement for a full look deflection
static const float kLookPointFull = 70;			// points from the touch-down for a full deflection (wheels)
static const CGFloat kCardStep = 44;			// points of a finger's slide from one of a script's cards to the next
static const double kCardPress = 0.09;			// seconds a step holds the d-pad down, and lets it up: two of the game's frames at 24
// 2026-10-27: while aiming on foot a sideways flick on the look area pushes the right stick full over for a moment,
// as a controller's player does to switch to the next target (the game wants it past 0.98 within two frames; finger
// speed alone got there only above kLookSpeedFull): at least kFlickSpeed, kFlickDistance in one direction, once a
// stroke (the finger slows down or lifts before the next)
static const float kFlickSpeed = 180;			// points a second
static const float kFlickDistance = 28;			// points
static const double kFlickSeconds = 0.12;		// how long the stick is held over
static const float kAimLookMax = 0.9f;			// while aiming the finger's speed stays under the switch (the flick does it)
static const float kSpinTurns = 2;				// Auto rotate: turns a second (By the Book's tooth wants more than one)
static const double kPauseSeconds = 0.15;		// how long a tap on the minimap holds Start
static const float kTapSlop = 10;				// points a finger may wander and still be a tap
static const float kSizeSteps[] = { 0.7f, 0.85f, 1.0f, 1.15f, 1.3f, 1.5f };	// edit mode: a tap steps through these
static const float kPromptGap = 14;				// points between prompted buttons in a row
static const double kRepeatDelay = 0.40;		// TC_REPEAT: held this long, it lets go and presses again every
static const double kRepeatPeriod = 0.16;		// ... this (half up, half down: each half spans a frame down to 12.5 FPS)
static const double kClickSeconds = 0.09;		// browser: how long a tap holds the left button (a frame or two)
static const float kPageSpeed = 900;			// browser: stage pixels a second while Up / Down are held (the view is 627)
static const float kFlingTau = 0.35f;			// browser: a flick's speed falls by e in this many seconds
static const float kFlingMax = 6000;			// ... starting at most this fast, stage pixels a second
static const float kStageW = 1280, kStageH = 720;	// the browser movie's stage (web_browser.gfx)

// ---------------------------------------------------------------- the virtual pad (read from game threads)
static os_unfair_lock s_padLock = OS_UNFAIR_LOCK_INIT;
static struct
{
	uint16_t buttons;
	uint8_t lt, rt;
	float lx, ly;			// -1..1, up positive
	float rx, ry;			// look: a speed (camera) or a direction (wheels)
	float axisRX, axisRY;	// a held button pushing the right stick (prompts): wins over the look area
	double lookTime;		// when rx/ry were last set by a finger movement (camera mode decays after it)
	bool lookPoint;
	float lookDX, lookDY;	// camera look: points moved since the game last took them (x right, y up), sensitivity applied
	bool lookDown;			// a finger is on the camera look area
	float zoomLog;			// scope pinch: log of the fingers' distance ratio since the game last took it (game batch 63)
	uint16_t timedButtons;	// held until timedUntil whatever the fingers do (a tap on the minimap)
	double timedUntil;
	uint16_t repeatButtons;	// TC_REPEAT buttons held since repeatSince (0: none), and the stick axis one pushes
	int8_t repeatAxis;
	double repeatSince;
	float scrollPx;			// browser: stage pixels the page was dragged since the game last took them (+: down the page)
	float flingV;			// ... a flick after the finger left, stage pixels a second at scrollTime (decaying)
	int8_t pageDir;			// ... Up (-1) or Down (+1) held
	double scrollTime;		// when the flick and the held button were last added to scrollPx
	float spinTurns;		// Auto rotate: the right stick going round clockwise at full deflection, turns a second (0: off)
	double spinSince;		// ... from up at this time
	bool aimingOnFoot;		// LT held on foot: the look's speed capped at kAimLookMax, flicks switch targets
	float flickDir;			// a flick: the right stick at -1 / +1 until flickUntil
	double flickUntil;
	bool active;			// overlay in use (no real controller)
} s_pad;

static double Now() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

static int16_t AxisValue(float v)
{
	v = v < -1 ? -1 : (v > 1 ? 1 : v);
	return (int16_t)lroundf(v * (v < 0 ? 32768.0f : 32767.0f));
}

// 2026-10-25: the touch controls hidden for a keyboard and mouse (user32_uikit.mm), not for a controller: pad 0 stays
// there, idle, so switching between touch and the keyboard doesn't unplug a pad under the game
static std::atomic<bool> s_hiddenForKeyboard{false};
// 2026-11-03 (game batch 128: where the speedometer goes): the touch controls on screen, no controller and no keyboard
static std::atomic<bool> s_controllerPresent{false};
extern "C" __attribute__((visibility("default"))) int compat_TouchControlsShown(void)
{
	return !s_controllerPresent.load(std::memory_order_relaxed) && !s_hiddenForKeyboard.load(std::memory_order_relaxed);
}
// 2026-11-05: the context on screen has its own arrows (or, on a wheel, a sliding finger): the ScriptHook add-on's pad for mod menus
// keeps away, or there are two sets (the user: "keep the circular ones").
static std::atomic<int> s_shownContextNow{-1};
extern "C" __attribute__((visibility("default"))) int compat_TouchHasArrows(void)
{
	switch (s_shownContextNow.load(std::memory_order_relaxed))
	{
	case TOUCH_CONTEXT_PHONE: case TOUCH_CONTEXT_WHEEL: case TOUCH_CONTEXT_MENU: case TOUCH_CONTEXT_MENU_GRAPHICS: case TOUCH_CONTEXT_SCRIPT_MENU:
		return compat_TouchControlsShown();
	}
	return 0;
}

extern "C" bool touchpad_get(macpad_state *out)
{
	os_unfair_lock_lock(&s_padLock);
	const auto p = s_pad;
	os_unfair_lock_unlock(&s_padLock);
	if (!p.active && s_hiddenForKeyboard.load(std::memory_order_relaxed))
	{
		memset(out, 0, sizeof(*out));
		out->connected = true;
		return true;
	}
	if (!p.active) return false;
	const double now = Now();
	memset(out, 0, sizeof(*out));
	out->connected = true;
	out->buttons = p.buttons | (now < p.timedUntil ? p.timedButtons : 0);
	out->lt = p.lt;
	out->rt = p.rt;
	out->lx = AxisValue(p.lx != 0 ? p.lx : s_gyroLX.load(std::memory_order_relaxed));	// 2026-11-09: a thumb first, else the tilt
	out->ly = AxisValue(p.ly);
	float rx = p.rx, ry = p.ry;
	if (!p.lookPoint && now - p.lookTime > 0.08) rx = ry = 0;	// the finger stopped: so does the camera
	if (p.aimingOnFoot && !p.lookPoint)	// a finger's speed never switches targets on its own (the flick does)
	{
		rx = rx < -kAimLookMax ? -kAimLookMax : (rx > kAimLookMax ? kAimLookMax : rx);
		ry = ry < -kAimLookMax ? -kAimLookMax : (ry > kAimLookMax ? kAimLookMax : ry);
	}
	if (p.axisRX || p.axisRY) { rx = p.axisRX; ry = p.axisRY; }
	if (now < p.flickUntil) { rx = p.flickDir; ry = 0; }
	if (p.spinTurns > 0)	// Auto rotate: where the turning stick is now, clockwise from up
	{
		const double a = 2 * M_PI * p.spinTurns * (now - p.spinSince);
		rx = (float)sin(a);
		ry = (float)cos(a);
	}
	out->rx = AxisValue(rx);
	out->ry = AxisValue(ry);
	// a TC_REPEAT button held past kRepeatDelay: up for the first half of each kRepeatPeriod, down for the second
	const double held = now - p.repeatSince;
	if (p.repeatSince > 0 && held >= kRepeatDelay && fmod(held - kRepeatDelay, kRepeatPeriod) < kRepeatPeriod / 2)
	{
		out->buttons &= ~p.repeatButtons;
		if (p.repeatAxis == AXIS_LX) out->lx = 0;
		if (p.repeatAxis == AXIS_LY) out->ly = 0;
	}
	return true;
}

// The browser's page (game batch 71): the flick and a held Up / Down up to `now` into scrollPx. Lock held.
static void ScrollAdvanceLocked(double now)
{
	const float dt = (float)MAX(0.0, now - s_pad.scrollTime);
	s_pad.scrollTime = now;
	if (s_pad.flingV != 0)
	{
		const float decay = expf(-dt / kFlingTau);
		s_pad.scrollPx += s_pad.flingV * kFlingTau * (1 - decay);
		s_pad.flingV *= decay;
		if (fabsf(s_pad.flingV) < 30) s_pad.flingV = 0;
	}
	s_pad.scrollPx += s_pad.pageDir * kPageSpeed * dt;
}

// The game, once a frame while the browser is on screen (batch 71): stage pixels to move the page by (+: down the page),
// for the movie's SCROLL_WEBPAGE_PIXELS
extern "C" __attribute__((visibility("default"))) bool compat_TouchScrollTake(float *pixels)
{
	os_unfair_lock_lock(&s_padLock);
	ScrollAdvanceLocked(Now());
	*pixels = s_pad.active ? s_pad.scrollPx : 0;
	s_pad.scrollPx = 0;
	os_unfair_lock_unlock(&s_padLock);
	return *pixels != 0;
}

// Where the browser movie's stage is on screen, fractions of it (game batch 71: in a 16:9 band on a wider screen); the
// game sends it when it changes, (0, 0, 1, 1) without the browser. Main thread.
static CGRect s_stageRect = { { 0, 0 }, { 1, 1 } };
extern "C" __attribute__((visibility("default"))) void compat_SetTouchPointerRect(float x, float y, float w, float h)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		s_stageRect = w > 0.01f && h > 0.01f ? CGRectMake(x, y, w, h) : CGRectMake(0, 0, 1, 1);
	});
}

// The camera's control helper (game batch 52) takes the finger's movement once a frame and turns it into an angle,
// rather than reading the right stick: no dead zone, response curve or acceleration in the way.
extern "C" __attribute__((visibility("default"))) bool compat_TouchLookTake(float *dx, float *dy)
{
	os_unfair_lock_lock(&s_padLock);
	const bool active = s_pad.active && (s_pad.lookDown || s_pad.lookDX != 0 || s_pad.lookDY != 0);
	*dx = active ? s_pad.lookDX : 0;
	*dy = active ? s_pad.lookDY : 0;
	s_pad.lookDX = s_pad.lookDY = 0;
	os_unfair_lock_unlock(&s_padLock);
	return active;
}

// The scope's zoom (game batch 63, camControlHelper::UpdateZoomControl): how much the pinch's fingers moved apart since the
// last call, as a factor (1 = no pinch)
extern "C" __attribute__((visibility("default"))) float compat_TouchZoomTake()
{
	os_unfair_lock_lock(&s_padLock);
	const float z = s_pad.active ? expf(s_pad.zoomLog) : 1.0f;
	s_pad.zoomLog = 0;
	os_unfair_lock_unlock(&s_padLock);
	return z;
}

// The launcher's Touch Look Sensitivity (launcher.mm), 1 when unset
static float LookSensitivity()
{
	const float s = [NSUserDefaults.standardUserDefaults floatForKey:@"touchLookSensitivity"];
	return s > 0.05f && s < 10 ? s : 1.0f;
}

// 2026-10-29 (the user's list: "touch control buttons opacity"): how much of the buttons and sticks shows, the
// launcher's Touch Controls Opacity or the edit mode's Opacity; 1 when unset. A pressed button shows fully.
static const float kOpacities[] = { 0.2f, 0.35f, 0.5f, 0.65f, 0.8f, 1.0f };
static float ControlsOpacity()
{
	const float o = [NSUserDefaults.standardUserDefaults floatForKey:@"touchOpacity"];
	return o >= 0.1f && o <= 1.0f ? o : 1.0f;
}

static void PressTimed(uint16_t buttons, double seconds)
{
	const double now = Now();
	os_unfair_lock_lock(&s_padLock);
	if (now >= s_pad.timedUntil) s_pad.timedButtons = 0;
	s_pad.timedButtons |= buttons;
	s_pad.timedUntil = MAX(s_pad.timedUntil, now + seconds);
	os_unfair_lock_unlock(&s_padLock);
}

// ---------------------------------------------------------------- what a button presses
struct TCControl
{
	uint16_t buttons;
	uint8_t trigger;
	int8_t axis;
	bool operator==(const TCControl &o) const { return buttons == o.buttons && trigger == o.trigger && axis == o.axis; }
	bool empty() const { return !buttons && !trigger && !axis; }
};

// What the custom button can press (the edit mode's menu); kept by name in the defaults (touchmap.<context>)
static const struct { const char *name; TCControl control; } kCustomMaps[] = {
	{ "A", { MACPAD_A, 0, 0 } }, { "B", { MACPAD_B, 0, 0 } }, { "X", { MACPAD_X, 0, 0 } }, { "Y", { MACPAD_Y, 0, 0 } },
	{ "LB", { MACPAD_LEFT_SHOULDER, 0, 0 } }, { "RB", { MACPAD_RIGHT_SHOULDER, 0, 0 } },
	{ "LT", { 0, 1, 0 } }, { "RT", { 0, 2, 0 } },
	{ "L3", { MACPAD_LEFT_THUMB, 0, 0 } }, { "R3", { MACPAD_RIGHT_THUMB, 0, 0 } },
	{ "L3+R3", { MACPAD_LEFT_THUMB | MACPAD_RIGHT_THUMB, 0, 0 } },
	{ "↑", { MACPAD_DPAD_UP, 0, 0 } }, { "↓", { MACPAD_DPAD_DOWN, 0, 0 } },
	{ "←", { MACPAD_DPAD_LEFT, 0, 0 } }, { "→", { MACPAD_DPAD_RIGHT, 0, 0 } },
	{ "Back", { MACPAD_BACK, 0, 0 } }, { "Start", { MACPAD_START, 0, 0 } },
};
static NSString *CustomKey(int context) { return [NSString stringWithFormat:@"touchmap.%d", context]; }
static int CustomMap(int context)	// index into kCustomMaps, -1 for none
{
	NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:CustomKey(context)];
	for (int i = 0; name && i < TC_N(kCustomMaps); i++)
		if ([name isEqualToString:@(kCustomMaps[i].name)]) return i;
	return -1;
}

// The controller button it stands for, as the game's prompts show it (Xbox): a small badge on its rim.
static NSString *BadgeText(TCControl c, UIColor **color)
{
	*color = [UIColor colorWithWhite:0.25 alpha:0.9];
	if (c.trigger) return c.trigger == 1 ? @"LT" : @"RT";
	if (abs(c.axis) == AXIS_PAGE) return nil;	// no pad button: the browser's page
	if (c.axis) return abs(c.axis) <= AXIS_LY ? @"LS" : @"RS";
	switch (c.buttons)
	{
	case MACPAD_A:
		*color = [UIColor colorWithRed:0.35 green:0.70 blue:0.20 alpha:0.95];
		return @"A";
	case MACPAD_B: *color = [UIColor colorWithRed:0.85 green:0.22 blue:0.18 alpha:0.95]; return @"B";
	case MACPAD_X: *color = [UIColor colorWithRed:0.18 green:0.45 blue:0.88 alpha:0.95]; return @"X";
	case MACPAD_Y: *color = [UIColor colorWithRed:0.90 green:0.68 blue:0.05 alpha:0.95]; return @"Y";
	case MACPAD_LEFT_SHOULDER: return @"LB";
	case MACPAD_RIGHT_SHOULDER: return @"RB";
	case MACPAD_LEFT_THUMB: return @"L3";
	case MACPAD_RIGHT_THUMB: return @"R3";
	case MACPAD_LEFT_THUMB | MACPAD_RIGHT_THUMB: return @"L3+R3";
	case MACPAD_DPAD_UP: return @"↑";
	case MACPAD_DPAD_DOWN: return @"↓";
	case MACPAD_DPAD_LEFT: return @"←";
	case MACPAD_DPAD_RIGHT: return @"→";
	default: return nil;	// Start and Back: their symbols say it
	}
}

// ---------------------------------------------------------------- the phone's left soft key (game batch 73)
// The icon numbers the phone's scripts give SET_SOFT_KEYS for the left key (slot 1) and what they mean there: 3 and 20
// Next (camera, contacts, email), 5 and 8 Call, 9 Enter No. (the keypad), 11 Barter, 12 Delete, 16 the email's reply
// and the texts' Link. The words come from the game when the app gives them (its own language); these stand in when not.
static NSString *SoftKeySymbol(int icon)
{
	switch (icon)
	{
	case 3: case 20: return @"arrow.right.circle";
	case 5: case 8: return @"phone.fill";
	case 9: return @"circle.grid.3x3.fill";
	case 11: return @"arrowshape.turn.up.left.2.fill";
	case 12: return @"trash.fill";
	case 16: return @"arrowshape.turn.up.left.fill";
	default: return @"ellipsis";
	}
}
static NSString *SoftKeyWord(int icon, NSString *text)
{
	NSString *t = [text stringByReplacingOccurrencesOfString:@"<[^>]*>" withString:@"" options:NSRegularExpressionSearch
	                                                    range:NSMakeRange(0, text.length)];	// the game's text comes as HTML
	t = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	if (t.length) return [t.lowercaseString capitalizedStringWithLocale:NSLocale.currentLocale];	// "ENTER NO." -> "Enter No."
	switch (icon)
	{
	case 3: case 20: return @"Next";
	case 5: case 8: return @"Call";
	case 9: return @"Keypad";
	case 11: return @"Barter";
	case 12: return @"Delete";
	case 16: return @"Reply";
	default: return @"Option";
	}
}

// ---------------------------------------------------------------- the button prompts (game batch 56)
// The game sends one line per prompted pad button: "<icon>\t<L|H>\t<text>". The icon is its button glyph (TextFormat.h
// FONT_CHAR_TOKEN_ID_CONTROLLER_*, counted from CONTROLLER_UP, as "b_N" in the game's strings); L: the text is a
// button bar's label; H: it is the help text after the button ("to turn on the TV.~n~Press ...").
struct TCPrompt
{
	TCControl control;
	NSString *symbol;	// SF Symbol, or nil for a text glyph
	NSString *glyph;
	NSString *caption;	// words above it (only the first of a pair)
	int group;			// the prompt line it came from: a pair stays in one row
};

static NSString *CleanText(NSString *s)
{
	NSMutableString *m = [s mutableCopy];
	[m replaceOccurrencesOfString:@"<[^>]*>" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, m.length)];
	[m replaceOccurrencesOfString:@"~n~" withString:@"\n" options:0 range:NSMakeRange(0, m.length)];
	[m replaceOccurrencesOfString:@"~[^~]*~" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, m.length)];
	for (NSArray *e in @[ @[@"&amp;", @"&"], @[@"&lt;", @"<"], @[@"&gt;", @">"], @[@"&quot;", @"\""], @[@"&#39;", @"'"], @[@"&nbsp;", @" "] ])
		[m replaceOccurrencesOfString:e[0] withString:e[1] options:0 range:NSMakeRange(0, m.length)];
	return [m stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// "to turn on the TV.~n~Press" -> "Turn on the TV"; " Purchase Vehicle." -> "Purchase Vehicle"; at most ~22 characters
static NSString *HelpCaption(NSString *after)
{
	NSString *s = CleanText(after);
	NSRange stop = [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".!?,;:(\n"]];
	if (stop.location != NSNotFound) s = [s substringToIndex:stop.location];
	s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	for (NSString *lead in @[ @"to ", @"or ", @"and " ])
		if ([s.lowercaseString hasPrefix:lead]) s = [s substringFromIndex:lead.length];
	for (NSString *cut in @[ @" or ", @" and " ])	// "X or Y to ..." / "X and click using": the next button's words
	{
		const NSRange r = [s rangeOfString:cut];
		if (r.location != NSNotFound && r.location < 3) s = @"";
	}
	if ([@[ @"and", @"or", @"to" ] containsObject:s.lowercaseString]) return nil;	// "~INPUT_SCRIPT_LT~ and ~INPUT_SCRIPT_RT~"
	if (s.length > 22)
	{
		const NSRange space = [s rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, 22)];
		s = [s substringToIndex:space.location != NSNotFound && space.location > 8 ? space.location : 22];
	}
	if (!s.length) return nil;
	return [[s substringToIndex:1].uppercaseString stringByAppendingString:[s substringFromIndex:1]];
}

static TCPrompt Prompt(uint16_t buttons, uint8_t trigger, int8_t axis, NSString *symbol, NSString *glyph)
{
	TCPrompt p;
	p.control = { buttons, trigger, axis };
	p.symbol = symbol;
	p.glyph = glyph;
	p.caption = nil;
	p.group = 0;
	return p;
}

// The touch controls for a button glyph. Two-way and four-way stick glyphs give a button per direction, except where
// the layout already has that stick or look area for a both-axes prompt ("move with the left stick").
// A prompted face or shoulder button with the game's words gets an icon for them, the words and its pad badge, like the
// layout's buttons (2026-10-22: the pause menu's "Hide Menu" was a yellow Y, the pad's own look). Matched on English and
// a few other languages' words; nothing matched keeps the letter.
static NSString *PromptSymbol(NSString *words)
{
	static const struct { const char *symbol; const char *keys; } kWords[] = {
		{ "eye.slash", "hide|ausblenden|masquer|nascondi|ocultar" },
		{ "eye", "show|view details|anzeigen|afficher|mostra|mostrar" },
		{ "trash", "delete|remove|discard|löschen|supprimer|elimina|eliminar|borrar" },
		{ "speedometer", "benchmark" },
		{ "square.and.arrow.down", "apply|save|übernehmen|speichern|appliquer|applica|aplicar|guardar" },
		{ "arrow.counterclockwise", "reset|restore|default|zurücksetzen|réinitialiser|ripristina|restablecer" },
		{ "arrow.clockwise", "retry|restart|replay|wiederholen|réessayer|riprova|reintentar" },
		{ "forward.end.fill", "skip|überspringen|passer|salta|saltar" },
		{ "rotate.3d", "rotate|drehen|pivoter|ruota|girar" },
		{ "plus.magnifyingglass", "zoom" },
		{ "arrow.up.arrow.down", "sort|sortieren|trier|ordina|ordenar" },
		{ "map", "map|waypoint|karte|carte|mappa|mapa" },
		{ "camera.fill", "photo|snapmatic|foto" },
		{ "phone.fill", "call|anrufen|appeler|chiama|llamar" },
		{ "info.circle", "help|info|hilfe|aide|aiuto|ayuda" },
		{ "arrow.left.arrow.right", "change|toggle|switch|cycle|ändern|wechseln|changer|cambia|cambiar" },
		{ "chevron.right", "next|weiter|suivant|avanti|siguiente" },
		{ "chevron.left", "previous|prev|zurück|précédent|indietro|anterior" },
		{ "xmark", "back|cancel|exit|quit|close|no|abbrechen|annuler|annulla|cancelar|beenden|quitter|esci|salir" },
		{ "checkmark", "select|accept|confirm|continue|ok|yes|choose|buy|purchase|equip|auswählen|bestätigen|sélectionner|confirmer|seleziona|conferma|seleccionar|aceptar|comprar" },
	};
	NSString *w = words.lowercaseString;
	if (!w.length) return nil;
	for (const auto &k : kWords)
		for (NSString *key in [@(k.keys) componentsSeparatedByString:@"|"])
		{
			// whole words only ("no" isn't in "Notify"): the key with no letter either side
			NSRange r = [w rangeOfString:key];
			while (r.location != NSNotFound)
			{
				const bool before = r.location == 0 || ![NSCharacterSet.letterCharacterSet characterIsMember:[w characterAtIndex:r.location - 1]];
				const NSUInteger end = NSMaxRange(r);
				const bool after = end >= w.length || ![NSCharacterSet.letterCharacterSet characterIsMember:[w characterAtIndex:end]];
				if (before && after) return @(k.symbol);
				r = [w rangeOfString:key options:0 range:NSMakeRange(r.location + 1, w.length - r.location - 1)];
			}
		}
	return nil;
}

static std::vector<TCPrompt> PromptsForIcon(int icon, bool stick, bool look)
{
	std::vector<TCPrompt> v;
	auto dpad = [&](uint16_t b, const char *sym) { v.push_back(Prompt(b, 0, 0, @(sym), nil)); };
	auto axis = [&](int8_t a, const char *sym) { v.push_back(Prompt(0, 0, a, @(sym), nil)); };
	auto face = [&](uint16_t b, uint8_t t, NSString *g) { v.push_back(Prompt(b, t, 0, nil, g)); };
	switch (icon)
	{
	case 0: case 4: dpad(MACPAD_DPAD_UP, "arrowtriangle.up.fill"); break;
	case 1: case 5: dpad(MACPAD_DPAD_DOWN, "arrowtriangle.down.fill"); break;
	case 2: case 6: dpad(MACPAD_DPAD_LEFT, "arrowtriangle.left.fill"); break;
	case 3: case 7: dpad(MACPAD_DPAD_RIGHT, "arrowtriangle.right.fill"); break;
	case 9:	// DPAD_ALL
		dpad(MACPAD_DPAD_UP, "arrowtriangle.up.fill"); dpad(MACPAD_DPAD_DOWN, "arrowtriangle.down.fill");
		dpad(MACPAD_DPAD_LEFT, "arrowtriangle.left.fill"); dpad(MACPAD_DPAD_RIGHT, "arrowtriangle.right.fill");
		break;
	case 10: dpad(MACPAD_DPAD_UP, "arrowtriangle.up.fill"); dpad(MACPAD_DPAD_DOWN, "arrowtriangle.down.fill"); break;
	case 11: dpad(MACPAD_DPAD_LEFT, "arrowtriangle.left.fill"); dpad(MACPAD_DPAD_RIGHT, "arrowtriangle.right.fill"); break;
	case 12: axis(AXIS_LY, "arrow.up"); break;
	case 13: axis(-AXIS_LY, "arrow.down"); break;
	case 14: axis(-AXIS_LX, "arrow.left"); break;
	case 15: axis(AXIS_LX, "arrow.right"); break;
	case 16: face(MACPAD_LEFT_THUMB, 0, @"L3"); break;
	case 17: case 20:	// LSTICK_ALL, LSTICK_ROTATE
		if (!stick) { axis(AXIS_LY, "arrow.up"); axis(-AXIS_LY, "arrow.down"); axis(-AXIS_LX, "arrow.left"); axis(AXIS_LX, "arrow.right"); }
		break;
	case 18: axis(AXIS_LY, "arrow.up"); axis(-AXIS_LY, "arrow.down"); break;
	case 19: axis(-AXIS_LX, "arrow.left"); axis(AXIS_LX, "arrow.right"); break;
	case 21: axis(AXIS_RY, "arrow.up"); break;
	case 22: axis(-AXIS_RY, "arrow.down"); break;
	case 23: axis(-AXIS_RX, "arrow.left"); break;
	case 24: axis(AXIS_RX, "arrow.right"); break;
	case 25: face(MACPAD_RIGHT_THUMB, 0, @"R3"); break;
	case 26: case 29:	// RSTICK_ALL, RSTICK_ROTATE
		if (!look) { axis(AXIS_RY, "arrow.up"); axis(-AXIS_RY, "arrow.down"); axis(-AXIS_RX, "arrow.left"); axis(AXIS_RX, "arrow.right"); }
		break;
	case 27: axis(AXIS_RY, "arrow.up"); axis(-AXIS_RY, "arrow.down"); break;
	case 28: axis(-AXIS_RX, "arrow.left"); axis(AXIS_RX, "arrow.right"); break;
	case 30: face(MACPAD_A, 0, @"A"); break;
	case 31: face(MACPAD_B, 0, @"B"); break;
	case 32: face(MACPAD_X, 0, @"X"); break;
	case 33: face(MACPAD_Y, 0, @"Y"); break;
	case 34: face(MACPAD_LEFT_SHOULDER, 0, @"LB"); break;
	case 35: face(0, 1, @"LT"); break;
	case 36: face(MACPAD_RIGHT_SHOULDER, 0, @"RB"); break;
	case 37: face(0, 2, @"RT"); break;
	case 38: v.push_back(Prompt(MACPAD_START, 0, 0, @"line.3.horizontal", nil)); break;
	case 39: v.push_back(Prompt(MACPAD_BACK, 0, 0, @"rectangle.on.rectangle", nil)); break;
	default: break;
	}
	return v;
}

// ---------------------------------------------------------------- a button
@interface TCButton : UIView
@property (nonatomic) const TCDef *def;			// NULL for a prompted button
@property (nonatomic) TCControl control;
@property (nonatomic) BOOL pressed;
@property (nonatomic) BOOL latched;
@property (nonatomic) BOOL prompted;			// the game asks for it: a cyan rim
@property (nonatomic, copy) NSString *caption;	// words above it
@property (nonatomic, copy) NSString *inlineLabel;	// a prompted button's words inside it (menus)
@property (nonatomic) CGFloat restAlpha;		// its opacity when not pressed (ControlsOpacity)
@property (nonatomic) int hideMark;				// 2026-11-10, the edit mode's corner on an optional control: 0 none, 1 - (hides it), 2 + (brings it back)
- (void)setLogo:(UIImage *)logo;	// batch 157: a picture in the symbol's place (the radio's station), nil the symbol again
@end

@implementation TCButton
{
	UILabel *_captionLabel;
	UIColor *_fill;
	UIImageView *_icon;		// the SF Symbol, if it has one
	UIImageView *_hideView;	// hideMark's corner
	UILabel *_label;		// its words under it, if any
	NSString *_symbolName;
}
// symbol: an SF Symbol, or glyph: big text in the middle; label: small text under it (sizes from 44 points)
- (instancetype)initWithSize:(CGFloat)size control:(TCControl)control symbol:(NSString *)symbol glyph:(NSString *)glyph
                       label:(NSString *)label badge:(BOOL)badge
{
	if ((self = [super initWithFrame:CGRectMake(0, 0, size, size)]))
	{
		_control = control;
		_restAlpha = 1;
		self.userInteractionEnabled = NO;	// the overlay does the hit-testing
		self.layer.cornerRadius = size / 2;
		self.layer.borderWidth = 2;
		const bool hasLabel = label.length && size >= 44;
		if (glyph)
		{
			UILabel *g = [[UILabel alloc] initWithFrame:CGRectMake(2, hasLabel ? -size * 0.08f : 0, size - 4, size)];
			g.text = glyph;
			g.textColor = UIColor.whiteColor;
			g.font = [UIFont systemFontOfSize:size * (glyph.length > 2 ? 0.24f : 0.38f) weight:UIFontWeightBold];
			g.textAlignment = NSTextAlignmentCenter;
			g.adjustsFontSizeToFitWidth = YES;
			g.minimumScaleFactor = 0.5;
			[self addSubview:g];
		}
		else if (symbol)
		{
			UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.32f weight:UIImageSymbolWeightSemibold];
			UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]];
			icon.tintColor = [UIColor colorWithWhite:1 alpha:0.9];
			icon.contentMode = UIViewContentModeCenter;
			icon.frame = CGRectMake(0, hasLabel ? -size * 0.09f : 0, size, size);
			[self addSubview:icon];
			_icon = icon;
			_symbolName = [symbol copy];
		}
		if (hasLabel)
		{
			// a prompted button's words (the game's, "Hide Menu") may run a little past the rim
			const CGFloat spill = glyph ? 6 : -2;
			UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(-spill, size * 0.60f, size + 2 * spill, size * 0.24f)];
			l.text = label;
			l.textColor = [UIColor colorWithWhite:1 alpha:0.9];
			l.font = [UIFont systemFontOfSize:MAX(9, size * 0.15f) weight:UIFontWeightSemibold];
			l.textAlignment = NSTextAlignmentCenter;
			l.lineBreakMode = NSLineBreakByClipping;
			l.adjustsFontSizeToFitWidth = YES;
			l.minimumScaleFactor = glyph ? 0.5 : 0.6;
			[self addSubview:l];
			_label = l;
		}
		UIColor *color;
		NSString *text = badge ? BadgeText(control, &color) : nil;
		if (text)
		{
			UILabel *b = [UILabel new];
			b.text = text;
			b.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
			b.textColor = UIColor.whiteColor;
			b.textAlignment = NSTextAlignmentCenter;
			b.backgroundColor = color;
			[b sizeToFit];
			const CGFloat h = 15, w = MAX(h, b.bounds.size.width + 7), r = size / 2;
			b.frame = CGRectMake(0, 0, w, h);
			b.center = CGPointMake(r + r * 0.72f, r - r * 0.72f);	// on the rim, top right
			b.layer.cornerRadius = h / 2;
			b.layer.masksToBounds = YES;
			[self addSubview:b];
		}
		[self updateLook];
	}
	return self;
}
// A prompted button's words inside it (menus): they may run a little past the rim, as the letter buttons' did
- (void)letLabelSpill:(CGFloat)spill
{
	if (!_label) return;
	const CGFloat size = self.bounds.size.width;
	CGRect f = _label.frame;
	f.origin.x = -spill;
	f.size.width = size + 2 * spill;
	_label.frame = f;
	_label.minimumScaleFactor = 0.5;
}
// Another icon and words in place (the phone's soft key, game batch 73): a finger on it keeps holding it
- (void)setSymbol:(NSString *)symbol label:(NSString *)label
{
	if (_icon && symbol && ![symbol isEqualToString:_symbolName])
	{
		const CGFloat size = self.bounds.size.width;
		UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.32f weight:UIImageSymbolWeightSemibold];
		_icon.image = [UIImage systemImageNamed:symbol withConfiguration:cfg] ?: _icon.image;
		_symbolName = [symbol copy];
	}
	if (_label && label && ![label isEqualToString:_label.text]) _label.text = label;
}
- (void)setLogo:(UIImage *)logo
{
	if (!_icon) return;
	const CGFloat size = self.bounds.size.width;
	const bool hasLabel = _label != nil;
	if (logo)
	{
		_icon.image = [logo imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
		_icon.contentMode = UIViewContentModeScaleAspectFit;
		const CGFloat side = size * (hasLabel ? 0.56f : 0.68f);
		_icon.frame = CGRectMake((size - side) / 2, hasLabel ? size * 0.06f : (size - side) / 2, side, side);
	}
	else
	{
		UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.32f weight:UIImageSymbolWeightSemibold];
		_icon.image = [UIImage systemImageNamed:_symbolName withConfiguration:cfg];
		_icon.contentMode = UIViewContentModeCenter;
		_icon.frame = CGRectMake(0, hasLabel ? -size * 0.09f : 0, size, size);
	}
}
- (void)setHideMark:(int)mark
{
	if (mark == _hideMark) return;
	_hideMark = mark;
	[_hideView removeFromSuperview];
	_hideView = nil;
	if (!mark) return;
	const CGFloat d = 20, r = self.bounds.size.width / 2;
	UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightBlack];
	UIImageView *v = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:mark == 1 ? @"minus" : @"plus" withConfiguration:cfg]];
	v.contentMode = UIViewContentModeCenter;
	v.tintColor = UIColor.whiteColor;
	v.backgroundColor = mark == 1 ? [UIColor colorWithRed:0.86 green:0.2 blue:0.2 alpha:1] : [UIColor colorWithRed:0.2 green:0.68 blue:0.3 alpha:1];
	v.frame = CGRectMake(0, 0, d, d);
	v.center = CGPointMake(r - r * 0.72f, r - r * 0.72f);	// on the rim, top left (the controller key's badge is top right)
	v.layer.cornerRadius = d / 2;
	v.layer.masksToBounds = YES;
	[self addSubview:v];
	_hideView = v;
}
- (void)setPressed:(BOOL)pressed { _pressed = pressed; [self updateLook]; }
- (void)setLatched:(BOOL)latched { _latched = latched; [self updateLook]; }
- (void)setPrompted:(BOOL)prompted { if (prompted != _prompted) { _prompted = prompted; [self updateLook]; } }
- (void)setRestAlpha:(CGFloat)restAlpha { if (restAlpha != _restAlpha) { _restAlpha = restAlpha; [self updateLook]; } }
- (void)updateLook
{
	const bool on = _pressed || _latched;
	self.alpha = _pressed ? MAX(_restAlpha, 0.9) : _restAlpha;
	self.backgroundColor = on ? [UIColor colorWithWhite:1 alpha:0.35] : (_fill ?: [UIColor colorWithWhite:0 alpha:0.28]);
	self.layer.borderColor = _latched ? [UIColor colorWithRed:1 green:0.8 blue:0.2 alpha:0.95].CGColor
	                       : _prompted ? [UIColor colorWithRed:0.35 green:0.85 blue:1 alpha:0.95].CGColor
	                                   : [UIColor colorWithWhite:1 alpha:0.55].CGColor;
	self.layer.borderWidth = _prompted && !_latched ? 3 : 2;
}
// The prompt's words in a pill above the button (two lines at most, a little wider than the button)
- (void)setCaption:(NSString *)caption
{
	if ((caption == _caption) || [caption isEqualToString:_caption]) return;
	_caption = [caption copy];
	if (!caption.length) { [_captionLabel removeFromSuperview]; _captionLabel = nil; return; }
	if (!_captionLabel)
	{
		_captionLabel = [UILabel new];
		_captionLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
		_captionLabel.textColor = UIColor.whiteColor;
		_captionLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
		_captionLabel.textAlignment = NSTextAlignmentCenter;
		_captionLabel.numberOfLines = 2;
		_captionLabel.layer.cornerRadius = 6;
		_captionLabel.layer.masksToBounds = YES;
		[self addSubview:_captionLabel];
	}
	_captionLabel.text = caption;
	const CGFloat size = self.bounds.size.width, maxW = MAX(size + 14, 64);
	const CGSize fit = [_captionLabel sizeThatFits:CGSizeMake(maxW - 8, 40)];
	const CGFloat w = MIN(maxW, fit.width + 10), h = fit.height + 4;
	_captionLabel.frame = CGRectMake((size - w) / 2, -h - 3, w, h);
}
@end

// 2026-11-08: GTA Online's sandbox, GTA VI (built on it): the launcher's pick, made before the game starts
extern "C" int compat_OnlineMode(void);
static bool Gta6Play()
{
	const char *e = getenv("MACPORT_GTA6");
	return e && e[0] && strcmp(e, "0");
}
static bool SandboxPlay() { return compat_OnlineMode() != 0; }	// GTA Online or GTA VI
static bool OnlinePlay() { return compat_OnlineMode() != 0 && !Gta6Play(); }	// GTA Online, not GTA VI
// How long a prompted Enter, Use or Detonate stays after the prompt has gone (a help text shown once fades, the thing is still there)
static const double kPromptLinger = 8;
static uint64_t ControlKey(TCControl c) { return (uint64_t)c.buttons | (uint64_t)c.trigger << 16 | (uint64_t)(uint8_t)c.axis << 24; }

// ---------------------------------------------------------------- the overlay
// ROLE_POINTER: a finger on the browser's page, the pointer under it (a tap when lifted); ROLE_SCROLL: it dragged the page
enum TouchRole { ROLE_NONE, ROLE_BUTTON, ROLE_STICK, ROLE_LOOK, ROLE_DRAG, ROLE_MAP_TAP, ROLE_PINCH, ROLE_RSTICK,
				 ROLE_POINTER, ROLE_SCROLL };

@interface TCTouch : NSObject
@property (nonatomic) int role;
@property (nonatomic, weak) TCButton *button;	// ROLE_BUTTON, ROLE_DRAG
@property (nonatomic) uint16_t buttons;			// what it holds down (kept across context changes)
@property (nonatomic) uint8_t trigger;
@property (nonatomic) int8_t axis;
@property (nonatomic) BOOL steering;			// a held button's finger picking a wheel slot
@property (nonatomic) BOOL moved;				// ROLE_DRAG: past kTapSlop (a drag, not a tap)
@property (nonatomic) CGPoint start, last;
@property (nonatomic) double startTime, lastTime;
@property (nonatomic) CGFloat speedY;			// ROLE_SCROLL: the finger's recent speed, points a second (down +)
@property (nonatomic) CGFloat speedX;			// ROLE_LOOK while aiming: the finger's recent sideways speed (right +)
@property (nonatomic) CGFloat flickX;			// ... points moved sideways fast in one direction (kFlickDistance: a flick)
@property (nonatomic) BOOL flickSpent;			// ... this stroke made its flick (until the finger slows down)
@property (nonatomic) BOOL lookHeld;			// ROLE_LOOK: held still long enough: R3 until it lifts (2026-11-01)
@property (nonatomic) BOOL lookMoved;			// ... moved past kHoldLookSlop first: a camera drag, no R3
@property (nonatomic) BOOL shootLook;			// ROLE_BUTTON: Shoot / Attack held and slid: it aims as well (2026-11-02)
@property (nonatomic) int cardsAt, cardsWant;	// a script's row of cards: where the slide is, the steps still to press
@property (nonatomic) BOOL cardsBusy;			// ... a step is being pressed
@property (nonatomic) int keyVk;				// 2026-11-13 (batch 153): the key a key button holds down until this touch ends
@property (nonatomic) uint16_t cardsPress;		// ... its button, down for now
@end
@implementation TCTouch
@end

@interface TCOverlay : UIView
@property (nonatomic, weak) UIView *shareSource;	// the launcher's button a share sheet points at (iPad), else the edit bar's
@end

@implementation TCOverlay
{
	int _context;
	int _shownContext;				// whose buttons are on screen (the edited one in edit mode)
	unsigned _features;				// TOUCH_FEATURE_* of the vehicle
	CGFloat _pinchDistance;			// the two ROLE_PINCH fingers' distance at the last move
	bool _controller;
	bool _editing;
	NSMutableArray<TCButton *> *_buttons;			// the layout's
	NSMutableArray<TCButton *> *_promptButtons;		// the prompted buttons the layout lacks
	std::vector<TCPrompt> _prompts;					// what the game prompts (after the layout's own are taken out)
	std::vector<std::pair<TCControl, NSString *>> _gamePrompts;	// every prompted control with its words, as sent
	std::vector<std::pair<uint64_t, double>> _promptedUntil;		// 2026-11-08: ControlKey -> until when TC_PROMPT_SHOWS keeps it up
	NSMapTable<UITouch *, TCTouch *> *_touches;
	NSMutableDictionary<NSString *, NSNumber *> *_latched;	// "context.id" of a toggle -> buttons | trigger << 16
	UIView *_stickBase, *_stickKnob, *_stickHint;
	// A minigame that reads a stick in every direction (2026-10-20): By the Book's teeth (rotate the right stick), the
	// yoga (both sticks to positions, then both triggers), the tattoo (hold the right stick in a direction). The game's
	// prompts say so (RSTICK_ALL/ROTATE, LSTICK_ALL/ROTATE glyphs); the camera area's stick, from the finger's speed,
	// can't hold a position or turn a circle. See rightStickMode / holdMode.
	bool _rightStickPrompt, _leftStickPrompt;
	UIView *_rstickBase, *_rstickKnob, *_rstickHint;
	bool _leftHeld, _rightHeld;			// hold mode: a stick kept where its finger left it
	CGPoint _leftHeldBase, _rightHeldBase;	// ... centred there
	CGPoint _leftHeldValue;					// ... the left one's lx, ly (the right one's stays in the pad's rx, ry)
	// The yoga (game batch 69): where each stick has to point for the pose on screen, degrees clockwise from up (-1:
	// none), and Auto pose, which points them there; the yoga's hold-and-match within 15 degrees is hard by thumb
	int _targetLeft, _targetRight;
	bool _autoPose;
	TCButton *_autoButton;
	// By the Book's tooth (2026-10-26, game batch 88): "Rotate (right stick) to pull it out" while RT stays held. The
	// right thumb is on RT, so the right stick is also where the left one is (rotateMode), and Auto rotate turns it
	// for the player (on until the stick game's script ends); the script wants it turned clockwise past 100 of 127,
	// faster than a turn a second, for about 6 s
	bool _rotatePrompt;
	bool _autoSpin;
	TCButton *_spinButton;
	UIButton *_editButton, *_cheatsButton, *_doneButton, *_resetButton;
	UIButton *_padTrainerButton;	// 2026-10-24: with a controller, the pause menu's "View: Trainer" (macpad.mm opens it)
	UIButton *_chatButton;			// 2026-11-01: in a session, the pause menu's Chat (a message to everyone, online.mm)
	// 2026-11-01: in a session with the microphone on: Talk, voice chat's push to talk; 2026-11-02 (game batch 120): Chat
	// while playing too. 2026-11-03 (game batch 124; the user: "Make the chat button and the voice chat buttons more in
	// line with the other buttons design"): round control buttons, not text pills, and Talk alone (the user: the talk mode
	// "in the launcher settings ... and not 2 buttons in the game"): held or tapped on and off as Talk Mode says
	TCButton *_talkCircle, *_hudChatCircle;
	BOOL _inSession, _micOn;		// ... as last looked (every second)
	int _talkMode;
	int _stance;					// 2026-11-05: what the game said the player is (compat_Stance), for Crouch / Prone
	int _menyooState;				// 2026-11-10: MenyooState() when last looked at
	UIButton *_contextButton, *_customButton, *_steerButton, *_gyroButton, *_layoutButton, *_opacityButton;
	UIButton *_keysButton;	// 2026-11-13 (batch 153)
	bool _gyroOn, _gyroFresh;		// 2026-11-09: Core Motion is steering; its next sample starts the smoothing
	double _gyroX, _gyroY;			// gravity, smoothed
	UILabel *_editHint;
	int _editIndex;			// into kEditable
	// Editing from the launcher (2026-10-21): its art behind, stand-ins for the HUD, and what Done goes back to
	void (^_launcherDone)(void);
	__weak UIView *_launcherView;
	UIImageView *_backdrop;
	UILabel *_mockMinimap, *_mockPhone, *_mockMenu;
	// The phone's left soft key (game batch 73): the icon its app set (-1 none, 0 not told yet) and its words
	int _softKeyIcon;
	NSString *_softKeyText;
}

- (instancetype)initWithFrame:(CGRect)frame
{
	if ((self = [super initWithFrame:frame]))
	{
		self.multipleTouchEnabled = YES;
		self.backgroundColor = UIColor.clearColor;
		self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		_buttons = [NSMutableArray array];
		_promptButtons = [NSMutableArray array];
		_touches = [NSMapTable strongToStrongObjectsMapTable];
		_latched = [NSMutableDictionary dictionary];
		_context = _shownContext = TOUCH_CONTEXT_HIDDEN;
		_shownContext = -1;

		_stickHint = [self circle:kStickRadius * 2 alpha:0.10 border:0.25];
		_stickBase = [self circle:kStickRadius * 2 alpha:0.15 border:0.45];
		_stickKnob = [self circle:kStickRadius * 0.9f alpha:0.40 border:0.7];
		_stickBase.hidden = _stickKnob.hidden = YES;
		_rstickHint = [self circle:kStickRadius * 2 alpha:0.10 border:0.25];
		_rstickBase = [self circle:kStickRadius * 2 alpha:0.15 border:0.45];
		_rstickKnob = [self circle:kStickRadius * 0.9f alpha:0.40 border:0.7];
		for (UIView *v in @[ _rstickHint, _rstickKnob ])	// "R": the right stick (the left one has no letter)
		{
			UILabel *r = [[UILabel alloc] initWithFrame:v.bounds];
			r.text = @"R";
			r.textAlignment = NSTextAlignmentCenter;
			r.font = [UIFont boldSystemFontOfSize:v.bounds.size.width * 0.32f];
			r.textColor = [UIColor colorWithWhite:1 alpha:0.75];
			[v addSubview:r];
		}
		_rstickHint.hidden = _rstickBase.hidden = _rstickKnob.hidden = YES;

		_editButton = [self textButton:@"Edit controls" action:@selector(beginEditing)];
		_cheatsButton = [self textButton:@"Trainer" action:@selector(showCheats)];	// 2026-10-23: the trainer and the cheat codes (cheatmenu.mm)
		_padTrainerButton = [self textButton:@"Trainer" action:@selector(showCheats)];
		_chatButton = [self textButton:@"Chat" action:@selector(showChat)];
		_talkMode = -1;
		[NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(sessionButtonsCheck) userInfo:nil repeats:YES];
		[NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(stanceCheck) userInfo:nil repeats:YES];
		[NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(promptLingerCheck) userInfo:nil repeats:YES];	// 2026-11-08
		_doneButton = [self textButton:@"Done" action:@selector(endEditing)];
		_resetButton = [self textButton:@"Reset" action:@selector(resetLayout)];
		_contextButton = [self textButton:@"" action:nil];
		_contextButton.showsMenuAsPrimaryAction = YES;
		NSMutableArray<UIAction *> *actions = [NSMutableArray array];
		__weak TCOverlay *weakSelf = self;
		for (int i = 0; i < TC_N(kEditable); i++)
			[actions addObject:[UIAction actionWithTitle:@(kLayouts[kEditable[i]].name) image:nil identifier:nil
			                                     handler:^(UIAction *a) { [weakSelf pickContext:i]; }]];
		_contextButton.menu = [UIMenu menuWithTitle:@"Edit the controls for" children:actions];
		_customButton = [self textButton:@"" action:nil];
		_customButton.showsMenuAsPrimaryAction = YES;
		NSMutableArray<UIAction *> *maps = [NSMutableArray arrayWithObject:[UIAction actionWithTitle:@"None" image:nil identifier:nil
		                                                                                     handler:^(UIAction *a) { [weakSelf pickCustom:-1]; }]];
		for (int i = 0; i < TC_N(kCustomMaps); i++)
			[maps addObject:[UIAction actionWithTitle:@(kCustomMaps[i].name) image:nil identifier:nil
			                                  handler:^(UIAction *a) { [weakSelf pickCustom:i]; }]];
		_customButton.menu = [UIMenu menuWithTitle:@"The custom button presses" children:maps];
		_keysButton = [self textButton:@"" action:nil];	// 2026-11-13 (batch 153): made when it opens (a shared layout may have changed the keys)
		_keysButton.showsMenuAsPrimaryAction = YES;
		_keysButton.menu = [UIMenu menuWithTitle:@"Buttons that press a keyboard key for mods (ScriptHook, .NET, .asi), in every layout" children:@[
			[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) { completion([weakSelf keysMenu].children ?: @[]); }] ]];
		_steerButton = [self textButton:@"" action:@selector(toggleSteering)];
		_gyroButton = [self textButton:@"" action:@selector(toggleGyro)];	// 2026-11-09
		_opacityButton = [self textButton:@"" action:nil];	// 2026-10-29
		_opacityButton.showsMenuAsPrimaryAction = YES;
		NSMutableArray<UIAction *> *opacities = [NSMutableArray array];
		for (float o : kOpacities)
			[opacities addObject:[UIAction actionWithTitle:[NSString stringWithFormat:@"%d%%", (int)lroundf(o * 100)] image:nil identifier:nil
			                                       handler:^(UIAction *a) { [weakSelf pickOpacity:o]; }]];
		_opacityButton.menu = [UIMenu menuWithTitle:@"How much the controls show" children:opacities];
		_layoutButton = [self textButton:@"Share / Import" action:nil];
		_layoutButton.showsMenuAsPrimaryAction = YES;
		_layoutButton.menu = [UIMenu menuWithTitle:@"The layout of every context" children:@[
			[UIAction actionWithTitle:@"Share as a file…" image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil
			                  handler:^(UIAction *a) { [weakSelf shareLayoutAsText:NO]; }],
			[UIAction actionWithTitle:@"Copy as text" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
			                  handler:^(UIAction *a) { [weakSelf shareLayoutAsText:YES]; }],
			[UIAction actionWithTitle:@"Import a file…" image:[UIImage systemImageNamed:@"folder"] identifier:nil
			                  handler:^(UIAction *a) { [weakSelf importLayoutFromFiles]; }],
			[UIAction actionWithTitle:@"Paste a layout" image:[UIImage systemImageNamed:@"doc.on.clipboard"] identifier:nil
			                  handler:^(UIAction *a) { [weakSelf importLayoutFromClipboard]; }],
		]];
		_targetLeft = _targetRight = -1;
		const TCControl none = { 0, 0, 0 };
		_autoButton = [[TCButton alloc] initWithSize:62 control:none symbol:@"figure.mind.and.body" glyph:nil label:@"Auto pose" badge:NO];
		_autoButton.hidden = YES;
		[self insertSubview:_autoButton belowSubview:_editButton];
		_spinButton = [[TCButton alloc] initWithSize:62 control:none symbol:@"arrow.clockwise" glyph:nil label:@"Auto rotate" badge:NO];
		_spinButton.hidden = YES;
		[self insertSubview:_spinButton belowSubview:_editButton];
		_talkCircle = [[TCButton alloc] initWithSize:kSessionButtonSize control:none symbol:@"mic.fill" glyph:nil label:HideTags() ? nil : @"Talk" badge:NO];
		_talkCircle.hidden = YES;
		[self insertSubview:_talkCircle belowSubview:_editButton];
		_hudChatCircle = [[TCButton alloc] initWithSize:kSessionButtonSize control:none symbol:@"bubble.left.fill" glyph:nil label:HideTags() ? nil : @"Chat" badge:NO];
		_hudChatCircle.hidden = YES;
		[self insertSubview:_hudChatCircle belowSubview:_editButton];
		_editHint = [UILabel new];
		_editHint.text = @"Drag a button to move it, tap it to resize, tap its − to hide it";
		_editHint.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
		_editHint.textColor = [UIColor colorWithWhite:1 alpha:0.8];
		_editHint.shadowColor = [UIColor colorWithWhite:0 alpha:0.6];
		_editHint.shadowOffset = CGSizeMake(0, 1);
		[_editHint sizeToFit];
		[self addSubview:_editHint];
		[self refresh];
	}
	return self;
}

- (UIView *)circle:(CGFloat)d alpha:(CGFloat)a border:(CGFloat)b
{
	UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, d, d)];
	v.userInteractionEnabled = NO;
	v.layer.cornerRadius = d / 2;
	v.layer.borderWidth = 2;
	v.layer.borderColor = [UIColor colorWithWhite:1 alpha:b].CGColor;
	v.backgroundColor = [UIColor colorWithWhite:1 alpha:a * 0.5];
	[self addSubview:v];
	return v;
}

// A text button at its title's one-line size. sizeToFit offers a configuration button its current width, and the
// title wraps to fit in it: one longer than the last ("Mic off" -> "Push to talk") came out three lines high
// (2026-11-02, the user: "click the push to talk button and then click again, the button will get bigger (3 lines)")
static void FitOneLine(UIButton *b)
{
	const CGSize s = [b sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
	b.bounds = CGRectMake(0, 0, ceil(s.width), ceil(s.height));
}

- (UIButton *)textButton:(NSString *)title action:(SEL)action
{
	UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
	cfg.baseBackgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
	cfg.baseForegroundColor = UIColor.whiteColor;
	cfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
	cfg.contentInsets = NSDirectionalEdgeInsetsMake(8, 14, 8, 14);
	cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
		NSMutableDictionary *m = [a mutableCopy];
		m[NSFontAttributeName] = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
		return m;
	};
	cfg.title = title;
	UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
	if (action) [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
	[self addSubview:b];
	return b;
}

// ---- geometry
- (CGRect)area { return self.portrait ? s_portraitControls : UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets); }
// The vertical mode: the controls keep their landscape places, measured from the lower area's edges
- (bool)portrait { return !CGRectIsEmpty(s_portraitControls); }
// The game's view in the overlay's coordinates: all of it in landscape, the strip at the top in the vertical mode
- (CGRect)gameRect { return self.portrait ? s_portraitGame : self.bounds; }
- (CGPoint)pointFor:(CGPoint)f	// a fraction of the safe area
{
	CGRect a = self.area;
	return CGPointMake(a.origin.x + f.x * a.size.width, a.origin.y + f.y * a.size.height);
}
- (CGPoint)anchorFor:(const TCDef *)def	// its default centre
{
	const CGRect a = self.area, b = self.bounds;
	const bool own = self.narrow && def->at != AT_SAME;
	CGFloat x = own ? def->tx : def->x, y = own ? def->ty : def->y;
	if (self.portrait)
	{
		for (const TCPortraitPlace &pp : kPortraitPlaces)
			if (!strcmp(pp.id, def->id)) { x = pp.x; y = pp.y; }
		if ((def->at == AT_PHONE || def->at == AT_PHONE_TOP) && x < 0) x += kPortraitPhoneShift;
	}
	const CGFloat safeX = x >= 0 ? a.origin.x + x : CGRectGetMaxX(a) + x, safeY = y >= 0 ? a.origin.y + y : CGRectGetMaxY(a) + y;
	switch (own ? def->at : AT_SAFE)
	{
	case AT_FRACTION: return CGPointMake(b.origin.x + x * b.size.width, b.origin.y + y * b.size.height);
	case AT_MAP_BELOW: { const CGRect m = self.minimapRect; return CGPointMake(m.origin.x + x, CGRectGetMaxY(m) + y); }
	case AT_MAP_RIGHT: { const CGRect m = self.minimapRect; return CGPointMake(CGRectGetMaxX(m) + x, m.origin.y + y); }
	case AT_PHONE: return CGPointMake(self.phoneRect.origin.x + x, safeY);
	case AT_PHONE_TOP: return CGPointMake(self.phoneRect.origin.x + x, self.phoneRect.origin.y + y);
	default: return CGPointMake(safeX, safeY);
	}
}
// Narrower than 16:9 (iPads, 4:3 to 3:2): the game's HUD and menus are laid out differently, see TCDef
- (bool)narrow
{
	if (self.portrait) return false;	// the layouts' landscape places, in the area under the game
	const CGSize s = self.bounds.size;
	return s.height > 0 && s.width / s.height < 1.7;
}
// The minimap, top left with -minimapTopLeft. The game lays its HUD out in a 16:9 band in the middle of a wider
// screen; measured on the iPhone 13 Pro (844x390 points): x 115..218, y 21..100 with the bars. On a narrower one it
// keeps to the corner at the height's scale: x 15..207, y 18..153 at 1024x768, x 18..222, y 19..163 at 1180x820.
- (CGRect)minimapRect
{
	if (self.portrait) return s_portraitMap;	// the enlarged one under the game (empty while the game draws none)
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	if (self.narrow)
		return CGRectMake(w * 0.015f, h * 0.023f, h * 0.25f, h * 0.18f);
	const CGFloat bandW = MIN(w, h * 16 / 9), bandX = (w - bandW) / 2;
	return CGRectMake(bandX + bandW * 0.05f, h * 0.03f, bandW * 0.165f, h * 0.24f);
}
// The phone, bottom right. iPhone 13 Pro: x 632..729, y 223..390 of 844x390. It is a 3D model, so on narrow screens it
// doesn't follow the minimap's rule: x 768..998, y 362..768 at 1024x768, x 965..1162, y 483..820 at 1180x820; its
// left and top edges are interpolated by the screen's shape between those two (clamped past them).
- (CGRect)phoneRect
{
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	if (self.narrow)
	{
		const CGFloat aspect = w / h;
		const CGFloat left = w * MAX(0.72f, MIN(0.86f, 0.75f + 0.64f * (aspect - 4.0f / 3))),
		              top = h * MAX(0.42f, MIN(0.72f, 0.47f + 1.13f * (aspect - 4.0f / 3)));
		return CGRectMake(left, top, w * 0.98f - left, h - top);
	}
	const CGFloat bandW = MIN(w, h * 16 / 9), bandRight = (w + bandW) / 2;
	return CGRectMake(bandRight - h * 0.35f, h * 0.572f, h * 0.25f, h * 0.428f);
}
// Where a touch-down starts the floating stick: the lower left of the safe area, no bigger than a thumb's reach
- (CGRect)stickZone
{
	const CGRect a = self.area;
	const CGFloat w = MIN(a.size.width * kStickZoneRight, kStickZoneMaxW), h = MIN(a.size.height * (1 - kStickZoneTop), kStickZoneMaxH);
	return CGRectMake(a.origin.x, CGRectGetMaxY(a) - h, w, h);
}

// ---- saved positions: an offset from the default (so a control nobody moved follows the defaults) and a size. The
// vertical mode keeps its own ("touch.v<context>.<id>", 2026-10-22): moves made for the landscape screen, twice as wide,
// crammed its controls together. Edit controls in the vertical mode changes only its layout.
static bool Vertical() { return !CGRectIsEmpty(s_portraitControls); }
static NSString *KeyFor(bool vertical, int context, const TCDef *def)
{
	return [NSString stringWithFormat:@"touch.%s%d.%s", vertical ? "v" : "", context, def->id];
}
static NSString *Key(int context, const TCDef *def) { return KeyFor(Vertical(), context, def); }
static NSString *LatchKey(int context, const TCDef *def) { return [NSString stringWithFormat:@"%d.%s", context, def->id]; }
// 2026-11-05: Crouch's rim lit while the player is crouched, Prone's while lying down (game batch 135)
static bool StanceLit(const TCDef *def, int stance)
{
	if (!(def->flags & TC_STANCE)) return false;
	return strcmp(def->id, "prone") ? stance == 1 : stance == 2;
}
static void SavedFor(bool vertical, int context, const TCDef *def, CGPoint *offset, float *scale)
{
	*offset = CGPointZero;
	*scale = 1;
	NSString *s = [NSUserDefaults.standardUserDefaults stringForKey:KeyFor(vertical, context, def)];
	float dx, dy, sc;
	if (s && sscanf(s.UTF8String, "%f %f %f", &dx, &dy, &sc) == 3 && fabsf(dx) < 4000 && fabsf(dy) < 4000 && sc >= 0.5f && sc <= 2)
	{
		*offset = CGPointMake(dx, dy);
		*scale = sc;
	}
}
static void Saved(int context, const TCDef *def, CGPoint *offset, float *scale) { SavedFor(Vertical(), context, def, offset, scale); }
static void Save(int context, const TCDef *def, CGPoint offset, float scale)
{
	NSString *key = Key(context, def);
	if (fabs(offset.x) < 0.5 && fabs(offset.y) < 0.5 && fabsf(scale - 1) < 0.01f)
		[NSUserDefaults.standardUserDefaults removeObjectForKey:key];	// back where it started: nothing to keep
	else
		[NSUserDefaults.standardUserDefaults setObject:[NSString stringWithFormat:@"%.1f %.1f %.2f", offset.x, offset.y, scale]
		                                        forKey:key];
}

// ---- a layout to share (2026-10-21): every context's moved or resized controls ("<context>.<id>": [dx, dy, scale], as
// Save keeps them; the vertical mode's under "vertical", 2026-10-22, which older versions skip), the custom buttons, the
// steering and the look sensitivity, as JSON. Offsets are points from each
// control's default place, which follows the screen's edges and HUD, so they carry over between phones; an import
// replaces the whole layout (whatever the file doesn't list goes back to its default).
static NSString *const kLayoutFormat = @"gtav-ios-touch-layout";
static NSNumber *Decimal(double v, int places)	// 1.15 in the JSON, not 1.1499999999999999
{
	static NSLocale *posix = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
	return [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.*f", places, v] locale:posix];
}
static NSDictionary *LayoutDictionary()
{
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	NSMutableDictionary *controls = [NSMutableDictionary dictionary], *vertical = [NSMutableDictionary dictionary],
	                    *custom = [NSMutableDictionary dictionary];
	for (int c = 0; c < TOUCH_CONTEXT_COUNT; c++)
	{
		const TCLayout &l = kLayouts[c];
		for (int i = 0; i < l.count; i++)
			for (int v = 0; v < 2; v++)
			{
				if (![d stringForKey:KeyFor(v, c, &l.defs[i])]) continue;
				CGPoint offset;
				float scale;
				SavedFor(v, c, &l.defs[i], &offset, &scale);
				(v ? vertical : controls)[[NSString stringWithFormat:@"%d.%s", c, l.defs[i].id]] =
				    @[ Decimal(offset.x, 1), Decimal(offset.y, 1), Decimal(scale, 2) ];
			}
		const int map = CustomMap(c);
		if (map >= 0) custom[[NSString stringWithFormat:@"%d", c]] = @(kCustomMaps[map].name);
	}
	NSMutableArray<NSString *> *hidden = [NSMutableArray array];	// 2026-11-10: by name (kOptionalControls); older versions skip it
	for (const char *name : kOptionalControls) if ([d boolForKey:HideKey(name)]) [hidden addObject:@(name)];
	NSMutableDictionary *keys = [NSMutableDictionary dictionary];	// 2026-11-13 (batch 153): the key buttons' keys by slot; older versions skip it
	for (int slot = 1; slot <= kTouchKeySlots; slot++)
		if (const char *name = TouchKeyName(slot)) keys[[NSString stringWithFormat:@"%d", slot]] = @(name);
	const CGSize s = UIScreen.mainScreen.bounds.size;
	return @{ @"format": kLayoutFormat, @"version": @1, @"screen": @[ @(MAX(s.width, s.height)), @(MIN(s.width, s.height)) ],
	          @"controls": controls, @"vertical": vertical, @"custom": custom, @"hidden": hidden, @"keys": keys, @"steering": @(ArrowSteering() ? 1 : 0),
	          @"lookSensitivity": Decimal(LookSensitivity(), 2), @"opacity": Decimal(ControlsOpacity(), 2) };
}
// Applies a shared layout (the file, or its text pasted, code fences and all); the error, or nil and maybe a note
static NSString *ApplyLayout(NSData *data, NSString **note)
{
	*note = nil;
	NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	const NSRange open = [text rangeOfString:@"{"], close = [text rangeOfString:@"}" options:NSBackwardsSearch];
	if (open.location == NSNotFound || close.location == NSNotFound || close.location < open.location)
		return @"That isn't a touch layout.";
	NSData *json = [[text substringWithRange:NSMakeRange(open.location, close.location - open.location + 1)] dataUsingEncoding:NSUTF8StringEncoding];
	NSDictionary *j = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
	if (![j isKindOfClass:NSDictionary.class] || ![j[@"format"] isEqual:kLayoutFormat]) return @"That isn't a touch layout from this game.";
	if ([j[@"version"] integerValue] > 1) return @"That layout is from a newer version of the game. Update this one first.";
	NSDictionary *controls = [j[@"controls"] isKindOfClass:NSDictionary.class] ? j[@"controls"] : @{};
	NSDictionary *vertical = [j[@"vertical"] isKindOfClass:NSDictionary.class] ? j[@"vertical"] : @{};
	NSDictionary *custom = [j[@"custom"] isKindOfClass:NSDictionary.class] ? j[@"custom"] : @{};
	// read it all before changing anything
	std::vector<std::pair<NSString *, NSString *>> positions, maps;
	int skipped = 0;
	for (int vert = 0; vert < 2; vert++)
	for (NSString *key in vert ? vertical : controls)
	{
		NSArray *v = (vert ? vertical : controls)[key];
		const int c = key.intValue;
		const NSRange dot = [key rangeOfString:@"."];
		const TCDef *def = NULL;
		if (dot.location != NSNotFound && c >= 0 && c < TOUCH_CONTEXT_COUNT)
			for (int i = 0; i < kLayouts[c].count; i++)
				if ([[key substringFromIndex:dot.location + 1] isEqualToString:@(kLayouts[c].defs[i].id)]) def = &kLayouts[c].defs[i];
		const bool ok = def && [v isKindOfClass:NSArray.class] && v.count == 3 && [v[0] isKindOfClass:NSNumber.class]
		                && [v[1] isKindOfClass:NSNumber.class] && [v[2] isKindOfClass:NSNumber.class]
		                && fabs([v[0] doubleValue]) < 4000 && fabs([v[1] doubleValue]) < 4000 && [v[2] doubleValue] >= 0.5 && [v[2] doubleValue] <= 2;
		if (!ok) { skipped++; continue; }
		positions.push_back({ KeyFor(vert, c, def), [NSString stringWithFormat:@"%.1f %.1f %.2f", [v[0] doubleValue], [v[1] doubleValue], [v[2] doubleValue]] });
	}
	for (NSString *key in custom)
	{
		const int c = key.intValue;
		bool known = false;
		for (int i = 0; i < TC_N(kCustomMaps); i++) known |= [custom[key] isKindOfClass:NSString.class] && [custom[key] isEqualToString:@(kCustomMaps[i].name)];
		if (known && c >= 0 && c < TOUCH_CONTEXT_COUNT) maps.push_back({ CustomKey(c), custom[key] });
		else skipped++;
	}
	NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
	for (int c = 0; c < TOUCH_CONTEXT_COUNT; c++)
	{
		for (int i = 0; i < kLayouts[c].count; i++)
		{
			[d removeObjectForKey:KeyFor(false, c, &kLayouts[c].defs[i])];
			[d removeObjectForKey:KeyFor(true, c, &kLayouts[c].defs[i])];
		}
		[d removeObjectForKey:CustomKey(c)];
	}
	for (auto &p : positions) [d setObject:p.second forKey:p.first];
	for (auto &m : maps) [d setObject:m.second forKey:m.first];
	// 2026-11-10: the hidden controls, by name; a file without the list (older) shows them all
	for (const char *name : kOptionalControls) [d removeObjectForKey:HideKey(name)];
	if ([j[@"hidden"] isKindOfClass:NSArray.class])
		for (id name in j[@"hidden"])
			for (const char *known : kOptionalControls)
				if ([name isKindOfClass:NSString.class] && [name isEqualToString:@(known)]) [d setBool:YES forKey:HideKey(known)];
	if ([j[@"keys"] isKindOfClass:NSDictionary.class])	// 2026-11-13 (batch 153): the key buttons; a file without the list (older) keeps the player's
	{
		NSDictionary *keys = j[@"keys"];
		for (int slot = 1; slot <= kTouchKeySlots; slot++)
		{
			[d removeObjectForKey:TouchKeyDefault(slot)];
			id name = keys[[NSString stringWithFormat:@"%d", slot]];
			for (const auto &k : kTouchKeys)
				if ([name isKindOfClass:NSString.class] && [name isEqualToString:@(k.name)]) [d setObject:name forKey:TouchKeyDefault(slot)];
		}
	}
	if ([j[@"steering"] isKindOfClass:NSNumber.class]) [d setInteger:[j[@"steering"] integerValue] == 1 ? 1 : 0 forKey:@"vehicleSteering"];
	const double look = [j[@"lookSensitivity"] isKindOfClass:NSNumber.class] ? [j[@"lookSensitivity"] doubleValue] : 0;
	if (look >= 0.5 && look <= 2.5) [d setFloat:(float)look forKey:@"touchLookSensitivity"];
	const double opacity = [j[@"opacity"] isKindOfClass:NSNumber.class] ? [j[@"opacity"] doubleValue] : 0;	// 2026-10-29
	if (opacity >= 0.1 && opacity <= 1) [d setFloat:(float)opacity forKey:@"touchOpacity"];
	NSMutableArray<NSString *> *notes = [NSMutableArray array];
	NSArray *screen = [j[@"screen"] isKindOfClass:NSArray.class] ? j[@"screen"] : nil;
	const CGSize s = UIScreen.mainScreen.bounds.size;
	if (screen.count == 2 && (fabs([screen[0] doubleValue] - MAX(s.width, s.height)) > 40 || fabs([screen[1] doubleValue] - MIN(s.width, s.height)) > 40))
		[notes addObject:[NSString stringWithFormat:@"It was made on a %.0f × %.0f screen, this one is %.0f × %.0f: a control may need moving.",
		                  [screen[0] doubleValue], [screen[1] doubleValue], MAX(s.width, s.height), MIN(s.width, s.height)]];
	if (skipped) [notes addObject:[NSString stringWithFormat:@"%d entr%@ this version doesn't know %@ left out.", skipped, skipped == 1 ? @"y" : @"ies", skipped == 1 ? @"was" : @"were"]];
	if (notes.count) *note = [notes componentsJoinedByString:@" "];
	fprintf(stderr, "[touch] layout imported: %zu controls, %zu custom buttons, %d skipped\n", positions.size(), maps.size(), skipped);
	return nil;
}

// A layout button: its own control, or for the custom button the one picked for it
- (TCButton *)buttonForDef:(const TCDef *)def context:(int)c scale:(float)scale
{
	TCControl control = { def->buttons, def->trigger, def->axis };
	NSString *glyph = nil, *symbol = @(def->symbol), *label = @(def->label);
	if (def->symbol[0] == '#')
	{
		glyph = @(def->symbol + 1);
		symbol = nil;
	}
	if (def->flags & TC_CUSTOM)
	{
		const int map = CustomMap(c);
		if (map >= 0)
		{
			control = kCustomMaps[map].control;
			glyph = @(kCustomMaps[map].name);
			label = @"";
		}
	}
	if (def->flags & TC_KEY)	// 2026-11-13 (batch 153): the key's name, big; no pad badge
	{
		const char *key = TouchKeyName(TouchKeySlot(def));
		glyph = @(key ?: "?");
		symbol = nil;
		label = @"";
	}
	const bool bare = HideTags();	// the letter of a glyph button is all it has, so that stays
	TCButton *b = [[TCButton alloc] initWithSize:(self.portrait ? PortraitSize(def) : def->size) * scale control:control symbol:symbol
	                                       glyph:glyph label:bare ? @"" : label badge:!bare && def->label[0] && !glyph];
	b.def = def;
	return b;
}

// Whether a layout button is on screen now
- (bool)defHidden:(const TCDef *)def aiming:(bool)aiming
{
	if ((def->flags & TC_ARROWS) && !ArrowSteering()) return true;	// in the edit mode too: only the ones in use
	if ((def->flags & TC_POWER) && (!PowerButtons() || compat_OnlineFreemode())) return true;	// game batch 172: none in GTA Online
	if ((def->flags & TC_GUARD) && !GuardButtons()) return true;	// 2026-11-13
	if ((def->flags & TC_WAYPOINT) && !WaypointButton()) return true;
	if ((def->flags & TC_MENYOO) && (!_menyooState || compat_OnlineFreemode())) return true;	// game batch 173: no mods in GTA Online
	if ((def->flags & TC_KEY) && !TouchKeyVk(TouchKeySlot(def))) return true;	// 2026-11-13: until Keys gives it one
	if (_editing) return false;
	if ((def->flags & TC_KEY) && !TouchKeySender()) return true;	// ... and in play only with an add-on that takes keys
	if (UserHidden(def)) return true;	// 2026-11-10: the player's choice, in the edit mode (above) still there, dimmed, to bring back
	if ((def->flags & TC_WHEN_AIMING) && !aiming) return true;
	if (def->flags & TC_PROMPTS) return true;
	if ((def->flags & TC_CUSTOM) && CustomMap(_shownContext) < 0) return true;
	if ((def->flags & TC_SOFTKEY) && _softKeyIcon < 0) return true;
	// 2026-11-08: in the edit mode (above) every button can be placed; in play the ones of no use here go (touchpad.h's TOUCH_FEATURE_*)
	if ((def->flags & TC_NOT_SANDBOX) && SandboxPlay()) return true;
	if ((def->flags & TC_NOT_ONLINE) && OnlinePlay()) return true;
	// batch 157 (the user's list: "Phone in gtaonline w the physical animation too"): GTA Online has the game's phone now
	// (game macport_online.cpp MacportSandboxPhone), GTA VI none
	if (!strcmp(def->id, "phone") && SandboxPlay() && Gta6Play()) return true;
	if ((def->flags & TC_PROMPT_SHOWS) && [self promptLingers:def]) return false;
	if (def->need && (def->need & _features) != def->need) return true;
	if (def->unless & _features) return true;
	return false;
}
// The floating stick: the layout's, unless arrow steering takes its place; the yoga has one in any layout; By the
// Book's tooth gives its place to the right stick (rotateMode)
- (bool)stickOn
{
	const bool steers = Steers(_shownContext) || (_shownContext == TOUCH_CONTEXT_PHONE && (_features & TOUCH_FEATURE_DRIVING));
	// 2026-11-13 (game batch 153): golf has the player's controls off (a script's menu) and is played with the left stick;
	// game batch 180: the Inside Track's betting console too (its cursor; Select and Back are the menu's A and B)
	const bool golf = (_features & TOUCH_FEATURE_LEFT_STICK) && _shownContext == TOUCH_CONTEXT_SCRIPT_MENU;
	return ((kLayouts[_shownContext].stick && !(steers && ArrowSteering())) || self.holdMode || golf) && !self.rotateMode;
}
// Whether the stick's ring shows while no finger is on it: the static stick's always, the floating one's only while editing
- (bool)stickHintShown { return self.stickOn && (StaticStick() || _editing); }
// Where the stick's ring shows before a finger is on it (the static stick's centre)
- (CGPoint)stickHintCenter
{
	const CGRect zone = self.stickZone;
	return CGPointMake(zone.origin.x + zone.size.width * 0.38f, zone.origin.y + zone.size.height * 0.49f);
}

// The prompts ask for the right stick in every direction (a minigame: By the Book's teeth, the yoga, the tattoo): touches
// on the right side that aren't on a button are a stick there, its deflection the finger's offset from where it
// landed (held as long as the finger is), instead of the camera's speed. Only while one of those minigames' scripts
// runs (TOUCH_FEATURE_STICK_GAME, 2026-10-21): LS Customs, shops and plenty of help texts prompt the right stick too,
// where it only turns the camera, which the camera area already does.
- (bool)rightStickMode
{
	return _rightStickPrompt && (_features & TOUCH_FEATURE_STICK_GAME) && !_editing && !_controller && _shownContext >= 0
	       && _shownContext != TOUCH_CONTEXT_HIDDEN && _shownContext != TOUCH_CONTEXT_WHEEL && !IsMenu(_shownContext);
}
// Both sticks asked for (the yoga: both sticks in position, then hold both triggers): a stick stays where its finger
// leaves it, until a finger moves it again (then from the same centre), so two thumbs are free for the triggers
- (bool)holdMode { return self.rightStickMode && _leftStickPrompt; }
// The right stick to be turned round with the left stick not asked for (By the Book's tooth, RSTICK_ROTATE, with RT
// held by the right thumb): the right stick takes the left one's place too, and Auto rotate is offered
- (bool)rotateMode { return self.rightStickMode && _rotatePrompt && !_leftStickPrompt; }
- (bool)autoSpinOn { return _autoSpin && self.rotateMode; }

// Where the right side starts (a minigame's right stick, Auto pose): past a third of the screen, or of the vertical mode's area
- (CGFloat)rightSideX
{
	return self.portrait ? CGRectGetMinX(s_portraitControls) + s_portraitControls.size.width * 0.35f : self.bounds.size.width * 0.35f;
}

// The right stick's place before a finger is on it: the right side's free middle, left of the button columns; in
// rotateMode the left stick's
- (CGPoint)rightStickHintCenter
{
	if (self.rotateMode) return self.stickHintCenter;
	const CGRect a = self.area;
	return CGPointMake(CGRectGetMaxX(a) + COL_C - 150, CGRectGetMidY(a) + a.size.height * 0.08f);
}

// The right stick at the finger p, centred at base
- (void)moveRightStickTo:(CGPoint)p base:(CGPoint)base
{
	CGFloat dx = p.x - base.x, dy = p.y - base.y;
	const CGFloat len = hypot(dx, dy);
	if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
	_rstickBase.center = base;
	_rstickKnob.center = CGPointMake(base.x + dx, base.y + dy);
	[self setLookX:dx / kStickRadius y:-dy / kStickRadius point:true];
}

// After anything that changes the modes above: let go of what they no longer allow, place the right stick's hint
- (void)updateStickMode
{
	const bool right = self.rightStickMode, hold = self.holdMode;
	if (!hold && _leftHeld)
	{
		_leftHeld = false;
		if (![self hasRole:ROLE_STICK]) _stickBase.hidden = _stickKnob.hidden = YES;
	}
	if (!hold && _rightHeld)
	{
		_rightHeld = false;
		if (![self hasRole:ROLE_RSTICK])
		{
			_rstickBase.hidden = _rstickKnob.hidden = YES;
			[self setLookX:0 y:0 point:false];
		}
	}
	if (!right)
	{
		for (UITouch *t in _touches)
		{
			TCTouch *tc = [_touches objectForKey:t];
			if (tc.role == ROLE_RSTICK)
			{
				tc.role = ROLE_NONE;
				[self setLookX:0 y:0 point:false];
			}
		}
		_rstickBase.hidden = _rstickKnob.hidden = YES;
	}
	_rstickHint.center = self.rightStickHintCenter;
	_rstickHint.hidden = !right || !_rstickBase.hidden;
	_stickHint.hidden = !self.stickHintShown || !_stickBase.hidden;
}

// ---- the yoga's Auto pose (game batch 69)
- (bool)autoPoseOn { return _autoPose && (_targetLeft >= 0 || _targetRight >= 0) && !_editing && !_controller; }
// A stick's deflection for a pose's angle (clockwise from up, as the yoga measures it): all the way, which its check
// wants (more than 100 of 127)
static CGPoint PoseDirection(int degrees)
{
	const double a = degrees * M_PI / 180;
	return CGPointMake(sin(a), cos(a));
}
// The button (while the game shows a pose) and the knobs where Auto pose holds the sticks
- (void)updateAutoPose
{
	const bool targets = _targetLeft >= 0 || _targetRight >= 0;
	const int c = _shownContext;
	_autoButton.hidden = !targets || _editing || _controller || c < 0 || c == TOUCH_CONTEXT_HIDDEN || c == TOUCH_CONTEXT_WHEEL || IsMenu(c);
	if (!_autoButton.hidden)
	{
		const CGPoint r = self.rightStickHintCenter;	// right of the right stick, clear of the help text above it
		_autoButton.center = CGPointMake(r.x + kStickRadius + 46, r.y);
		_autoButton.latched = _autoPose;
		_autoButton.caption = _autoPose ? @"Holding the pose" : nil;
	}
	if (!self.autoPoseOn) return;
	const CGFloat reach = kStickRadius * 0.8f;
	if (_targetLeft >= 0)
	{
		const CGPoint d = PoseDirection(_targetLeft), base = _stickHint.center;
		_stickBase.center = base;
		_stickKnob.center = CGPointMake(base.x + d.x * reach, base.y - d.y * reach);
		_stickBase.hidden = _stickKnob.hidden = NO;
		_stickHint.hidden = YES;
	}
	if (_targetRight >= 0)
	{
		const CGPoint d = PoseDirection(_targetRight), base = self.rightStickHintCenter;
		_rstickBase.center = base;
		_rstickKnob.center = CGPointMake(base.x + d.x * reach, base.y - d.y * reach);
		_rstickBase.hidden = _rstickKnob.hidden = NO;
		_rstickHint.hidden = YES;
	}
}
- (void)setStickTargetsLeft:(int)left right:(int)right
{
	if (left == _targetLeft && right == _targetRight) return;
	_targetLeft = left;
	_targetRight = right;
	if (left < 0 && right < 0 && _autoPose) [self hidePoseKnobs];	// between poses: Auto pose stays on until the script ends
	[self refresh];
}
- (void)hidePoseKnobs
{
	if (![self hasRole:ROLE_STICK] && !_leftHeld) _stickBase.hidden = _stickKnob.hidden = YES;
	if (![self hasRole:ROLE_RSTICK] && !_rightHeld) _rstickBase.hidden = _rstickKnob.hidden = YES;
}
- (void)toggleAutoPose
{
	_autoPose = !_autoPose;
	// the sticks the fingers left (hold mode) give way to the pose, and come back empty
	_leftHeld = _rightHeld = false;
	_stickBase.hidden = _stickKnob.hidden = _rstickBase.hidden = _rstickKnob.hidden = YES;
	[self setLookX:0 y:0 point:false];
	[self refresh];
}

// ---- Auto rotate (By the Book's tooth, game batch 88): the button beside the right stick in rotateMode, and the knob
// going round with the stick (touchpad_get turns the stick itself, from the time, so it doesn't hang on touches)
- (void)updateAutoSpin
{
	const CGPoint r = self.rightStickHintCenter;
	_spinButton.hidden = !self.rotateMode;
	if (!_spinButton.hidden)
	{
		_spinButton.center = CGPointMake(r.x + kStickRadius + 46, r.y);
		_spinButton.latched = _autoSpin;
		_spinButton.caption = _autoSpin ? @"Turning the stick" : nil;
	}
	CALayer *knob = _rstickKnob.layer;
	if (!self.autoSpinOn)
	{
		if ([knob animationForKey:@"spin"])
		{
			[knob removeAnimationForKey:@"spin"];
			if (![self hasRole:ROLE_RSTICK]) _rstickBase.hidden = _rstickKnob.hidden = YES;
			_rstickHint.hidden = !self.rightStickMode || !_rstickBase.hidden;
		}
		return;
	}
	_rstickBase.center = r;
	_rstickBase.hidden = _rstickKnob.hidden = NO;
	_rstickHint.hidden = YES;
	if (![knob animationForKey:@"spin"])
	{
		const CGFloat reach = kStickRadius * 0.8f;
		_rstickKnob.center = CGPointMake(r.x, r.y - reach);
		CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"position"];
		a.path = [UIBezierPath bezierPathWithArcCenter:r radius:reach startAngle:-M_PI_2 endAngle:1.5 * M_PI clockwise:YES].CGPath;
		a.duration = 1.0 / kSpinTurns;
		a.repeatCount = HUGE_VALF;
		a.calculationMode = kCAAnimationPaced;
		[knob addAnimation:a forKey:@"spin"];
	}
}
- (void)toggleAutoSpin
{
	_autoSpin = !_autoSpin;
	// a finger on the stick lets go of it (Auto rotate turns it, or the finger has to land again)
	for (UITouch *t in _touches)
		if ([_touches objectForKey:t].role == ROLE_RSTICK) [_touches objectForKey:t].role = ROLE_NONE;
	_rstickBase.hidden = _rstickKnob.hidden = YES;
	[self setLookX:0 y:0 point:false];
	[self refresh];
}

// ---- editing from the launcher: its art behind the controls, and boxes where the minimap, phone and menu are
- (UILabel *)mockLabel:(NSString *)text
{
	UILabel *l = [UILabel new];
	l.text = text;
	l.textAlignment = NSTextAlignmentCenter;
	l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
	l.textColor = [UIColor colorWithWhite:1 alpha:0.75];
	l.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
	l.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
	l.layer.borderWidth = 1;
	l.layer.cornerRadius = 8;
	l.layer.masksToBounds = YES;
	l.userInteractionEnabled = NO;
	[self insertSubview:l atIndex:1];	// above the backdrop, under everything else
	return l;
}
- (void)updateLauncherBackdrop
{
	const bool on = _editing && _launcherDone;
	_backdrop.hidden = !on;
	_mockMinimap.hidden = _mockPhone.hidden = _mockMenu.hidden = YES;
	if (!on) return;
	_backdrop.frame = self.bounds;
	if (!_mockMinimap)
	{
		_mockMinimap = [self mockLabel:@"Minimap"];
		_mockPhone = [self mockLabel:@"Phone"];
		_mockMenu = [self mockLabel:@"Pause menu"];
	}
	const int c = kEditable[_editIndex];
	const CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	_mockMinimap.frame = self.minimapRect;
	_mockPhone.frame = self.phoneRect;
	// the menu's content: x 186..658, y 60..330 of the iPhone 13 Pro's 844x390 (a 16:9 band); the width less 5% a side
	// on a narrow screen
	const CGFloat bandW = MIN(w, h * 16 / 9), bandX = (w - bandW) / 2;
	_mockMenu.frame = self.narrow ? CGRectMake(w * 0.05f, h * 0.08f, w * 0.9f, h * 0.74f)
	                              : CGRectMake(bandX + bandW * 0.16f, h * 0.154f, bandW * 0.68f, h * 0.69f);
	// the brightness screen in the menu's place; the browser's page fills the band (the whole width when narrow)
	if (c == TOUCH_CONTEXT_BROWSER) _mockMenu.frame = self.narrow ? self.bounds : CGRectMake(bandX, 0, bandW, h);
	_mockMenu.text = c == TOUCH_CONTEXT_BROWSER ? @"Web page" : c == TOUCH_CONTEXT_CALIBRATION ? @"Brightness screen" : @"Pause menu";
	const bool screen = IsMenu(c) || c == TOUCH_CONTEXT_BROWSER || c == TOUCH_CONTEXT_CALIBRATION;
	_mockMenu.hidden = !screen;
	_mockMinimap.hidden = screen || c == TOUCH_CONTEXT_CUTSCENE;
	_mockPhone.hidden = c != TOUCH_CONTEXT_PHONE;
}
- (void)editFromLauncher:(UIView *)launcher backdrop:(UIImage *)image done:(void (^)(void))done
{
	_launcherView = launcher;
	_launcherDone = [done copy];
	if (!_backdrop)
	{
		_backdrop = [UIImageView new];
		_backdrop.contentMode = UIViewContentModeScaleAspectFill;
		_backdrop.clipsToBounds = YES;
		_backdrop.alpha = 0.55;	// over the black of the game's view: dimmed, so the controls stand out
		_backdrop.userInteractionEnabled = NO;
		[self insertSubview:_backdrop atIndex:0];
	}
	_backdrop.image = image;
	[self.superview bringSubviewToFront:self];
	[self beginEditing];
}

// 2026-11-08 (game batch 148): Attack and Reload, as what's in the player's hands makes them: fists or a melee weapon, Attack is the
// punch (and Reload has gone, defHidden); a gun that reloads, Reload; anything else in hand (grenades), B is the punch
- (void)applyWeaponFace:(TCButton *)b
{
	const bool melee = !_editing && (_features & TOUCH_FEATURE_MELEE), gun = _editing || (_features & TOUCH_FEATURE_GUN);
	if (!strcmp(b.def->id, "fire"))
		[b setSymbol:melee ? @"figure.boxing" : @(b.def->symbol) label:melee ? @"Punch" : @(b.def->label)];
	else
		[b setSymbol:gun ? @(b.def->symbol) : @"figure.boxing" label:gun ? @(b.def->label) : @"Punch"];
}
// 2026-11-08: whether the game prompts this button's control, now or within kPromptLinger
- (bool)promptLingers:(const TCDef *)def
{
	const uint64_t key = ControlKey({ def->buttons, def->trigger, def->axis });
	for (auto &u : _promptedUntil)
		if (u.first == key && Now() < u.second) return true;
	return false;
}
// A lingering button's time ran out: it goes (the refresh's defHidden)
- (void)promptLingerCheck
{
	const double now = Now();
	bool ended = false;
	for (auto it = _promptedUntil.begin(); it != _promptedUntil.end(); )
	{
		if (it->second <= now) { ended = true; it = _promptedUntil.erase(it); continue; }
		++it;
	}
	if (ended) [self refresh];
}

// ---- what's on screen
- (void)refresh
{
	const int c = _editing ? kEditable[_editIndex] : (_controller ? TOUCH_CONTEXT_HIDDEN : _context);
	if (c != _shownContext)
	{
		for (TCButton *b in _buttons) [b removeFromSuperview];
		[_buttons removeAllObjects];
		const TCLayout &l = kLayouts[c];
		for (int i = 0; i < l.count; i++)
		{
			CGPoint offset;
			float scale;
			Saved(c, &l.defs[i], &offset, &scale);
			TCButton *b = [self buttonForDef:&l.defs[i] context:c scale:scale];
			[self insertSubview:b belowSubview:_editButton];
			[_buttons addObject:b];
		}
		// a toggle stays latched only while its context is on screen (and through a wheel, which it may have opened)
		if (c != TOUCH_CONTEXT_WHEEL)
			for (NSString *key in _latched.allKeys)
				if (key.intValue != c) [_latched removeObjectForKey:key];
		_shownContext = c;
		s_shownContextNow.store(c, std::memory_order_relaxed);
	}
	[self updateGyro];
	bool aiming = false;
	for (TCButton *b in _buttons)
		if ((b.def->flags & TC_TOGGLE) && _latched[LatchKey(_shownContext, b.def)]) aiming = true;
	const CGRect bounds = self.bounds;
	for (TCButton *b in _buttons)
	{
		CGPoint offset;
		float scale;
		Saved(_shownContext, b.def, &offset, &scale);
		const CGPoint a = [self anchorFor:b.def];
		const CGFloat r = b.bounds.size.width / 2;
		b.center = CGPointMake(MAX(r, MIN(bounds.size.width - r, a.x + offset.x)), MAX(r, MIN(bounds.size.height - r, a.y + offset.y)));
		b.hidden = [self defHidden:b.def aiming:aiming];
		b.hideMark = _editing && CanHide(b.def) ? (UserHidden(b.def) ? 2 : 1) : 0;
		b.latched = !_editing && (_latched[LatchKey(_shownContext, b.def)] != nil || StanceLit(b.def, _stance));
		if (b.def->flags & TC_WEAPON_FACE) [self applyWeaponFace:b];	// 2026-11-08
		if (!strcmp(b.def->id, "radio")) [b setLogo:_editing ? nil : RadioLogo(s_radioStation)];	// batch 157: the station's own
		if (b.def->flags & TC_SOFTKEY)
			[b setSymbol:SoftKeySymbol(_editing ? 0 : _softKeyIcon) label:SoftKeyWord(_editing ? 0 : _softKeyIcon, _editing ? nil : _softKeyText)];
	}
	[self updatePrompts];
	// how much they show (2026-10-29, ControlsOpacity): the layout's buttons and the sticks; prompted ones at least half
	const CGFloat opacity = ControlsOpacity();
	for (TCButton *b in _buttons) b.restAlpha = b.hideMark == 2 ? MIN(opacity, 0.4f) : opacity;
	for (TCButton *b in _promptButtons) b.restAlpha = MAX(opacity, 0.5);
	_autoButton.restAlpha = _spinButton.restAlpha = _talkCircle.restAlpha = _hudChatCircle.restAlpha = opacity;
	for (UIView *v in @[ _stickHint, _stickBase, _stickKnob, _rstickHint, _rstickBase, _rstickKnob ]) v.alpha = opacity;
	[self releaseHiddenButtons];
	const bool stick = self.stickOn;
	_stickHint.center = self.stickHintCenter;
	_stickHint.hidden = !stick || !self.stickHintShown || !_stickBase.hidden;
	[self updateStickMode];
	_editButton.hidden = _cheatsButton.hidden = _editing || _controller || !IsMenu(_context);
	_chatButton.hidden = _cheatsButton.hidden || !_inSession;
	// 2026-11-01: voice chat's Talk and (2026-11-02) Chat while playing
	const bool playingInSession = !_editing && !_controller && _inSession && !IsMenu(_context) && _context != TOUCH_CONTEXT_HIDDEN &&
	                              _context != TOUCH_CONTEXT_CUTSCENE;
	_hudChatCircle.hidden = !playingInSession;
	_talkCircle.hidden = !playingInSession || !_micOn;
	[self updateTalkCircle];
	_doneButton.hidden = _resetButton.hidden = _contextButton.hidden = _customButton.hidden = _layoutButton.hidden = _editHint.hidden = !_editing;
	_keysButton.hidden = !_editing;	// 2026-11-13 (batch 153)
	_opacityButton.hidden = !_editing;
	UIButtonConfiguration *opacityCfg = _opacityButton.configuration;
	opacityCfg.title = [NSString stringWithFormat:@"Opacity: %d%%", (int)lroundf(ControlsOpacity() * 100)];
	_opacityButton.configuration = opacityCfg;
	_steerButton.hidden = !_editing || !Steers(kEditable[_editIndex]);
	UIButtonConfiguration *steerCfg = _steerButton.configuration;
	steerCfg.title = ArrowSteering() ? @"Steering: arrows" : @"Steering: stick";
	_steerButton.configuration = steerCfg;
	_gyroButton.hidden = _steerButton.hidden;
	UIButtonConfiguration *gyroCfg = _gyroButton.configuration;
	gyroCfg.title = GyroSteering() ? @"Gyro: on" : @"Gyro: off";
	_gyroButton.configuration = gyroCfg;
	UIButtonConfiguration *cfg = _contextButton.configuration;
	cfg.title = @(kLayouts[kEditable[_editIndex]].name);
	_contextButton.configuration = cfg;
	const int map = CustomMap(kEditable[_editIndex]);
	cfg = _customButton.configuration;
	cfg.title = [NSString stringWithFormat:@"Custom: %s", map >= 0 ? kCustomMaps[map].name : "none"];
	_customButton.configuration = cfg;
	NSMutableArray<NSString *> *keys = [NSMutableArray array];	// 2026-11-13 (batch 153): "Keys: F10, F7"
	for (int slot = 1; slot <= kTouchKeySlots; slot++)
		if (const char *name = TouchKeyName(slot)) [keys addObject:@(name)];
	cfg = _keysButton.configuration;
	cfg.title = keys.count ? [@"Keys: " stringByAppendingString:[keys componentsJoinedByString:@", "]] : @"Keys: none";
	_keysButton.configuration = cfg;
	for (UIButton *b in @[ _editButton, _cheatsButton, _chatButton, _doneButton, _resetButton, _contextButton, _customButton, _keysButton, _steerButton, _gyroButton, _layoutButton, _opacityButton ])
		FitOneLine(b);
	_editButton.center = [self pointFor:CGPointMake(self.narrow || self.portrait ? 0.30f : 0.10f, 0.92f)];	// narrow, upright: right of the d-pad
	_cheatsButton.center = CGPointMake(CGRectGetMaxX(_editButton.frame) + 10 + _cheatsButton.bounds.size.width / 2, _editButton.center.y);
	_chatButton.center = CGPointMake(CGRectGetMaxX(_cheatsButton.frame) + 10 + _chatButton.bounds.size.width / 2, _editButton.center.y);
	[self layoutSessionRow];
	// a controller in the pause menu: its View (Share) button opens the trainer; this says so, with the button's glyph.
	// Beside the overlay, not in it: the overlay hides itself while a controller is connected.
	_padTrainerButton.hidden = _editing || !_controller || !IsMenu(_context);
	if (!_padTrainerButton.hidden && self.superview)
	{
		if (_padTrainerButton.superview != self.superview) [self.superview addSubview:_padTrainerButton];
		else [self.superview bringSubviewToFront:_padTrainerButton];
		UIButtonConfiguration *padCfg = _padTrainerButton.configuration;
		NSString *glyph = MPPadSymbol(MPPadOptions) ?: s_hiddenForKeyboard ? @"cursorarrow.rays" : @"rectangle.on.rectangle";	// a mouse clicks it
		padCfg.image = [UIImage systemImageNamed:glyph withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
		padCfg.imagePadding = 7;
		_padTrainerButton.configuration = padCfg;
		FitOneLine(_padTrainerButton);
		_padTrainerButton.center = [self convertPoint:_editButton.center toView:self.superview];
	}
	// the edit bar, two rows: [context] [Custom] [Keys], then [Reset] [Opacity] [Share / Import] [Done]; of a few places, the one
	// covering the fewest of the layout's buttons (one under it couldn't be dragged), the first of equals
	const CGFloat gap = 12;
	NSArray<NSArray<UIButton *> *> *rows = _steerButton.hidden ? @[ @[ _contextButton, _customButton, _keysButton ], @[ _resetButton, _opacityButton, _layoutButton, _doneButton ] ]
	                                     : @[ @[ _contextButton, _customButton, _keysButton ], @[ _steerButton, _gyroButton ], @[ _resetButton, _opacityButton, _layoutButton, _doneButton ] ];	// batch 153: Keys
	static const CGPoint kBarPlaces[] = { { 0.40f, 0.30f }, { 0.55f, 0.06f }, { 0.40f, 0.52f }, { 0.55f, 0.30f }, { 0.28f, 0.30f }, { 0.50f, 0.70f } };
	const int places = _editing ? TC_N(kBarPlaces) : 1;
	CGPoint bar = CGPointZero;
	CGFloat y = 0;
	int bestPlace = 0, bestCovered = 1 << 30;
	for (int pass = 0; pass < 2; pass++)	// look, then lay it out where it's best
		for (int i = pass ? bestPlace : 0; i < (pass ? bestPlace + 1 : places); i++)
		{
			bar = [self pointFor:kBarPlaces[i]];
			y = bar.y;
			CGRect all = CGRectNull;
			for (NSArray<UIButton *> *row in rows)
			{
				CGFloat total = -gap;
				for (UIButton *b in row) total += b.bounds.size.width + gap;
				CGFloat x = bar.x - total / 2;
				for (UIButton *b in row)
				{
					b.center = CGPointMake(x + b.bounds.size.width / 2, y);
					x += b.bounds.size.width + gap;
					all = CGRectUnion(all, b.frame);
				}
				y += _contextButton.bounds.size.height + 10;
			}
			int covered = 0;
			for (TCButton *b in _buttons)
				if (!b.hidden && CGRectIntersectsRect(CGRectInset(all, -6, -6), b.frame)) covered++;
			if (!pass && covered < bestCovered) { bestCovered = covered; bestPlace = i; }
		}
	_editHint.center = CGPointMake(bar.x, y - _contextButton.bounds.size.height / 2 + 4);
	[self updateAutoPose];
	[self updateAutoSpin];
	[self updateLauncherBackdrop];
	self.hidden = _controller && !_editing;	// the launcher's edit mode with a controller connected
	[self publish];
}

// The prompted controls: a cyan rim and the prompt's words on the layout's own buttons, a row of buttons for the rest
- (void)updatePrompts
{
	const TCLayout &l = kLayouts[_shownContext];
	std::vector<TCPrompt> want;
	for (TCButton *b in _buttons) { b.prompted = NO; b.caption = nil; }
	if (!_editing && !_controller && l.promptsMax > 0)
		for (auto &gp : _gamePrompts)
		{
			const TCControl &want1 = gp.first;
			TCButton *own = nil;
			for (TCButton *b in _buttons)
				if (!b.hidden && !(b.def->flags & TC_PROMPTS) && b.control == want1) { own = b; break; }
			if (own)
			{
				own.prompted = YES;
				if (l.promptCaptions && !own.caption && gp.second) own.caption = gp.second;
				continue;
			}
			bool dup = false;
			for (auto &w : want) dup |= w.control == want1;
			if (dup || (int)want.size() >= l.promptsMax) continue;
			for (auto &p : _prompts)
				if (p.control == want1) { TCPrompt q = p; q.caption = gp.second; want.push_back(q); break; }
		}
	// the same controls as on screen: just move them (a finger may be on one)
	bool same = want.size() == (size_t)_promptButtons.count;
	for (size_t i = 0; same && i < want.size(); i++)
		same = _promptButtons[i].control == want[i].control
		       && (l.promptCaptions || [_promptButtons[i].inlineLabel ?: @"" isEqualToString:want[i].caption ?: @""]);
	const TCDef *anchorDef = NULL;
	for (int i = 0; i < l.count; i++) if (l.defs[i].flags & TC_PROMPTS) anchorDef = &l.defs[i];
	if (!same)
	{
		for (TCButton *b in _promptButtons)
		{
			for (UITouch *t in _touches)	// a finger on a prompted button that goes: it lets go
			{
				TCTouch *tc = [_touches objectForKey:t];
				if (tc.button == b) { tc.role = ROLE_NONE; tc.buttons = 0; tc.trigger = 0; tc.axis = 0; }
			}
			[b removeFromSuperview];
		}
		[_promptButtons removeAllObjects];
		CGPoint offset = CGPointZero;
		float scale = 1;
		if (anchorDef) Saved(_shownContext, anchorDef, &offset, &scale);
		const CGFloat size = (anchorDef ? anchorDef->size : 50) * scale;
		for (auto &p : want)
		{
			NSString *inside = l.promptCaptions ? nil : p.caption;
			NSString *symbol = p.symbol, *glyph = p.glyph;
			NSString *named = glyph ? PromptSymbol(p.caption) : nil;	// a face / shoulder button: an icon for its words
			if (named) { symbol = named; glyph = nil; }
			TCButton *b = [[TCButton alloc] initWithSize:size control:p.control symbol:symbol glyph:glyph label:inside
			                                       badge:symbol != nil && !HideTags()];
			b.inlineLabel = inside;
			if (inside && symbol) [b letLabelSpill:8];
			b.prompted = YES;
			b.restAlpha = MAX(ControlsOpacity(), 0.5f);
			[self insertSubview:b belowSubview:_editButton];
			[_promptButtons addObject:b];
		}
	}
	for (size_t i = 0; i < want.size(); i++) _promptButtons[i].caption = l.promptCaptions ? want[i].caption : nil;
	if (!anchorDef || !_promptButtons.count) return;
	// rows of promptsPerRow in the prompts' order, a pair kept together; a row that grows to the left ends at the anchor
	std::vector<int> rowOf(want.size()), colOf(want.size()), rowCount;
	int row = 0, col = 0;
	for (size_t i = 0; i < want.size(); i++)
	{
		int groupLeft = 0;
		for (size_t j = i; j < want.size() && want[j].group == want[i].group; j++) groupLeft++;
		const bool groupStart = i == 0 || want[i - 1].group != want[i].group;
		if (col > 0 && (col >= l.promptsPerRow || (groupStart && col + groupLeft > l.promptsPerRow)))
		{
			row++;
			col = 0;
		}
		rowOf[i] = row;
		colOf[i] = col++;
		rowCount.resize(row + 1);
		rowCount[row] = col;
	}
	CGPoint offset;
	float scale;
	Saved(_shownContext, anchorDef, &offset, &scale);
	const CGPoint a = [self anchorFor:anchorDef];
	const CGFloat size = anchorDef->size * scale, step = size + (l.promptCaptions ? kPromptGap : 2);
	const bool right = (anchorDef->flags & TC_GROW_RIGHT) || self.portrait;	// the vertical mode's row: top left, see kPortraitPlaces
	const CGFloat rowStep = self.portrait ? fabsf(l.promptsRowStep) : l.promptsRowStep;
	for (size_t i = 0; i < want.size(); i++)
	{
		const CGFloat x = right ? colOf[i] * step : -(rowCount[rowOf[i]] - 1 - colOf[i]) * step;
		_promptButtons[i].center = CGPointMake(a.x + offset.x + x, a.y + offset.y + rowOf[i] * rowStep);
	}
}

// A control that leaves the screen under a finger lets go of what it held (a hidden view never hears the finger
// lift). A context change keeps them: the finger holding Weapons is what keeps the weapon wheel open.
- (void)releaseHiddenButtons
{
	for (UITouch *t in _touches)
	{
		TCTouch *tc = [_touches objectForKey:t];
		if (tc.role == ROLE_BUTTON && tc.button && tc.button.hidden)
		{
			if (tc.button == _talkCircle && compat_VoiceTalkMode() == VOICE_TALK_PUSH) [self talkUp];
			tc.button.pressed = NO;
			tc.role = ROLE_NONE;
			tc.buttons = 0;
			tc.trigger = 0;
			tc.axis = 0;
		}
	}
}

- (void)layoutSubviews { [super layoutSubviews]; [self refresh]; }

- (void)setContext:(int)context
{
	if (context == _context) return;
	if (_context == TOUCH_CONTEXT_BROWSER) [self leavePage];
	_context = context;
	[self refresh];
}

- (void)setFeatures:(unsigned)features
{
	if (features == _features) return;
	_features = features;
	if (!(features & TOUCH_FEATURE_STICK_GAME) && _autoPose)	// the yoga's script ended
	{
		_autoPose = false;
		[self hidePoseKnobs];
	}
	if (!(features & TOUCH_FEATURE_STICK_GAME))	// ... or By the Book's
		_autoSpin = false;
	[self refresh];
}

// The phone's left soft key (game batch 73)
- (void)setSoftKeyIcon:(int)icon text:(NSString *)text
{
	if (icon == _softKeyIcon && (text == _softKeyText || [text isEqualToString:_softKeyText])) return;
	_softKeyIcon = icon;
	_softKeyText = [text copy];
	[self refresh];
}

// The game's prompt lines (see TCPrompt above)
- (void)setPromptText:(NSString *)text
{
	_gamePrompts.clear();
	_prompts.clear();
	const TCLayout &l = kLayouts[_context];
	NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
	// a stick in every direction (LSTICK_ALL 17, LSTICK_ROTATE 20, RSTICK_ALL 26, RSTICK_ROTATE 29), both triggers (35, 37)
	bool left = false, right = false, rotate = false, lt = false, rt = false;
	for (NSString *line in lines)
	{
		const int icon = [line componentsSeparatedByString:@"\t"].count >= 3 ? line.intValue : -1;
		left |= icon == 17 || icon == 20;
		right |= icon == 26 || icon == 29;
		rotate |= icon == 29;	// game batch 88: By the Book's "Rotate ~PAD_RSTICK_ROTATE~ to pull it out."
		lt |= icon == 35;
		rt |= icon == 37;
	}
	_leftStickPrompt = left;
	_rightStickPrompt = right;
	_rotatePrompt = rotate;
	int lineNo = 0;
	for (NSString *line in lines)
	{
		lineNo++;
		NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
		if (f.count < 3 || !f[0].length) continue;
		NSString *words = [f[1] isEqualToString:@"H"] ? HelpCaption(f[2]) : CleanText(f[2]);
		if (!words.length) words = nil;
		// with the right stick asked for too (a minigame), the sticks are sticks (rightStickMode), not arrow buttons
		std::vector<TCPrompt> ps = PromptsForIcon(f[0].intValue, l.stick || (left && right), l.look == LOOK_CAMERA || right);
		for (size_t i = 0; i < ps.size(); i++)
		{
			bool seen = false;
			for (auto &g : _gamePrompts)
				if (g.first == ps[i].control) { seen = true; if (!g.second && words && i == 0) g.second = words; }
			if (seen) continue;
			_gamePrompts.push_back({ ps[i].control, i == 0 ? words : nil });	// a pair's words go on its first
			ps[i].group = lineNo;
			_prompts.push_back(ps[i]);
		}
	}
	// 2026-11-08: what's prompted now keeps its button up a while (TC_PROMPT_SHOWS)
	const double lingerUntil = Now() + kPromptLinger;
	for (auto &g : _gamePrompts)
	{
		const uint64_t key = ControlKey(g.first);
		bool found = false;
		for (auto &u : _promptedUntil)
			if (u.first == key) { u.second = lingerUntil; found = true; }
		if (!found) _promptedUntil.push_back({ key, lingerUntil });
	}
	if (lt && rt)
	{
		// both triggers at once (the yoga's breathing, By the Book's clips): one button for a thumb
		TCPrompt both = Prompt(0, 3, 0, nil, @"LT+RT");
		both.group = ++lineNo;
		_gamePrompts.push_back({ both.control, @"Both triggers" });
		_prompts.push_back(both);
	}
	[self refresh];
}

- (void)setControllerPresent:(bool)present
{
	if (present == _controller) return;
	_controller = present;
	s_controllerPresent = present;
	if (present) { [self cancelAll]; [_latched removeAllObjects]; _leftHeld = _rightHeld = false; }
	[self refresh];
}

// ---- the pad state from the touches
// One press of the d-pad for a step along a script's row of cards: down for a few of the game's frames and up for as long, or it
// would read as one press. A finger that lifted lets its steps go: the mod picks on the wheel button's release.
- (void)cardsStep:(TCTouch *)tc
{
	if (tc.cardsBusy || !tc.cardsWant) return;
	tc.cardsBusy = YES;
	tc.cardsPress = tc.cardsWant > 0 ? MACPAD_DPAD_RIGHT : MACPAD_DPAD_LEFT;
	tc.cardsWant += tc.cardsWant > 0 ? -1 : 1;
	[self publish];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCardPress * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		tc.cardsPress = 0;
		[self publish];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCardPress * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			tc.cardsBusy = NO;
			[self cardsStep:tc];
		});
	});
}

- (void)publish
{
	uint16_t buttons = 0;
	uint8_t lt = 0, rt = 0;
	float lx = 0, ly = 0, axisLX = 0, axisLY = 0, axisRX = 0, axisRY = 0;
	bool lookDown = false;
	int8_t pageDir = 0, repeatAxis = 0;
	uint16_t repeatButtons = 0;
	double repeatSince = 0;
	for (UITouch *t in _touches)
	{
		TCTouch *tc = [_touches objectForKey:t];
		buttons |= tc.buttons | tc.cardsPress;
		if (tc.role == ROLE_LOOK && _shownContext >= 0 && kLayouts[_shownContext].look == LOOK_CAMERA) lookDown = true;
		if (tc.role == ROLE_LOOK && tc.lookHeld) buttons |= MACPAD_RIGHT_THUMB;	// 2026-11-01: hold to look behind
		if (tc.role == ROLE_BUTTON && tc.shootLook) lookDown = true;	// 2026-11-02: Shoot slid, aiming
		if (tc.trigger == 1 || tc.trigger == 3) lt = 255;	// 3: LT+RT
		if (tc.trigger == 2 || tc.trigger == 3) rt = 255;
		switch (abs(tc.axis))
		{
		case AXIS_LX: axisLX = tc.axis > 0 ? 1 : -1; break;
		case AXIS_LY: axisLY = tc.axis > 0 ? 1 : -1; break;
		case AXIS_RX: axisRX = tc.axis > 0 ? 1 : -1; break;
		case AXIS_RY: axisRY = tc.axis > 0 ? 1 : -1; break;
		case AXIS_PAGE: pageDir = tc.axis > 0 ? 1 : -1; break;
		}
		if (tc.role == ROLE_BUTTON && tc.button.def && (tc.button.def->flags & TC_REPEAT) && (tc.buttons || tc.axis))
		{
			repeatButtons |= tc.buttons;
			if (abs(tc.axis) == AXIS_LX || abs(tc.axis) == AXIS_LY) repeatAxis = (int8_t)abs(tc.axis);
			repeatSince = MAX(repeatSince, tc.startTime);	// the latest finger's rhythm
		}
		if (tc.role == ROLE_STICK)
		{
			const CGFloat dx = tc.last.x - tc.start.x, dy = tc.last.y - tc.start.y;
			const CGFloat len = hypot(dx, dy), s = len > kStickRadius ? kStickRadius / len : 1;
			lx = dx * s / kStickRadius;
			ly = -dy * s / kStickRadius;
		}
	}
	if (_leftHeld && ![self hasRole:ROLE_STICK])	// hold mode: where the finger left it
	{
		lx = _leftHeldValue.x;
		ly = _leftHeldValue.y;
	}
	if (axisLX) lx = axisLX;	// a held arrow button wins over the stick on its axis
	if (axisLY) ly = axisLY;
	if (self.autoPoseOn)	// the yoga: both sticks where the pose on screen wants them
	{
		if (_targetLeft >= 0)
		{
			const CGPoint d = PoseDirection(_targetLeft);
			lx = d.x;
			ly = d.y;
		}
		if (_targetRight >= 0)
		{
			const CGPoint d = PoseDirection(_targetRight);
			axisRX = d.x;
			axisRY = d.y;
		}
	}
	if (!_editing)
		for (NSNumber *n in _latched.allValues)
		{
			buttons |= n.unsignedIntValue & 0xffff;
			if ((n.unsignedIntValue >> 16) == 1) lt = 255;
			if ((n.unsignedIntValue >> 16) == 2) rt = 255;
		}
	// batch 157: Sprint with the stick at its rim (the launcher's Sprint: Auto), on foot and not aiming (after the latched Aim)
	if (SprintMode() == 2 && _shownContext == TOUCH_CONTEXT_ON_FOOT && !_editing && !lt && hypot(lx, ly) >= 0.95)
		buttons |= MACPAD_A;
	os_unfair_lock_lock(&s_padLock);
	s_pad.buttons = buttons;
	s_pad.lt = lt;
	s_pad.rt = rt;
	s_pad.aimingOnFoot = lt && _shownContext == TOUCH_CONTEXT_ON_FOOT && !_editing;
	if (!s_pad.aimingOnFoot) s_pad.flickUntil = 0;
	s_pad.lx = lx;
	s_pad.ly = ly;
	s_pad.axisRX = axisRX;
	s_pad.axisRY = axisRY;
	s_pad.lookDown = lookDown;
	if (!lookDown && (_shownContext < 0 || kLayouts[_shownContext].look != LOOK_CAMERA)) s_pad.lookDX = s_pad.lookDY = 0;	// nothing left over for later
	s_pad.repeatButtons = repeatButtons;
	s_pad.repeatAxis = repeatAxis;
	s_pad.repeatSince = repeatSince;
	const bool spin = self.autoSpinOn;
	if (spin && s_pad.spinTurns <= 0) s_pad.spinSince = Now();	// from up, as the knob starts
	s_pad.spinTurns = spin ? kSpinTurns : 0;
	if (pageDir != s_pad.pageDir)
	{
		ScrollAdvanceLocked(Now());	// what the old state moved, from the last take until now
		s_pad.pageDir = pageDir;
	}
	s_pad.active = !_controller;	// stays connected while editing (nothing pressed): no unplugged pad for the game
	os_unfair_lock_unlock(&s_padLock);
}

// ---- the browser's page (game batch 71)
// Stage pixels per point, up and down: the stage's height on screen is the game's rectangle (compat_SetTouchPointerRect)
- (CGFloat)pagePixelsPerPoint
{
	const CGFloat h = s_stageRect.size.height * self.gameRect.size.height;
	return h > 1 ? kStageH / h : 1;
}
// The mouse at the stage's spot under p: the game takes its position over the whole screen and the browser puts its
// pointer at that fraction of its stage, so the point is mapped from the stage's rectangle to the screen (clamped to
// it). nudge: a little relative motion too, which makes the game take the mouse as the input in use (IS_USING_CURSOR),
// so the browser shows its pointer there at once.
- (CGPoint)pointerAt:(CGPoint)p type:(int)type nudge:(bool)nudge
{
	const CGRect g = self.gameRect;	// the point the mouse gets is the game view's own (the vertical mode's is a strip)
	if (g.size.width < 1 || g.size.height < 1) return p;
	const CGFloat u = ((p.x - g.origin.x) / g.size.width - s_stageRect.origin.x) / s_stageRect.size.width;
	const CGFloat v = ((p.y - g.origin.y) / g.size.height - s_stageRect.origin.y) / s_stageRect.size.height;
	const CGPoint q = CGPointMake(MAX(0, MIN(1, u)) * g.size.width, MAX(0, MIN(1, v)) * g.size.height);
	macwin_touch_mouse(type, q.x, q.y, nudge ? 1 : 0, 0);
	return q;
}
// The vertical mode: only a finger on the game's view points at the page (one below it only drags it)
- (bool)onPage:(CGPoint)p { return !self.portrait || CGRectContainsPoint(s_portraitGame, p); }
// A tap: the left button at the pointer, let go kClickSeconds later (the game reads its state once a frame)
- (void)clickAt:(CGPoint)p
{
	if (![self onPage:p]) return;
	const CGPoint q = [self pointerAt:p type:MW_MOUSEDOWN nudge:false];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kClickSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		macwin_touch_mouse(MW_MOUSEUP, q.x, q.y, 0, 0);
	});
}
// The page moved by a finger's dy points (down +): the page follows it (stage pixels, + down the page)
- (void)dragPage:(CGFloat)dy
{
	os_unfair_lock_lock(&s_padLock);
	s_pad.scrollPx -= (float)(dy * self.pagePixelsPerPoint);
	os_unfair_lock_unlock(&s_padLock);
}
- (void)flingPage:(CGFloat)speedY
{
	float v = (float)(-speedY * self.pagePixelsPerPoint);
	v = MAX(-kFlingMax, MIN(kFlingMax, v));
	os_unfair_lock_lock(&s_padLock);
	ScrollAdvanceLocked(Now());
	s_pad.flingV = fabsf(v) > 150 ? v : 0;	// a slow lift isn't a flick
	os_unfair_lock_unlock(&s_padLock);
}
- (void)stopPage
{
	os_unfair_lock_lock(&s_padLock);
	ScrollAdvanceLocked(Now());
	s_pad.flingV = 0;
	os_unfair_lock_unlock(&s_padLock);
}
// The browser went: fingers on the page do nothing more, a flick stops
- (void)leavePage
{
	for (UITouch *t in _touches)
	{
		TCTouch *tc = [_touches objectForKey:t];
		if (tc.role == ROLE_POINTER || tc.role == ROLE_SCROLL) tc.role = ROLE_NONE;
	}
	[self stopPage];
}

// While aiming on foot: a sideways flick on the look area (see kFlickSpeed) is the right stick pushed full over for
// kFlickSeconds, the next target to that side
- (void)aimFlick:(TCTouch *)tc dx:(CGFloat)dx dt:(double)dt now:(double)now
{
	if (!s_pad.aimingOnFoot)
	{
		tc.flickX = 0;
		tc.flickSpent = NO;
		return;
	}
	tc.speedX = 0.6f * dx / dt + 0.4f * tc.speedX;
	const CGFloat speed = fabs(tc.speedX);
	if (speed < kFlickSpeed * 0.5f)
		tc.flickSpent = NO;	// slowed down: the next stroke may flick
	if (speed < kFlickSpeed || (tc.flickX != 0 && (dx > 0) != (tc.flickX > 0)))
		tc.flickX = 0;
	if (speed < kFlickSpeed || tc.flickSpent)
		return;
	tc.flickX += dx;
	if (fabs(tc.flickX) < kFlickDistance)
		return;
	os_unfair_lock_lock(&s_padLock);
	s_pad.flickDir = tc.flickX > 0 ? 1 : -1;
	s_pad.flickUntil = now + kFlickSeconds;
	os_unfair_lock_unlock(&s_padLock);
	tc.flickX = 0;
	tc.flickSpent = YES;
}

- (void)setLookX:(float)x y:(float)y point:(bool)point
{
	os_unfair_lock_lock(&s_padLock);
	s_pad.rx = x;
	s_pad.ry = y;
	s_pad.lookPoint = point;
	s_pad.lookTime = Now();
	os_unfair_lock_unlock(&s_padLock);
}

- (TCButton *)buttonAt:(CGPoint)p
{
	TCButton *best = nil;
	CGFloat bestD = 1e9;
	for (NSArray<TCButton *> *list in @[ _buttons, _promptButtons, @[ _autoButton, _spinButton, _talkCircle, _hudChatCircle ] ])
		for (TCButton *b in list)
		{
			if (b.hidden) continue;
			const CGFloat d = hypot(p.x - b.center.x, p.y - b.center.y);
			if (d <= b.bounds.size.width * 0.5f + 10 && d < bestD) { best = b; bestD = d; }	// a little slack around each
		}
	return best;
}

// 2026-11-10: the edit mode's - / + corner under a finger, the nearest of them
- (TCButton *)hideMarkAt:(CGPoint)p
{
	TCButton *best = nil;
	CGFloat bestD = 16;
	for (TCButton *b in _buttons)
	{
		if (b.hidden || !b.hideMark) continue;
		const CGFloat d = hypot(p.x - (b.center.x - b.bounds.size.width * 0.36f), p.y - (b.center.y - b.bounds.size.width * 0.36f));
		if (d <= bestD) { best = b; bestD = d; }
	}
	return best;
}

// Touches the overlay doesn't want (the pause menu or the brightness screen outside its buttons, nothing on screen) go
// to the game's view, which turns them into the mouse. The browser's page stays here: a drag mustn't click.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
	if (self.hidden) return nil;
	UIView *hit = [super hitTest:point withEvent:event];
	if (hit && hit != self) return hit;	// the edit mode's UIKit controls
	if (_editing) return self;
	if (_shownContext == TOUCH_CONTEXT_HIDDEN || IsMenu(_shownContext) || _shownContext == TOUCH_CONTEXT_CALIBRATION)
		return [self buttonAt:point] ? self : nil;
	return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	const double now = Now();
	for (UITouch *t in touches)
	{
		const CGPoint p = [t locationInView:self];
		TCTouch *tc = [TCTouch new];
		tc.start = tc.last = p;
		tc.startTime = tc.lastTime = now;
		TCButton *b = [self buttonAt:p];
		const TCLayout &l = kLayouts[_shownContext];
		if (_editing)
		{
			if (TCButton *corner = [self hideMarkAt:p]) b = corner;	// 2026-11-10: over whichever button's middle is nearer (Custom over Crouch)
			if (!b || !b.def) continue;
			tc.role = ROLE_DRAG;
			tc.button = b;
			b.pressed = YES;
		}
		else if (b)
		{
			const TCDef *def = b.def;
			tc.role = ROLE_BUTTON;
			tc.button = b;
			b.pressed = YES;
			if (b == _autoButton)
				[self toggleAutoPose];
			else if (b == _spinButton)
				[self toggleAutoSpin];
			else if (b == _talkCircle)	// held (push to talk) or a tap on / off (toggle)
			{
				if (compat_VoiceTalkMode() == VOICE_TALK_TOGGLE) compat_VoiceTalkToggle();
				else voice_push_to_talk(true);
				[self updateTalkCircle];
			}
			else if (b == _hudChatCircle)
				[self showChat];
			else if (def && ((def->flags & TC_TOGGLE) || (!strcmp(def->id, "run") && SprintMode() == 1)))	// batch 157: Sprint latched
			{
				NSString *key = LatchKey(_shownContext, def);
				if (_latched[key]) [_latched removeObjectForKey:key];
				else _latched[key] = @(b.control.buttons | (b.control.trigger << 16));
				[self refresh];	// the aiming-only controls come and go
			}
			else if (def && (def->flags & TC_STANCE))	// 2026-11-05: the game crouches or lies down (game batch 135)
				compat_StanceTap(strcmp(def->id, "prone") ? 1 : 2);
			else if (def && (def->flags & TC_MENYOO))	// 2026-11-10
				MenyooToggle();
			else if (def && (def->flags & TC_TRAINER))	// 2026-11-10: once this touch is handled: the sheet going up cancels the touches
				dispatch_async(dispatch_get_main_queue(), ^{ [self showCheats]; });
			else if (def && (def->flags & TC_POWER))	// 2026-11-09: as the trainer's Do it now rows
				compat_TrainerQueueCommand(strcmp(def->id, "toss") ? "power shockwave" : "power toss");
			else if (def && (def->flags & TC_GUARD))	// 2026-11-13: as the trainer's Bodyguards rows
				compat_TrainerQueueCommand(!strcmp(def->id, "guardhold") ? "guards hold" : !strcmp(def->id, "guardattack") ? "guards attack" : "guards follow");
			else if (def && (def->flags & TC_WAYPOINT))	// 2026-11-13
				compat_TrainerQueueCommand("teleport waypoint");
			else if (def && (def->flags & TC_INTERACT))	// batch 158: the game's own interaction menu where it runs (the trainer's page otherwise)
				compat_TrainerQueueCommand("interact menu");
			else if (def && (def->flags & TC_INVENTORY))	// batch 157
				dispatch_async(dispatch_get_main_queue(), ^{ [self showInventoryWheel]; });
			else if (def && (def->flags & TC_KEY))	// 2026-11-13 (batch 153): down now, up when the finger lifts
			{
				if (const int vk = TouchKeyVk(TouchKeySlot(def)))
				{
					SendTouchKey(vk, true);
					tc.keyVk = vk;
				}
			}
			else
			{
				tc.buttons = b.control.buttons;
				tc.trigger = b.control.trigger;
				tc.axis = b.control.axis;
			}
		}
		else if (_shownContext == TOUCH_CONTEXT_BROWSER)
		{
			// the page, one finger at a time: the pointer goes under it now; lifted where it landed, it clicks there;
			// dragged, it moves the page (touchesMoved). Landing stops a flick, as on any iOS page.
			if ([self hasRole:ROLE_POINTER] || [self hasRole:ROLE_SCROLL]) continue;
			tc.role = ROLE_POINTER;
			[self stopPage];
			if ([self onPage:p]) [self pointerAt:p type:MW_MOUSEMOVE nudge:true];
		}
		else if (_shownContext == TOUCH_CONTEXT_ON_FOOT && (_features & TOUCH_FEATURE_SCOPE) && ![self hasRole:ROLE_PINCH]
		         && ([self touchWithRole:ROLE_LOOK] || [self touchWithRole:ROLE_STICK]))
		{
			// a second finger while scoped: the two pinch the zoom (game batch 63) instead of looking or walking
			TCTouch *other = [self touchWithRole:ROLE_LOOK] ?: [self touchWithRole:ROLE_STICK];
			if (other.role == ROLE_STICK)
			{
				_stickBase.hidden = _stickKnob.hidden = YES;
				_stickHint.hidden = !self.stickHintShown;
			}
			else
				[self setLookX:0 y:0 point:false];
			other.role = ROLE_PINCH;
			tc.role = ROLE_PINCH;
			_pinchDistance = hypot(p.x - other.last.x, p.y - other.last.y);
		}
		else if (self.autoPoseOn && (CGRectContainsPoint(self.stickZone, p) || p.x > self.rightSideX))
			continue;	// Auto pose holds the sticks: a finger on either does nothing
		else if (self.autoSpinOn && (CGRectContainsPoint(self.stickZone, p) || p.x > self.rightSideX))
			continue;	// Auto rotate turns the right stick: so does a finger on it
		else if (self.rotateMode && ![self hasRole:ROLE_RSTICK] && CGRectContainsPoint(self.stickZone, p))
		{
			// By the Book's tooth: the right stick where the left one is (the right thumb holds RT)
			tc.role = ROLE_RSTICK;
			[self moveRightStickTo:p base:p];
			_rstickBase.hidden = _rstickKnob.hidden = NO;
			_rstickHint.hidden = YES;
		}
		else if (self.stickOn && CGRectContainsPoint(self.stickZone, p) && ![self hasRole:ROLE_STICK])
		{
			tc.role = ROLE_STICK;
			if (_leftHeld)
			{
				// hold mode: moved again from the same centre (the knob jumps to the finger)
				tc.start = _leftHeldBase;
				_leftHeld = false;
				CGFloat dx = p.x - tc.start.x, dy = p.y - tc.start.y;
				const CGFloat len = hypot(dx, dy);
				if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
				_stickBase.center = tc.start;
				_stickKnob.center = CGPointMake(tc.start.x + dx, tc.start.y + dy);
			}
			else if (StaticStick())	// 2026-11-07: the static stick: deflected from its ring's centre, not centred on the finger
			{
				tc.start = self.stickHintCenter;
				CGFloat dx = p.x - tc.start.x, dy = p.y - tc.start.y;
				const CGFloat len = hypot(dx, dy);
				if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
				_stickBase.center = tc.start;
				_stickKnob.center = CGPointMake(tc.start.x + dx, tc.start.y + dy);
			}
			else
				_stickBase.center = _stickKnob.center = p;
			_stickBase.hidden = _stickKnob.hidden = NO;
			_stickHint.hidden = YES;
		}
		else if (self.rightStickMode && ![self hasRole:ROLE_RSTICK] && p.x > CGRectGetMaxX(self.stickZone)
		         && p.x > self.rightSideX)
		{
			// the right stick a minigame reads (rightStickMode): centred where the finger lands, or where it was held
			tc.role = ROLE_RSTICK;
			tc.start = _rightHeld ? _rightHeldBase : p;
			_rightHeld = false;
			[self moveRightStickTo:p base:tc.start];
			_rstickBase.hidden = _rstickKnob.hidden = NO;
			_rstickHint.hidden = YES;
		}
		else if (l.stick && CGRectContainsPoint(self.minimapRect, p))
			tc.role = ROLE_MAP_TAP;	// pauses on release, unless it turns into a camera drag
		else if (l.look != LOOK_NONE && ![self hasRole:ROLE_LOOK])
		{
			tc.role = ROLE_LOOK;
			if (l.look == LOOK_CAMERA && HoldToLookIn(_shownContext, s_pad.aimingOnFoot))	// 2026-11-01: still there in a moment: R3
				[self performSelector:@selector(lookHoldCheck) withObject:nil afterDelay:kHoldLookSeconds + 0.01];
		}
		else
			continue;
		[_touches setObject:tc forKey:t];
	}
	[self publish];
}
// 2026-11-01: the look area's finger held still since it came down: R3 (Look Behind) until it lifts
- (void)lookHoldCheck
{
	TCTouch *tc = [self touchWithRole:ROLE_LOOK];
	if (!tc || tc.lookHeld || tc.lookMoved || _editing || Now() - tc.startTime < kHoldLookSeconds || !HoldToLookIn(_shownContext, s_pad.aimingOnFoot)) return;
	tc.lookHeld = YES;
	[self publish];
}

- (TCTouch *)touchWithRole:(int)role
{
	for (UITouch *t in _touches) if ([_touches objectForKey:t].role == role) return [_touches objectForKey:t];
	return nil;
}

// 2026-11-05 (a tester: "add a toggle option to turn off the function of sliding the screen for aiming while holding the
// fire button": a finger resting on Shoot moved the crosshair): the launcher's Aim by Sliding Shoot, on unless switched off
static bool FireSlideAims()
{
	id v = [NSUserDefaults.standardUserDefaults objectForKey:@"fireSlideAims"];
	return !v || [v boolValue];
}
// 2026-11-02: a held button that aims when its finger slides: Shoot / Attack (the right trigger) on foot, in a car.
// The evening (the user: "do the camera movement while pressing shoot button in car too"): a driver's Shoot is the
// right shoulder (RB: the right trigger is Gas there), which the trigger test had left out
- (bool)shootAims:(TCTouch *)tc
{
	const TCDef *def = tc.button.def;
	return FireSlideAims() && def && (def->trigger == 2 || def->buttons == MACPAD_RIGHT_SHOULDER) && (!strcmp(def->id, "fire") || !strcmp(def->id, "fire2")) &&
	       _shownContext >= 0 && _shownContext != TOUCH_CONTEXT_AIRCRAFT && kLayouts[_shownContext].look == LOOK_CAMERA;
}

- (bool)hasRole:(int)role
{
	for (UITouch *t in _touches) if ([_touches objectForKey:t].role == role) return true;
	return false;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
	for (UITouch *t in touches)
	{
		TCTouch *tc = [_touches objectForKey:t];
		if (!tc) continue;
		const CGPoint p = [t locationInView:self];
		const double now = Now();
		const bool pastSlop = hypot(p.x - tc.start.x, p.y - tc.start.y) > kTapSlop;
		if (tc.role == ROLE_MAP_TAP && pastSlop)
			tc.role = [self hasRole:ROLE_LOOK] ? ROLE_NONE : ROLE_LOOK;
		if (tc.role == ROLE_POINTER && pastSlop)
		{
			// a drag, not a tap: the page follows the finger from where it landed (the pointer stays there)
			tc.role = ROLE_SCROLL;
			tc.last = tc.start;
			tc.lastTime = tc.startTime;
		}
		if (tc.role == ROLE_STICK)
		{
			CGFloat dx = p.x - tc.start.x, dy = p.y - tc.start.y;
			const CGFloat len = hypot(dx, dy);
			if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
			_stickKnob.center = CGPointMake(tc.start.x + dx, tc.start.y + dy);
		}
		else if (tc.role == ROLE_RSTICK)
			[self moveRightStickTo:p base:tc.start];
		else if (tc.role == ROLE_POINTER && [self onPage:tc.start])
			[self pointerAt:p type:MW_MOUSEMOVE nudge:false];	// still a tap: the pointer stays under the finger
		else if (tc.role == ROLE_SCROLL)
		{
			[self dragPage:p.y - tc.last.y];
			const double dt = MAX(now - tc.lastTime, 1.0 / 240);
			tc.speedY = 0.6f * (p.y - tc.last.y) / dt + 0.4f * tc.speedY;
		}
		else if (tc.role == ROLE_LOOK)
		{
			if (!tc.lookMoved && hypot(p.x - tc.start.x, p.y - tc.start.y) > kHoldLookSlop) tc.lookMoved = YES;	// 2026-11-01
			if (kLayouts[_shownContext].look == LOOK_POINT)
				[self setLookX:(p.x - tc.start.x) / kLookPointFull y:-(p.y - tc.start.y) / kLookPointFull point:true];
			else
			{
				// the camera takes the movement itself (compat_TouchLookTake); the stick is for anything else reading it
				const float sensitivity = LookSensitivity();
				os_unfair_lock_lock(&s_padLock);
				s_pad.lookDX += (p.x - tc.last.x) * sensitivity;
				s_pad.lookDY -= (p.y - tc.last.y) * sensitivity;
				os_unfair_lock_unlock(&s_padLock);
				const double dt = MAX(now - tc.lastTime, 1.0 / 240);
				[self setLookX:(p.x - tc.last.x) / dt / kLookSpeedFull y:-(p.y - tc.last.y) / dt / kLookSpeedFull point:false];
				[self aimFlick:tc dx:p.x - tc.last.x dt:dt now:now];
			}
		}
		else if (tc.role == ROLE_BUTTON && (tc.shootLook || (pastSlop && [self shootAims:tc])))
		{
			// 2026-11-02 (the user: "the camera to move using the Shoot button itself while I keep pressing and holding it,
			// so that aiming and shooting become easier ... When you are in driving it's more difficult"): a finger on
			// Shoot / Attack that slides moves the camera as the look area does, the trigger still held. On foot and in
			// cars (drive-bys), not aircraft (their guns point where the aircraft does)
			tc.shootLook = YES;
			const float sensitivity = LookSensitivity();
			os_unfair_lock_lock(&s_padLock);
			s_pad.lookDX += (p.x - tc.last.x) * sensitivity;
			s_pad.lookDY -= (p.y - tc.last.y) * sensitivity;
			os_unfair_lock_unlock(&s_padLock);
			const double dt = MAX(now - tc.lastTime, 1.0 / 240);
			[self setLookX:(p.x - tc.last.x) / dt / kLookSpeedFull y:-(p.y - tc.last.y) / dt / kLookSpeedFull point:false];
		}
		else if (tc.role == ROLE_BUTTON && kLayouts[_shownContext].look == LOOK_POINT && ![self hasRole:ROLE_LOOK] && !tc.button.superview)
		{
			// the finger holding the button that opened a wheel (Weapons, Radio, Switch) picks the slot by sliding; its
			// button went with the context change (the wheel's own ◀ ▶ don't steer)
			tc.steering = YES;
			if (_features & TOUCH_FEATURE_SCRIPT_CARDS)
			{
				// batch 132: a row of cards has no direction to point in, only left and right: a step every so many points
				const int at = (int)lround((p.x - tc.start.x) / kCardStep);
				tc.cardsWant += at - tc.cardsAt;
				tc.cardsAt = at;
				[self cardsStep:tc];
			}
			else
				[self setLookX:(p.x - tc.start.x) / kLookPointFull y:-(p.y - tc.start.y) / kLookPointFull point:true];
		}
		else if (tc.role == ROLE_DRAG && (tc.moved || pastSlop))
		{
			tc.moved = YES;
			tc.button.center = CGPointMake(tc.button.center.x + p.x - tc.last.x, tc.button.center.y + p.y - tc.last.y);
		}
		tc.last = p;
		tc.lastTime = now;
	}
	// the pinch: the zoom grows with the fingers' distance (a factor of 2 apart = 2x zoom)
	TCTouch *pinch[2] = { nil, nil };
	int n = 0;
	for (UITouch *t in _touches)
		if ([_touches objectForKey:t].role == ROLE_PINCH && n < 2) pinch[n++] = [_touches objectForKey:t];
	if (n == 2)
	{
		const CGFloat d = hypot(pinch[0].last.x - pinch[1].last.x, pinch[0].last.y - pinch[1].last.y);
		if (_pinchDistance > 20 && d > 20)
		{
			os_unfair_lock_lock(&s_padLock);
			s_pad.zoomLog += logf((float)(d / _pinchDistance));
			os_unfair_lock_unlock(&s_padLock);
		}
		_pinchDistance = d;
	}
	[self publish];
}

- (void)endTouches:(NSSet<UITouch *> *)touches cancelled:(bool)cancelled
{
	bool rebuild = false;
	for (UITouch *t in touches)
	{
		TCTouch *tc = [_touches objectForKey:t];
		if (!tc) continue;
		if (tc.keyVk)	// 2026-11-13 (batch 153): a key button's key goes up with its finger
		{
			SendTouchKey(tc.keyVk, false);
			tc.keyVk = 0;
		}
		if (tc.role == ROLE_STICK && self.holdMode && !cancelled)
		{
			// the yoga: the stick stays where the finger leaves it
			CGFloat dx = tc.last.x - tc.start.x, dy = tc.last.y - tc.start.y;
			const CGFloat len = hypot(dx, dy), sc = len > kStickRadius ? kStickRadius / len : 1;
			_leftHeld = true;
			_leftHeldBase = tc.start;
			_leftHeldValue = CGPointMake(dx * sc / kStickRadius, -dy * sc / kStickRadius);
		}
		else if (tc.role == ROLE_STICK)
		{
			_stickBase.hidden = _stickKnob.hidden = YES;
			_stickHint.hidden = !self.stickHintShown;
		}
		else if (tc.role == ROLE_RSTICK && self.holdMode && !cancelled)
		{
			_rightHeld = true;	// its deflection stays in the pad (setLookX point)
			_rightHeldBase = tc.start;
		}
		else if (tc.role == ROLE_RSTICK)
		{
			[self setLookX:0 y:0 point:false];
			_rstickBase.hidden = _rstickKnob.hidden = YES;
			_rstickHint.hidden = !self.rightStickMode;
		}
		else if (tc.role == ROLE_LOOK || tc.steering || tc.shootLook)
			[self setLookX:0 y:0 point:false];
		else if (tc.role == ROLE_PINCH)
		{
			for (UITouch *o in _touches)	// the other finger does nothing more until it's lifted
				if (o != t && [_touches objectForKey:o].role == ROLE_PINCH) [_touches objectForKey:o].role = ROLE_NONE;
		}
		else if (tc.role == ROLE_MAP_TAP && !cancelled)
			PressTimed(MACPAD_START, kPauseSeconds);
		else if (tc.role == ROLE_POINTER && !cancelled)
			[self clickAt:tc.last];	// a tap on the browser's page: a click where the pointer is
		else if (tc.role == ROLE_SCROLL && !cancelled)
			[self flingPage:Now() - tc.lastTime < 0.08 ? tc.speedY : 0];	// a flick runs on; a finger that stopped first doesn't
		else if (tc.role == ROLE_DRAG && tc.button && tc.button.def && !cancelled)
		{
			const TCDef *def = tc.button.def;
			CGPoint offset;
			float scale;
			Saved(_shownContext, def, &offset, &scale);
			if (tc.moved)
			{
				const CGPoint a = [self anchorFor:def];
				offset = CGPointMake(tc.button.center.x - a.x, tc.button.center.y - a.y);
			}
			else if ([self hideMarkAt:tc.start] == tc.button)
				SetUserHidden(def, !UserHidden(def));	// 2026-11-10: a tap on its - / + corner
			else
			{
				// a tap: the next size up, from the largest back to the smallest
				int i = 0;
				while (i < TC_N(kSizeSteps) && kSizeSteps[i] <= scale + 0.01f) i++;
				scale = i < TC_N(kSizeSteps) ? kSizeSteps[i] : kSizeSteps[0];
				rebuild = true;
			}
			Save(_shownContext, def, offset, scale);
		}
		if (tc.role == ROLE_BUTTON && tc.button == _talkCircle && compat_VoiceTalkMode() == VOICE_TALK_PUSH)
			[self talkUp];
		tc.button.pressed = NO;
		[_touches removeObjectForKey:t];
	}
	[self publish];
	if (rebuild) _shownContext = -1;
	if (_editing) [self refresh];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self endTouches:touches cancelled:false]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self endTouches:touches cancelled:true]; }

- (void)cancelAll
{
	NSMutableSet *all = [NSMutableSet set];
	for (UITouch *t in _touches) [all addObject:t];
	[self endTouches:all cancelled:true];
}

// ---- edit mode
- (void)beginEditing
{
	[self cancelAll];
	_editing = true;
	_shownContext = -1;
	[self refresh];
}
- (void)endEditing
{
	[self cancelAll];
	_editing = false;
	_shownContext = -1;
	void (^done)(void) = _launcherDone;
	_launcherDone = nil;
	[self refresh];
	if (done)	// back under the launcher, which takes the touches again
	{
		if (_launcherView.superview == self.superview) [self.superview insertSubview:self belowSubview:_launcherView];
		done();
	}
}
- (void)pickContext:(int)index { _editIndex = index; _shownContext = -1; [self refresh]; }
- (void)toggleSteering
{
	[NSUserDefaults.standardUserDefaults setInteger:ArrowSteering() ? 0 : 1 forKey:@"vehicleSteering"];
	[NSNotificationCenter.defaultCenter postNotificationName:@"MacportTouchLayoutChanged" object:nil];
	_shownContext = -1;
	[self refresh];
}
- (void)toggleGyro
{
	[NSUserDefaults.standardUserDefaults setBool:!GyroSteering() forKey:@"gyroSteering"];
	[NSNotificationCenter.defaultCenter postNotificationName:@"MacportTouchLayoutChanged" object:nil];
	[self refresh];
}
// Core Motion runs only while it steers: the switch on, the player at the wheel of something that steers with the left stick
// (the phone may be up), not in the edit mode
- (void)updateGyro
{
	const bool driving = Steers(_shownContext) || (_shownContext == TOUCH_CONTEXT_PHONE && (_features & TOUCH_FEATURE_DRIVING));
	const bool wanted = !_editing && driving && GyroSteering();
	if (wanted == _gyroOn) return;
	_gyroOn = wanted;
	_gyroFresh = true;
	s_gyroLX.store(0, std::memory_order_relaxed);
	if (!wanted) { [s_motion stopDeviceMotionUpdates]; return; }
	if (!s_motion) s_motion = [CMMotionManager new];
	static bool s_logged;
	if (!s_logged) { s_logged = true; fprintf(stderr, "[touch] gyroscope steering: %s\n", s_motion.deviceMotionAvailable ? "on" : "no motion sensors here"); }
	if (!s_motion.deviceMotionAvailable) return;
	s_motion.deviceMotionUpdateInterval = 1.0 / 60;
	__weak auto weakSelf = self;
	[s_motion startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue withHandler:^(CMDeviceMotion *motion, NSError *) {
		if (motion) [weakSelf gyroGravityX:motion.gravity.x y:motion.gravity.y];
	}];
}
- (void)gyroGravityX:(double)x y:(double)y
{
	if (!_gyroOn) return;
	_gyroX = _gyroFresh ? x : _gyroX + (x - _gyroX) * 0.35;		// about 40 ms at 60 samples a second
	_gyroY = _gyroFresh ? y : _gyroY + (y - _gyroY) * 0.35;
	_gyroFresh = false;
	s_gyroLX.store(self.hidden ? 0 : GyroStick(_gyroX, _gyroY, self.window.windowScene.interfaceOrientation), std::memory_order_relaxed);	// hidden: a panel covers the game
}
- (void)pickOpacity:(float)opacity
{
	[NSUserDefaults.standardUserDefaults setFloat:opacity forKey:@"touchOpacity"];
	[NSNotificationCenter.defaultCenter postNotificationName:@"MacportTouchLayoutChanged" object:nil];
	[self refresh];
}
- (void)pickCustom:(int)map
{
	NSString *key = CustomKey(kEditable[_editIndex]);
	if (map < 0) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
	else [NSUserDefaults.standardUserDefaults setObject:@(kCustomMaps[map].name) forKey:key];
	_shownContext = -1;
	[self refresh];
}
// 2026-11-13 (batch 153): Keys: what each of the four key buttons presses (kTouchKeys by group), the same in every layout
- (UIMenu *)keysMenu
{
	__weak TCOverlay *weakSelf = self;
	NSMutableArray<UIMenuElement *> *slots = [NSMutableArray array];
	for (int slot = 1; slot <= kTouchKeySlots; slot++)
	{
		const int now = TouchKeyIndex(slot);
		NSMutableArray<UIMenuElement *> *groups = [NSMutableArray arrayWithObject:
			[UIAction actionWithTitle:@"None" image:nil identifier:nil handler:^(UIAction *a) { [weakSelf pickKey:nil slot:slot]; }]];
		for (const char *group : kTouchKeyGroups)
		{
			NSMutableArray<UIMenuElement *> *keys = [NSMutableArray array];
			for (int i = 0; i < (int)(sizeof(kTouchKeys) / sizeof(kTouchKeys[0])); i++)
			{
				if (strcmp(kTouchKeys[i].group, group)) continue;
				NSString *name = @(kTouchKeys[i].name);
				UIAction *a = [UIAction actionWithTitle:name image:nil identifier:nil handler:^(UIAction *x) { [weakSelf pickKey:name slot:slot]; }];
				a.state = i == now ? UIMenuElementStateOn : UIMenuElementStateOff;
				[keys addObject:a];
			}
			[groups addObject:[UIMenu menuWithTitle:@(group) children:keys]];
		}
		[slots addObject:[UIMenu menuWithTitle:[NSString stringWithFormat:@"Key %d: %s", slot, now >= 0 ? kTouchKeys[now].name : "none"] children:groups]];
	}
	return [UIMenu menuWithTitle:@"Buttons that press a keyboard key for mods (ScriptHook, .NET, .asi), in every layout" children:slots];
}
- (void)pickKey:(NSString *)name slot:(int)slot
{
	if (name) [NSUserDefaults.standardUserDefaults setObject:name forKey:TouchKeyDefault(slot)];
	else [NSUserDefaults.standardUserDefaults removeObjectForKey:TouchKeyDefault(slot)];
	_shownContext = -1;
	[self refresh];
}
- (void)resetLayout
{
	const int c = kEditable[_editIndex];
	const TCLayout &l = kLayouts[c];
	for (int i = 0; i < l.count; i++)
	{
		[NSUserDefaults.standardUserDefaults removeObjectForKey:Key(c, &l.defs[i])];
		if (CanHide(&l.defs[i])) SetUserHidden(&l.defs[i], false);	// 2026-11-10
	}
	_shownContext = -1;
	[self refresh];
}
- (void)showCheats { cheatmenu_present(self); }
// batch 157 (the user's list: "an inventory wheel (coffee, tablet, phone etc) - the player will equip those"): what the
// trainer's In your hands has, in a ring over the game; a tap holds it ("hold <what>"), the middle puts it away, a tap
// beside the ring closes it. The game keeps running behind it.
// batch 158 (the user: "in the action wheel/inventory wheel, add like a second section that will pull out the dance/animations
// wheel instead of relying on the trainer"): sections beside the ring (left of it, above it on a tall screen): Items, GTA
// Online's Actions (12 a page, More turns the page), the Dances and Together (with the nearest bodyguard), as the trainer's
// Interaction page has them; the middle stops what plays (Items: puts away what's held). It opens at the section left last.
struct TCWheelItem { const char *title, *symbol, *command; };
static const TCWheelItem kWheelItems[] = {
	{ "Coffee", "cup.and.saucer.fill", "hold coffee" }, { "Beer", "drop.fill", "hold beer" },
	{ "Bottle", "takeoutbag.and.cup.and.straw.fill", "hold bottle" }, { "Cigarette", "flame.fill", "hold cigarette" },
	{ "Joint", "leaf.fill", "hold joint" }, { "Phone call", "phone.fill", "hold phone" }, { "Texting", "message.fill", "hold texting" },
	{ "Tablet", "ipad", "hold tablet" }, { "Clipboard", "doc.text.fill", "hold clipboard" }, { "Briefcase", "briefcase.fill", "hold briefcase" },
	{ "Donut", "circle.circle.fill", "hold donut" }, { "Bagel", "circle.dotted", "hold bagel" }, { "Sandwich", "square.stack.fill", "hold sandwich" },
};
static const TCWheelItem kWheelActions[] = {	// cheatmenu.mm's Interaction › Actions, in its order
	{ "Wave", "hand.wave.fill", "interact action wave" }, { "Thumbs up", "hand.thumbsup.fill", "interact action thumbs_up" },
	{ "Salute", "flag.fill", "interact action salute" }, { "Slow clap", "hands.clap.fill", "interact action slow_clap" },
	{ "Face palm", "exclamationmark.bubble.fill", "interact action face_palm" }, { "Jazz hands", "hands.sparkles.fill", "interact action jazz_hands" },
	{ "Peace", "v.circle.fill", "interact action peace" }, { "Blow kiss", "heart.fill", "interact action blow_kiss" },
	{ "Finger kiss", "mouth.fill", "interact action finger_kiss" }, { "Shush", "speaker.slash.fill", "interact action shush" },
	{ "Surrender", "hand.raised.fill", "interact action surrender" }, { "Photo", "camera.fill", "interact action photography" },
	{ "Rock out", "bolt.fill", "interact action rock" }, { "Air guitar", "guitars.fill", "interact action air_guitar" },
	{ "Air synth", "pianokeys", "interact action air_synth" }, { "Air drums", "music.note", "interact action air_drums" },
	{ "DJ", "headphones", "interact action dj" }, { "Knuckles", "burst.fill", "interact action knuckle_crunch" },
	{ "Chicken", "hare.fill", "interact action chicken_taunt" }, { "Chin brush", "person.fill", "interact action chin_brush" },
	{ "No way", "xmark.octagon.fill", "interact action no_way" }, { "Oh snap", "exclamationmark.triangle.fill", "interact action oh_snap" },
	{ "Mind blown", "sparkles", "interact action mind_blown" }, { "Cry baby", "drop.triangle.fill", "interact action cry_baby" },
	{ "You loco", "tornado", "interact action you_loco" }, { "Shadow box", "figure.boxing", "interact action shadow_boxing" },
	{ "Karate", "figure.martial.arts", "interact action karate_chops" }, { "Respect", "hand.thumbsup.circle.fill", "interact action respect" },
	{ "Call me", "phone.arrow.up.right.fill", "interact action call_me" }, { "Bang bang", "scope", "interact action bang_bang" },
	{ "Thumb ears", "ear.fill", "interact action thumb_on_ears" }, { "Cash rain", "dollarsign.circle.fill", "interact action raining_cash" },
	{ "Smoke flick", "smoke.fill", "interact action smoke_flick" }, { "The finger", "hand.point.up.fill", "interact action finger" },
};
static const TCWheelItem kWheelDances[] = {	// cheatmenu.mm's Interaction › Dance
	{ "Michael's", "music.note", "interact dance michael" }, { "Tao's", "music.note", "interact dance tao" },
	{ "Mountain", "music.note", "interact dance mountain" }, { "Private", "music.note", "interact dance private" },
	{ "Uncle Disco", "music.note", "interact dance disco" }, { "Woogie", "music.note", "interact dance woogie" },
	{ "Salsa roll", "music.note", "interact dance salsa" }, { "Raise roof", "music.note", "interact dance roof" },
	{ "Tunes", "music.note", "interact dance tunes" }, { "Heart pump", "music.note", "interact dance heart" },
};
static const TCWheelItem kWheelTogether[] = {	// cheatmenu.mm's Interaction › With a bodyguard (the nearest, on foot)
	{ "Hug", "figure.2.arms.open", "guards emote hug" }, { "Kiss", "heart.fill", "guards emote kiss" },
	{ "Handshake", "hand.raised.fill", "guards emote handshake" }, { "High five", "hand.raised.fingers.spread.fill", "guards emote highfive" },
	{ "Bro hug", "person.2.fill", "guards emote brohug" }, { "Fist bump", "hand.thumbsup.fill", "guards emote fistbump" },
	{ "Backslap", "hand.point.right.fill", "guards emote backslap" }, { "Dance", "music.note", "interact dancewith michael" },
	{ "Selfie", "camera.fill", "interact selfie" },
	{ "Hand in hand", "figure.walk", "couple hands" }, { "Carry", "heart.circle.fill", "couple carry arms" },	// batch 169
};
struct TCWheelSection { const char *title, *symbol; const TCWheelItem *items; int count; TCWheelItem middle; };
#define WHEEL_ITEMS(a) a, (int)(sizeof(a) / sizeof(a[0]))
static const TCWheelSection kWheelSections[] = {
	{ "Items", "bag.fill", WHEEL_ITEMS(kWheelItems), { "Put away", "xmark", "hold none" } },
	{ "Actions", "hand.wave.fill", WHEEL_ITEMS(kWheelActions), { "Stop", "stop.fill", "interact stop" } },
	{ "Dances", "music.note", WHEEL_ITEMS(kWheelDances), { "Stop", "stop.fill", "interact stop" } },
	{ "Together", "person.2.fill", WHEEL_ITEMS(kWheelTogether), { "Stop", "stop.fill", "interact stop" } },
};
#undef WHEEL_ITEMS
enum { kWheelPerPage = 12, kWheelTag = 0x1A7E };
static NSString *const kWheelSectionKey = @"inventoryWheelSection";
- (void)showInventoryWheel
{
	UIView *old = [self viewWithTag:kWheelTag];
	[old removeFromSuperview];
	if (old) return;	// the button again: closed
	UIControl *shade = [[UIControl alloc] initWithFrame:self.bounds];
	shade.tag = kWheelTag;
	shade.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
	shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[shade addAction:[UIAction actionWithHandler:^(UIAction *a) { [(UIView *)a.sender removeFromSuperview]; }] forControlEvents:UIControlEventTouchUpInside];
	[self addSubview:shade];
	[self fillWheel:shade section:(int)[NSUserDefaults.standardUserDefaults integerForKey:kWheelSectionKey] page:0];
}
// The wheel's buttons for a section and page (a section's tap or More fills it again)
- (void)fillWheel:(UIControl *)shade section:(int)section page:(int)page
{
	const int sections = (int)(sizeof(kWheelSections) / sizeof(kWheelSections[0]));
	if (section < 0 || section >= sections) section = 0;
	const TCWheelSection &s = kWheelSections[section];
	const int pages = (s.count + kWheelPerPage - 1) / kWheelPerPage;
	if (page < 0 || page >= pages) page = 0;
	for (UIView *v in [shade.subviews copy]) [v removeFromSuperview];
	const CGRect all = shade.bounds, safe = UIEdgeInsetsInsetRect(all, self.safeAreaInsets);
	const CGPoint c = CGPointMake(CGRectGetMidX(all), CGRectGetMidY(all));
	const CGFloat radius = MIN(all.size.width, all.size.height) * 0.36, d = 62;
	__weak UIControl *weakShade = shade;
	__weak __typeof(self) weakSelf = self;
	UIButtonConfiguration *(^style)(NSString *, NSString *, BOOL) = ^UIButtonConfiguration *(NSString *title, NSString *symbol, BOOL lit) {
		UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
		UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
		cfg.image = [UIImage systemImageNamed:symbol withConfiguration:sc] ?: [UIImage systemImageNamed:@"sparkles" withConfiguration:sc];	// newer than this iOS
		cfg.title = title;
		cfg.imagePadding = 2;
		cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
		cfg.baseBackgroundColor = lit ? UIColor.whiteColor : [UIColor colorWithWhite:0.08 alpha:0.85];
		cfg.baseForegroundColor = lit ? UIColor.blackColor : UIColor.whiteColor;
		cfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 2, 4, 2);
		cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) {
			NSMutableDictionary *m = [a mutableCopy];
			m[NSFontAttributeName] = [UIFont systemFontOfSize:9 weight:UIFontWeightSemibold];
			return m;
		};
		return cfg;
	};
	UIButton *(^ring)(NSString *, NSString *, void (^)(void)) = ^UIButton *(NSString *title, NSString *symbol, void (^tap)(void)) {
		UIButtonConfiguration *cfg = style(title, symbol, NO);
		cfg.imagePlacement = NSDirectionalRectEdgeTop;
		UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *) { tap(); }]];
		b.titleLabel.adjustsFontSizeToFitWidth = YES;
		b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.5].CGColor;
		b.layer.borderWidth = 1.5;
		b.layer.cornerRadius = d / 2;
		return b;
	};
	void (^send)(const char *) = ^(const char *command) {
		compat_TrainerQueueCommand(command);
		[weakShade removeFromSuperview];
	};
	// the ring: this page's items, and More when there are pages
	const int first = page * kWheelPerPage, shown = MIN(kWheelPerPage, s.count - first), n = shown + (pages > 1);
	for (int i = 0; i < n; i++)
	{
		UIButton *b;
		if (i < shown)
		{
			const char *command = s.items[first + i].command;
			b = ring(@(s.items[first + i].title), @(s.items[first + i].symbol), ^{ send(command); });
		}
		else
			b = ring([NSString stringWithFormat:@"More %d/%d", page + 1, pages], @"ellipsis.circle.fill", ^{ [weakSelf fillWheel:weakShade section:section page:page + 1]; });
		const double a = -M_PI_2 + 2 * M_PI * i / n;
		b.frame = CGRectMake(c.x + radius * cos(a) - d / 2, c.y + radius * sin(a) - d / 2, d, d);
		[shade addSubview:b];
	}
	const char *middleCommand = s.middle.command;
	UIButton *middle = ring(@(s.middle.title), @(s.middle.symbol), ^{ send(middleCommand); });
	middle.frame = CGRectMake(c.x - d / 2, c.y - d / 2, d, d);
	[shade addSubview:middle];
	// the sections: a column left of the ring, or a row above it when there's no room beside it (the vertical mode)
	const CGFloat gap = 8, h = 34, ringLeft = c.x - radius - d / 2, ringTop = c.y - radius - d / 2;
	CGFloat w = 112;
	const bool column = ringLeft - CGRectGetMinX(safe) >= w + 2 * 12;
	if (!column) w = MIN(w, (safe.size.width - 24 - (sections - 1) * gap) / sections);
	for (int i = 0; i < sections; i++)
	{
		UIButtonConfiguration *cfg = style(@(kWheelSections[i].title), @(kWheelSections[i].symbol), i == section);
		cfg.imagePlacement = NSDirectionalRectEdgeLeading;
		cfg.imagePadding = 6;
		UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:[UIAction actionWithHandler:^(UIAction *) {
			[NSUserDefaults.standardUserDefaults setInteger:i forKey:kWheelSectionKey];
			[weakSelf fillWheel:weakShade section:i page:0];
		}]];
		b.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.5].CGColor;
		b.layer.borderWidth = 1;
		b.layer.cornerRadius = h / 2;
		if (column)
			b.frame = CGRectMake(MAX(CGRectGetMinX(safe) + 12, ringLeft - 20 - w), c.y - (sections * h + (sections - 1) * gap) / 2 + i * (h + gap), w, h);
		else
			b.frame = CGRectMake(c.x - (sections * w + (sections - 1) * gap) / 2 + i * (w + gap), MAX(CGRectGetMinY(safe) + 8, ringTop - 14 - h), w, h);
		[shade addSubview:b];
	}
}
// 2026-11-05: the player crouched, lay down or stood up (game batch 135; the duck input held does it too): the rims
- (void)stanceCheck
{
	// 2026-11-10: Menyoo started (its button comes), its menu opened or closed (the rim)
	const int menyoo = MenyooState();
	if ((menyoo != 0) != (_menyooState != 0))
	{
		_menyooState = menyoo;
		[self refresh];
	}
	_menyooState = menyoo;
	for (TCButton *b in _buttons)
		if (b.def && (b.def->flags & TC_MENYOO) && b.latched != (!_editing && menyoo == 2)) b.latched = !_editing && menyoo == 2;
	const int stance = compat_Stance();
	if (stance == _stance) return;
	_stance = stance;
	for (TCButton *b in _buttons)
		if (b.def && (b.def->flags & TC_STANCE)) b.latched = !_editing && StanceLit(b.def, stance);
}
// 2026-11-01: a session started or ended, the microphone turned on or off: the Chat and Talk buttons
- (void)sessionButtonsCheck
{
	const BOOL inSession = online_in_session(), micOn = compat_VoiceMicOn() != 0;
	if (!_talkCircle.hidden) [self updateTalkCircle];	// a keyboard's N toggles it too
	if (inSession == _inSession && micOn == _micOn && compat_VoiceTalkMode() == _talkMode) return;
	if (!inSession || !micOn || compat_VoiceTalkMode() != _talkMode) voice_talk_reset();	// a toggle doesn't stay on past it
	_inSession = inSession;
	_micOn = micOn;
	_talkMode = compat_VoiceTalkMode();
	[self refresh];
}
// Top middle, side by side: the HUD's corners and the subtitles stay clear (those shown)
- (void)layoutSessionRow
{
	CGFloat rowWidth = -12;
	for (TCButton *b in @[ _talkCircle, _hudChatCircle ])
		if (!b.hidden) rowWidth += b.bounds.size.width + 12;
	const CGRect a = self.area;
	CGFloat rowX = CGRectGetMidX(a) - rowWidth / 2;
	const CGFloat y = CGRectGetMinY(a) + 6 + kSessionButtonSize / 2;
	for (TCButton *b in @[ _talkCircle, _hudChatCircle ])
		if (!b.hidden)
		{
			b.center = CGPointMake(rowX + b.bounds.size.width / 2, y);
			rowX += b.bounds.size.width + 12;
		}
}
// Talking: the yellow rim of a switched-on control and a waveform; the words say how it works
- (void)updateTalkCircle
{
	const bool talking = compat_VoicePushToTalk() != 0;
	_talkCircle.latched = talking;
	[_talkCircle setSymbol:talking ? @"waveform" : @"mic.fill"
	                 label:talking ? @"Talking" : compat_VoiceTalkMode() == VOICE_TALK_TOGGLE ? @"Talk" : @"Hold"];
}
- (void)talkUp
{
	voice_push_to_talk(false);
	[self updateTalkCircle];
}
// 2026-11-01 (the user's list: "voice chat/text chat"): a message to everyone in the session; the game sends it as its
// chat box sends a typed one, and the box shows it. Nothing keeps it (online.mm).
- (void)showChat
{
	UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"Chat" message:@"To everyone in the session" preferredStyle:UIAlertControllerStyleAlert];
	[ask addTextFieldWithConfigurationHandler:^(UITextField *field) {
		field.placeholder = @"Message";
		field.returnKeyType = UIReturnKeySend;
	}];
	__weak UIAlertController *weakAsk = ask;
	[ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
	[ask addAction:[UIAlertAction actionWithTitle:@"Send" style:UIAlertActionStyleDefault handler:^(UIAlertAction *) {
		compat_OnlineSendChat(weakAsk.textFields.firstObject.text.UTF8String ?: "");
	}]];
	[self.topController presentViewController:ask animated:YES completion:nil];
}

// ---- sharing the layout (see LayoutDictionary)
- (UIViewController *)topController
{
	UIViewController *vc = self.window.rootViewController;
	while (vc.presentedViewController) vc = vc.presentedViewController;
	return vc;
}
- (void)tell:(NSString *)title message:(NSString *)message
{
	UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
	[self.topController presentViewController:a animated:YES completion:nil];
}
- (void)shareLayoutAsText:(BOOL)text
{
	NSData *json = [NSJSONSerialization dataWithJSONObject:LayoutDictionary() options:NSJSONWritingSortedKeys error:nil];
	if (!json) return;
	if (text)
	{
		UIPasteboard.generalPasteboard.string = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
		[self tell:@"Layout copied" message:@"Paste it in a message. On the other device: Edit controls › Share / Import › Paste a layout."];
		return;
	}
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"GTA V touch layout.json"]];
	if (![json writeToURL:url atomically:YES]) return;
	UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ url ] applicationActivities:nil];
	UIView *source = self.shareSource ?: _layoutButton;	// iPad: the popover's arrow
	self.shareSource = nil;
	share.popoverPresentationController.sourceView = source;
	share.popoverPresentationController.sourceRect = source.bounds;
	[self.topController presentViewController:share animated:YES completion:nil];
}
- (void)importLayoutData:(NSData *)data
{
	NSString *note = nil;
	NSString *error = ApplyLayout(data, &note);
	if (error) { [self tell:@"Not imported" message:error]; return; }
	_shownContext = -1;
	[self refresh];
	[NSNotificationCenter.defaultCenter postNotificationName:@"MacportTouchLayoutChanged" object:nil];	// the launcher's rows
	[self tell:@"Layout imported" message:note ?: @"Every context now has the shared layout."];
}
- (void)importLayoutFromClipboard
{
	NSString *s = UIPasteboard.generalPasteboard.string;
	if (!s.length) { [self tell:@"Not imported" message:@"The clipboard has no text. Copy the layout first (Share / Import › Copy as text)."]; return; }
	[self importLayoutData:[s dataUsingEncoding:NSUTF8StringEncoding]];
}
- (void)importLayoutFromFiles
{
	UIDocumentPickerViewController *pick = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[ @"public.json", @"public.text", @"public.data" ]
	                                                                                              inMode:UIDocumentPickerModeImport];
	pick.delegate = (id<UIDocumentPickerDelegate>)self;
	[self.topController presentViewController:pick animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	NSURL *url = urls.firstObject;
	const BOOL scoped = [url startAccessingSecurityScopedResource];
	NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
	if (scoped) [url stopAccessingSecurityScopedResource];
	if (data.length > 256 * 1024) data = nil;	// a layout is a few KB
	if (!data) { [self tell:@"Not imported" message:@"That file couldn't be read."]; return; }
	[self importLayoutData:data];
}
@end

// ---------------------------------------------------------------- the C interface
static TCOverlay *s_overlay;
static std::atomic<int> s_gameContext{TOUCH_CONTEXT_HIDDEN};	// the game's context for macpad.mm, on the game's threads
static int s_pendingContext = TOUCH_CONTEXT_HIDDEN;
static unsigned s_pendingFeatures;
static NSString *s_pendingPrompts;
static bool s_pendingController;	// what the overlay was told: a controller, or the keyboard and mouse in use
static bool s_realController, s_keyboardInUse;
static void TellControllerPresent()
{
	s_hiddenForKeyboard = s_keyboardInUse && !s_realController;
	s_pendingController = s_realController || s_keyboardInUse;
	[s_overlay setControllerPresent:s_pendingController];
}
static int s_pendingSoftKey;
static NSString *s_pendingSoftKeyText;

extern "C" void touchpad_attach(UIView *host)
{
	if (s_overlay) return;
	s_overlay = [[TCOverlay alloc] initWithFrame:host.bounds];
	[host addSubview:s_overlay];
	[s_overlay setFeatures:s_pendingFeatures];
	[s_overlay setContext:s_pendingContext];
	if (s_pendingPrompts) [s_overlay setPromptText:s_pendingPrompts];
	[s_overlay setSoftKeyIcon:s_pendingSoftKey text:s_pendingSoftKeyText];
	[s_overlay setControllerPresent:s_pendingController];
}

// 2026-10-24, macpad.mm: the pause menu is up (a controller's View button opens the trainer there); the trainer
extern "C" bool touchpad_in_pause_menu(void)
{
	const int c = s_gameContext.load(std::memory_order_relaxed);
	return c == TOUCH_CONTEXT_MENU || c == TOUCH_CONTEXT_MENU_GRAPHICS;
}
extern "C" void touchpad_open_trainer(void)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		if (s_overlay) cheatmenu_present(s_overlay);
	});
}

extern "C" void touchpad_set_controller_present(bool present)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		s_realController = present;
		TellControllerPresent();
	});
}
extern "C" void touchpad_set_keyboard_in_use(bool inUse)
{
	if (inUse == s_keyboardInUse) return;	// main thread
	s_keyboardInUse = inUse;
	TellControllerPresent();
}

// the game's current context (TOUCH_CONTEXT_*), from batch 39
extern "C" __attribute__((visibility("default"))) void compat_SetTouchContext(int context)
{
	if (context < 0 || context >= TOUCH_CONTEXT_COUNT) context = TOUCH_CONTEXT_HIDDEN;
	s_gameContext.store(context, std::memory_order_relaxed);
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingContext = context;
		[s_overlay setContext:context];
	});
}

// the vehicle's features (TOUCH_FEATURE_*), from batch 56
extern "C" __attribute__((visibility("default"))) void compat_SetTouchFeatures(unsigned features)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingFeatures = features;
		[s_overlay setFeatures:features];
	});
}

// the yoga's pose, from batch 69: the angle each stick has to point at (clockwise from up), -1 for none
extern "C" __attribute__((visibility("default"))) void compat_SetTouchStickTargets(int left, int right)
{
	dispatch_async(dispatch_get_main_queue(), ^{ [s_overlay setStickTargetsLeft:left right:right]; });
}

// The launcher (launcher.mm, 2026-10-21): the edit mode over its art, and the layout's share and import
extern "C" void touchpad_edit_from_launcher(UIView *launcher, UIImage *backdrop, void (^done)(void))
{
	if (!s_overlay) { if (done) done(); return; }
	[s_overlay editFromLauncher:launcher backdrop:backdrop done:done];
}
extern "C" void touchpad_share_layout(bool asText, UIView *source)
{
	s_overlay.shareSource = source;
	[s_overlay shareLayoutAsText:asText];
}
extern "C" void touchpad_import_layout(bool fromClipboard)
{
	if (fromClipboard) [s_overlay importLayoutFromClipboard];
	else [s_overlay importLayoutFromFiles];
}

extern "C" void touchpad_set_portrait(CGRect controls, CGRect game, CGRect map)
{
	if (CGRectEqualToRect(controls, s_portraitControls) && CGRectEqualToRect(game, s_portraitGame) && CGRectEqualToRect(map, s_portraitMap))
		return;
	s_portraitControls = controls;
	s_portraitGame = game;
	s_portraitMap = map;
	[s_overlay setNeedsLayout];	// everything's place again (refresh)
}

// The game's text (UTF-8). 2026-11-05 (testers: Thai captions over the touch buttons came out garbled): a character the
// game cut short made the whole text fall back to Latin-1; now only what isn't whole UTF-8 is left out (utf8_repair)
static NSString *GameText(const char *s)
{
	if (!s) return nil;
	const size_t n = strlen(s);
	if (NSString *t = [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding]) return t;
	const std::string whole = compat::utf8_repair(s, n);
	return [[NSString alloc] initWithBytes:whole.data() length:whole.size() encoding:NSUTF8StringEncoding] ?: @"";
}
// the phone's left soft key, from batch 73: its icon (-1 none, 0 not told yet) and words (the game's text, may be "")
// batch 157: the station the radio plays ("" off), for the Radio button's logo (game macport_interact.cpp)
extern "C" __attribute__((visibility("default"))) void compat_TouchSetRadioStation(const char *name)
{
	NSString *station = name ? @(name) : @"";
	dispatch_async(dispatch_get_main_queue(), ^{
		if ([station isEqualToString:s_radioStation]) return;
		s_radioStation = station;
		[s_overlay refresh];
	});
}
extern "C" __attribute__((visibility("default"))) void compat_SetTouchSoftKey(int icon, const char *text)
{
	NSString *t = GameText(text);
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingSoftKey = icon;
		s_pendingSoftKeyText = t;
		[s_overlay setSoftKeyIcon:icon text:t];
	});
}

// the button prompts on screen, from batch 56 (see TCPrompt)
extern "C" __attribute__((visibility("default"))) void compat_SetTouchPrompts(const char *prompts)
{
	NSString *text = GameText(prompts) ?: @"";
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingPrompts = text;
		[s_overlay setPromptText:text];
	});
}

// 2026-10-29 (the GTA Online creator, creator_ios.mm): the controls out of sight while a panel covers the game; the
// panel takes the touches, so the pad stays idle
extern "C" void touchpad_set_suspended(bool suspended)
{
	s_overlay.hidden = suspended;
}

#if TARGET_OS_MACCATALYST	// tools/touchharness: a Mac has no gyroscope
extern "C" void touchpad_test_gravity(double x, double y) { [s_overlay gyroGravityX:x y:y]; }
#endif

// The view the overlay sits on (the game's), for panels laid over the game
extern "C" UIView *touchpad_host_view(void) { return s_overlay.superview; }
