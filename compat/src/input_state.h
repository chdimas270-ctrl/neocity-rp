// Keyboard/mouse state shared by user32 (window messages, raw input, GetKeyState), DirectInput
// and XInput. Fed by the Cocoa event translation in user32_window.mm (main thread); read from any
// thread (the game polls DirectInput on its input thread), so the tables are atomics.
#pragma once
#include <windows.h>
#include <stdint.h>

namespace compat {

// macOS virtual keycode (kVK_*) -> Windows key. dik is the DirectInput (set 1) scancode, with
// 0x80 meaning "extended" (E0 prefix); vk the Win32 virtual key (left/right specific for modifiers).
struct KeyInfo { uint8_t dik; uint8_t vk; };
const KeyInfo &KeyFromMac(unsigned short keyCode);
unsigned DikToVk(unsigned dik);					// for MapVirtualKey
unsigned VkToDik(unsigned vk);

// Key state. Called by the event translation; updates VK (incl. generic SHIFT/CONTROL/MENU) and DIK
// tables and appends a buffered DirectInput event.
void KeyEvent(const KeyInfo &k, bool down, uint32_t timeMs);
bool VkDown(unsigned vk);						// GetAsyncKeyState high bit
bool VkToggled(unsigned vk);					// GetKeyState low bit (Caps Lock)
void SetCapsLock(bool on);
void ReleaseAllKeys(uint32_t timeMs);			// on focus loss: everything goes up

// DirectInput keyboard: 256-byte state and buffered events (DIDEVICEOBJECTDATA-like).
void DikSnapshot(uint8_t out[256]);
struct DikEvent { uint32_t ofs, data, timeMs, seq; };
// Copies up to *count events after the reader's sequence number into out; returns false on overflow.
bool DikRead(uint32_t &readerSeq, DikEvent *out, uint32_t *count, bool peek);

// Mouse: accumulated relative motion and button state for DirectInput mouse devices.
void MouseMotion(int dx, int dy, int wheel);
void MouseButton(int index, bool down);			// 0 left, 1 right, 2 middle, 3/4 x buttons
void MouseTake(int *dx, int *dy, int *wheel, uint8_t buttons[8]);

// Raw input: which devices the game registered for (usage page 1: 2 = mouse, 6 = keyboard).
extern bool g_rawMouse, g_rawKeyboard;
HRAWINPUT StoreRawInput(const RAWINPUT &ri);	// ring buffer; returns the WM_INPUT lParam handle
const RAWINPUT *FetchRawInput(HRAWINPUT h);

} // namespace compat
