// The Android touch controls' logic: which buttons show, what a finger does, what the game's pad reads. A port of compat/src/touchpad.mm
// without UIKit, using the same layout tables (touch_tables.inc). The Java overlay (TouchOverlay.java) only forwards fingers and draws
// what draw_list says. Coordinates are points (Android dp), like the iOS tables'.
//
// Not ported yet: the edit mode, the vertical mode, Auto pose / Auto rotate, the script cards' finger steps, Talk and Chat.
#pragma once
#include <string>

namespace touchcore {

enum { TOUCH_DOWN = 0, TOUCH_MOVE = 1, TOUCH_UP = 2, TOUCH_CANCEL = 3 };

// A touch the controls don't want (the menus outside their buttons): the game's mouse. type is MW_MOUSEMOVE / DOWN / UP, in points.
typedef void (*MouseFn)(int type, float x, float y, float dx, float dy);

// All on the UI thread.
void attach(MouseFn mouse);
void set_size(float width, float height);
void touch(int action, int id, float x, float y);
void tick();					// ~30 times a second: what the game said, timers
int version();					// changes whenever draw_list would
std::string draw_list();		// one line an item: kind, x, y, size, alpha, flags, glyph, label, badge, badge colour, caption (tab-separated)

// Any thread: a real controller was used (the controls hide), until a finger touches the screen.
void controller_used();
bool controller_in_use();

}
