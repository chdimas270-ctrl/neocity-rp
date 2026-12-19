// C interface to the GameController layer (macpad.mm) for xinput.cpp. Button bits match XInput's.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
	MACPAD_DPAD_UP = 0x0001, MACPAD_DPAD_DOWN = 0x0002, MACPAD_DPAD_LEFT = 0x0004, MACPAD_DPAD_RIGHT = 0x0008,
	MACPAD_START = 0x0010, MACPAD_BACK = 0x0020, MACPAD_LEFT_THUMB = 0x0040, MACPAD_RIGHT_THUMB = 0x0080,
	MACPAD_LEFT_SHOULDER = 0x0100, MACPAD_RIGHT_SHOULDER = 0x0200,
	MACPAD_A = 0x1000, MACPAD_B = 0x2000, MACPAD_X = 0x4000, MACPAD_Y = 0x8000,
};

typedef struct macpad_state {
	bool connected;
	uint16_t buttons;
	uint8_t lt, rt;
	int16_t lx, ly, rx, ry;
} macpad_state;

void macpad_init(void);
bool macpad_get(int index, macpad_state *out);
void macpad_rumble(int index, uint16_t low, uint16_t high);

// user32_window.cpp: post WM_DEVICECHANGE (DBT_DEVNODES_CHANGED) to the top-level windows
void compat_post_device_change(void);

#ifdef __cplusplus
}
#endif
