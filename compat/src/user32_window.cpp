// user32: windows, the message queue, input messages, geometry, monitors, cursor, keyboard.
// Windows are NSWindows (user32_cocoa.mm). The process's main thread belongs to Cocoa (compat_RunMainEventLoop):
// it turns Cocoa events into messages on the queue below, which the game's render thread pumps.
#include "kobject.h"
#include <dbt.h>
#include "input_state.h"
#include "macwin.h"
#include "modhost.h"
#include "paths.h"
#include "utf.h"

#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <string.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#ifndef WM_INPUT
#define WM_INPUT 0x00FF
#endif

namespace compat {

// ---------------------------------------------------------------- classes and windows
struct WndClass
{
	std::u16string name;
	WNDPROC proc;
	UINT style;
	int wndExtra;
	HINSTANCE inst;
	HICON icon;
	HCURSOR cursor;
};
static std::mutex s_classLock;
static std::vector<WndClass> s_classes;
static ATOM s_nextAtom = 0xC000;

struct Wnd
{
	static constexpr uint32_t kMagic = 0x57494E44;	// 'WIND'
	uint32_t magic = kMagic;
	macwin_window *mw = nullptr;
	WNDPROC proc = nullptr;
	DWORD style = 0, exStyle = 0;
	LONG_PTR userData = 0, id = 0;
	HINSTANCE inst = nullptr;
	HWND parent = nullptr;
	std::u16string className, title;
	std::vector<LONG_PTR> extra;
	// cached client rectangle in screen game pixels
	int cx = 0, cy = 0, cw = 0, ch = 0;
	bool visible = false, minimized = false, maximized = false, destroyed = false;
};
static std::mutex s_windowsLock;
static std::vector<Wnd *> s_windows;		// created on game threads, walked by the Cocoa thread too
static Wnd *s_focus = nullptr, *s_capture = nullptr;
static bool s_appActive = true;
static bool s_overlay = false;	// macOS: the trainer has the keyboard and mouse (MW_OVERLAY)

static Wnd *W(HWND h)
{
	Wnd *w = (Wnd *)h;
	if (!w || (uintptr_t)w < 0x10000) return nullptr;
	return w->magic == Wnd::kMagic && !w->destroyed ? w : nullptr;
}

static unsigned MacStyle(DWORD style)
{
	if (style & WS_POPUP) return 0;
	unsigned s = 0;
	if ((style & WS_CAPTION) == WS_CAPTION) s |= MWS_TITLED;
	if (style & WS_THICKFRAME) s |= MWS_RESIZABLE;
	if (style & WS_MINIMIZEBOX) s |= MWS_MINIATURIZABLE;
	if (style & WS_SYSMENU) s |= MWS_CLOSABLE;
	if (!s && !(style & WS_POPUP) && (style & WS_BORDER)) s |= MWS_TITLED;
	return s;
}
static int TitleHeight(DWORD style) { return (MacStyle(style) & MWS_TITLED) ? macwin_title_height() : 0; }

static void RefreshRect(Wnd *w)
{
	if (w->mw) macwin_get_client_rect(w->mw, &w->cx, &w->cy, &w->cw, &w->ch);
}

// ---------------------------------------------------------------- message queue
struct QMsg { MSG msg; };
static std::mutex s_queueLock;
static std::deque<MSG> s_queue;
static bool s_quitPosted = false;
static int s_quitCode = 0;
static DWORD s_lastMessageTime = 0;

struct Timer { HWND hwnd; UINT_PTR id; UINT ms; TIMERPROC fn; uint64_t due; };
static std::mutex s_timerLock;
static std::vector<Timer> s_timers;

static void Post(HWND h, UINT msg, WPARAM w, LPARAM l)
{
	MSG m;
	memset(&m, 0, sizeof(m));
	m.hwnd = h; m.message = msg; m.wParam = w; m.lParam = l;
	m.time = (DWORD)NowMs();
	{
		std::lock_guard<std::mutex> g(s_queueLock);
		s_queue.push_back(m);
	}
	if (!macwin_is_main_thread()) macwin_wake();
}

static LRESULT Send(Wnd *w, UINT msg, WPARAM wp, LPARAM lp)
{
	if (!w || !w->proc) return 0;
	return w->proc((HWND)w, msg, wp, lp);
}

static std::vector<Wnd *> WindowList()
{
	std::lock_guard<std::mutex> g(s_windowsLock);
	return s_windows;
}

static Wnd *MainWindow()
{
	for (Wnd *w : WindowList()) if (!w->destroyed && !w->parent) return w;
	return nullptr;
}

// ---------------------------------------------------------------- input translation
static DWORD MkFlags()
{
	DWORD f = 0;
	if (VkDown(VK_LBUTTON)) f |= MK_LBUTTON;
	if (VkDown(VK_RBUTTON)) f |= MK_RBUTTON;
	if (VkDown(VK_MBUTTON)) f |= MK_MBUTTON;
	if (VkDown(VK_XBUTTON1)) f |= MK_XBUTTON1;
	if (VkDown(VK_XBUTTON2)) f |= MK_XBUTTON2;
	if (VkDown(VK_SHIFT)) f |= MK_SHIFT;
	if (VkDown(VK_CONTROL)) f |= MK_CONTROL;
	return f;
}

static double s_rawFracX = 0, s_rawFracY = 0;

static void RawMouse(USHORT buttonFlags, USHORT buttonData, LONG dx, LONG dy)
{
	if (!g_rawMouse) return;
	RAWINPUT ri;
	memset(&ri, 0, sizeof(ri));
	ri.header.dwType = RIM_TYPEMOUSE;
	ri.header.dwSize = sizeof(RAWINPUTHEADER) + sizeof(RAWMOUSE);
	ri.header.hDevice = (HANDLE)(uintptr_t)1;
	ri.header.wParam = RIM_INPUT;
	ri.data.mouse.usFlags = MOUSE_MOVE_RELATIVE;
	ri.data.mouse.usButtonFlags = buttonFlags;
	ri.data.mouse.usButtonData = buttonData;
	ri.data.mouse.lLastX = dx;
	ri.data.mouse.lLastY = dy;
	Wnd *w = s_focus ? s_focus : MainWindow();
	Post((HWND)w, WM_INPUT, RIM_INPUT, (LPARAM)StoreRawInput(ri));
}

static void RawKey(const KeyInfo &k, bool down)
{
	if (!g_rawKeyboard || !k.dik) return;
	RAWINPUT ri;
	memset(&ri, 0, sizeof(ri));
	ri.header.dwType = RIM_TYPEKEYBOARD;
	ri.header.dwSize = sizeof(RAWINPUTHEADER) + sizeof(RAWKEYBOARD);
	ri.header.hDevice = (HANDLE)(uintptr_t)2;
	ri.header.wParam = RIM_INPUT;
	ri.data.keyboard.MakeCode = k.dik & 0x7F;
	ri.data.keyboard.Flags = (USHORT)((down ? RI_KEY_MAKE : RI_KEY_BREAK) | ((k.dik & 0x80) ? RI_KEY_E0 : 0));
	ri.data.keyboard.VKey = k.vk;
	ri.data.keyboard.Message = down ? WM_KEYDOWN : WM_KEYUP;
	Wnd *w = s_focus ? s_focus : MainWindow();
	Post((HWND)w, WM_INPUT, RIM_INPUT, (LPARAM)StoreRawInput(ri));
}

static WPARAM GenericVk(unsigned vk)
{
	switch (vk)
	{
	case VK_LSHIFT: case VK_RSHIFT: return VK_SHIFT;
	case VK_LCONTROL: case VK_RCONTROL: return VK_CONTROL;
	case VK_LMENU: case VK_RMENU: return VK_MENU;
	default: return vk;
	}
}

static void KeyMessage(Wnd *w, const KeyInfo &k, bool down, bool repeat, uint32_t time)
{
	bool wasDown = VkDown(k.vk);
	if (!repeat) KeyEvent(k, down, time);
	if (!repeat) RawKey(k, down);
	if (!repeat && k.vk) modhost_key(k.vk, down);	// 2026-11-03: the ScriptHook add-on's plugins (Menyoo's F8, its numpad keys)
	if (!k.vk || !w) return;
	bool alt = VkDown(VK_MENU);
	bool sys = alt || k.vk == VK_F10;
	UINT msg = down ? (sys ? WM_SYSKEYDOWN : WM_KEYDOWN) : (sys ? WM_SYSKEYUP : WM_KEYUP);
	LPARAM lp = 1 | ((LPARAM)(k.dik & 0x7F) << 16) | ((k.dik & 0x80) ? (1 << 24) : 0)
	          | (alt ? (1 << 29) : 0) | ((down ? (repeat || wasDown) : 1) ? (1 << 30) : 0) | (down ? 0 : (LPARAM)1u << 31);
	Post((HWND)w, msg, GenericVk(k.vk), lp);
}

static void UpdateCursorLock();
static void EventClientPos(Wnd *w, const macwin_event &e, int *x, int *y, bool move);

static void Translate(const macwin_event &e)
{
	Wnd *w = W((HWND)e.userdata);
	s_lastMessageTime = e.timeMs;
	switch (e.type)
	{
	case MW_KEYDOWN:
	case MW_KEYUP:
		KeyMessage(w, KeyFromMac(e.keyCode), e.type == MW_KEYDOWN, e.isRepeat, e.timeMs);
		break;
	case MW_FLAGS:
	{
		const KeyInfo &k = KeyFromMac(e.keyCode);
		if (k.vk == VK_CAPITAL)
		{
			SetCapsLock(e.down);
			KeyMessage(w, k, true, false, e.timeMs);
			KeyMessage(w, k, false, false, e.timeMs);
		}
		else if (e.down != VkDown(k.vk))
			KeyMessage(w, k, e.down, false, e.timeMs);
		break;
	}
	case MW_CHAR:
		if (w) Post((HWND)w, VkDown(VK_MENU) && !VkDown(VK_CONTROL) ? WM_SYSCHAR : WM_CHAR, e.ch, 1);
		break;
	case MW_MOUSEMOVE:
	{
		MouseMotion((int)lround(e.dx), (int)lround(e.dy), 0);
		s_rawFracX += e.dx; s_rawFracY += e.dy;
		LONG rx = (LONG)s_rawFracX, ry = (LONG)s_rawFracY;
		s_rawFracX -= rx; s_rawFracY -= ry;
		if (rx || ry) RawMouse(0, 0, rx, ry);
		int cx, cy;
		EventClientPos(w, e, &cx, &cy, true);
		if (w) Post((HWND)w, WM_MOUSEMOVE, MkFlags(), MAKELPARAM((short)cx, (short)cy));
		break;
	}
	case MW_MOUSEDOWN:
	case MW_MOUSEUP:
	{
		bool down = e.type == MW_MOUSEDOWN;
		static const UINT downMsg[5] = { WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN, WM_XBUTTONDOWN, WM_XBUTTONDOWN };
		static const UINT upMsg[5] = { WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP, WM_XBUTTONUP, WM_XBUTTONUP };
		static const unsigned vks[5] = { VK_LBUTTON, VK_RBUTTON, VK_MBUTTON, VK_XBUTTON1, VK_XBUTTON2 };
		static const USHORT rawDown[5] = { RI_MOUSE_LEFT_BUTTON_DOWN, RI_MOUSE_RIGHT_BUTTON_DOWN, RI_MOUSE_MIDDLE_BUTTON_DOWN, RI_MOUSE_BUTTON_4_DOWN, RI_MOUSE_BUTTON_5_DOWN };
		static const USHORT rawUp[5] = { RI_MOUSE_LEFT_BUTTON_UP, RI_MOUSE_RIGHT_BUTTON_UP, RI_MOUSE_MIDDLE_BUTTON_UP, RI_MOUSE_BUTTON_4_UP, RI_MOUSE_BUTTON_5_UP };
		int b = e.button < 0 || e.button > 4 ? 2 : e.button;
		KeyInfo k = { 0, (uint8_t)vks[b] };
		KeyEvent(k, down, e.timeMs);
		MouseButton(b, down);
		RawMouse(down ? rawDown[b] : rawUp[b], 0, 0, 0);
		WPARAM wp = MkFlags();
		if (b >= 3) wp |= (WPARAM)(b == 3 ? XBUTTON1 : XBUTTON2) << 16;
		int cx, cy;
		EventClientPos(w, e, &cx, &cy, false);
		if (w) Post((HWND)w, down ? downMsg[b] : upMsg[b], wp, MAKELPARAM((short)cx, (short)cy));
		break;
	}
	case MW_WHEEL:
	case MW_HWHEEL:
	{
		bool h = e.type == MW_HWHEEL;
		if (!h) MouseMotion(0, 0, e.wheel);
		RawMouse(h ? RI_MOUSE_HWHEEL : RI_MOUSE_WHEEL, (USHORT)(short)e.wheel, 0, 0);
		if (w)
		{
			int cx, cy;
			EventClientPos(w, e, &cx, &cy, false);
			int sx = w->cx + cx, sy = w->cy + cy;	// wheel messages carry screen coordinates
			Post((HWND)w, h ? WM_MOUSEHWHEEL : WM_MOUSEWHEEL, MAKEWPARAM(MkFlags(), (short)e.wheel), MAKELPARAM((short)sx, (short)sy));
		}
		break;
	}
	case MW_ACTIVATE:
		if (w)
		{
			s_focus = w;
			Post((HWND)w, WM_ACTIVATE, WA_ACTIVE, 0);
			Post((HWND)w, WM_SETFOCUS, 0, 0);
		}
		UpdateCursorLock();
		break;
	case MW_DEACTIVATE:
		ReleaseAllKeys(e.timeMs);
		if (w)
		{
			Post((HWND)w, WM_ACTIVATE, WA_INACTIVE, 0);
			Post((HWND)w, WM_KILLFOCUS, 0, 0);
			if (s_focus == w) s_focus = nullptr;
		}
		UpdateCursorLock();
		break;
	case MW_APP_ACTIVE:
	case MW_APP_INACTIVE:
		s_appActive = e.type == MW_APP_ACTIVE;
		for (Wnd *x : WindowList()) if (!x->destroyed) Post((HWND)x, WM_ACTIVATEAPP, s_appActive, 0);
		UpdateCursorLock();
		break;
	case MW_RESIZE:
	case MW_MOVE:
		if (w)
		{
			int ow = w->cw, oh = w->ch;
			RefreshRect(w);
			if (e.type == MW_MOVE) Post((HWND)w, WM_MOVE, 0, MAKELPARAM((short)w->cx, (short)w->cy));
			else if (ow != w->cw || oh != w->ch)
				Post((HWND)w, WM_SIZE, w->maximized ? SIZE_MAXIMIZED : SIZE_RESTORED, MAKELPARAM(w->cw, w->ch));
		}
		break;
	case MW_MINIMIZE:
		if (w) { w->minimized = true; Post((HWND)w, WM_SIZE, SIZE_MINIMIZED, 0); }
		break;
	case MW_RESTORE:
		if (w) { w->minimized = false; RefreshRect(w); Post((HWND)w, WM_SIZE, SIZE_RESTORED, MAKELPARAM(w->cw, w->ch)); }
		break;
	case MW_CLOSE:
		if (w) Post((HWND)w, WM_CLOSE, 0, 0);
		break;
	case MW_QUIT:
		if (Wnd *m = MainWindow()) Post((HWND)m, WM_CLOSE, 0, 0);
		else { s_quitPosted = true; }
		break;
	case MW_OVERLAY:	// 2026-10-28, the Mac's trainer: whatever was held goes up; the cursor is free while it shows
	{
		s_overlay = e.down;
		ReleaseAllKeys(e.timeMs);
		static const unsigned vks[5] = { VK_LBUTTON, VK_RBUTTON, VK_MBUTTON, VK_XBUTTON1, VK_XBUTTON2 };
		for (int b = 0; b < 5; b++)
		{
			KeyInfo k = { 0, (uint8_t)vks[b] };
			KeyEvent(k, false, e.timeMs);
			MouseButton(b, false);
		}
		UpdateCursorLock();
		break;
	}
	}
}

static void FireTimers()
{
	uint64_t now = NowMs();
	std::lock_guard<std::mutex> g(s_timerLock);
	for (Timer &t : s_timers)
		if (now >= t.due)
		{
			t.due = now + (t.ms ? t.ms : 1);
			Post(t.hwnd, WM_TIMER, t.id, (LPARAM)t.fn);
		}
}

static uint64_t NextTimerDue()
{
	std::lock_guard<std::mutex> g(s_timerLock);
	uint64_t best = 0;
	for (Timer &t : s_timers) if (!best || t.due < best) best = t.due;
	return best;
}

extern "C" void compat_MapZoomAdd(float logScale);	// input_state.cpp
// MACPORT_TEST_KEYS="<seconds>:<macOS keycode>[:<held ms>],..." in the environment presses those keys that long after
// the first pump, for scripted screenshots of menus and the phone at other screen shapes (53 Esc, 126 Up, 125 Down, 36
// Return, 58 Option). A key is let go after 150 ms, or after the held time given (2026-11-06: holding the character
// wheel's Alt while arrows pick a card).
struct TestKey { uint64_t at; unsigned short code; int state; unsigned held; };
static std::vector<TestKey> s_keys;	// the main thread's (Pump)
static void ParseTestKeys(const char *spec, uint64_t base)
{
	double sec;
	unsigned code, held;
	int used;
	while (spec && sscanf(spec, " %lf:%u%n", &sec, &code, &used) == 2)
	{
		spec += used;
		held = 150;
		if (*spec == ':' && sscanf(spec, ":%u%n", &held, &used) == 1)
			spec += used;
		s_keys.push_back({ base + (uint64_t)(sec * 1000), (unsigned short)code, 0, held });
		spec = *spec == ',' ? spec + 1 : NULL;
	}
}
// batch 159 (Mac tests of the local GTA Online: the game's MACPORT_FM_TEST "keys"): more keys in MACPORT_TEST_KEYS' form from
// the game thread, timed from when they're queued; the main thread's next pump takes them
static std::mutex s_keysQueueLock;
static std::vector<std::pair<uint64_t, std::string>> s_keysQueued;
extern "C" __attribute__((visibility("default"))) void compat_TestKeysQueue(const char *spec)
{
	if (!spec || !*spec) return;
	std::lock_guard<std::mutex> g(s_keysQueueLock);
	s_keysQueued.push_back({ NowMs(), spec });
}
static std::atomic<unsigned> s_testButtons{ 0 };	// batch 178: the test buttons held (ioMouse takes them while the window isn't in front: bit 0 left, 1 right)
extern "C" __attribute__((visibility("default"))) unsigned compat_TestMouseButtons() { return s_testButtons; }
static void TestKeys()
{
	static bool s_parsed;
	const uint64_t now = NowMs();
	if (!s_parsed)
	{
		s_parsed = true;
		ParseTestKeys(getenv("MACPORT_TEST_KEYS"), now);
	}
	{
		std::lock_guard<std::mutex> g(s_keysQueueLock);
		for (const auto &q : s_keysQueued) ParseTestKeys(q.second.c_str(), q.first);
		s_keysQueued.clear();
	}
	for (TestKey &k : s_keys)
		if (k.state < 2 && now >= k.at + (k.state ? k.held : 0))
		{
			if (k.code == 9003 || k.code == 9004)	// batch 158: not a key, the right mouse button (the browser's back and close); batch 178: the left one (a roulette bet)
			{
				Wnd *main = MainWindow();
				macwin_event ev = {};
				ev.type = k.state ? MW_MOUSEUP : MW_MOUSEDOWN;
				ev.userdata = main;
				ev.timeMs = (uint32_t)now;
				ev.button = k.code == 9003 ? 1 : 0;
				s_testButtons = k.state ? s_testButtons & ~(1u << ev.button) : s_testButtons | 1u << ev.button;
				fprintf(stderr, "[macport] test %s button %s\n", k.code == 9003 ? "right" : "left", k.state ? "up" : "down");
				Translate(ev);
				k.state++;
				continue;
			}
			if (k.code == 9001 || k.code == 9002)	// 2026-10-29: not a key, a pinch on the pause map (input_state.cpp): 9001 in, 9002 out
			{
				fprintf(stderr, "[macport] test pinch %s\n", k.code == 9001 ? "in" : "out");
				compat_MapZoomAdd(k.code == 9001 ? 0.47f : -0.47f);
				k.state = 2;
				continue;
			}
			fprintf(stderr, "[macport] test key %u %s\n", k.code, k.state ? "up" : "down");
			KeyMessage(MainWindow(), KeyFromMac(k.code), k.state == 0, false, (uint32_t)now);
			// 2026-11-21: the hold counts from the real press: a key queued while this loop slept (MACPORT_FM_TEST's "keys"
			// from the game thread) was pressed and let go in the same pump, between two of the game's keyboard reads, and lost
			if (k.state == 0)
				k.at = now;
			k.state++;
		}
}
// The next test key's moment, 0 for none: the Mac's main loop wakes for it (its idle wait is 0.5 s, so a 150 ms tap was
// let go ~0.5 s late and read as a hold; 2026-11-06)
__attribute__((unused)) static uint64_t NextTestKeyDue()	// (the iPhone's loop is UIKit's)
{
	uint64_t best = 0;
	for (const TestKey &k : s_keys)
		if (k.state < 2)
		{
			const uint64_t t = k.at + (k.state ? k.held : 0);
			if (!best || t < best) best = t;
		}
	return best;
}

static void Pump(double timeout)
{
	if (!macwin_is_main_thread()) return;
	macwin_event ev[64];
	int n = macwin_poll(ev, 64, timeout);
	for (int i = 0; i < n; i++) Translate(ev[i]);
	TestKeys();
	FireTimers();
}

static bool Matches(const MSG &m, HWND h, UINT minF, UINT maxF)
{
	if (h && h != (HWND)-1 && m.hwnd != h) return false;
	if (h == (HWND)-1 && m.hwnd) return false;
	if (minF == 0 && maxF == 0) return true;
	return m.message >= minF && m.message <= maxF;
}

static bool Take(LPMSG out, HWND h, UINT minF, UINT maxF, bool remove)
{
	std::lock_guard<std::mutex> g(s_queueLock);
	for (auto it = s_queue.begin(); it != s_queue.end(); ++it)
		if (Matches(*it, h, minF, maxF))
		{
			*out = *it;
			if (remove) s_queue.erase(it);
			return true;
		}
	if (s_quitPosted && (minF == 0 && maxF == 0 || (WM_QUIT >= minF && WM_QUIT <= maxF)))
	{
		memset(out, 0, sizeof(*out));
		out->message = WM_QUIT;
		out->wParam = (WPARAM)s_quitCode;
		if (remove) s_quitPosted = false;
		return true;
	}
	return false;
}

// ---------------------------------------------------------------- cursor
static int s_cursorCount = 0;			// ShowCursor display counter (>= 0 visible)
static bool s_clip = false;
static RECT s_clipRect;
static HCURSOR s_cursor = (HCURSOR)(uintptr_t)1;

// While the game hides and clips the cursor, the Mac cursor is detached from the mouse
// (CGAssociateMouseAndMouseCursorPosition) so camera motion never stops at a screen edge. A detached cursor doesn't
// move, but Windows' hidden cursor does, inside the clip rectangle, and games read it with GetCursorPos (GTA's menu
// pointer does). So while detached, a virtual cursor follows the mouse deltas. The Cocoa thread moves it, game
// threads read it.
static std::mutex s_cursorLock;
static bool s_locked = false;
static double s_virtX, s_virtY;			// screen game pixels, valid while s_locked

static void ClampVirtual()
{
	if (!s_clip) return;
	s_virtX = std::min(std::max(s_virtX, (double)s_clipRect.left), (double)(s_clipRect.right - 1));
	s_virtY = std::min(std::max(s_virtY, (double)s_clipRect.top), (double)(s_clipRect.bottom - 1));
}

static void CursorPos(int *x, int *y)
{
	std::lock_guard<std::mutex> g(s_cursorLock);
	if (s_locked) { *x = (int)lround(s_virtX); *y = (int)lround(s_virtY); return; }
	macwin_cursor_pos(x, y);
}

// Cocoa thread: a mouse event's position in client coordinates (the virtual cursor's while detached). A touch (iOS) has
// no motion to follow: the virtual cursor goes to its point, or anything reading GetCursorPos in the world (the phone's
// browser, whose pointer stayed in the corner) never sees the finger.
static void EventClientPos(Wnd *w, const macwin_event &e, int *x, int *y, bool move)
{
	*x = e.x; *y = e.y;
	std::lock_guard<std::mutex> g(s_cursorLock);
	if (!s_locked) return;
	if (e.absolute) { s_virtX = e.x + (w ? w->cx : 0); s_virtY = e.y + (w ? w->cy : 0); ClampVirtual(); }
	else if (move) { s_virtX += e.dx; s_virtY += e.dy; ClampVirtual(); }
	if (w) { *x = (int)lround(s_virtX) - w->cx; *y = (int)lround(s_virtY) - w->cy; }
}

static void UpdateCursorLock()
{
	std::lock_guard<std::mutex> g(s_cursorLock);
	bool active = s_appActive && s_focus && !s_overlay;	// the trainer over the game wants the cursor as it is
	bool lock = active && s_clip && s_cursorCount < 0;
	if (lock != s_locked)
	{
		if (lock) { int x, y; macwin_cursor_pos(&x, &y); s_virtX = x; s_virtY = y; ClampVirtual(); }
		else if (active) macwin_cursor_warp((int)lround(s_virtX), (int)lround(s_virtY));	// shown again where the game had it
		s_locked = lock;
	}
	macwin_cursor_lock(lock);
	macwin_cursor_show(!(active && (s_cursorCount < 0 || !s_cursor)));
}

// ---------------------------------------------------------------- monitors
struct Screen { int x, y, w, h, wx, wy, ww, wh, hz; char name[128]; };
static std::vector<Screen> Screens()
{
	std::vector<Screen> v;
	int n = macwin_screen_count();
	for (int i = 0; i < n; i++)
	{
		Screen s;
		if (macwin_screen_info(i, &s.x, &s.y, &s.w, &s.h, &s.wx, &s.wy, &s.ww, &s.wh, &s.hz, s.name, sizeof(s.name))) v.push_back(s);
	}
	if (v.empty()) { Screen s = { 0, 0, 1440, 900, 0, 0, 1440, 900, 60, "Display" }; v.push_back(s); }
#if !MACPORT_IOS
	// MACPORT_TEST_SCREEN=<w>x<h> (a Mac test, 2026-10-23): the first screen that size, e.g. upright like a phone's in the
	// Full Screen vertical mode, for the game's mode and resolution lists
	static const char *test = getenv("MACPORT_TEST_SCREEN");
	int tw = 0, th = 0;
	if (test && sscanf(test, "%dx%d", &tw, &th) == 2 && tw > 0 && th > 0)
	{
		v[0].w = v[0].ww = tw;
		v[0].h = v[0].wh = th;
	}
#endif
	return v;
}
static HMONITOR MonitorAt(int x, int y, DWORD flags)
{
	std::vector<Screen> s = Screens();
	for (size_t i = 0; i < s.size(); i++)
		if (x >= s[i].x && x < s[i].x + s[i].w && y >= s[i].y && y < s[i].y + s[i].h) return (HMONITOR)(uintptr_t)(i + 1);
	if (flags == MONITOR_DEFAULTTONULL) return NULL;
	// nearest by center distance
	size_t best = 0; double bd = 1e30;
	for (size_t i = 0; i < s.size(); i++)
	{
		double cx = s[i].x + s[i].w / 2.0 - x, cy = s[i].y + s[i].h / 2.0 - y;
		double d = cx * cx + cy * cy;
		if (d < bd) { bd = d; best = i; }
	}
	return (HMONITOR)(uintptr_t)(flags == MONITOR_DEFAULTTOPRIMARY ? 1 : best + 1);
}

// Display modes: the current one (last) plus smaller sizes. DXMT's DXGI output lists these (it asks
// EnumDisplaySettingsW), so this is the game's Resolution menu, which keeps modes at least 800 wide
// (grcAdapterD3D11Output::FilterModes). The display mode itself never changes: in Fullscreen the game's frame is
// stretched over the screen (upscaled by MetalFX first when that is on), so a smaller size trades sharpness for speed;
// with the Aspect Ratio on Auto the game draws for the screen's shape whatever the size. Borderless centres a window
// of that size instead.
struct Mode { int w, h, hz; };
static bool NarrowScreen(const Screen &sc) { return sc.h > 0 && sc.w < sc.h * 1.7; }	// an iPad's, not a phone's or a Mac's
static bool PortraitScreen(const Screen &sc) { return sc.h > sc.w; }	// the full-screen vertical mode's (iOS, 2026-10-23)
static void AddMode(std::vector<Mode> &m, const Screen &sc, int w, int h)
{
	w &= ~1;
	h &= ~1;
	// the game keeps modes from 800 wide, portrait ones from 400 (grcAdapterD3D11Output::FilterModes, game batch 76)
	if (w < (PortraitScreen(sc) ? 400 : 800) || w > sc.w || h > sc.h || (w == sc.w && h == sc.h)) return;
	for (const Mode &x : m) if (x.w == w && x.h == h) return;
	m.push_back({ w, h, sc.hz });
}
static std::vector<Mode> ModesFor(const Screen &sc)
{
	std::vector<Mode> m;
	// fractions of the screen in its own shape (19.5:9 on recent iPhones, 16:10 on most Macs)
	static const int fractions[][2] = { {1,3}, {2,5}, {1,2}, {3,5}, {2,3}, {3,4}, {5,6} };
	for (auto &f : fractions) AddMode(m, sc, sc.w * f[0] / f[1], sc.h * f[0] / f[1]);
	// and the usual sizes that fit: a phone gets the 16:9 ones, an iPad (4:3 to 3:2) the usual heights in its own
	// shape, as a 16:9 frame stretched over it would squeeze the HUD (the game sizes it by the back buffer)
#if MACPORT_IOS
	if (PortraitScreen(sc))	// the full-screen vertical mode: the usual widths in the screen's own shape
	{
		static const int widths[] = { 480, 540, 576, 600, 648, 720, 768, 810, 864, 900, 960, 1080, 1200, 1440 };
		for (int w : widths) AddMode(m, sc, w, (int)lround((double)w * sc.h / sc.w));
	}
	else if (NarrowScreen(sc))
	{
		static const int heights[] = { 600, 648, 720, 768, 810, 864, 900, 960, 1080, 1200, 1440 };
		for (int h : heights) AddMode(m, sc, (int)lround((double)h * sc.w / sc.h), h);
	}
	static const int sizes[][2] = { {854,480}, {960,540}, {1024,576}, {1152,648}, {1280,720}, {1600,900}, {1920,1080} };
	if (!NarrowScreen(sc))
#else
	static const int sizes[][2] = { {800,600}, {854,480}, {960,540}, {960,600}, {1024,576}, {1024,640}, {1024,768},
	                                {1152,648}, {1152,720}, {1280,720}, {1280,800}, {1366,768}, {1440,900}, {1600,900},
	                                {1680,1050}, {1920,1080}, {1920,1200}, {2560,1440}, {2560,1600}, {2880,1800}, {3024,1964}, {3456,2234} };
#endif
	for (auto &z : sizes) AddMode(m, sc, z[0], z[1]);
	std::sort(m.begin(), m.end(), [](const Mode &a, const Mode &b) { return a.w * a.h < b.w * b.h; });
	m.push_back({ sc.w, sc.h, sc.hz });
#if MACPORT_IOS
	// 2026-11-07 (the user's list: "higher resolution option - up to device native res"): past the screen's own size (the
	// game's screen is 2 pixels a point) up to the panel's pixels (3 a point on most iPhones: 2532x1170 on a 13 Pro): its shape
	// at 2.5 and 3 a point, and the 16:9 sizes that fit. They come after the screen's own size, which stays the current mode
	// (CurrentMode): the game's window doesn't change (macwin_set_client_rect does nothing here); DXMT gives the layer a
	// drawable the frame's size (capped at the panel's pixels), so Core Animation shows a native-size frame 1:1.
	int nw = 0, nh = 0;
	if (macwin_screen_pixels(&nw, &nh) && (sc.w >= sc.h) != (nw >= nh)) std::swap(nw, nh);	// as the screen is held
	if (nw > sc.w && nh > sc.h)
	{
		std::vector<Mode> above;
		auto add = [&](int w, int h) {
			w &= ~1;
			h &= ~1;
			if (w > nw || h > nh || (w <= sc.w && h <= sc.h)) return;
			for (const Mode &x : above) if (x.w == w && x.h == h) return;
			above.push_back({ w, h, sc.hz });
		};
		for (double k : { 1.25, 1.5 }) add((int)lround(sc.w * k), (int)lround(sc.h * k));
		add(nw, nh);
		static const int wide[][2] = { {1920,1080}, {2560,1440} };
		if (!PortraitScreen(sc))
			for (auto &z : wide) add(z[0], z[1]);
		std::sort(above.begin(), above.end(), [](const Mode &a, const Mode &b) { return a.w * a.h < b.w * b.h; });
		m.insert(m.end(), above.begin(), above.end());
	}
#endif
	return m;
}
// The screen's own size in the list: the current mode (iOS has larger sizes after it since 2026-11-07)
static size_t CurrentMode(const std::vector<Mode> &m, const Screen &sc)
{
	for (size_t i = 0; i < m.size(); i++) if (m[i].w == sc.w && m[i].h == sc.h) return i;
	return m.size() - 1;
}
static std::vector<Mode> Modes(int screen)
{
	std::vector<Screen> s = Screens();
	if (screen < 0 || screen >= (int)s.size()) screen = 0;
	return ModesFor(s[screen]);
}

template <class DEVMODE_T>
static BOOL FillDevMode(int screen, DWORD mode, DEVMODE_T *dm)
{
	std::vector<Mode> modes = Modes(screen);
	Mode md;
	std::vector<Screen> s = Screens();
	if (mode == ENUM_CURRENT_SETTINGS || mode == ENUM_REGISTRY_SETTINGS) md = modes[CurrentMode(modes, s[screen >= 0 && screen < (int)s.size() ? screen : 0])];
	else if (mode < modes.size()) md = modes[mode];
	else return FALSE;
	WORD size = dm->dmSize;
	memset((char *)dm + offsetof(DEVMODE_T, dmSpecVersion), 0, sizeof(*dm) - offsetof(DEVMODE_T, dmSpecVersion));
	dm->dmSize = size ? size : (WORD)sizeof(*dm);
	dm->dmFields = DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_DISPLAYORIENTATION;
	dm->dmBitsPerPel = 32;
	dm->dmPelsWidth = (DWORD)md.w;
	dm->dmPelsHeight = (DWORD)md.h;
	dm->dmDisplayFrequency = (DWORD)md.hz;
	dm->dmDisplayOrientation = DMDO_DEFAULT;
	return TRUE;
}

static int ScreenFromDeviceName(const std::string &name)
{
	if (name.empty()) return 0;
	size_t p = name.find("DISPLAY");
	if (p == std::string::npos) return 0;
	return atoi(name.c_str() + p + 7) - 1;
}

template <class DD, class CH>
static BOOL DisplayDevice(DWORD idx, DD *dd, bool monitor)
{
	std::vector<Screen> s = Screens();
	if (idx >= s.size()) return FALSE;
	char name[32], id[64];
	snprintf(name, sizeof(name), monitor ? "\\\\.\\DISPLAY%u\\Monitor0" : "\\\\.\\DISPLAY%u", idx + 1);
	snprintf(id, sizeof(id), "PCI\\VEN_106B&DEV_0001&SUBSYS_00000000&REV_00");
	auto put = [](CH *dst, size_t cap, const char *src)
	{
		size_t i = 0;
		for (; src[i] && i + 1 < cap; i++) dst[i] = (CH)(unsigned char)src[i];
		dst[i] = 0;
	};
	put(dd->DeviceName, sizeof(dd->DeviceName) / sizeof(CH), name);
	put(dd->DeviceString, sizeof(dd->DeviceString) / sizeof(CH), monitor ? s[idx].name : "Apple GPU");
	put(dd->DeviceID, sizeof(dd->DeviceID) / sizeof(CH), id);
	put(dd->DeviceKey, sizeof(dd->DeviceKey) / sizeof(CH), "");
	dd->StateFlags = DISPLAY_DEVICE_ATTACHED_TO_DESKTOP | (idx == 0 ? DISPLAY_DEVICE_PRIMARY_DEVICE : 0);
	return TRUE;
}
} // namespace compat

using namespace compat;

extern "C" {

// For DXMT's native window-system integration: the CAMetalLayer/NSView behind an HWND.
__attribute__((visibility("default"))) void *compat_GetMetalLayer(HWND h) { Wnd *w = W(h); return w ? macwin_metal_layer(w->mw) : nullptr; }
// the game's FPS counter (batch 37): text in the top-right corner over the game, NULL hides it
__attribute__((visibility("default"))) void compat_SetOverlayText(const char *utf8) { macwin_set_overlay(utf8); }
// the game's frame limiter (batch 49): the display's refresh follows the limit where it can; returns the screen's
// highest refresh rate (whether DXMT can pace presents to the limit)
__attribute__((visibility("default"))) int compat_SetFrameRateLimit(int fps) { return macwin_set_frame_rate_limit(fps); }
// The Resolution list (smallest first, the screen's own size last), for the iOS launcher; returns the count
__attribute__((visibility("default"))) int compat_GetDisplayModes(int *w, int *h, int max)
{
	std::vector<Mode> m = Modes(0);
	int n = 0;
	for (const Mode &x : m)
		if (n < max) { w[n] = x.w; h[n] = x.h; n++; }
	return n;
}
// 2026-11-07: which of them is the screen's own size (the launcher's presets stop there; iOS lists the panel's larger
// sizes after it)
__attribute__((visibility("default"))) int compat_GetCurrentDisplayMode(void)
{
	std::vector<Screen> s = Screens();
	return (int)CurrentMode(Modes(0), s[0]);
}
#if MACPORT_IOS
// The Resolution list the full-screen vertical mode will have (the launcher, before the screen turns): the screen
// upright, w x h game pixels (user32_uikit.mm compat_PortraitScreenSize)
extern "C" void compat_PortraitScreenSize(int *w, int *h);
__attribute__((visibility("default"))) int compat_GetPortraitDisplayModes(int *w, int *h, int max)
{
	std::vector<Screen> s = Screens();
	if (s.empty()) return 0;
	Screen sc = s[0];
	compat_PortraitScreenSize(&sc.w, &sc.h);
	sc.ww = sc.w; sc.wh = sc.h;
	std::vector<Mode> m = ModesFor(sc);
	int n = 0;
	for (const Mode &x : m)
		if (n < max) { w[n] = x.w; h[n] = x.h; n++; }
	return n;
}
#endif
// A default resolution for an iPad's screen (batch 54, the low-memory profile's 960x540): the mode in the screen's own
// shape nearest it in pixels; left alone on phones and Macs
__attribute__((visibility("default"))) void compat_ScreenShapedMode(int *w, int *h)
{
#if !MACPORT_IOS
	return;
#endif
	std::vector<Screen> s = Screens();
	if (s.empty() || !NarrowScreen(s[0])) return;
	const double want = (double)*w * *h;
	const Mode *best = nullptr;
	std::vector<Mode> m = Modes(0);
	for (const Mode &x : m)
		if (!best || fabs((double)x.w * x.h - want) < fabs((double)best->w * best->h - want)) best = &x;
	if (best) { *w = best->w; *h = best->h; }
}
__attribute__((visibility("default"))) void *compat_GetNSView(HWND h) { Wnd *w = W(h); return w ? macwin_view(w->mw) : nullptr; }
__attribute__((visibility("default"))) BOOL compat_GetClientSize(HWND h, UINT *width, UINT *height)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	*width = (UINT)w->cw; *height = (UINT)w->ch;
	return TRUE;
}

// ---------------------------------------------------------------- classes
static ATOM Register(const std::u16string &name, WNDPROC proc, UINT style, int extra, HINSTANCE inst, HICON icon, HCURSOR cursor)
{
	std::lock_guard<std::mutex> g(s_classLock);
	for (auto &c : s_classes) if (c.name == name) { SetLastError(ERROR_CLASS_ALREADY_EXISTS); return 0; }
	WndClass c = { name, proc, style, extra, inst, icon, cursor };
	s_classes.push_back(c);
	return s_nextAtom++;
}
static std::u16string ClassName(LPCWSTR n)
{
	if ((uintptr_t)n < 0x10000) { char buf[16]; snprintf(buf, sizeof(buf), "#%u", (unsigned)(uintptr_t)n); return to_utf16(buf); }
	return std::u16string((const char16_t *)n);
}
static std::u16string ClassName(LPCSTR n)
{
	if ((uintptr_t)n < 0x10000) { char buf[16]; snprintf(buf, sizeof(buf), "#%u", (unsigned)(uintptr_t)n); return to_utf16(buf); }
	return to_utf16(n);
}
ATOM WINAPI RegisterClassW(const WNDCLASSW *wc) { return Register(ClassName(wc->lpszClassName), wc->lpfnWndProc, wc->style, wc->cbWndExtra, wc->hInstance, wc->hIcon, wc->hCursor); }
ATOM WINAPI RegisterClassA(const WNDCLASSA *wc) { return Register(ClassName(wc->lpszClassName), wc->lpfnWndProc, wc->style, wc->cbWndExtra, wc->hInstance, wc->hIcon, wc->hCursor); }
ATOM WINAPI RegisterClassExW(const WNDCLASSEXW *wc) { return Register(ClassName(wc->lpszClassName), wc->lpfnWndProc, wc->style, wc->cbWndExtra, wc->hInstance, wc->hIcon, wc->hCursor); }
ATOM WINAPI RegisterClassExA(const WNDCLASSEXA *wc) { return Register(ClassName(wc->lpszClassName), wc->lpfnWndProc, wc->style, wc->cbWndExtra, wc->hInstance, wc->hIcon, wc->hCursor); }
static BOOL Unregister(const std::u16string &name)
{
	std::lock_guard<std::mutex> g(s_classLock);
	for (auto it = s_classes.begin(); it != s_classes.end(); ++it) if (it->name == name) { s_classes.erase(it); return TRUE; }
	return FALSE;
}
BOOL WINAPI UnregisterClassA(LPCSTR n, HINSTANCE) { return Unregister(ClassName(n)); }
BOOL WINAPI UnregisterClassW(LPCWSTR n, HINSTANCE) { return Unregister(ClassName(n)); }

// ---------------------------------------------------------------- create / destroy
static HWND Create(DWORD exStyle, const std::u16string &cls, const std::u16string &title, DWORD style, int x, int y, int w, int h, HWND parent, HMENU menu, HINSTANCE inst, LPVOID param)
{
	WndClass wc;
	{
		std::lock_guard<std::mutex> g(s_classLock);
		bool found = false;
		for (auto &c : s_classes) if (c.name == cls) { wc = c; found = true; break; }
		if (!found) { SetLastError(ERROR_CANNOT_FIND_WND_CLASS); return NULL; }
	}
	Wnd *wnd = new Wnd();
	wnd->proc = wc.proc;
	wnd->style = style;
	wnd->exStyle = exStyle;
	wnd->inst = inst;
	wnd->parent = parent;
	wnd->id = (LONG_PTR)menu;
	wnd->className = cls;
	wnd->title = title;
	wnd->extra.resize((size_t)(wc.wndExtra + 7) / 8);

	std::vector<Screen> scr = Screens();
	if (x == CW_USEDEFAULT || (int)x == (int)0x80000000) x = scr[0].wx + 64;
	if (y == CW_USEDEFAULT || (int)y == (int)0x80000000) y = scr[0].wy + 64;
	if (w == CW_USEDEFAULT || (int)w == (int)0x80000000 || w <= 0) w = 1280;
	if (h == CW_USEDEFAULT || (int)h == (int)0x80000000 || h <= 0) h = 720;
	int th = TitleHeight(style);
	wnd->cx = x; wnd->cy = y + th; wnd->cw = w; wnd->ch = h - th > 0 ? h - th : 1;

	{
		std::lock_guard<std::mutex> g(s_windowsLock);
		s_windows.push_back(wnd);
	}
	HWND hwnd = (HWND)wnd;

	CREATESTRUCTW cs;
	memset(&cs, 0, sizeof(cs));
	cs.lpCreateParams = param; cs.hInstance = inst; cs.hMenu = menu; cs.hwndParent = parent;
	cs.cx = w; cs.cy = h; cs.x = x; cs.y = y; cs.style = (LONG)style; cs.dwExStyle = exStyle;
	cs.lpszName = (LPCWSTR)wnd->title.c_str(); cs.lpszClass = (LPCWSTR)wnd->className.c_str();

	if (!(style & WS_CHILD))
	{
		std::string t = to_utf8(title.c_str());
		wnd->mw = macwin_create(wnd->cx, wnd->cy, wnd->cw, wnd->ch, MacStyle(style), t.c_str(), hwnd);
		RefreshRect(wnd);
	}
	if (!Send(wnd, WM_NCCREATE, 0, (LPARAM)&cs) && wnd->proc) { /* games return TRUE via DefWindowProc */ }
	if (Send(wnd, WM_CREATE, 0, (LPARAM)&cs) == -1) { DestroyWindow(hwnd); return NULL; }
	Send(wnd, WM_SIZE, SIZE_RESTORED, MAKELPARAM(wnd->cw, wnd->ch));
	Send(wnd, WM_MOVE, 0, MAKELPARAM((short)wnd->cx, (short)wnd->cy));
	if (style & WS_VISIBLE) ShowWindow(hwnd, SW_SHOW);
	return hwnd;
}

HWND WINAPI CreateWindowExW(DWORD ex, LPCWSTR cls, LPCWSTR title, DWORD style, int x, int y, int w, int h, HWND parent, HMENU menu, HINSTANCE inst, LPVOID param)
{
	return Create(ex, ClassName(cls), title ? std::u16string((const char16_t *)title) : std::u16string(), style, x, y, w, h, parent, menu, inst, param);
}
HWND WINAPI CreateWindowExA(DWORD ex, LPCSTR cls, LPCSTR title, DWORD style, int x, int y, int w, int h, HWND parent, HMENU menu, HINSTANCE inst, LPVOID param)
{
	return Create(ex, ClassName(cls), title ? to_utf16(title) : std::u16string(), style, x, y, w, h, parent, menu, inst, param);
}

BOOL WINAPI DestroyWindow(HWND h)
{
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return FALSE; }
	Send(w, WM_DESTROY, 0, 0);
	Send(w, WM_NCDESTROY, 0, 0);
	w->destroyed = true;
	if (w->mw) { macwin_destroy(w->mw); w->mw = nullptr; }
	if (s_focus == w) s_focus = nullptr;
	if (s_capture == w) s_capture = nullptr;
	{
		std::lock_guard<std::mutex> g(s_queueLock);
		for (auto it = s_queue.begin(); it != s_queue.end();) if (it->hwnd == h) it = s_queue.erase(it); else ++it;
	}
	// keep the object (callers may still hold the HWND); W() rejects it from now on
	return TRUE;
}

BOOL WINAPI ShowWindow(HWND h, int cmd)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	BOOL was = w->visible;
	switch (cmd)
	{
	case SW_HIDE: w->visible = false; if (w->mw) macwin_show(w->mw, 0); break;
	case SW_MINIMIZE: case SW_SHOWMINIMIZED: case SW_SHOWMINNOACTIVE: case SW_FORCEMINIMIZE:
		w->visible = true; if (w->mw) macwin_show(w->mw, 2); break;
	case SW_MAXIMIZE: w->visible = true; w->maximized = true; if (w->mw) macwin_show(w->mw, 3); break;
	case SW_SHOWNOACTIVATE: case SW_SHOWNA: w->visible = true; if (w->mw) macwin_show(w->mw, 4); break;
	default: w->visible = true; w->maximized = false; if (w->mw) macwin_show(w->mw, 1); s_focus = w; break;
	}
	if (!was && w->visible) Send(w, WM_SHOWWINDOW, TRUE, 0);
	return was;
}
BOOL WINAPI UpdateWindow(HWND h) { return W(h) != nullptr; }
BOOL WINAPI IsWindow(HWND h) { return W(h) != nullptr; }
BOOL WINAPI IsWindowVisible(HWND h) { Wnd *w = W(h); return w && w->visible; }
BOOL WINAPI IsIconic(HWND h) { Wnd *w = W(h); return w && w->mw && macwin_is_minimized(w->mw); }
BOOL WINAPI IsZoomed(HWND h) { Wnd *w = W(h); return w && w->maximized; }
BOOL WINAPI EnableWindow(HWND, BOOL) { return FALSE; }
BOOL WINAPI IsWindowEnabled(HWND h) { return W(h) != nullptr; }

// ---------------------------------------------------------------- geometry
BOOL WINAPI GetClientRect(HWND h, LPRECT r)
{
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return FALSE; }
	r->left = 0; r->top = 0; r->right = w->cw; r->bottom = w->ch;
	return TRUE;
}
BOOL WINAPI GetWindowRect(HWND h, LPRECT r)
{
	if (h == GetDesktopWindow())
	{
		Screen s = Screens()[0];
		r->left = s.x; r->top = s.y; r->right = s.x + s.w; r->bottom = s.y + s.h;
		return TRUE;
	}
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return FALSE; }
	r->left = w->cx; r->top = w->cy - TitleHeight(w->style); r->right = w->cx + w->cw; r->bottom = w->cy + w->ch;
	return TRUE;
}
BOOL WINAPI AdjustWindowRectEx(LPRECT r, DWORD style, BOOL, DWORD) { r->top -= TitleHeight(style); return TRUE; }
BOOL WINAPI AdjustWindowRect(LPRECT r, DWORD style, BOOL menu) { return AdjustWindowRectEx(r, style, menu, 0); }

static void Place(Wnd *w, int x, int y, int ww, int wh, bool move, bool size)
{
	int th = TitleHeight(w->style);
	int ncx = move ? x : w->cx, ncy = move ? y + th : w->cy;
	int ncw = size ? ww : w->cw, nch = size ? (wh - th > 0 ? wh - th : 1) : w->ch;
	bool sized = ncw != w->cw || nch != w->ch, moved = ncx != w->cx || ncy != w->cy;
	w->cx = ncx; w->cy = ncy; w->cw = ncw; w->ch = nch;
	if (w->mw && (sized || moved)) macwin_set_client_rect(w->mw, ncx, ncy, ncw, nch);
	if (moved) Send(w, WM_MOVE, 0, MAKELPARAM((short)ncx, (short)ncy));
	if (sized) Send(w, WM_SIZE, SIZE_RESTORED, MAKELPARAM(ncw, nch));
}

BOOL WINAPI SetWindowPos(HWND h, HWND after, int x, int y, int cx, int cy, UINT flags)
{
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return FALSE; }
	if (flags & SWP_FRAMECHANGED && w->mw) macwin_set_style(w->mw, MacStyle(w->style));
	Place(w, x, y, cx, cy, !(flags & SWP_NOMOVE), !(flags & SWP_NOSIZE));
	if (flags & SWP_SHOWWINDOW) ShowWindow(h, (flags & SWP_NOACTIVATE) ? SW_SHOWNA : SW_SHOW);
	if (flags & SWP_HIDEWINDOW) ShowWindow(h, SW_HIDE);
	// WM_WINDOWPOSCHANGED, like Windows, also when the size stays the same: the game's ChangeDevice waits for it
	// (device_win32.cpp) before the device reset that applies the menu's Shadow / Reflection / Water quality, MSAA,
	// SSAO, Post FX and VSync. Without it those changes stayed pending: shown in the menu and saved, never applied.
	const UINT nothing = SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER;
	if ((flags & (nothing | SWP_FRAMECHANGED | SWP_SHOWWINDOW | SWP_HIDEWINDOW)) != nothing)
	{
		const int th = TitleHeight(w->style);
		WINDOWPOS pos = { h, after, w->cx, w->cy - th, w->cw, w->ch + th, flags };
		Send(w, WM_WINDOWPOSCHANGED, 0, (LPARAM)&pos);
	}
	return TRUE;
}
BOOL WINAPI MoveWindow(HWND h, int x, int y, int cx, int cy, BOOL) { return SetWindowPos(h, NULL, x, y, cx, cy, SWP_NOZORDER); }

BOOL WINAPI GetWindowPlacement(HWND h, WINDOWPLACEMENT *wp)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	wp->flags = 0;
	wp->showCmd = w->minimized ? SW_SHOWMINIMIZED : w->maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
	wp->ptMinPosition.x = wp->ptMinPosition.y = -1;
	wp->ptMaxPosition.x = wp->ptMaxPosition.y = -1;
	GetWindowRect(h, &wp->rcNormalPosition);
	return TRUE;
}
BOOL WINAPI SetWindowPlacement(HWND h, const WINDOWPLACEMENT *wp)
{
	const RECT &r = wp->rcNormalPosition;
	SetWindowPos(h, NULL, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER);
	ShowWindow(h, (int)wp->showCmd);
	return TRUE;
}

BOOL WINAPI ClientToScreen(HWND h, LPPOINT p)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	p->x += w->cx; p->y += w->cy;
	return TRUE;
}
BOOL WINAPI ScreenToClient(HWND h, LPPOINT p)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	p->x -= w->cx; p->y -= w->cy;
	return TRUE;
}
int WINAPI MapWindowPoints(HWND from, HWND to, LPPOINT pts, UINT n)
{
	int fx = 0, fy = 0, tx = 0, ty = 0;
	if (Wnd *w = W(from)) { fx = w->cx; fy = w->cy; }
	if (Wnd *w = W(to)) { tx = w->cx; ty = w->cy; }
	for (UINT i = 0; i < n; i++) { pts[i].x += fx - tx; pts[i].y += fy - ty; }
	return MAKELONG((short)(fx - tx), (short)(fy - ty));
}

// ---------------------------------------------------------------- window data
static LONG_PTR GetLong(HWND h, int idx)
{
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return 0; }
	switch (idx)
	{
	case GWL_STYLE: return (LONG_PTR)(LONG)w->style;
	case GWL_EXSTYLE: return (LONG_PTR)(LONG)w->exStyle;
	case GWLP_WNDPROC: return (LONG_PTR)w->proc;
	case GWLP_USERDATA: return w->userData;
	case GWLP_HINSTANCE: return (LONG_PTR)w->inst;
	case GWLP_ID: return w->id;
	case GWLP_HWNDPARENT: return (LONG_PTR)w->parent;
	default:
		if (idx >= 0 && (size_t)idx / 8 < w->extra.size()) return w->extra[(size_t)idx / 8];
		SetLastError(ERROR_INVALID_INDEX);
		return 0;
	}
}
static LONG_PTR SetLong(HWND h, int idx, LONG_PTR v)
{
	Wnd *w = W(h);
	if (!w) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return 0; }
	LONG_PTR old = GetLong(h, idx);
	switch (idx)
	{
	case GWL_STYLE:
	{
		DWORD oldStyle = w->style;
		w->style = (DWORD)v;
		if (w->mw && MacStyle(oldStyle) != MacStyle(w->style)) macwin_set_style(w->mw, MacStyle(w->style));
		break;
	}
	case GWL_EXSTYLE: w->exStyle = (DWORD)v; break;
	case GWLP_WNDPROC: w->proc = (WNDPROC)v; break;
	case GWLP_USERDATA: w->userData = v; break;
	case GWLP_HINSTANCE: w->inst = (HINSTANCE)v; break;
	case GWLP_ID: w->id = v; break;
	default:
		if (idx >= 0 && (size_t)idx / 8 < w->extra.size()) w->extra[(size_t)idx / 8] = v;
		break;
	}
	return old;
}
LONG WINAPI GetWindowLongA(HWND h, int idx) { return (LONG)GetLong(h, idx); }
LONG WINAPI SetWindowLongA(HWND h, int idx, LONG v) { return (LONG)SetLong(h, idx, idx == GWL_STYLE || idx == GWL_EXSTYLE ? (LONG_PTR)(DWORD)v : v); }
LONG WINAPI GetWindowLongW(HWND h, int idx) { return (LONG)GetLong(h, idx); }
LONG WINAPI SetWindowLongW(HWND h, int idx, LONG v) { return SetWindowLongA(h, idx, v); }
LONG_PTR WINAPI GetWindowLongPtrA(HWND h, int idx) { return GetLong(h, idx); }
LONG_PTR WINAPI SetWindowLongPtrA(HWND h, int idx, LONG_PTR v) { return SetLong(h, idx, v); }
LONG_PTR WINAPI GetWindowLongPtrW(HWND h, int idx) { return GetLong(h, idx); }
LONG_PTR WINAPI SetWindowLongPtrW(HWND h, int idx, LONG_PTR v) { return SetLong(h, idx, v); }

int WINAPI GetWindowTextA(HWND h, LPSTR buf, int n)
{
	Wnd *w = W(h);
	if (!w || n <= 0) return 0;
	std::string t = to_utf8(w->title.c_str());
	strlcpy(buf, t.c_str(), (size_t)n);
	return (int)strlen(buf);
}
BOOL WINAPI SetWindowTextW(HWND h, LPCWSTR text)
{
	Wnd *w = W(h);
	if (!w) return FALSE;
	w->title = text ? std::u16string((const char16_t *)text) : std::u16string();
	if (w->mw) macwin_set_title(w->mw, to_utf8(w->title.c_str()).c_str());
	return TRUE;
}
BOOL WINAPI SetWindowTextA(HWND h, LPCSTR text)
{
	std::u16string t = to_utf16(text ? text : "");
	return SetWindowTextW(h, (LPCWSTR)t.c_str());
}
int WINAPI GetClassNameA(HWND h, LPSTR buf, int n)
{
	Wnd *w = W(h);
	if (!w || n <= 0) return 0;
	strlcpy(buf, to_utf8(w->className.c_str()).c_str(), (size_t)n);
	return (int)strlen(buf);
}
HWND WINAPI FindWindowA(LPCSTR cls, LPCSTR title)
{
	for (Wnd *w : WindowList())
	{
		if (w->destroyed) continue;
		if (cls && w->className != ClassName(cls)) continue;
		if (title && w->title != to_utf16(title)) continue;
		return (HWND)w;
	}
	return NULL;
}
BOOL WINAPI EnumWindows(WNDENUMPROC fn, LPARAM l)
{
	std::vector<Wnd *> copy = WindowList();
	for (Wnd *w : copy) if (!w->destroyed && !fn((HWND)w, l)) break;
	return TRUE;
}
DWORD WINAPI GetWindowThreadProcessId(HWND, LPDWORD pid) { if (pid) *pid = GetCurrentProcessId(); return 1; }

// ---------------------------------------------------------------- focus / activation
HWND WINAPI GetParent(HWND h) { Wnd *w = W(h); return w ? w->parent : NULL; }
HWND WINAPI SetParent(HWND h, HWND p) { Wnd *w = W(h); if (!w) return NULL; HWND old = w->parent; w->parent = p; return old; }
HWND WINAPI GetDesktopWindow(void) { return (HWND)(uintptr_t)0x10010; }
HWND WINAPI GetForegroundWindow(void) { return s_appActive ? (HWND)s_focus : NULL; }
BOOL WINAPI SetForegroundWindow(HWND h) { Wnd *w = W(h); if (!w) return FALSE; if (w->mw) macwin_activate(w->mw); s_focus = w; return TRUE; }
BOOL WINAPI LockSetForegroundWindow(UINT) { return TRUE; }
HWND WINAPI GetActiveWindow(void) { return (HWND)s_focus; }
HWND WINAPI SetActiveWindow(HWND h) { HWND old = (HWND)s_focus; SetForegroundWindow(h); return old; }
HWND WINAPI GetFocus(void) { return (HWND)s_focus; }
HWND WINAPI SetFocus(HWND h) { HWND old = (HWND)s_focus; if (Wnd *w = W(h)) s_focus = w; return old; }
HWND WINAPI GetLastActivePopup(HWND h) { return h; }
HWND WINAPI GetCapture(void) { return (HWND)s_capture; }
HWND WINAPI SetCapture(HWND h) { HWND old = (HWND)s_capture; s_capture = W(h); return old; }
BOOL WINAPI ReleaseCapture(void) { s_capture = nullptr; return TRUE; }
BOOL WINAPI BringWindowToTop(HWND h) { return SetForegroundWindow(h); }
BOOL WINAPI FlashWindowEx(PFLASHWINFO) { return TRUE; }
BOOL WINAPI RedrawWindow(HWND, const RECT *, HRGN, UINT) { return TRUE; }
BOOL WINAPI InvalidateRect(HWND, const RECT *, BOOL) { return TRUE; }
BOOL WINAPI ValidateRect(HWND, const RECT *) { return TRUE; }
HMENU WINAPI GetSystemMenu(HWND, BOOL) { return NULL; }
BOOL WINAPI EnableMenuItem(HMENU, UINT, UINT) { return TRUE; }

// ---------------------------------------------------------------- messages
// When a game thread last pumped messages (the render thread does every frame): Cmd+Q on a hung game exits.
static std::atomic<uint64_t> s_lastGamePumpMs{0};

BOOL WINAPI PeekMessageW(LPMSG msg, HWND h, UINT minF, UINT maxF, UINT remove)
{
	if (!macwin_is_main_thread())
	{
		// iOS ends apps that submit GPU work from the background: the game's frame loop (its render thread pumps
		// messages every frame) waits here until the app is in front again.
		while (macwin_app_suspended()) usleep(50000);
		s_lastGamePumpMs.store(NowMs(), std::memory_order_relaxed);
	}
	if (Take(msg, h, minF, maxF, (remove & PM_REMOVE) != 0)) return TRUE;
	Pump(0);
	return Take(msg, h, minF, maxF, (remove & PM_REMOVE) != 0);
}
BOOL WINAPI PeekMessageA(LPMSG msg, HWND h, UINT minF, UINT maxF, UINT remove) { return PeekMessageW(msg, h, minF, maxF, remove); }
BOOL WINAPI GetMessageW(LPMSG msg, HWND h, UINT minF, UINT maxF)
{
	for (;;)
	{
		if (PeekMessageW(msg, h, minF, maxF, PM_REMOVE)) return msg->message != WM_QUIT;
		uint64_t due = NextTimerDue();
		double timeout = -1;
		if (due) { uint64_t now = NowMs(); timeout = due > now ? (due - now) / 1000.0 : 0; }
		if (macwin_is_main_thread()) Pump(timeout);
		else Sleep(1);
	}
}
BOOL WINAPI GetMessageA(LPMSG msg, HWND h, UINT minF, UINT maxF) { return GetMessageW(msg, h, minF, maxF); }
BOOL WINAPI WaitMessage(void) { if (macwin_is_main_thread()) Pump(-1); else Sleep(1); return TRUE; }

// Cocoa thread: false once the game has pumped messages and then stopped for 3 s (hung, or a very long load).
extern "C" __attribute__((visibility("default"))) bool compat_GameResponsive(void)
{
	const uint64_t last = s_lastGamePumpMs.load(std::memory_order_relaxed);
	return !last || NowMs() - last < 3000;
}

// The game's main thread (CommonMain) is 'thread', created suspended; the process's first thread stays with Cocoa,
// which wants windows and events there. Until 'thread' exits it services the main dispatch queue (window calls
// made from game threads wait on it), translates Cocoa events into the Win32 queue the game's pump reads, and
// fires timers.
static std::atomic<bool> s_gameThreadDone{false};
static void *GameThreadWatcher(void *thread)
{
	WaitForSingleObject((HANDLE)thread, INFINITE);
	s_gameThreadDone = true;
	macwin_wake();
	return nullptr;
}
#if MACPORT_IOS
// iOS: UIKit takes the main thread for good (macwin_run_app); the game thread starts when the window exists, the
// display link pumps the queue, and the game ending ends the process.
static HANDLE s_gameThread;
static void *GameThreadExit(void *)
{
	WaitForSingleObject(s_gameThread, INFINITE);
	DWORD code = 0;
	GetExitCodeThread(s_gameThread, &code);
	fflush(NULL);
	_exit((int)code);
}
static void PatchProgress(int done, int total, const char *archive)
{
	char text[512];
	snprintf(text, sizeof(text), "Preparing the game data (first start only)\n%d / %d\n%s", done + 1, total, archive);
	macwin_set_status(text);
}

// Before the game: the data must be there (moved into the app's Documents in Files), and archives still encrypted as
// the Windows install has them get their decryption patches (Documents/GTAV_patch, tools/rpfdecrypt) applied once.
static void *PrepareAndStartGame(void *)
{
	const char *home = getenv("HOME");
	const std::string docs = std::string(home ? home : "") + "/Documents";
	if (DataMissing())
	{
		macwin_set_status("Grand Theft Auto V can't find its game data.\n\nIn the Files app, move the GTAV folder (with "
		                  "common.rpf and the other .rpf files) to On My iPhone > GTA V, then start the app again.");
		return nullptr;
	}
	struct stat st;
	const std::string patchDir = docs + "/GTAV_patch";
	if (stat(patchDir.c_str(), &st) == 0 && S_ISDIR(st.st_mode))
	{
		if (!ApplyDataPatches(patchDir, DataDir(), PatchProgress))
		{
			macwin_set_status("The game data doesn't match its decryption patches (Documents/GTAV_patch).\n"
			                  "See Documents/Logs/run.log.");
			return nullptr;
		}
	}
	else if (stat((DataDir() + "/.macport_decrypted").c_str(), &st) != 0)
		fprintf(stderr, "datapatch: no patches and no .macport_decrypted marker: assuming the data is already decrypted\n");
	macwin_set_status(nullptr);
	macwin_boot_logo();	// 2026-11-05: the logo over the game until it has loaded (bootlogo.mm)
	pthread_t watcher;
	pthread_create(&watcher, nullptr, GameThreadExit, nullptr);
	ResumeThread(s_gameThread);
	return nullptr;
}
static void OnAppLaunched()
{
	pthread_t prepare;
	pthread_create(&prepare, nullptr, PrepareAndStartGame, nullptr);
	pthread_detach(prepare);
}
static void OnAppTick() { Pump(0); }
extern "C" __attribute__((visibility("default"))) DWORD compat_RunMainEventLoop(HANDLE thread)
{
	s_gameThread = thread;
	macwin_run_app(OnAppLaunched, OnAppTick);
	return 0;
}
#else
extern "C" __attribute__((visibility("default"))) DWORD compat_RunMainEventLoop(HANDLE thread)
{
	macwin_init();	// before any game thread can ask for the application object
	// 2026-10-28: the launcher (launcher_mac.mm) first, as on iOS: the game reads what its Play writes when it starts.
	// Asked every start, since it also takes a one-run benchmark's options out of commandline.txt.
	if (macwin_launcher_wanted()) macwin_launcher_run();
	pthread_t watcher;
	pthread_create(&watcher, nullptr, GameThreadWatcher, thread);
	ResumeThread(thread);
	while (!s_gameThreadDone)
	{
		uint64_t due = NextTimerDue();
		if (const uint64_t key = NextTestKeyDue()) due = due ? std::min(due, key) : key;	// 2026-11-06: a test's keys on time
		double timeout = 0.5;
		if (due) { uint64_t now = NowMs(); timeout = due > now ? std::min((due - now) / 1000.0, timeout) : 0; }
		Pump(timeout);
	}
	pthread_join(watcher, nullptr);
	DWORD code = 0;
	GetExitCodeThread(thread, &code);
	return code;
}
#endif
BOOL WINAPI TranslateMessage(const MSG *) { return FALSE; }	// WM_CHAR is generated from the Cocoa key events
LRESULT WINAPI DispatchMessageW(const MSG *msg)
{
	if (msg->message == WM_TIMER && msg->lParam)
	{
		((TIMERPROC)msg->lParam)(msg->hwnd, WM_TIMER, msg->wParam, (DWORD)NowMs());
		return 0;
	}
	Wnd *w = W(msg->hwnd);
	return w ? Send(w, msg->message, msg->wParam, msg->lParam) : 0;
}
LRESULT WINAPI DispatchMessageA(const MSG *msg) { return DispatchMessageW(msg); }
BOOL WINAPI PostMessageW(HWND h, UINT msg, WPARAM w, LPARAM l)
{
	if (h && !W(h) && h != HWND_BROADCAST) { SetLastError(ERROR_INVALID_WINDOW_HANDLE); return FALSE; }
	Post(h, msg, w, l);
	return TRUE;
}
BOOL WINAPI PostMessageA(HWND h, UINT msg, WPARAM w, LPARAM l) { return PostMessageW(h, msg, w, l); }
// macpad.mm on a game controller (dis)connecting: Windows tells top-level windows with WM_DEVICECHANGE, and that is
// when rage looks for newly plugged-in XInput pads (winpriv.cpp); one connecting after the game's first check stays
// invisible without it.
extern "C" void compat_post_device_change(void)
{
	for (Wnd *w : WindowList())
		if (!w->destroyed && !w->parent) Post((HWND)w, WM_DEVICECHANGE, DBT_DEVNODES_CHANGED, 0);
}
BOOL WINAPI PostThreadMessageA(DWORD, UINT msg, WPARAM w, LPARAM l) { Post(NULL, msg, w, l); return TRUE; }
LRESULT WINAPI SendMessageW(HWND h, UINT msg, WPARAM w, LPARAM l) { return Send(W(h), msg, w, l); }
LRESULT WINAPI SendMessageA(HWND h, UINT msg, WPARAM w, LPARAM l) { return Send(W(h), msg, w, l); }
void WINAPI PostQuitMessage(int code) { s_quitCode = code; s_quitPosted = true; if (!macwin_is_main_thread()) macwin_wake(); }
DWORD WINAPI GetMessageTime(void) { return s_lastMessageTime; }

LRESULT WINAPI DefWindowProcW(HWND h, UINT msg, WPARAM w, LPARAM l)
{
	switch (msg)
	{
	case WM_NCCREATE: return TRUE;
	case WM_CLOSE: DestroyWindow(h); return 0;
	case WM_SYSKEYDOWN:
		if (w == VK_F4 && (l & (1 << 29))) Post(h, WM_CLOSE, 0, 0);
		return 0;
	case WM_SYSCOMMAND:
		if ((w & 0xFFF0) == SC_CLOSE) Post(h, WM_CLOSE, 0, 0);
		else if ((w & 0xFFF0) == SC_MINIMIZE) ShowWindow(h, SW_MINIMIZE);
		else if ((w & 0xFFF0) == SC_RESTORE) ShowWindow(h, SW_RESTORE);
		return 0;
	case WM_SETCURSOR:
		SetCursor(s_cursor);
		return TRUE;
	case WM_ERASEBKGND: return 1;
	case WM_GETMINMAXINFO: return 0;
	default: return 0;
	}
}
LRESULT WINAPI DefWindowProcA(HWND h, UINT msg, WPARAM w, LPARAM l) { return DefWindowProcW(h, msg, w, l); }
LRESULT WINAPI CallWindowProcA(WNDPROC proc, HWND h, UINT msg, WPARAM w, LPARAM l) { return proc ? proc(h, msg, w, l) : 0; }

UINT_PTR WINAPI SetTimer(HWND h, UINT_PTR id, UINT ms, TIMERPROC fn)
{
	std::lock_guard<std::mutex> g(s_timerLock);
	static UINT_PTR nextId = 0x100;
	if (!h && !id) id = nextId++;
	if (!macwin_is_main_thread()) macwin_wake();	// the Cocoa thread fires timers: let it recompute its wait
	for (Timer &t : s_timers) if (t.hwnd == h && t.id == id) { t.ms = ms; t.fn = fn; t.due = NowMs() + ms; return id; }
	s_timers.push_back({ h, id, ms < USER_TIMER_MINIMUM ? USER_TIMER_MINIMUM : ms, fn, NowMs() + ms });
	return id;
}
BOOL WINAPI KillTimer(HWND h, UINT_PTR id)
{
	std::lock_guard<std::mutex> g(s_timerLock);
	for (auto it = s_timers.begin(); it != s_timers.end(); ++it) if (it->hwnd == h && it->id == id) { s_timers.erase(it); return TRUE; }
	return FALSE;
}

// ---------------------------------------------------------------- cursor
HCURSOR WINAPI SetCursor(HCURSOR c) { HCURSOR old = s_cursor; s_cursor = c; UpdateCursorLock(); return old; }
HCURSOR WINAPI GetCursor(void) { return s_cursor; }
int WINAPI ShowCursor(BOOL show) { s_cursorCount += show ? 1 : -1; UpdateCursorLock(); return s_cursorCount; }
BOOL WINAPI GetCursorPos(LPPOINT p) { int x, y; CursorPos(&x, &y); p->x = x; p->y = y; return TRUE; }
BOOL WINAPI SetCursorPos(int x, int y)
{
	{
		std::lock_guard<std::mutex> g(s_cursorLock);
		if (s_locked) { s_virtX = x; s_virtY = y; ClampVirtual(); return TRUE; }
	}
	macwin_cursor_warp(x, y);
	return TRUE;
}
BOOL WINAPI ClipCursor(const RECT *r)
{
	{
		std::lock_guard<std::mutex> g(s_cursorLock);
		s_clip = r != NULL;
		if (r) s_clipRect = *r;
		ClampVirtual();
	}
	UpdateCursorLock();
	return TRUE;
}
BOOL WINAPI GetClipCursor(LPRECT r)
{
	if (s_clip) *r = s_clipRect;
	else { Screen s = Screens()[0]; r->left = s.x; r->top = s.y; r->right = s.x + s.w; r->bottom = s.y + s.h; }
	return TRUE;
}
BOOL WINAPI GetCursorInfo(PCURSORINFO ci)
{
	ci->flags = s_cursorCount >= 0 ? CURSOR_SHOWING : 0;
	ci->hCursor = s_cursor;
	int x, y; CursorPos(&x, &y);
	ci->ptScreenPos.x = x; ci->ptScreenPos.y = y;
	return TRUE;
}
UINT WINAPI GetDoubleClickTime(void) { return 500; }
HICON WINAPI LoadIconA(HINSTANCE, LPCSTR) { return (HICON)(uintptr_t)2; }
HICON WINAPI LoadIconW(HINSTANCE, LPCWSTR) { return (HICON)(uintptr_t)2; }
HCURSOR WINAPI LoadCursorA(HINSTANCE, LPCSTR) { return (HCURSOR)(uintptr_t)1; }
HCURSOR WINAPI LoadCursorW(HINSTANCE, LPCWSTR) { return (HCURSOR)(uintptr_t)1; }
BOOL WINAPI DestroyIcon(HICON) { return TRUE; }
HANDLE WINAPI LoadImageA(HINSTANCE, LPCSTR, UINT, int, int, UINT) { return (HANDLE)(uintptr_t)2; }
int WINAPI LoadStringA(HINSTANCE, UINT, LPSTR buf, int n) { if (n > 0) buf[0] = 0; return 0; }
int WINAPI LoadStringW(HINSTANCE, UINT, LPWSTR buf, int n) { if (n > 0) buf[0] = 0; return 0; }

// ---------------------------------------------------------------- keyboard
SHORT WINAPI GetAsyncKeyState(int vk) { return VkDown((unsigned)vk) ? (SHORT)0x8000 : 0; }
SHORT WINAPI GetKeyState(int vk) { return (SHORT)((VkDown((unsigned)vk) ? 0x8000 : 0) | (VkToggled((unsigned)vk) ? 1 : 0)); }
BOOL WINAPI GetKeyboardState(PBYTE state)
{
	for (int i = 0; i < 256; i++) state[i] = (BYTE)((VkDown((unsigned)i) ? 0x80 : 0) | (VkToggled((unsigned)i) ? 1 : 0));
	return TRUE;
}
UINT WINAPI MapVirtualKeyW(UINT code, UINT type)
{
	switch (type)
	{
	case MAPVK_VK_TO_VSC: return VkToDik(code) & 0x7F;
	case MAPVK_VSC_TO_VK: case MAPVK_VSC_TO_VK_EX:
	{
		unsigned vk = DikToVk(code);
		if (type == MAPVK_VSC_TO_VK) vk = (unsigned)GenericVk(vk);
		return vk;
	}
	case MAPVK_VK_TO_CHAR:
		if ((code >= 'A' && code <= 'Z') || (code >= '0' && code <= '9') || code == VK_SPACE) return code;
		switch (code) { case VK_OEM_PLUS: return '='; case VK_OEM_MINUS: return '-'; case VK_OEM_COMMA: return ','; case VK_OEM_PERIOD: return '.';
		                case VK_OEM_1: return ';'; case VK_OEM_2: return '/'; case VK_OEM_3: return '`'; case VK_OEM_4: return '['; case VK_OEM_5: return '\\';
		                case VK_OEM_6: return ']'; case VK_OEM_7: return '\''; }
		return 0;
	case MAPVK_VK_TO_VSC_EX:
	{
		unsigned dik = VkToDik(code);
		return (dik & 0x7F) | ((dik & 0x80) ? 0xE000 : 0);
	}
	}
	return 0;
}
UINT WINAPI MapVirtualKeyA(UINT code, UINT type) { return MapVirtualKeyW(code, type); }
UINT WINAPI MapVirtualKeyExA(UINT code, UINT type, HKL) { return MapVirtualKeyW(code, type); }
UINT WINAPI MapVirtualKeyExW(UINT code, UINT type, HKL) { return MapVirtualKeyW(code, type); }
int WINAPI ToUnicodeEx(UINT vk, UINT, const BYTE *state, LPWSTR buf, int n, UINT, HKL)
{
	UINT c = MapVirtualKeyW(vk, MAPVK_VK_TO_CHAR);
	if (!c || n < 1) return 0;
	bool shift = state && (state[VK_SHIFT] & 0x80);
	bool caps = state && (state[VK_CAPITAL] & 1);
	if (c >= 'A' && c <= 'Z' && !(shift ^ caps)) c += 32;
	buf[0] = (wchar_t)c;
	return 1;
}
int WINAPI ToUnicode(UINT vk, UINT scan, const BYTE *state, LPWSTR buf, int n, UINT flags) { return ToUnicodeEx(vk, scan, state, buf, n, flags, NULL); }

static const char *KeyName(unsigned vk)
{
	switch (vk)
	{
	case VK_ESCAPE: return "Esc"; case VK_RETURN: return "Enter"; case VK_TAB: return "Tab"; case VK_BACK: return "Backspace";
	case VK_SPACE: return "Space"; case VK_SHIFT: case VK_LSHIFT: return "Shift"; case VK_RSHIFT: return "Right Shift";
	case VK_CONTROL: case VK_LCONTROL: return "Ctrl"; case VK_RCONTROL: return "Right Ctrl"; case VK_MENU: case VK_LMENU: return "Alt";
	case VK_RMENU: return "Right Alt"; case VK_CAPITAL: return "Caps Lock"; case VK_LEFT: return "Left"; case VK_RIGHT: return "Right";
	case VK_UP: return "Up"; case VK_DOWN: return "Down"; case VK_INSERT: return "Insert"; case VK_DELETE: return "Delete";
	case VK_HOME: return "Home"; case VK_END: return "End"; case VK_PRIOR: return "Page Up"; case VK_NEXT: return "Page Down";
	case VK_LWIN: return "Command"; case VK_RWIN: return "Right Command"; case VK_NUMLOCK: return "Num Lock";
	case VK_MULTIPLY: return "Num *"; case VK_ADD: return "Num +"; case VK_SUBTRACT: return "Num -"; case VK_DIVIDE: return "Num /"; case VK_DECIMAL: return "Num .";
	default: return nullptr;
	}
}
int WINAPI GetKeyNameTextA(LONG lparam, LPSTR buf, int n)
{
	unsigned scan = ((unsigned)lparam >> 16) & 0xFF;
	bool ext = (lparam >> 24) & 1;
	unsigned vk = DikToVk(scan | (ext ? 0x80 : 0));
	char tmp[32] = "";
	if (const char *k = KeyName(vk)) strlcpy(tmp, k, sizeof(tmp));
	else if (vk >= VK_F1 && vk <= VK_F24) snprintf(tmp, sizeof(tmp), "F%u", vk - VK_F1 + 1);
	else if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) snprintf(tmp, sizeof(tmp), "Num %u", vk - VK_NUMPAD0);
	else if (UINT c = MapVirtualKeyW(vk, MAPVK_VK_TO_CHAR)) { tmp[0] = (char)c; tmp[1] = 0; }
	if (n > 0) strlcpy(buf, tmp, (size_t)n);
	return (int)strlen(tmp);
}
int WINAPI GetKeyNameTextW(LONG lparam, LPWSTR buf, int n)
{
	char tmp[64];
	GetKeyNameTextA(lparam, tmp, sizeof(tmp));
	std::u16string w = to_utf16(tmp);
	if (n <= 0) return 0;
	size_t c = w.size() < (size_t)n - 1 ? w.size() : (size_t)n - 1;
	memcpy(buf, w.data(), c * sizeof(wchar_t));
	buf[c] = 0;
	return (int)c;
}

// One US-English keyboard layout: the game maps keys by VK/scancode and shows names from GetKeyNameText.
static const HKL kLayout = (HKL)(uintptr_t)0x04090409;
HKL WINAPI GetKeyboardLayout(DWORD) { return kLayout; }
int WINAPI GetKeyboardLayoutList(int n, HKL *list) { if (n > 0 && list) list[0] = kLayout; return 1; }
HKL WINAPI LoadKeyboardLayoutW(LPCWSTR, UINT) { return kLayout; }
HKL WINAPI ActivateKeyboardLayout(HKL, UINT) { return kLayout; }
BOOL WINAPI UnloadKeyboardLayout(HKL) { return TRUE; }
BOOL WINAPI GetKeyboardLayoutNameA(LPSTR name) { strcpy(name, "00000409"); return TRUE; }

HHOOK WINAPI SetWindowsHookExA(int, HOOKPROC, HINSTANCE, DWORD) { static uintptr_t next = 0x100; return (HHOOK)(next++); }
HHOOK WINAPI SetWindowsHookExW(int id, HOOKPROC fn, HINSTANCE mod, DWORD tid) { return SetWindowsHookExA(id, fn, mod, tid); }
BOOL WINAPI UnhookWindowsHookEx(HHOOK) { return TRUE; }
LRESULT WINAPI CallNextHookEx(HHOOK, int, WPARAM, LPARAM) { return 0; }

// ---------------------------------------------------------------- raw input
BOOL WINAPI RegisterRawInputDevices(PCRAWINPUTDEVICE devs, UINT n, UINT)
{
	for (UINT i = 0; i < n; i++)
	{
		if (devs[i].usUsagePage != 1) continue;
		bool on = !(devs[i].dwFlags & RIDEV_REMOVE);
		if (devs[i].usUsage == 2) g_rawMouse = on;
		else if (devs[i].usUsage == 6) g_rawKeyboard = on;
	}
	return TRUE;
}
UINT WINAPI GetRawInputData(HRAWINPUT h, UINT cmd, LPVOID data, PUINT size, UINT headerSize)
{
	const RAWINPUT *ri = FetchRawInput(h);
	if (!ri || headerSize != sizeof(RAWINPUTHEADER)) { SetLastError(ERROR_INVALID_HANDLE); return (UINT)-1; }
	UINT need = cmd == RID_HEADER ? (UINT)sizeof(RAWINPUTHEADER) : ri->header.dwSize;
	if (!data) { *size = need; return 0; }
	if (*size < need) { *size = need; SetLastError(ERROR_INSUFFICIENT_BUFFER); return (UINT)-1; }
	memcpy(data, ri, need);
	return need;
}
UINT WINAPI GetRawInputBuffer(PRAWINPUT, PUINT size, UINT) { if (size) *size = 0; return 0; }
UINT WINAPI GetRawInputDeviceList(PRAWINPUTDEVICELIST list, PUINT n, UINT)
{
	if (!list) { *n = 2; return 0; }
	if (*n < 2) { *n = 2; SetLastError(ERROR_INSUFFICIENT_BUFFER); return (UINT)-1; }
	list[0].hDevice = (HANDLE)(uintptr_t)1; list[0].dwType = RIM_TYPEMOUSE;
	list[1].hDevice = (HANDLE)(uintptr_t)2; list[1].dwType = RIM_TYPEKEYBOARD;
	return 2;
}
UINT WINAPI GetRawInputDeviceInfoA(HANDLE dev, UINT cmd, LPVOID data, PUINT size)
{
	if (cmd == RIDI_DEVICENAME)
	{
		const char *name = dev == (HANDLE)(uintptr_t)1 ? "\\\\?\\HID#macOS_Mouse" : "\\\\?\\HID#macOS_Keyboard";
		UINT need = (UINT)strlen(name) + 1;
		if (!data || *size < need) { *size = need; return data ? (UINT)-1 : 0; }
		memcpy(data, name, need);
		return need;
	}
	if (cmd == RIDI_DEVICEINFO)
	{
		RID_DEVICE_INFO info;
		memset(&info, 0, sizeof(info));
		info.cbSize = sizeof(info);
		info.dwType = dev == (HANDLE)(uintptr_t)1 ? RIM_TYPEMOUSE : RIM_TYPEKEYBOARD;
		if (info.dwType == RIM_TYPEMOUSE) { info.mouse.dwNumberOfButtons = 5; info.mouse.dwSampleRate = 125; }
		else { info.keyboard.dwType = 4; info.keyboard.dwNumberOfFunctionKeys = 12; info.keyboard.dwNumberOfKeysTotal = 101; }
		if (!data || *size < sizeof(info)) { *size = sizeof(info); return data ? (UINT)-1 : 0; }
		memcpy(data, &info, sizeof(info));
		return sizeof(info);
	}
	if (size) *size = 0;
	return 0;
}

// ---------------------------------------------------------------- monitors and display settings
HMONITOR WINAPI MonitorFromPoint(POINT p, DWORD flags) { return MonitorAt(p.x, p.y, flags); }
HMONITOR WINAPI MonitorFromRect(LPCRECT r, DWORD flags) { return MonitorAt((r->left + r->right) / 2, (r->top + r->bottom) / 2, flags); }
HMONITOR WINAPI MonitorFromWindow(HWND h, DWORD flags)
{
	Wnd *w = W(h);
	if (!w) return flags == MONITOR_DEFAULTTONULL ? NULL : (HMONITOR)(uintptr_t)1;
	return MonitorAt(w->cx + w->cw / 2, w->cy + w->ch / 2, flags);
}
static BOOL MonitorInfo(HMONITOR m, LPMONITORINFO info, bool wide)
{
	std::vector<Screen> s = Screens();
	size_t i = (size_t)(uintptr_t)m;
	if (!i || i > s.size()) { SetLastError(ERROR_INVALID_MONITOR_HANDLE); return FALSE; }
	const Screen &sc = s[i - 1];
	info->rcMonitor = { sc.x, sc.y, sc.x + sc.w, sc.y + sc.h };
	info->rcWork = { sc.wx, sc.wy, sc.wx + sc.ww, sc.wy + sc.wh };
	info->dwFlags = i == 1 ? MONITORINFOF_PRIMARY : 0;
	char dev[32];
	snprintf(dev, sizeof(dev), "\\\\.\\DISPLAY%zu", i);
	if (info->cbSize >= sizeof(MONITORINFOEXA))
	{
		if (wide)
		{
			std::u16string w = to_utf16(dev);
			memcpy(((MONITORINFOEXW *)info)->szDevice, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
		}
		else strlcpy(((MONITORINFOEXA *)info)->szDevice, dev, CCHDEVICENAME);
	}
	return TRUE;
}
BOOL WINAPI GetMonitorInfoA(HMONITOR m, LPMONITORINFO info) { return MonitorInfo(m, info, false); }
BOOL WINAPI GetMonitorInfoW(HMONITOR m, LPMONITORINFO info) { return MonitorInfo(m, info, true); }
BOOL WINAPI EnumDisplayMonitors(HDC, LPCRECT, MONITORENUMPROC fn, LPARAM l)
{
	std::vector<Screen> s = Screens();
	for (size_t i = 0; i < s.size(); i++)
	{
		RECT r = { s[i].x, s[i].y, s[i].x + s[i].w, s[i].y + s[i].h };
		if (!fn((HMONITOR)(uintptr_t)(i + 1), NULL, &r, l)) break;
	}
	return TRUE;
}
BOOL WINAPI EnumDisplaySettingsA(LPCSTR dev, DWORD mode, DEVMODEA *dm) { return FillDevMode(ScreenFromDeviceName(dev ? dev : ""), mode, dm); }
BOOL WINAPI EnumDisplaySettingsW(LPCWSTR dev, DWORD mode, DEVMODEW *dm) { return FillDevMode(ScreenFromDeviceName(dev ? to_utf8(dev) : std::string()), mode, dm); }
LONG WINAPI ChangeDisplaySettingsA(DEVMODEA *, DWORD) { return DISP_CHANGE_SUCCESSFUL; }	// the game renders at its own size; the display mode stays
LONG WINAPI ChangeDisplaySettingsW(DEVMODEW *, DWORD) { return DISP_CHANGE_SUCCESSFUL; }
LONG WINAPI ChangeDisplaySettingsExA(LPCSTR, DEVMODEA *, HWND, DWORD, LPVOID) { return DISP_CHANGE_SUCCESSFUL; }
LONG WINAPI ChangeDisplaySettingsExW(LPCWSTR, DEVMODEW *, HWND, DWORD, LPVOID) { return DISP_CHANGE_SUCCESSFUL; }
BOOL WINAPI EnumDisplaySettingsExA(LPCSTR dev, DWORD mode, DEVMODEA *dm, DWORD) { return EnumDisplaySettingsA(dev, mode, dm); }
BOOL WINAPI EnumDisplaySettingsExW(LPCWSTR dev, DWORD mode, DEVMODEW *dm, DWORD) { return EnumDisplaySettingsW(dev, mode, dm); }

BOOL WINAPI EnumDisplayDevicesA(LPCSTR dev, DWORD idx, PDISPLAY_DEVICEA dd, DWORD) { return DisplayDevice<DISPLAY_DEVICEA, char>(dev ? (DWORD)ScreenFromDeviceName(dev) : idx, dd, dev != NULL && idx == 0) && (!dev || idx == 0); }
BOOL WINAPI EnumDisplayDevicesW(LPCWSTR dev, DWORD idx, PDISPLAY_DEVICEW dd, DWORD) { return DisplayDevice<DISPLAY_DEVICEW, wchar_t>(dev ? (DWORD)ScreenFromDeviceName(to_utf8(dev)) : idx, dd, dev != NULL && idx == 0) && (!dev || idx == 0); }

LONG WINAPI GetDisplayConfigBufferSizes(UINT32, UINT32 *paths, UINT32 *modes) { *paths = 0; *modes = 0; return ERROR_NOT_SUPPORTED; }
LONG WINAPI QueryDisplayConfig(UINT32, UINT32 *, DISPLAYCONFIG_PATH_INFO *, UINT32 *, DISPLAYCONFIG_MODE_INFO *, UINT32 *) { return ERROR_NOT_SUPPORTED; }
LONG WINAPI DisplayConfigGetDeviceInfo(DISPLAYCONFIG_DEVICE_INFO_HEADER *) { return ERROR_NOT_SUPPORTED; }

int WINAPI GetSystemMetrics(int idx)
{
	std::vector<Screen> s = Screens();
	int vl = 0, vt = 0, vr = 0, vb = 0;
	for (auto &x : s) { vl = x.x < vl ? x.x : vl; vt = x.y < vt ? x.y : vt; vr = x.x + x.w > vr ? x.x + x.w : vr; vb = x.y + x.h > vb ? x.y + x.h : vb; }
	switch (idx)
	{
	case SM_CXSCREEN: case SM_CXFULLSCREEN: return s[0].w;
	case SM_CYSCREEN: return s[0].h;
	case SM_CYFULLSCREEN: return s[0].wh;
	case SM_CYCAPTION: return macwin_title_height();
	case SM_CXBORDER: case SM_CYBORDER: case SM_CXDLGFRAME: case SM_CYDLGFRAME: case SM_CXFRAME: case SM_CYFRAME: case SM_CXPADDEDBORDER: return 0;
	case SM_CXICON: case SM_CYICON: case SM_CXCURSOR: case SM_CYCURSOR: return 32;
	case SM_CXSMICON: case SM_CYSMICON: return 16;
	case SM_MOUSEPRESENT: return 1;
	case SM_SWAPBUTTON: return 0;
	case SM_CXMIN: return 136;
	case SM_CYMIN: return 39;
	case SM_CXDOUBLECLK: case SM_CYDOUBLECLK: return 4;
	case SM_CMONITORS: return (int)s.size();
	case SM_XVIRTUALSCREEN: return vl;
	case SM_YVIRTUALSCREEN: return vt;
	case SM_CXVIRTUALSCREEN: return vr - vl;
	case SM_CYVIRTUALSCREEN: return vb - vt;
	case SM_CXVSCROLL: return 16;
	case SM_CYMENU: return 0;
	case SM_REMOTESESSION: return 0;
	default: return 0;
	}
}

BOOL WINAPI SystemParametersInfoA(UINT action, UINT, PVOID pv, UINT)
{
	switch (action)
	{
	case SPI_GETWORKAREA:
	{
		Screen s = Screens()[0];
		*(RECT *)pv = { s.wx, s.wy, s.wx + s.ww, s.wy + s.wh };
		return TRUE;
	}
	case SPI_GETMOUSESPEED: *(int *)pv = 10; return TRUE;
	case SPI_GETSCREENSAVEACTIVE: *(BOOL *)pv = FALSE; return TRUE;
	case SPI_GETSTICKYKEYS: case SPI_GETTOGGLEKEYS: case SPI_GETFILTERKEYS:
	{
		DWORD cb = *(DWORD *)pv;			// all three structs start with cbSize then dwFlags
		memset(pv, 0, cb);
		*(DWORD *)pv = cb;
		return TRUE;
	}
	default:
		return TRUE;
	}
}

// ---------------------------------------------------------------- message boxes
static int MessageBoxUtf8(const std::string &text, const std::string &caption, UINT type)
{
	int buttons = 0;
	switch (type & 0xF)
	{
	case MB_OKCANCEL: buttons = 1; break;
	case MB_ABORTRETRYIGNORE: buttons = 2; break;
	case MB_YESNOCANCEL: buttons = 3; break;
	case MB_YESNO: buttons = 4; break;
	case MB_RETRYCANCEL: buttons = 5; break;
	}
	int icon = (type & 0xF0) == MB_ICONERROR ? 2 : (type & 0xF0) == MB_ICONWARNING ? 1 : 0;
	fprintf(stderr, "[MessageBox] %s: %s\n", caption.c_str(), text.c_str());
	if (getenv("MACPORT_NO_MESSAGEBOX")) return IDOK;	// scripted runs: logged and answered OK (rage's Quitf, ...)
	macwin_cursor_lock(false);
	macwin_cursor_show(true);
	int r = macwin_message_box(text.c_str(), caption.c_str(), buttons, icon);
	UpdateCursorLock();
	static const int ids[6][3] = { { IDOK }, { IDOK, IDCANCEL }, { IDABORT, IDRETRY, IDIGNORE }, { IDYES, IDNO, IDCANCEL }, { IDYES, IDNO }, { IDRETRY, IDCANCEL } };
	return ids[buttons][r >= 0 && r < 3 ? r : 0] ? ids[buttons][r >= 0 && r < 3 ? r : 0] : IDOK;
}
int WINAPI MessageBoxA(HWND, LPCSTR text, LPCSTR caption, UINT type) { return MessageBoxUtf8(text ? text : "", caption ? caption : "", type); }
int WINAPI MessageBoxW(HWND, LPCWSTR text, LPCWSTR caption, UINT type) { return MessageBoxUtf8(text ? to_utf8(text) : "", caption ? to_utf8(caption) : "", type); }
BOOL WINAPI MessageBeep(UINT) { return TRUE; }
BOOL WINAPI IsDialogMessageA(HWND, LPMSG) { return FALSE; }
HWND WINAPI CreateDialogIndirectParamA(HINSTANCE, LPCDLGTEMPLATEA, HWND, DLGPROC, LPARAM) { return NULL; }
HWND WINAPI GetDlgItem(HWND, int) { return NULL; }
BOOL WINAPI CheckDlgButton(HWND, int, UINT) { return FALSE; }
LONG WINAPI GetDialogBaseUnits(void) { return MAKELONG(8, 16); }
BOOL WINAPI WinHelpA(HWND, LPCSTR, UINT, ULONG_PTR) { return FALSE; }

// ---------------------------------------------------------------- clipboard
static std::string s_clipText;
BOOL WINAPI OpenClipboard(HWND) { return TRUE; }
BOOL WINAPI CloseClipboard(void) { return TRUE; }
BOOL WINAPI EmptyClipboard(void) { macwin_clipboard_set(""); return TRUE; }
HANDLE WINAPI SetClipboardData(UINT fmt, HANDLE mem)
{
	if (fmt == CF_UNICODETEXT) macwin_clipboard_set(to_utf8((const wchar_t *)mem).c_str());
	else if (fmt == CF_TEXT) macwin_clipboard_set((const char *)mem);
	return mem;
}
HANDLE WINAPI GetClipboardData(UINT fmt)
{
	static std::u16string wide;
	char *s = macwin_clipboard_get();
	s_clipText = s ? s : "";
	free(s);
	if (fmt == CF_UNICODETEXT) { wide = to_utf16(s_clipText.c_str()); return (HANDLE)wide.c_str(); }
	return (HANDLE)s_clipText.c_str();
}
BOOL WINAPI IsClipboardFormatAvailable(UINT fmt)
{
	if (fmt != CF_TEXT && fmt != CF_UNICODETEXT) return FALSE;
	char *s = macwin_clipboard_get();
	BOOL ok = s && *s;
	free(s);
	return ok;
}

// ---------------------------------------------------------------- painting (nothing to paint: the game renders with D3D)
HDC WINAPI BeginPaint(HWND, LPPAINTSTRUCT ps) { memset(ps, 0, sizeof(*ps)); ps->hdc = (HDC)(uintptr_t)3; return ps->hdc; }
BOOL WINAPI EndPaint(HWND, const PAINTSTRUCT *) { return TRUE; }
HDC WINAPI GetDC(HWND) { return (HDC)(uintptr_t)3; }
int WINAPI ReleaseDC(HWND, HDC) { return 1; }
int WINAPI FillRect(HDC, const RECT *, HBRUSH) { return 1; }
DWORD WINAPI GetSysColor(int) { return 0; }
int WINAPI DrawTextA(HDC, LPCSTR, int, LPRECT, UINT) { return 0; }
BOOL WINAPI DrawIcon(HDC, int, int, HICON) { return TRUE; }

// ---------------------------------------------------------------- rects / strings
BOOL WINAPI SetRect(LPRECT r, int l, int t, int rt, int b) { r->left = l; r->top = t; r->right = rt; r->bottom = b; return TRUE; }
BOOL WINAPI SetRectEmpty(LPRECT r) { memset(r, 0, sizeof(*r)); return TRUE; }
BOOL WINAPI IsRectEmpty(const RECT *r) { return r->right <= r->left || r->bottom <= r->top; }
BOOL WINAPI PtInRect(const RECT *r, POINT p) { return p.x >= r->left && p.x < r->right && p.y >= r->top && p.y < r->bottom; }
BOOL WINAPI OffsetRect(LPRECT r, int dx, int dy) { r->left += dx; r->right += dx; r->top += dy; r->bottom += dy; return TRUE; }
BOOL WINAPI IntersectRect(LPRECT out, const RECT *a, const RECT *b)
{
	RECT r = { a->left > b->left ? a->left : b->left, a->top > b->top ? a->top : b->top,
	           a->right < b->right ? a->right : b->right, a->bottom < b->bottom ? a->bottom : b->bottom };
	if (r.right <= r.left || r.bottom <= r.top) { memset(out, 0, sizeof(*out)); return FALSE; }
	*out = r;
	return TRUE;
}
BOOL WINAPI EqualRect(const RECT *a, const RECT *b) { return !memcmp(a, b, sizeof(RECT)); }
LPSTR WINAPI CharLowerA(LPSTR s) { if ((uintptr_t)s < 0x10000) return (LPSTR)(uintptr_t)tolower((int)(uintptr_t)s); for (char *p = s; *p; ++p) *p = (char)tolower((unsigned char)*p); return s; }
LPSTR WINAPI CharUpperA(LPSTR s) { if ((uintptr_t)s < 0x10000) return (LPSTR)(uintptr_t)toupper((int)(uintptr_t)s); for (char *p = s; *p; ++p) *p = (char)toupper((unsigned char)*p); return s; }
DWORD WINAPI CharLowerBuffA(LPSTR s, DWORD n) { for (DWORD i = 0; i < n; i++) s[i] = (char)tolower((unsigned char)s[i]); return n; }
DWORD WINAPI CharUpperBuffA(LPSTR s, DWORD n) { for (DWORD i = 0; i < n; i++) s[i] = (char)toupper((unsigned char)s[i]); return n; }
int WINAPI wvsprintfA(LPSTR buf, LPCSTR fmt, va_list args) { return vsnprintf(buf, 1024, fmt, args); }	// wsprintf's documented limit
int WINAPIV wsprintfA(LPSTR buf, LPCSTR fmt, ...) { va_list ap; va_start(ap, fmt); int r = vsnprintf(buf, 1024, fmt, ap); va_end(ap); return r; }

} // extern "C"

// Wtsapi32.h declares these with C++ linkage
BOOL WTSRegisterSessionNotification(HWND, DWORD) { return TRUE; }
BOOL WTSUnRegisterSessionNotification(HWND) { return TRUE; }
