// C interface between the Cocoa layer (user32_cocoa.mm, no Windows headers: Objective-C's BOOL and
// Win32's BOOL can't share a translation unit) and the Win32 user32 emulation (user32_window.cpp).
//
// Coordinates are Windows-style: origin at the top-left of the primary screen, y down, in "game
// pixels". A game pixel is one point by default, or one backing pixel with GTA5_RETINA=1
// (macwin_pixel_scale() says which).
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct macwin_window macwin_window;

enum {
	MW_KEYDOWN = 1, MW_KEYUP, MW_FLAGS, MW_CHAR,
	MW_MOUSEMOVE, MW_MOUSEDOWN, MW_MOUSEUP, MW_WHEEL, MW_HWHEEL,
	MW_ACTIVATE, MW_DEACTIVATE, MW_RESIZE, MW_MOVE, MW_CLOSE, MW_MINIMIZE, MW_RESTORE,
	MW_APP_ACTIVE, MW_APP_INACTIVE, MW_QUIT, MW_WAKE,
	MW_OVERLAY,					// macOS: the trainer took the keyboard and mouse (down) or gave them back
};

typedef struct macwin_event {
	int type;
	macwin_window *window;		// NULL for app-level events
	void *userdata;				// the window's userdata (its HWND)
	uint32_t timeMs;
	unsigned short keyCode;		// key events: macOS virtual keycode
	bool isRepeat;
	bool down;					// MW_FLAGS: the modifier went down
	unsigned modifiers;			// NSEventModifierFlags
	uint16_t ch;				// MW_CHAR: one UTF-16 unit
	int x, y;					// mouse position in client game pixels
	double dx, dy;				// relative motion (game pixels)
	int button;					// 0 left, 1 right, 2 middle, 3/4 x buttons
	int wheel;					// in WHEEL_DELTA (120) units
	bool absolute;				// iOS: a touch's point, not a mouse's motion: a hidden, clipped cursor goes there
} macwin_event;

// app
void macwin_init(void);
bool macwin_is_main_thread(void);
double macwin_pixel_scale(void);
// Pumps Cocoa events (main thread only) and returns up to `max` translated events; waits up to
// timeoutSeconds (0 = poll, <0 = forever) when there is nothing to return.
int macwin_poll(macwin_event *out, int max, double timeoutSeconds);
void macwin_wake(void);				// any thread: make a waiting macwin_poll return
void macwin_quit_requested_reset(void);
bool macwin_app_suspended(void);		// iOS: the app is in the background (no GPU work allowed); macOS: false
// iOS only: run UIKit on this (the main) thread, never returning. onLaunched runs once the window exists; onTick
// runs on the main thread every display frame (it pumps the Win32 queue).
void macwin_run_app(void (*onLaunched)(void), void (*onTick)(void));
// iOS: a line of text over the (black) game view, for work before the game starts; NULL or "" hides it.
void macwin_set_status(const char *utf8);
// iOS (any thread, returns once it's up): the boot logo over the game, as its thread starts (bootlogo.mm, 2026-11-05)
void macwin_boot_logo(void);
// iOS (main thread): a mouse event (MW_MOUSEMOVE / DOWN / UP, the left button) at a point of the game's view, as a touch
// on the view makes one, for the touch controls' pointer (the in-game browser); dx, dy: relative motion besides, points
void macwin_touch_mouse(int type, double x, double y, double dx, double dy);
// small text in the top-right corner over the game (the FPS counter); NULL or "" hides it
void macwin_set_overlay(const char *utf8);
// (any thread) who is talking in voice chat (2026-11-13, game batch 154; voice_audio.mm): a microphone and a name a line at the
// top right, '\n' after each name, "\1" before the local player's; "" hides it
void macwin_set_talkers(const char *utf8);
// the game's frame limit (0 = none): where it can, the display refreshes at a rate the limit divides (iOS: the display
// link's preferred rate, which ProMotion follows); returns the screen's highest refresh rate
int macwin_set_frame_rate_limit(int fps);
// thermal state, temperature and power (power_info.mm), sampled at most once a second; NAN where unreadable
typedef struct macwin_power { int thermal; double temp_c, cpu_w, total_w, pcore_w, task_w, cores; } macwin_power;
macwin_power macwin_power_sample(void);
int macwin_thermal_cached(void);					// the last sample's state, -1 before one (crash reports)
const char *macwin_thermal_name(int state);		// NSProcessInfoThermalState: nominal, fair, serious, critical
void macwin_power_text(char *buf, size_t size);	// "serious  34.5 C  CPU 2.1 W  total 4.8 W" (what is readable)
void macwin_power_detail(char *buf, size_t size);	// both CPU energy sources, the P cores' share, CPU time (log)
void macwin_thread_cpu(char *buf, size_t size);	// the busiest threads since the last call, % of one core (log)

// windows
enum { MWS_TITLED = 1, MWS_RESIZABLE = 2, MWS_MINIATURIZABLE = 4, MWS_CLOSABLE = 8 };
macwin_window *macwin_create(int x, int y, int cw, int ch, unsigned style, const char *titleUtf8, void *userdata);
void macwin_destroy(macwin_window *w);
void macwin_show(macwin_window *w, int how);		// 0 hide, 1 show + activate, 2 minimize, 3 maximize, 4 show without activating
void macwin_set_title(macwin_window *w, const char *titleUtf8);
void macwin_set_style(macwin_window *w, unsigned style);
void macwin_set_client_rect(macwin_window *w, int x, int y, int cw, int ch);
void macwin_get_client_rect(macwin_window *w, int *x, int *y, int *cw, int *ch);	// screen position + size
int macwin_title_height(void);					// frame added above the client area by MWS_TITLED
void macwin_activate(macwin_window *w);
bool macwin_is_key(macwin_window *w);
bool macwin_is_minimized(macwin_window *w);
void *macwin_metal_layer(macwin_window *w);		// CAMetalLayer * of the content view
void *macwin_view(macwin_window *w);			// NSView *

// cursor
void macwin_cursor_show(bool show);
void macwin_cursor_lock(bool lock);				// detach the cursor from the mouse (relative motion only)
void macwin_cursor_warp(int x, int y);			// screen game pixels
void macwin_cursor_pos(int *x, int *y);

// screens (index 0 is the primary)
int macwin_screen_count(void);
bool macwin_screen_info(int index, int *x, int *y, int *w, int *h, int *workX, int *workY, int *workW, int *workH, int *refreshHz, char *nameUtf8, int nameSize);
// 2026-11-07 (iOS): the panel's own pixels (UIScreen.nativeBounds), the longer side first; false where there's none
bool macwin_screen_pixels(int *w, int *h);

// dialogs, clipboard
int macwin_message_box(const char *textUtf8, const char *captionUtf8, int buttons, int icon);	// returns 0-based button index
// macOS: an alert with Choose Folder… and Quit, then a folder picker; the path picked, false for Quit
bool macwin_choose_folder(const char *titleUtf8, const char *textUtf8, char *out, size_t size);
void macwin_clipboard_set(const char *utf8);
char *macwin_clipboard_get(void);				// malloc'd UTF-8 or NULL
void macwin_open_url(const char *utf8);

// macOS (2026-10-28): the trainer (cheatmenu_mac.mm), over the game's window
void *macwin_main_view(void);					// the game window's content view (NSView *), NULL before there is one
void macwin_overlay_input(bool on);				// the trainer has the keyboard and mouse (main thread): MW_OVERLAY
void macwin_trainer_toggle(void);				// Command-T, F4, a controller's View in the pause menu; any thread
bool macwin_trainer_open(void);
bool macwin_creator_open(void);					// the GTA Online character creator (creator_mac.mm) is up; no trainer then
bool macwin_trainer_holds_pad(void);			// macpad.mm: the game reads the pad as idle
bool macwin_trainer_pause_menu(void);			// the game's pause menu is up (cheat.cpp, compat_TrainerSetPauseMenu)
// macOS (2026-10-28): the launcher (launcher_mac.mm) before the game thread starts (compat_RunMainEventLoop)
bool macwin_launcher_wanted(void);				// MACPORT_LAUNCHER, Option held, Show Launcher at Start; also undoes a benchmark run
void macwin_launcher_run(void);					// main thread: until Play (the options written); quitting there ends the process
void macwin_set_metal_hud(bool on);				// the launcher's Metal Performance HUD, on the game window's layer when it's made

#ifdef __cplusplus
}
#endif
