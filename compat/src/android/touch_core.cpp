// See touch_core.h. The structure follows compat/src/touchpad.mm function by function, so a change there is easy to carry over.
#include "touch_core.h"

#include "../macwin.h"
#include "../touchpad.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <algorithm>
#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

typedef double CGFloat;
#include "touch_tables.inc"

#define EXPORT __attribute__((visibility("default")))

namespace {

double Now()
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

// ---------------------------------------------------------------- what the game's pad reads (game threads and the UI thread)
std::mutex s_padLock;
struct PadState
{
	uint16_t buttons = 0;
	uint8_t lt = 0, rt = 0;
	float lx = 0, ly = 0;
	float rx = 0, ry = 0;
	float axisRX = 0, axisRY = 0;
	double lookTime = 0;
	bool lookPoint = false;
	float lookDX = 0, lookDY = 0;
	bool lookDown = false;
	float zoomLog = 0;
	uint16_t timedButtons = 0;
	double timedUntil = 0;
	uint16_t repeatButtons = 0;
	int8_t repeatAxis = 0;
	double repeatSince = 0;
	float scrollPx = 0, flingV = 0;
	int8_t pageDir = 0;
	double scrollTime = 0;
	bool aimingOnFoot = false;
	float flickDir = 0;
	double flickUntil = 0;
	bool active = false;
} s_pad;

std::atomic<bool> s_controllerUsed{false};

int16_t AxisValue(float v)
{
	v = v < -1 ? -1 : (v > 1 ? 1 : v);
	return (int16_t)lroundf(v * (v < 0 ? 32768.0f : 32767.0f));
}

void PressTimed(uint16_t buttons, double seconds)
{
	const double now = Now();
	std::lock_guard<std::mutex> hold(s_padLock);
	if (now >= s_pad.timedUntil) s_pad.timedButtons = 0;
	s_pad.timedButtons |= buttons;
	s_pad.timedUntil = std::max(s_pad.timedUntil, now + seconds);
}

void ScrollAdvanceLocked(double now)
{
	const float dt = (float)std::max(0.0, now - s_pad.scrollTime);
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

// ---------------------------------------------------------------- controls
struct Control
{
	uint16_t buttons = 0;
	uint8_t trigger = 0;
	int8_t axis = 0;
	Control() {}
	Control(uint16_t b, uint8_t t, int8_t a) : buttons(b), trigger(t), axis(a) {}
	bool operator==(const Control &o) const { return buttons == o.buttons && trigger == o.trigger && axis == o.axis; }
};

uint64_t ControlKey(const Control &c) { return (uint64_t)c.buttons | (uint64_t)c.trigger << 16 | (uint64_t)(uint8_t)c.axis << 24; }

// The pad button it stands for, on its rim; colours as the game's prompts show them
const char *BadgeText(const Control &c, uint32_t *color)
{
	*color = 0xE6404040;
	if (c.trigger) return c.trigger == 1 ? "LT" : c.trigger == 2 ? "RT" : "LT+RT";
	if (abs(c.axis) == AXIS_PAGE) return nullptr;
	if (c.axis) return abs(c.axis) <= AXIS_LY ? "LS" : "RS";
	switch (c.buttons)
	{
	case MACPAD_A: *color = 0xF259B333; return "A";
	case MACPAD_B: *color = 0xF2D9382E; return "B";
	case MACPAD_X: *color = 0xF22E73E0; return "X";
	case MACPAD_Y: *color = 0xF2E6AD0D; return "Y";
	case MACPAD_LEFT_SHOULDER: return "LB";
	case MACPAD_RIGHT_SHOULDER: return "RB";
	case MACPAD_LEFT_THUMB: return "L3";
	case MACPAD_RIGHT_THUMB: return "R3";
	case MACPAD_LEFT_THUMB | MACPAD_RIGHT_THUMB: return "L3+R3";
	case MACPAD_DPAD_UP: return "\xE2\x86\x91";
	case MACPAD_DPAD_DOWN: return "\xE2\x86\x93";
	case MACPAD_DPAD_LEFT: return "\xE2\x86\x90";
	case MACPAD_DPAD_RIGHT: return "\xE2\x86\x92";
	default: return nullptr;
	}
}

// iOS draws SF Symbols; here the few with an obvious character get it, the others show their word
const char *SymbolGlyph(const char *symbol)
{
	static const struct { const char *name, *glyph; } kGlyphs[] = {
		{ "arrowtriangle.up.fill", "\xE2\x96\xB2" }, { "arrowtriangle.down.fill", "\xE2\x96\xBC" },
		{ "arrowtriangle.left.fill", "\xE2\x97\x80" }, { "arrowtriangle.right.fill", "\xE2\x96\xB6" },
		{ "chevron.up", "\xE2\x96\xB2" }, { "chevron.down", "\xE2\x96\xBC" }, { "chevron.left", "\xE2\x97\x80" }, { "chevron.right", "\xE2\x96\xB6" },
		{ "chevron.left.2", "\xC2\xAB" }, { "chevron.right.2", "\xC2\xBB" },
		{ "checkmark", "\xE2\x9C\x93" }, { "xmark", "\xE2\x9C\x95" }, { "chevron.backward", "\xE2\x97\x80" },
		{ "pause.fill", "II" }, { "plus", "+" }, { "sun.min.fill", "\xE2\x88\x92" }, { "sun.max.fill", "+" },
		{ "arrow.up", "\xE2\x86\x91" }, { "arrow.down", "\xE2\x86\x93" }, { "arrow.left", "\xE2\x86\x90" }, { "arrow.right", "\xE2\x86\x92" },
		{ "line.3.horizontal", "\xE2\x89\xA1" },
	};
	for (const auto &k : kGlyphs)
		if (!strcmp(symbol, k.name)) return k.glyph;
	return "";
}

struct Button
{
	const TCDef *def = nullptr;		// null: a prompted button
	Control control;
	float size = 0, x = 0, y = 0;
	std::string glyph, label, caption, inlineLabel;
	bool badge = false, hidden = false, pressed = false, latched = false, prompted = false, onScreen = true;
	float restAlpha = 1;
};
typedef std::shared_ptr<Button> ButtonP;

struct Point { float x = 0, y = 0; };
struct Rect
{
	float x = 0, y = 0, w = 0, h = 0;
	bool contains(float px, float py) const { return px >= x && px < x + w && py >= y && py < y + h; }
};

enum Role { ROLE_NONE, ROLE_BUTTON, ROLE_STICK, ROLE_LOOK, ROLE_MAP_TAP, ROLE_PINCH, ROLE_RSTICK, ROLE_POINTER, ROLE_SCROLL, ROLE_MOUSE };

struct Touch
{
	int role = ROLE_NONE;
	ButtonP button;
	uint16_t buttons = 0;
	uint8_t trigger = 0;
	int8_t axis = 0;
	Point start, last;
	double startTime = 0, lastTime = 0;
	float speedX = 0, speedY = 0, flickX = 0;
	bool flickSpent = false, lookHeld = false, lookMoved = false, shootLook = false, steering = false;
};

struct Prompt
{
	Control control;
	std::string glyph, caption;
	bool badge = false;
	int group = 0;
};

// ---------------------------------------------------------------- state (UI thread)
struct State
{
	touchcore::MouseFn mouse = nullptr;
	float w = 760, h = 360;
	int context = TOUCH_CONTEXT_HIDDEN, shown = -1;
	unsigned features = 0;
	bool controller = false;
	int softKeyIcon = 0, stance = 0;
	std::string softKeyText;
	std::vector<ButtonP> buttons, promptButtons;
	std::map<std::pair<int, std::string>, uint32_t> latched;
	std::vector<std::pair<Control, std::string>> gamePrompts;
	std::vector<Prompt> prompts;
	std::vector<std::pair<uint64_t, double>> promptedUntil;
	std::map<int, Touch> touches;
	bool leftStickPrompt = false, rightStickPrompt = false, rotatePrompt = false;
	bool leftHeld = false, rightHeld = false;
	Point leftHeldBase, leftHeldValue, rightHeldBase;
	bool stickShown = false, rstickShown = false;
	Point stickBase, stickKnob, rstickBase, rstickKnob;
	float pinchDistance = 0;
	Rect stageRect{ 0, 0, 1, 1 };
	double clickUpAt = 0;
	Point clickUp;
	int version = 0;
} S;

// What the game said, picked up by tick()
std::mutex s_pendingLock;
struct Pending
{
	int context = TOUCH_CONTEXT_HIDDEN;
	unsigned features = 0;
	int softKeyIcon = 0;
	std::string softKeyText, prompts;
	Rect stage{ 0, 0, 1, 1 };
	int generation = 0;
} s_pending;

const TCLayout &ShownLayout() { return kLayouts[S.shown < 0 ? 0 : S.shown]; }
bool IsMenu(int context) { return context == TOUCH_CONTEXT_MENU || context == TOUCH_CONTEXT_MENU_GRAPHICS; }

bool HoldToLookIn(int context, bool aiming)
{
	const bool vehicle = context == TOUCH_CONTEXT_VEHICLE || context == TOUCH_CONTEXT_AIRCRAFT || context == TOUCH_CONTEXT_BICYCLE;
	return vehicle || (context == TOUCH_CONTEXT_ON_FOOT && !aiming);
}

// ---------------------------------------------------------------- places
Rect Area() { return Rect{ 0, 0, S.w, S.h }; }
bool Narrow() { return S.h > 0 && S.w / S.h < 1.7f; }

Rect MinimapRect()
{
	if (Narrow()) return Rect{ S.w * 0.015f, S.h * 0.023f, S.h * 0.25f, S.h * 0.18f };
	const float bandW = std::min(S.w, S.h * 16 / 9), bandX = (S.w - bandW) / 2;
	return Rect{ bandX + bandW * 0.05f, S.h * 0.03f, bandW * 0.165f, S.h * 0.24f };
}

Rect PhoneRect()
{
	if (Narrow())
	{
		const float aspect = S.w / S.h;
		const float left = S.w * std::max(0.72f, std::min(0.86f, 0.75f + 0.64f * (aspect - 4.0f / 3)));
		const float top = S.h * std::max(0.42f, std::min(0.72f, 0.47f + 1.13f * (aspect - 4.0f / 3)));
		return Rect{ left, top, S.w * 0.98f - left, S.h - top };
	}
	const float bandW = std::min(S.w, S.h * 16 / 9), bandRight = (S.w + bandW) / 2;
	return Rect{ bandRight - S.h * 0.35f, S.h * 0.572f, S.h * 0.25f, S.h * 0.428f };
}

Point AnchorFor(const TCDef *def)
{
	const Rect a = Area();
	const bool own = Narrow() && def->at != AT_SAME;
	const float x = own ? def->tx : def->x, y = own ? def->ty : def->y;
	const float safeX = x >= 0 ? a.x + x : a.x + a.w + x, safeY = y >= 0 ? a.y + y : a.y + a.h + y;
	Point p;
	switch (own ? def->at : (uint8_t)AT_SAFE)
	{
	case AT_FRACTION: p.x = x * S.w; p.y = y * S.h; break;
	case AT_MAP_BELOW: { const Rect m = MinimapRect(); p.x = m.x + x; p.y = m.y + m.h + y; break; }
	case AT_MAP_RIGHT: { const Rect m = MinimapRect(); p.x = m.x + m.w + x; p.y = m.y + y; break; }
	case AT_PHONE: p.x = PhoneRect().x + x; p.y = safeY; break;
	case AT_PHONE_TOP: p.x = PhoneRect().x + x; p.y = PhoneRect().y + y; break;
	default: p.x = safeX; p.y = safeY; break;
	}
	return p;
}

Rect StickZone()
{
	const Rect a = Area();
	const float w = std::min(a.w * kStickZoneRight, kStickZoneMaxW), h = std::min(a.h * (1 - kStickZoneTop), kStickZoneMaxH);
	return Rect{ a.x, a.y + a.h - h, w, h };
}

// ---------------------------------------------------------------- the phone's left soft key
std::string SoftKeyWord(int icon, const std::string &text);

// ---------------------------------------------------------------- the prompts' words
std::string Trim(const std::string &s)
{
	size_t a = s.find_first_not_of(" \t\r\n"), b = s.find_last_not_of(" \t\r\n");
	return a == std::string::npos ? "" : s.substr(a, b - a + 1);
}

std::string RemoveBetween(const std::string &s, char open, char close)
{
	std::string out;
	for (size_t i = 0; i < s.size();)
	{
		if (s[i] == open)
		{
			const size_t end = s.find(close, i + 1);
			if (end != std::string::npos) { i = end + 1; continue; }
		}
		out.push_back(s[i++]);
	}
	return out;
}

void ReplaceAll(std::string &s, const char *from, const char *to)
{
	const size_t n = strlen(from), m = strlen(to);
	for (size_t i = 0; (i = s.find(from, i)) != std::string::npos; i += m) s.replace(i, n, to);
}

std::string CleanText(std::string s)
{
	s = RemoveBetween(s, '<', '>');
	ReplaceAll(s, "~n~", "\n");
	s = RemoveBetween(s, '~', '~');
	static const char *const kEntities[][2] = { { "&amp;", "&" }, { "&lt;", "<" }, { "&gt;", ">" }, { "&quot;", "\"" }, { "&#39;", "'" }, { "&nbsp;", " " } };
	for (const auto &e : kEntities) ReplaceAll(s, e[0], e[1]);
	return Trim(s);
}

std::string Lower(std::string s)
{
	for (char &c : s) c = (char)tolower((unsigned char)c);
	return s;
}

std::string CutUtf8(const std::string &s, size_t n)		// at most n bytes, no character cut in half
{
	if (s.size() <= n) return s;
	while (n > 0 && ((unsigned char)s[n] & 0xC0) == 0x80) n--;
	return s.substr(0, n);
}

std::string HelpCaption(const std::string &after)
{
	std::string s = CleanText(after);
	const size_t stop = s.find_first_of(".!?,;:(\n");
	if (stop != std::string::npos) s.resize(stop);
	s = Trim(s);
	for (const char *lead : { "to ", "or ", "and " })
		if (Lower(s).compare(0, strlen(lead), lead) == 0) s.erase(0, strlen(lead));
	for (const char *cut : { " or ", " and " })
	{
		const size_t r = s.find(cut);
		if (r != std::string::npos && r < 3) s.clear();
	}
	const std::string l = Lower(s);
	if (l == "and" || l == "or" || l == "to") return "";
	if (s.size() > 22)
	{
		const size_t space = s.rfind(' ', 22);
		s = space != std::string::npos && space > 8 ? s.substr(0, space) : CutUtf8(s, 22);
	}
	if (!s.empty()) s[0] = (char)toupper((unsigned char)s[0]);
	return s;
}

std::string SoftKeyWord(int icon, const std::string &text)
{
	std::string t = Trim(RemoveBetween(text, '<', '>'));
	if (!t.empty())
	{
		bool start = true;		// "ENTER NO." -> "Enter No."
		for (char &c : t)
		{
			c = start ? (char)toupper((unsigned char)c) : (char)tolower((unsigned char)c);
			start = c == ' ';
		}
		return t;
	}
	switch (icon)
	{
	case 3: case 20: return "Next";
	case 5: case 8: return "Call";
	case 9: return "Keypad";
	case 11: return "Barter";
	case 12: return "Delete";
	case 16: return "Reply";
	default: return "Option";
	}
}

Prompt MakePrompt(uint16_t buttons, uint8_t trigger, int8_t axis, const char *symbol, const char *glyph)
{
	Prompt p;
	p.control = Control(buttons, trigger, axis);
	p.glyph = glyph ? glyph : SymbolGlyph(symbol);
	p.badge = symbol != nullptr;
	return p;
}

std::vector<Prompt> PromptsForIcon(int icon, bool stick, bool look)
{
	std::vector<Prompt> v;
	auto dpad = [&](uint16_t b, const char *sym) { v.push_back(MakePrompt(b, 0, 0, sym, nullptr)); };
	auto axis = [&](int8_t a, const char *sym) { v.push_back(MakePrompt(0, 0, a, sym, nullptr)); };
	auto face = [&](uint16_t b, uint8_t t, const char *g) { v.push_back(MakePrompt(b, t, 0, nullptr, g)); };
	const char *up = "arrowtriangle.up.fill", *down = "arrowtriangle.down.fill", *left = "arrowtriangle.left.fill", *right = "arrowtriangle.right.fill";
	switch (icon)
	{
	case 0: case 4: dpad(MACPAD_DPAD_UP, up); break;
	case 1: case 5: dpad(MACPAD_DPAD_DOWN, down); break;
	case 2: case 6: dpad(MACPAD_DPAD_LEFT, left); break;
	case 3: case 7: dpad(MACPAD_DPAD_RIGHT, right); break;
	case 9: dpad(MACPAD_DPAD_UP, up); dpad(MACPAD_DPAD_DOWN, down); dpad(MACPAD_DPAD_LEFT, left); dpad(MACPAD_DPAD_RIGHT, right); break;
	case 10: dpad(MACPAD_DPAD_UP, up); dpad(MACPAD_DPAD_DOWN, down); break;
	case 11: dpad(MACPAD_DPAD_LEFT, left); dpad(MACPAD_DPAD_RIGHT, right); break;
	case 12: axis(AXIS_LY, "arrow.up"); break;
	case 13: axis(-AXIS_LY, "arrow.down"); break;
	case 14: axis(-AXIS_LX, "arrow.left"); break;
	case 15: axis(AXIS_LX, "arrow.right"); break;
	case 16: face(MACPAD_LEFT_THUMB, 0, "L3"); break;
	case 17: case 20:
		if (!stick) { axis(AXIS_LY, "arrow.up"); axis(-AXIS_LY, "arrow.down"); axis(-AXIS_LX, "arrow.left"); axis(AXIS_LX, "arrow.right"); }
		break;
	case 18: axis(AXIS_LY, "arrow.up"); axis(-AXIS_LY, "arrow.down"); break;
	case 19: axis(-AXIS_LX, "arrow.left"); axis(AXIS_LX, "arrow.right"); break;
	case 21: axis(AXIS_RY, "arrow.up"); break;
	case 22: axis(-AXIS_RY, "arrow.down"); break;
	case 23: axis(-AXIS_RX, "arrow.left"); break;
	case 24: axis(AXIS_RX, "arrow.right"); break;
	case 25: face(MACPAD_RIGHT_THUMB, 0, "R3"); break;
	case 26: case 29:
		if (!look) { axis(AXIS_RY, "arrow.up"); axis(-AXIS_RY, "arrow.down"); axis(-AXIS_RX, "arrow.left"); axis(AXIS_RX, "arrow.right"); }
		break;
	case 27: axis(AXIS_RY, "arrow.up"); axis(-AXIS_RY, "arrow.down"); break;
	case 28: axis(-AXIS_RX, "arrow.left"); axis(AXIS_RX, "arrow.right"); break;
	case 30: face(MACPAD_A, 0, "A"); break;
	case 31: face(MACPAD_B, 0, "B"); break;
	case 32: face(MACPAD_X, 0, "X"); break;
	case 33: face(MACPAD_Y, 0, "Y"); break;
	case 34: face(MACPAD_LEFT_SHOULDER, 0, "LB"); break;
	case 35: face(0, 1, "LT"); break;
	case 36: face(MACPAD_RIGHT_SHOULDER, 0, "RB"); break;
	case 37: face(0, 2, "RT"); break;
	case 38: v.push_back(MakePrompt(MACPAD_START, 0, 0, "line.3.horizontal", nullptr)); break;
	case 39: v.push_back(MakePrompt(MACPAD_BACK, 0, 0, nullptr, "Back")); break;
	default: break;
	}
	return v;
}

// ---------------------------------------------------------------- modes
bool StickOn();
bool RightStickMode()
{
	return S.rightStickPrompt && (S.features & TOUCH_FEATURE_STICK_GAME) && !S.controller && S.shown >= 0 && S.shown != TOUCH_CONTEXT_HIDDEN
	       && S.shown != TOUCH_CONTEXT_WHEEL && !IsMenu(S.shown);
}
bool HoldMode() { return RightStickMode() && S.leftStickPrompt; }
bool RotateMode() { return RightStickMode() && S.rotatePrompt && !S.leftStickPrompt; }
// 2026-11-25 (game batch 180), as touchpad.mm's stickOn: a script's menu that the game says is played with the left stick (golf
// since batch 153, the Inside Track's betting console since 180) has it, its arrows hidden (TOUCH_FEATURE_LEFT_STICK)
bool StickOn()
{
	const bool leftStickGame = (S.features & TOUCH_FEATURE_LEFT_STICK) && S.shown == TOUCH_CONTEXT_SCRIPT_MENU;
	return (ShownLayout().stick || HoldMode() || leftStickGame) && !RotateMode();
}
float RightSideX() { return S.w * 0.35f; }

bool HasRole(int role)
{
	for (auto &t : S.touches) if (t.second.role == role) return true;
	return false;
}
Touch *TouchWithRole(int role)
{
	for (auto &t : S.touches) if (t.second.role == role) return &t.second;
	return nullptr;
}

void SetLook(float x, float y, bool point)
{
	std::lock_guard<std::mutex> hold(s_padLock);
	s_pad.rx = x;
	s_pad.ry = y;
	s_pad.lookPoint = point;
	s_pad.lookTime = Now();
}

void UpdateStickMode()
{
	const bool right = RightStickMode(), hold = HoldMode();
	if (!hold && S.leftHeld)
	{
		S.leftHeld = false;
		if (!HasRole(ROLE_STICK)) S.stickShown = false;
	}
	if (!hold && S.rightHeld)
	{
		S.rightHeld = false;
		if (!HasRole(ROLE_RSTICK)) { S.rstickShown = false; SetLook(0, 0, false); }
	}
	if (!right)
	{
		for (auto &t : S.touches)
			if (t.second.role == ROLE_RSTICK) { t.second.role = ROLE_NONE; SetLook(0, 0, false); }
		S.rstickShown = false;
	}
}

// ---------------------------------------------------------------- publishing
void Publish()
{
	uint16_t buttons = 0, repeatButtons = 0;
	uint8_t lt = 0, rt = 0;
	float lx = 0, ly = 0, axisLX = 0, axisLY = 0, axisRX = 0, axisRY = 0;
	bool lookDown = false;
	int8_t pageDir = 0, repeatAxis = 0;
	double repeatSince = 0;
	for (auto &e : S.touches)
	{
		Touch &tc = e.second;
		buttons |= tc.buttons;
		if (tc.role == ROLE_LOOK && S.shown >= 0 && kLayouts[S.shown].look == LOOK_CAMERA) lookDown = true;
		if (tc.role == ROLE_LOOK && tc.lookHeld) buttons |= MACPAD_RIGHT_THUMB;
		if (tc.role == ROLE_BUTTON && tc.shootLook) lookDown = true;
		if (tc.trigger == 1 || tc.trigger == 3) lt = 255;
		if (tc.trigger == 2 || tc.trigger == 3) rt = 255;
		switch (abs(tc.axis))
		{
		case AXIS_LX: axisLX = tc.axis > 0 ? 1.f : -1.f; break;
		case AXIS_LY: axisLY = tc.axis > 0 ? 1.f : -1.f; break;
		case AXIS_RX: axisRX = tc.axis > 0 ? 1.f : -1.f; break;
		case AXIS_RY: axisRY = tc.axis > 0 ? 1.f : -1.f; break;
		case AXIS_PAGE: pageDir = tc.axis > 0 ? 1 : -1; break;
		}
		if (tc.role == ROLE_BUTTON && tc.button && tc.button->def && (tc.button->def->flags & TC_REPEAT) && (tc.buttons || tc.axis))
		{
			repeatButtons |= tc.buttons;
			if (abs(tc.axis) == AXIS_LX || abs(tc.axis) == AXIS_LY) repeatAxis = (int8_t)abs(tc.axis);
			repeatSince = std::max(repeatSince, tc.startTime);
		}
		if (tc.role == ROLE_STICK)
		{
			const float dx = tc.last.x - tc.start.x, dy = tc.last.y - tc.start.y;
			const float len = hypotf(dx, dy), s = len > kStickRadius ? kStickRadius / len : 1;
			lx = dx * s / kStickRadius;
			ly = -dy * s / kStickRadius;
		}
	}
	if (S.leftHeld && !HasRole(ROLE_STICK)) { lx = S.leftHeldValue.x; ly = S.leftHeldValue.y; }
	if (axisLX != 0) lx = axisLX;
	if (axisLY != 0) ly = axisLY;
	for (auto &l : S.latched)
	{
		buttons |= (uint16_t)(l.second & 0xffff);
		if ((l.second >> 16) == 1) lt = 255;
		if ((l.second >> 16) == 2) rt = 255;
	}
	std::lock_guard<std::mutex> hold(s_padLock);
	s_pad.buttons = buttons;
	s_pad.lt = lt;
	s_pad.rt = rt;
	s_pad.aimingOnFoot = lt && S.shown == TOUCH_CONTEXT_ON_FOOT;
	if (!s_pad.aimingOnFoot) s_pad.flickUntil = 0;
	s_pad.lx = lx;
	s_pad.ly = ly;
	s_pad.axisRX = axisRX;
	s_pad.axisRY = axisRY;
	s_pad.lookDown = lookDown;
	if (!lookDown && (S.shown < 0 || kLayouts[S.shown].look != LOOK_CAMERA)) s_pad.lookDX = s_pad.lookDY = 0;
	s_pad.repeatButtons = repeatButtons;
	s_pad.repeatAxis = repeatAxis;
	s_pad.repeatSince = repeatSince;
	if (pageDir != s_pad.pageDir)
	{
		ScrollAdvanceLocked(Now());
		s_pad.pageDir = pageDir;
	}
	s_pad.active = !S.controller;
}

// ---------------------------------------------------------------- what's on screen
bool PromptLingers(const TCDef *def)
{
	const uint64_t key = ControlKey(Control(def->buttons, def->trigger, def->axis));
	const double now = Now();
	for (auto &u : S.promptedUntil)
		if (u.first == key && now < u.second) return true;
	return false;
}

bool DefHidden(const TCDef *def, bool aiming)
{
	if (def->flags & TC_ARROWS) return true;		// arrow steering isn't offered yet
	if ((def->flags & TC_WHEN_AIMING) && !aiming) return true;
	if (def->flags & TC_PROMPTS) return true;
	if (def->flags & TC_CUSTOM) return true;		// picked in the edit mode, which isn't ported yet
	if ((def->flags & TC_SOFTKEY) && S.softKeyIcon < 0) return true;
	if ((def->flags & TC_PROMPT_SHOWS) && PromptLingers(def)) return false;
	if (def->need && (def->need & S.features) != def->need) return true;
	if (def->unless & S.features) return true;
	return false;
}

void SetFace(Button &b, const char *symbol, const std::string &label)
{
	b.glyph = symbol[0] == '#' ? symbol + 1 : SymbolGlyph(symbol);
	b.label = label;
}

ButtonP MakeButton(const TCDef *def)
{
	ButtonP b = std::make_shared<Button>();
	b->def = def;
	b->control = Control(def->buttons, def->trigger, def->axis);
	b->size = def->size;
	SetFace(*b, def->symbol, def->label);
	b->badge = def->label[0] && def->symbol[0] != '#';
	return b;
}

void UpdatePrompts()
{
	const TCLayout &l = kLayouts[S.shown];
	std::vector<Prompt> want;
	for (auto &b : S.buttons) { b->prompted = false; b->caption.clear(); }
	if (!S.controller && l.promptsMax > 0)
		for (auto &gp : S.gamePrompts)
		{
			ButtonP own;
			for (auto &b : S.buttons)
				if (!b->hidden && !(b->def->flags & TC_PROMPTS) && b->control == gp.first) { own = b; break; }
			if (own)
			{
				own->prompted = true;
				if (l.promptCaptions && own->caption.empty() && !gp.second.empty()) own->caption = gp.second;
				continue;
			}
			bool dup = false;
			for (auto &w : want) dup |= w.control == gp.first;
			if (dup || (int)want.size() >= l.promptsMax) continue;
			for (auto &p : S.prompts)
				if (p.control == gp.first) { Prompt q = p; q.caption = gp.second; want.push_back(q); break; }
		}
	bool same = want.size() == S.promptButtons.size();
	for (size_t i = 0; same && i < want.size(); i++)
		same = S.promptButtons[i]->control == want[i].control && (l.promptCaptions || S.promptButtons[i]->inlineLabel == want[i].caption);
	const TCDef *anchorDef = nullptr;
	for (int i = 0; i < l.count; i++) if (l.defs[i].flags & TC_PROMPTS) anchorDef = &l.defs[i];
	if (!same)
	{
		for (auto &b : S.promptButtons)
		{
			for (auto &t : S.touches)
				if (t.second.button == b) { t.second.role = ROLE_NONE; t.second.buttons = 0; t.second.trigger = 0; t.second.axis = 0; }
			b->onScreen = false;
		}
		S.promptButtons.clear();
		const float size = anchorDef ? anchorDef->size : 50;
		for (auto &p : want)
		{
			ButtonP b = std::make_shared<Button>();
			b->control = p.control;
			b->size = size;
			b->glyph = p.glyph;
			b->label = l.promptCaptions ? "" : p.caption;
			b->inlineLabel = b->label;
			b->badge = p.badge;
			b->prompted = true;
			S.promptButtons.push_back(b);
		}
	}
	for (size_t i = 0; i < want.size(); i++)
	{
		S.promptButtons[i]->caption = l.promptCaptions ? want[i].caption : "";
		S.promptButtons[i]->restAlpha = 1;
	}
	if (!anchorDef || S.promptButtons.empty()) return;
	std::vector<int> rowOf(want.size()), colOf(want.size()), rowCount;
	int row = 0, col = 0;
	for (size_t i = 0; i < want.size(); i++)
	{
		int groupLeft = 0;
		for (size_t j = i; j < want.size() && want[j].group == want[i].group; j++) groupLeft++;
		const bool groupStart = i == 0 || want[i - 1].group != want[i].group;
		if (col > 0 && (col >= l.promptsPerRow || (groupStart && col + groupLeft > l.promptsPerRow))) { row++; col = 0; }
		rowOf[i] = row;
		colOf[i] = col++;
		rowCount.resize((size_t)row + 1);
		rowCount[(size_t)row] = col;
	}
	const Point a = AnchorFor(anchorDef);
	const float step = anchorDef->size + (l.promptCaptions ? (float)kPromptGap : 2.f);
	const bool right = (anchorDef->flags & TC_GROW_RIGHT) != 0;
	for (size_t i = 0; i < want.size(); i++)
	{
		const float x = right ? colOf[i] * step : -(rowCount[(size_t)rowOf[i]] - 1 - colOf[i]) * step;
		S.promptButtons[i]->x = a.x + x;
		S.promptButtons[i]->y = a.y + rowOf[i] * l.promptsRowStep;
	}
}

void ReleaseHiddenButtons()
{
	for (auto &e : S.touches)
	{
		Touch &tc = e.second;
		if (tc.role == ROLE_BUTTON && tc.button && tc.button->hidden && tc.button->onScreen)
		{
			tc.button->pressed = false;
			tc.role = ROLE_NONE;
			tc.buttons = 0;
			tc.trigger = 0;
			tc.axis = 0;
		}
	}
}

void ApplyWeaponFace(Button &b)
{
	const bool melee = (S.features & TOUCH_FEATURE_MELEE) != 0, gun = (S.features & TOUCH_FEATURE_GUN) != 0;
	if (!strcmp(b.def->id, "fire")) SetFace(b, melee ? "" : b.def->symbol, melee ? "Punch" : b.def->label);
	else SetFace(b, gun ? b.def->symbol : "", gun ? b.def->label : "Punch");
}

void Refresh()
{
	const int c = S.controller ? (int)TOUCH_CONTEXT_HIDDEN : S.context;
	if (c != S.shown)
	{
		for (auto &b : S.buttons) b->onScreen = false;
		S.buttons.clear();
		const TCLayout &l = kLayouts[c];
		for (int i = 0; i < l.count; i++) S.buttons.push_back(MakeButton(&l.defs[i]));
		if (c != TOUCH_CONTEXT_WHEEL)
			for (auto it = S.latched.begin(); it != S.latched.end();)
				it = it->first.first != c ? S.latched.erase(it) : std::next(it);
		S.shown = c;
	}
	bool aiming = false;
	for (auto &b : S.buttons)
		if ((b->def->flags & TC_TOGGLE) && S.latched.count({ S.shown, b->def->id })) aiming = true;
	for (auto &b : S.buttons)
	{
		const Point a = AnchorFor(b->def);
		const float r = b->size / 2;
		b->x = std::max(r, std::min(S.w - r, a.x));
		b->y = std::max(r, std::min(S.h - r, a.y));
		b->hidden = DefHidden(b->def, aiming);
		const bool stanceLit = (b->def->flags & TC_STANCE) && (strcmp(b->def->id, "prone") ? S.stance == 1 : S.stance == 2);
		b->latched = S.latched.count({ S.shown, b->def->id }) != 0 || stanceLit;
		if (b->def->flags & TC_WEAPON_FACE) ApplyWeaponFace(*b);
		if (b->def->flags & TC_SOFTKEY) b->label = SoftKeyWord(S.softKeyIcon, S.softKeyText);
	}
	UpdatePrompts();
	ReleaseHiddenButtons();
	UpdateStickMode();
	Publish();
	S.version++;
}

void SetPromptText(const std::string &text)
{
	S.gamePrompts.clear();
	S.prompts.clear();
	const TCLayout &l = kLayouts[S.context];
	std::vector<std::vector<std::string>> lines;
	for (size_t i = 0; i <= text.size();)
	{
		size_t end = text.find('\n', i);
		if (end == std::string::npos) end = text.size();
		std::vector<std::string> fields;
		const std::string line = text.substr(i, end - i);
		for (size_t f = 0; f <= line.size();)
		{
			size_t tab = fields.size() < 2 ? line.find('\t', f) : std::string::npos;
			if (tab == std::string::npos) tab = line.size();
			fields.push_back(line.substr(f, tab - f));
			f = tab + 1;
		}
		lines.push_back(fields);
		i = end + 1;
	}
	bool left = false, right = false, rotate = false, lt = false, rt = false;
	for (auto &f : lines)
	{
		const int icon = f.size() >= 3 ? atoi(f[0].c_str()) : -1;
		left |= icon == 17 || icon == 20;
		right |= icon == 26 || icon == 29;
		rotate |= icon == 29;
		lt |= icon == 35;
		rt |= icon == 37;
	}
	S.leftStickPrompt = left;
	S.rightStickPrompt = right;
	S.rotatePrompt = rotate;
	int lineNo = 0;
	for (auto &f : lines)
	{
		lineNo++;
		if (f.size() < 3 || f[0].empty()) continue;
		const std::string words = f[1] == "H" ? HelpCaption(f[2]) : CleanText(f[2]);
		std::vector<Prompt> ps = PromptsForIcon(atoi(f[0].c_str()), l.stick || (left && right), l.look == LOOK_CAMERA || right);
		for (size_t i = 0; i < ps.size(); i++)
		{
			bool seen = false;
			for (auto &g : S.gamePrompts)
				if (g.first == ps[i].control) { seen = true; if (g.second.empty() && !words.empty() && i == 0) g.second = words; }
			if (seen) continue;
			S.gamePrompts.push_back({ ps[i].control, i == 0 ? words : "" });
			ps[i].group = lineNo;
			S.prompts.push_back(ps[i]);
		}
	}
	const double lingerUntil = Now() + kPromptLinger;
	for (auto &g : S.gamePrompts)
	{
		const uint64_t key = ControlKey(g.first);
		bool found = false;
		for (auto &u : S.promptedUntil)
			if (u.first == key) { u.second = lingerUntil; found = true; }
		if (!found) S.promptedUntil.push_back({ key, lingerUntil });
	}
	if (lt && rt)
	{
		Prompt both = MakePrompt(0, 3, 0, nullptr, "LT+RT");
		both.group = ++lineNo;
		S.gamePrompts.push_back({ both.control, "Both triggers" });
		S.prompts.push_back(both);
	}
}

// ---------------------------------------------------------------- touches
ButtonP ButtonAt(float x, float y)
{
	ButtonP best;
	float bestD = 1e9f;
	for (auto *list : { &S.buttons, &S.promptButtons })
		for (auto &b : *list)
		{
			if (b->hidden) continue;
			const float d = hypotf(x - b->x, y - b->y);
			if (d <= b->size * 0.5f + 10 && d < bestD) { best = b; bestD = d; }
		}
	return best;
}

void MoveRightStick(Point p, Point base)
{
	float dx = p.x - base.x, dy = p.y - base.y;
	const float len = hypotf(dx, dy);
	if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
	S.rstickBase = base;
	S.rstickKnob.x = base.x + dx;
	S.rstickKnob.y = base.y + dy;
	SetLook(dx / kStickRadius, -dy / kStickRadius, true);
}

float PagePixelsPerPoint()
{
	const float h = S.stageRect.h * S.h;
	return h > 1 ? (float)kStageH / h : 1;
}

Point PointerAt(Point p, int type, bool nudge)
{
	const float u = (p.x / S.w - S.stageRect.x) / S.stageRect.w, v = (p.y / S.h - S.stageRect.y) / S.stageRect.h;
	Point q;
	q.x = std::max(0.f, std::min(1.f, u)) * S.w;
	q.y = std::max(0.f, std::min(1.f, v)) * S.h;
	if (S.mouse) S.mouse(type, q.x, q.y, nudge ? 1.f : 0.f, 0.f);
	return q;
}

void StopPage()
{
	std::lock_guard<std::mutex> hold(s_padLock);
	ScrollAdvanceLocked(Now());
	s_pad.flingV = 0;
}

void LeavePage()
{
	for (auto &t : S.touches)
		if (t.second.role == ROLE_POINTER || t.second.role == ROLE_SCROLL) t.second.role = ROLE_NONE;
	StopPage();
}

void AimFlick(Touch &tc, float dx, double dt, double now)
{
	bool aiming;
	{
		std::lock_guard<std::mutex> hold(s_padLock);
		aiming = s_pad.aimingOnFoot;
	}
	if (!aiming) { tc.flickX = 0; tc.flickSpent = false; return; }
	tc.speedX = 0.6f * dx / (float)dt + 0.4f * tc.speedX;
	const float speed = fabsf(tc.speedX);
	if (speed < kFlickSpeed * 0.5f) tc.flickSpent = false;
	if (speed < kFlickSpeed || (tc.flickX != 0 && (dx > 0) != (tc.flickX > 0))) tc.flickX = 0;
	if (speed < kFlickSpeed || tc.flickSpent) return;
	tc.flickX += dx;
	if (fabsf(tc.flickX) < kFlickDistance) return;
	{
		std::lock_guard<std::mutex> hold(s_padLock);
		s_pad.flickDir = tc.flickX > 0 ? 1.f : -1.f;
		s_pad.flickUntil = now + kFlickSeconds;
	}
	tc.flickX = 0;
	tc.flickSpent = true;
}

bool ShootAims(const Touch &tc)
{
	const TCDef *def = tc.button ? tc.button->def : nullptr;
	return def && (def->trigger == 2 || def->buttons == MACPAD_RIGHT_SHOULDER) && (!strcmp(def->id, "fire") || !strcmp(def->id, "fire2"))
	       && S.shown >= 0 && S.shown != TOUCH_CONTEXT_AIRCRAFT && kLayouts[S.shown].look == LOOK_CAMERA;
}

void AddLook(const Touch &tc, Point p, double now, double dt)
{
	{
		std::lock_guard<std::mutex> hold(s_padLock);
		s_pad.lookDX += p.x - tc.last.x;
		s_pad.lookDY -= p.y - tc.last.y;
	}
	SetLook((p.x - tc.last.x) / (float)dt / kLookSpeedFull, -(p.y - tc.last.y) / (float)dt / kLookSpeedFull, false);
	(void)now;
}

void TouchDown(int id, Point p)
{
	const double now = Now();
	Touch tc;
	tc.start = tc.last = p;
	tc.startTime = tc.lastTime = now;
	ButtonP b = ButtonAt(p.x, p.y);
	const TCLayout &l = ShownLayout();
	const bool mouseScreen = S.shown == TOUCH_CONTEXT_HIDDEN || IsMenu(S.shown) || S.shown == TOUCH_CONTEXT_CALIBRATION;
	if (mouseScreen && !b)
	{
		// the controls don't want it: the game's mouse, one finger at a time
		if (HasRole(ROLE_MOUSE)) return;
		tc.role = ROLE_MOUSE;
		if (S.mouse)
		{
			S.mouse(MW_MOUSEMOVE, p.x, p.y, 0, 0);
			S.mouse(MW_MOUSEDOWN, p.x, p.y, 0, 0);
		}
	}
	else if (b)
	{
		const TCDef *def = b->def;
		tc.role = ROLE_BUTTON;
		tc.button = b;
		b->pressed = true;
		if (def && (def->flags & TC_TOGGLE))
		{
			const std::pair<int, std::string> key(S.shown, def->id);
			if (S.latched.count(key)) S.latched.erase(key);
			else S.latched[key] = (uint32_t)b->control.buttons | ((uint32_t)b->control.trigger << 16);
			S.touches[id] = tc;
			Refresh();
			return;
		}
		if (def && (def->flags & TC_STANCE))
			compat_StanceTap(strcmp(def->id, "prone") ? 1 : 2);
		else
		{
			tc.buttons = b->control.buttons;
			tc.trigger = b->control.trigger;
			tc.axis = b->control.axis;
		}
	}
	else if (S.shown == TOUCH_CONTEXT_BROWSER)
	{
		if (HasRole(ROLE_POINTER) || HasRole(ROLE_SCROLL)) return;
		tc.role = ROLE_POINTER;
		StopPage();
		PointerAt(p, MW_MOUSEMOVE, true);
	}
	else if (S.shown == TOUCH_CONTEXT_ON_FOOT && (S.features & TOUCH_FEATURE_SCOPE) && !HasRole(ROLE_PINCH) && (TouchWithRole(ROLE_LOOK) || TouchWithRole(ROLE_STICK)))
	{
		Touch *other = TouchWithRole(ROLE_LOOK);
		if (!other) other = TouchWithRole(ROLE_STICK);
		if (other->role == ROLE_STICK) S.stickShown = false;
		else SetLook(0, 0, false);
		other->role = ROLE_PINCH;
		tc.role = ROLE_PINCH;
		S.pinchDistance = hypotf(p.x - other->last.x, p.y - other->last.y);
	}
	else if (RotateMode() && !HasRole(ROLE_RSTICK) && StickZone().contains(p.x, p.y))
	{
		tc.role = ROLE_RSTICK;
		MoveRightStick(p, p);
		S.rstickShown = true;
	}
	else if (StickOn() && StickZone().contains(p.x, p.y) && !HasRole(ROLE_STICK))
	{
		tc.role = ROLE_STICK;
		if (S.leftHeld)
		{
			tc.start = S.leftHeldBase;
			S.leftHeld = false;
			float dx = p.x - tc.start.x, dy = p.y - tc.start.y;
			const float len = hypotf(dx, dy);
			if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
			S.stickBase = tc.start;
			S.stickKnob.x = tc.start.x + dx;
			S.stickKnob.y = tc.start.y + dy;
		}
		else
			S.stickBase = S.stickKnob = p;
		S.stickShown = true;
	}
	else if (RightStickMode() && !HasRole(ROLE_RSTICK) && p.x > StickZone().x + StickZone().w && p.x > RightSideX())
	{
		tc.role = ROLE_RSTICK;
		tc.start = S.rightHeld ? S.rightHeldBase : p;
		S.rightHeld = false;
		MoveRightStick(p, tc.start);
		S.rstickShown = true;
	}
	else if (l.stick && MinimapRect().contains(p.x, p.y))
		tc.role = ROLE_MAP_TAP;
	else if (l.look != LOOK_NONE && !HasRole(ROLE_LOOK))
		tc.role = ROLE_LOOK;
	else
		return;
	S.touches[id] = tc;
}

void TouchMove(int id, Point p)
{
	auto it = S.touches.find(id);
	if (it == S.touches.end()) return;
	Touch &tc = it->second;
	const double now = Now();
	const bool pastSlop = hypotf(p.x - tc.start.x, p.y - tc.start.y) > kTapSlop;
	if (tc.role == ROLE_MAP_TAP && pastSlop) tc.role = HasRole(ROLE_LOOK) ? ROLE_NONE : ROLE_LOOK;
	if (tc.role == ROLE_POINTER && pastSlop)
	{
		tc.role = ROLE_SCROLL;
		tc.last = tc.start;
		tc.lastTime = tc.startTime;
	}
	const double dt = std::max(now - tc.lastTime, 1.0 / 240);
	if (tc.role == ROLE_MOUSE)
	{
		if (S.mouse) S.mouse(MW_MOUSEMOVE, p.x, p.y, p.x - tc.last.x, p.y - tc.last.y);
	}
	else if (tc.role == ROLE_STICK)
	{
		float dx = p.x - tc.start.x, dy = p.y - tc.start.y;
		const float len = hypotf(dx, dy);
		if (len > kStickRadius) { dx *= kStickRadius / len; dy *= kStickRadius / len; }
		S.stickKnob.x = tc.start.x + dx;
		S.stickKnob.y = tc.start.y + dy;
	}
	else if (tc.role == ROLE_RSTICK)
		MoveRightStick(p, tc.start);
	else if (tc.role == ROLE_POINTER)
		PointerAt(p, MW_MOUSEMOVE, false);
	else if (tc.role == ROLE_SCROLL)
	{
		{
			std::lock_guard<std::mutex> hold(s_padLock);
			s_pad.scrollPx -= (p.y - tc.last.y) * PagePixelsPerPoint();
		}
		tc.speedY = 0.6f * (p.y - tc.last.y) / (float)dt + 0.4f * tc.speedY;
	}
	else if (tc.role == ROLE_LOOK)
	{
		if (!tc.lookMoved && hypotf(p.x - tc.start.x, p.y - tc.start.y) > kHoldLookSlop) tc.lookMoved = true;
		if (ShownLayout().look == LOOK_POINT)
			SetLook((p.x - tc.start.x) / kLookPointFull, -(p.y - tc.start.y) / kLookPointFull, true);
		else
		{
			AddLook(tc, p, now, dt);
			AimFlick(tc, p.x - tc.last.x, dt, now);
		}
	}
	else if (tc.role == ROLE_BUTTON && (tc.shootLook || (pastSlop && ShootAims(tc))))
	{
		tc.shootLook = true;
		AddLook(tc, p, now, dt);
	}
	else if (tc.role == ROLE_BUTTON && ShownLayout().look == LOOK_POINT && !HasRole(ROLE_LOOK) && tc.button && !tc.button->onScreen)
	{
		// the finger holding the button that opened a wheel picks the slot by sliding
		tc.steering = true;
		SetLook((p.x - tc.start.x) / kLookPointFull, -(p.y - tc.start.y) / kLookPointFull, true);
	}
	tc.last = p;
	tc.lastTime = now;
}

void AfterMoves()
{
	Touch *pinch[2] = { nullptr, nullptr };
	int n = 0;
	for (auto &t : S.touches)
		if (t.second.role == ROLE_PINCH && n < 2) pinch[n++] = &t.second;
	if (n == 2)
	{
		const float d = hypotf(pinch[0]->last.x - pinch[1]->last.x, pinch[0]->last.y - pinch[1]->last.y);
		if (S.pinchDistance > 20 && d > 20)
		{
			std::lock_guard<std::mutex> hold(s_padLock);
			s_pad.zoomLog += logf(d / S.pinchDistance);
		}
		S.pinchDistance = d;
	}
}

void TouchUp(int id, bool cancelled)
{
	auto it = S.touches.find(id);
	if (it == S.touches.end()) return;
	Touch &tc = it->second;
	if (tc.role == ROLE_MOUSE)
	{
		if (S.mouse) S.mouse(MW_MOUSEUP, tc.last.x, tc.last.y, 0, 0);
	}
	else if (tc.role == ROLE_STICK && HoldMode() && !cancelled)
	{
		float dx = tc.last.x - tc.start.x, dy = tc.last.y - tc.start.y;
		const float len = hypotf(dx, dy), sc = len > kStickRadius ? kStickRadius / len : 1;
		S.leftHeld = true;
		S.leftHeldBase = tc.start;
		S.leftHeldValue.x = dx * sc / kStickRadius;
		S.leftHeldValue.y = -dy * sc / kStickRadius;
	}
	else if (tc.role == ROLE_STICK)
		S.stickShown = false;
	else if (tc.role == ROLE_RSTICK && HoldMode() && !cancelled)
	{
		S.rightHeld = true;
		S.rightHeldBase = tc.start;
	}
	else if (tc.role == ROLE_RSTICK)
	{
		SetLook(0, 0, false);
		S.rstickShown = false;
	}
	else if (tc.role == ROLE_LOOK || tc.steering || tc.shootLook)
		SetLook(0, 0, false);
	else if (tc.role == ROLE_PINCH)
	{
		for (auto &o : S.touches)
			if (o.first != id && o.second.role == ROLE_PINCH) o.second.role = ROLE_NONE;
	}
	else if (tc.role == ROLE_MAP_TAP && !cancelled)
		PressTimed(MACPAD_START, kPauseSeconds);
	else if (tc.role == ROLE_POINTER && !cancelled)
	{
		S.clickUp = PointerAt(tc.last, MW_MOUSEDOWN, false);
		S.clickUpAt = Now() + kClickSeconds;
	}
	else if (tc.role == ROLE_SCROLL && !cancelled)
	{
		float v = (Now() - tc.lastTime < 0.08 ? -tc.speedY : 0) * PagePixelsPerPoint();
		v = std::max(-(float)kFlingMax, std::min((float)kFlingMax, v));
		std::lock_guard<std::mutex> hold(s_padLock);
		ScrollAdvanceLocked(Now());
		s_pad.flingV = fabsf(v) > 150 ? v : 0;
	}
	if (tc.button) tc.button->pressed = false;
	S.touches.erase(it);
}

void ApplyController(bool used)
{
	if (used == S.controller) return;
	S.controller = used;
	if (used)
	{
		std::vector<int> ids;
		for (auto &t : S.touches) ids.push_back(t.first);
		for (int id : ids) TouchUp(id, true);
		S.latched.clear();
		S.leftHeld = S.rightHeld = false;
	}
	Refresh();
}

void AppendItem(std::string &out, char kind, float x, float y, float size, float alpha, int flags, const std::string &glyph, const std::string &label,
                const char *badge, uint32_t badgeColor, const std::string &caption)
{
	char head[96];
	snprintf(head, sizeof(head), "%c\t%.1f\t%.1f\t%.1f\t%.2f\t%d\t", kind, x, y, size, alpha, flags);
	out += head;
	out += glyph + "\t" + label + "\t" + (badge ? badge : "") + "\t";
	snprintf(head, sizeof(head), "%u\t", badgeColor);
	out += head;
	for (char c : caption) out.push_back(c == '\t' ? ' ' : c == '\n' ? '\r' : c);	// the record separator is \n; Java turns \r back into a line break
	out.push_back('\n');
}

void AppendButton(std::string &out, const Button &b)
{
	if (b.hidden) return;
	uint32_t color = 0;
	const char *badge = b.badge ? BadgeText(b.control, &color) : nullptr;
	AppendItem(out, 'B', b.x, b.y, b.size, b.pressed ? std::max(b.restAlpha, 0.9f) : b.restAlpha, (b.pressed ? 1 : 0) | (b.latched ? 2 : 0) | (b.prompted ? 4 : 0),
	           b.glyph, b.label, badge, color, b.caption);
}

} // namespace

// ---------------------------------------------------------------- the UI thread's side
namespace touchcore {

void attach(MouseFn mouse)
{
	S.mouse = mouse;
	S.shown = -1;
	Refresh();
}

void set_size(float width, float height)
{
	S.w = width;
	S.h = height;
	S.shown = -1;
	Refresh();
}

void controller_used() { s_controllerUsed.store(true, std::memory_order_relaxed); }
bool controller_in_use() { return s_controllerUsed.load(std::memory_order_relaxed); }

void touch(int action, int id, float x, float y)
{
	Point p;
	p.x = x;
	p.y = y;
	if (action == TOUCH_DOWN && s_controllerUsed.exchange(false, std::memory_order_relaxed)) ApplyController(false);	// a finger on the glass: the touch controls again
	switch (action)
	{
	case TOUCH_DOWN: TouchDown(id, p); break;
	case TOUCH_MOVE: TouchMove(id, p); AfterMoves(); break;
	case TOUCH_UP: TouchUp(id, false); break;
	default: TouchUp(id, true); break;
	}
	Publish();
	S.version++;
}

void tick()
{
	static int s_generation = -1;
	std::string prompts;
	bool promptsChanged = false, changed = false;
	{
		std::lock_guard<std::mutex> hold(s_pendingLock);
		if (s_pending.generation != s_generation)
		{
			s_generation = s_pending.generation;
			if (S.context != s_pending.context)
			{
				if (S.context == TOUCH_CONTEXT_BROWSER) LeavePage();
				S.context = s_pending.context;
				changed = true;
			}
			if (S.features != s_pending.features) { S.features = s_pending.features; changed = true; }
			if (S.softKeyIcon != s_pending.softKeyIcon || S.softKeyText != s_pending.softKeyText)
			{
				S.softKeyIcon = s_pending.softKeyIcon;
				S.softKeyText = s_pending.softKeyText;
				changed = true;
			}
			S.stageRect = s_pending.stage;
			prompts = s_pending.prompts;
			promptsChanged = true;
		}
	}
	const bool used = s_controllerUsed.load(std::memory_order_relaxed);
	if (used != S.controller) { ApplyController(used); changed = true; }
	if (promptsChanged) { SetPromptText(prompts); changed = true; }
	const int stance = compat_Stance();
	if (stance != S.stance) { S.stance = stance; changed = true; }
	const double now = Now();
	for (auto it = S.promptedUntil.begin(); it != S.promptedUntil.end();)
	{
		if (it->second <= now) { changed = true; it = S.promptedUntil.erase(it); }
		else ++it;
	}
	if (Touch *tc = TouchWithRole(ROLE_LOOK))
		if (!tc->lookHeld && !tc->lookMoved && now - tc->startTime >= kHoldLookSeconds && HoldToLookIn(S.shown, s_pad.aimingOnFoot))
		{
			tc->lookHeld = true;
			Publish();
		}
	if (S.clickUpAt != 0 && now >= S.clickUpAt)
	{
		S.clickUpAt = 0;
		if (S.mouse) S.mouse(MW_MOUSEUP, S.clickUp.x, S.clickUp.y, 0, 0);
	}
	if (changed || S.shown < 0) Refresh();
}

int version() { return S.version; }

std::string draw_list()
{
	std::string out;
	if (S.controller) return out;
	for (auto &b : S.buttons) AppendButton(out, *b);
	for (auto &b : S.promptButtons) AppendButton(out, *b);
	const std::string none;
	if (S.stickShown)
	{
		AppendItem(out, 'S', S.stickBase.x, S.stickBase.y, (float)kStickRadius * 2, 1, 0, none, none, nullptr, 0, none);
		AppendItem(out, 'K', S.stickKnob.x, S.stickKnob.y, (float)kStickRadius * 0.9f, 1, 0, none, none, nullptr, 0, none);
	}
	if (S.rstickShown)
	{
		AppendItem(out, 'S', S.rstickBase.x, S.rstickBase.y, (float)kStickRadius * 2, 1, 0, none, none, nullptr, 0, none);
		AppendItem(out, 'K', S.rstickKnob.x, S.rstickKnob.y, (float)kStickRadius * 0.9f, 1, 0, none, none, nullptr, 0, none);
	}
	return out;
}

} // namespace touchcore

// ---------------------------------------------------------------- the game's and the pad's side (any thread)
extern "C" bool touchpad_get(macpad_state *out)
{
	PadState p;
	{
		std::lock_guard<std::mutex> hold(s_padLock);
		p = s_pad;
	}
	if (!p.active) return false;
	const double now = Now();
	memset(out, 0, sizeof(*out));
	out->connected = true;
	out->buttons = p.buttons | (now < p.timedUntil ? p.timedButtons : 0);
	out->lt = p.lt;
	out->rt = p.rt;
	out->lx = AxisValue(p.lx);
	out->ly = AxisValue(p.ly);
	float rx = p.rx, ry = p.ry;
	if (!p.lookPoint && now - p.lookTime > 0.08) rx = ry = 0;
	if (p.aimingOnFoot && !p.lookPoint)
	{
		rx = rx < -kAimLookMax ? -kAimLookMax : (rx > kAimLookMax ? kAimLookMax : rx);
		ry = ry < -kAimLookMax ? -kAimLookMax : (ry > kAimLookMax ? kAimLookMax : ry);
	}
	if (p.axisRX != 0 || p.axisRY != 0) { rx = p.axisRX; ry = p.axisRY; }
	if (now < p.flickUntil) { rx = p.flickDir; ry = 0; }
	out->rx = AxisValue(rx);
	out->ry = AxisValue(ry);
	const double held = now - p.repeatSince;
	if (p.repeatSince > 0 && held >= kRepeatDelay && fmod(held - kRepeatDelay, kRepeatPeriod) < kRepeatPeriod / 2)
	{
		out->buttons &= (uint16_t)~p.repeatButtons;
		if (p.repeatAxis == AXIS_LX) out->lx = 0;
		if (p.repeatAxis == AXIS_LY) out->ly = 0;
	}
	return true;
}

extern "C" {

EXPORT int compat_TouchControlsShown(void) { return !touchcore::controller_in_use(); }

EXPORT bool compat_TouchScrollTake(float *pixels)
{
	std::lock_guard<std::mutex> hold(s_padLock);
	ScrollAdvanceLocked(Now());
	*pixels = s_pad.active ? s_pad.scrollPx : 0;
	s_pad.scrollPx = 0;
	return *pixels != 0;
}

EXPORT bool compat_TouchLookTake(float *dx, float *dy)
{
	std::lock_guard<std::mutex> hold(s_padLock);
	const bool active = s_pad.active && (s_pad.lookDown || s_pad.lookDX != 0 || s_pad.lookDY != 0);
	*dx = active ? s_pad.lookDX : 0;
	*dy = active ? s_pad.lookDY : 0;
	s_pad.lookDX = s_pad.lookDY = 0;
	return active;
}

EXPORT float compat_TouchZoomTake()
{
	std::lock_guard<std::mutex> hold(s_padLock);
	const float z = s_pad.active ? expf(s_pad.zoomLog) : 1.0f;
	s_pad.zoomLog = 0;
	return z;
}

EXPORT void compat_SetTouchContext(int context)
{
	if (context < 0 || context >= TOUCH_CONTEXT_COUNT) context = TOUCH_CONTEXT_HIDDEN;
	std::lock_guard<std::mutex> hold(s_pendingLock);
	s_pending.context = context;
	s_pending.generation++;
}

EXPORT void compat_SetTouchFeatures(unsigned features)
{
	std::lock_guard<std::mutex> hold(s_pendingLock);
	s_pending.features = features;
	s_pending.generation++;
}

EXPORT void compat_SetTouchPointerRect(float x, float y, float w, float h)
{
	std::lock_guard<std::mutex> hold(s_pendingLock);
	s_pending.stage = w > 0.01f && h > 0.01f ? Rect{ x, y, w, h } : Rect{ 0, 0, 1, 1 };
	s_pending.generation++;
}

EXPORT void compat_SetTouchSoftKey(int icon, const char *text)
{
	std::lock_guard<std::mutex> hold(s_pendingLock);
	s_pending.softKeyIcon = icon;
	s_pending.softKeyText = text ? text : "";
	s_pending.generation++;
}

EXPORT void compat_SetTouchPrompts(const char *prompts)
{
	std::lock_guard<std::mutex> hold(s_pendingLock);
	s_pending.prompts = prompts ? prompts : "";
	s_pending.generation++;
}

EXPORT void compat_SetTouchStickTargets(int, int) {}		// the yoga's Auto pose: not ported yet

} // extern "C"
