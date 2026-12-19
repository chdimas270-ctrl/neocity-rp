// [macport] 2026-11-03: the add-on host. The ScriptHook add-on (addons/scripthook: posthook 3.4 by hihellohejo, ported
// to these hooks: ScriptHookV's API for plugins such as Menyoo, ScriptHookV .NET for .NET script mods, MetalShade's
// effects, the launcher's SHRINK MOD and AUTO HEAT) is ScriptHookV.dylib in the app. Nothing loads it unless the
// ScriptHook pack is in the mods folder and switched on (IMPORT MOD; mods/<name>/mod.json with kind "scripthook"):
// libgtacompat then opens it (compat_ModAddon) and hands it the UI half of the host, the game the game half.
// Shared by the game (src/game/game/macport_modhost.cpp), libgtacompat (compat/src/modhost.mm) and the add-on.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MACPORT_GAMEHOST_VERSION 2	// 2 (2026-11-19, batch 157): corona, vehicle_extra
#define MACPORT_UIHOST_VERSION 1

// The game's half, handed to the add-on's macport_addon_game() when the game starts (before its scripts).
typedef struct macport_gamehost
{
	int version;		// MACPORT_GAMEHOST_VERSION
	int game_version;	// ScriptHookV's eGameVersion of this build: 77 (1.0.2699.0)

	// Natives by ScriptHookV's (the public) hashes. A native runs only inside the add-on's tick (its script thread);
	// native_call returns 0 elsewhere, or for NULL. args and ret are 8-byte slots as a script pushes them (a Vector3
	// result fills three); referenced Vector3 parameters are copied back as the game's scripts get them.
	void *(*native_handler)(uint64_t hash);
	int (*native_call)(void *native, uint64_t *args, int argc, uint64_t *ret);
	int (*in_tick)(void);

	// The world. which: 0 peds, 1 vehicles, 2 objects, 3 pickups; entities without a script handle get one only while
	// more than `reserve` handles stay free for the game's own scripts (the rest are left out). In the tick only.
	int (*world_get_all)(int which, int *handles, int size, int reserve);
	void *(*handle_address)(int handle);	// the entity behind a script handle, NULL if none
	uint64_t *(*global_address)(int id);	// a script global, NULL if its block isn't loaded

	// Every frame. tick: on the add-on's script thread (macport_shv), where natives run. present: on the render thread
	// before each Present, with the IDXGISwapChain and the scene's depth (an ID3D11Texture2D, NULL if none).
	void (*set_tick)(void (*tick)(void));
	void (*set_present)(void (*present)(void *swapchain, void *depth));
	void (*set_fps_cap)(int fps);	// a cap under the frame rate limit (0: none)

	// visualsettings.dat as loaded (the game's or a mod's): a setting's value by atStringHash of its name, NULL if there
	// is none; update re-runs the systems that read them (1 coronas and lights, 2 distant lights, 4 vehicles, 8 post
	// FX). From the tick only.
	float *(*visual_value)(uint32_t hash);
	void (*visual_update)(int what);

	// 1 while the player is a guest in someone else's GTA Online session: the add-on's tick doesn't run there
	int (*session_guest)(void);

	// Version 2 (2026-11-19, batch 157: ELS 1.05's AdvancedHookV, which patches the PC game for these). A light's glow for
	// this frame: the game's coronas (position, size, colour 0xAARRGGBB, intensity, eCoronaFlags). A vehicle's extra
	// (1-14) switched on or off; repair 0 leaves out the repair SET_VEHICLE_EXTRA does when it switches one on (ELS flashes a
	// light bar's extras many times a second). 1 if done. In the tick only.
	void (*corona)(const float *position, float size, uint32_t colour, float intensity, int flags);
	int (*vehicle_extra)(int vehicle, int extra, int on, int repair);
} macport_gamehost;

// The UI's half (libgtacompat), handed to the add-on's macport_addon_ui() on the main thread when it loads.
typedef struct macport_uihost
{
	int version;			// MACPORT_UIHOST_VERSION
	const char *docs;		// the app's documents (the Mac: ~/Documents)
	const char *logs;		// the Logs folder (run.log)
	const char *pack;		// the ScriptHook pack's folder: <game data>/mods/<name>
	const char *frameworks;	// the app's libraries (GTAV.app/Frameworks; the Mac: the game's folder)
	void (*log)(const char *line);	// a line in run.log

	// iOS: a category at the end of the trainer's sidebar. make() returns a UIViewController, retained (CFBridgingRetain);
	// the pages on its navigation stack get a controller's buttons through -padPressed:(NSInteger), padfocus.h's
	// MPPadButton numbers, if they answer it
	void (*trainer_category)(const char *title, const char *symbol, void *(*make)(void));
	// iOS: a button on the launcher's Mods page, in a row under IMPORT MOD; label() is read at each layout,
	// tapped(the launcher's view controller)
	void (*mods_button)(const char *(*label)(void), void (*tapped)(void *viewController));
	// iOS: IMPORT MOD's import of a file, as if picked
	void (*import_mod)(void *viewController, const char *path);
	// keyboard keys as the game gets them (a Mac's or an iPad's keyboard): Win32 virtual-key codes
	void (*key_listener)(void (*fn)(int vk, int down));
} macport_uihost;

// The add-on's entry points (ScriptHookV.dylib)
typedef int (*macport_addon_game_fn)(const macport_gamehost *host);	// 1: run its script thread
typedef void (*macport_addon_ui_fn)(const macport_uihost *ui);

// libgtacompat: the add-on, opened the first time it's asked for (its UI half handed over then), NULL when the
// ScriptHook pack isn't there or is switched off
void *compat_ModAddon(void);

#ifdef __cplusplus
}
#endif
