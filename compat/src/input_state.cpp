#include "input_state.h"
#include "missing.h"

#include <atomic>
#include <mutex>
#include <string.h>

namespace compat {

// ---------------------------------------------------------------- key tables
// Indexed by macOS virtual keycode (Carbon kVK_*). { DIK scancode (0x80 = extended), VK }
static const KeyInfo s_macKeys[128] = {
	/*00 A*/ {0x1E,'A'}, /*01 S*/ {0x1F,'S'}, /*02 D*/ {0x20,'D'}, /*03 F*/ {0x21,'F'},
	/*04 H*/ {0x23,'H'}, /*05 G*/ {0x22,'G'}, /*06 Z*/ {0x2C,'Z'}, /*07 X*/ {0x2D,'X'},
	/*08 C*/ {0x2E,'C'}, /*09 V*/ {0x2F,'V'}, /*0A §*/ {0x56,0xE2}, /*0B B*/ {0x30,'B'},
	/*0C Q*/ {0x10,'Q'}, /*0D W*/ {0x11,'W'}, /*0E E*/ {0x12,'E'}, /*0F R*/ {0x13,'R'},
	/*10 Y*/ {0x15,'Y'}, /*11 T*/ {0x14,'T'}, /*12 1*/ {0x02,'1'}, /*13 2*/ {0x03,'2'},
	/*14 3*/ {0x04,'3'}, /*15 4*/ {0x05,'4'}, /*16 6*/ {0x07,'6'}, /*17 5*/ {0x06,'5'},
	/*18 =*/ {0x0D,0xBB}, /*19 9*/ {0x0A,'9'}, /*1A 7*/ {0x08,'7'}, /*1B -*/ {0x0C,0xBD},
	/*1C 8*/ {0x09,'8'}, /*1D 0*/ {0x0B,'0'}, /*1E ]*/ {0x1B,0xDD}, /*1F O*/ {0x18,'O'},
	/*20 U*/ {0x16,'U'}, /*21 [*/ {0x1A,0xDB}, /*22 I*/ {0x17,'I'}, /*23 P*/ {0x19,'P'},
	/*24 Return*/ {0x1C,0x0D}, /*25 L*/ {0x26,'L'}, /*26 J*/ {0x24,'J'}, /*27 '*/ {0x28,0xDE},
	/*28 K*/ {0x25,'K'}, /*29 ;*/ {0x27,0xBA}, /*2A \*/ {0x2B,0xDC}, /*2B ,*/ {0x33,0xBC},
	/*2C /*/ {0x35,0xBF}, /*2D N*/ {0x31,'N'}, /*2E M*/ {0x32,'M'}, /*2F .*/ {0x34,0xBE},
	/*30 Tab*/ {0x0F,0x09}, /*31 Space*/ {0x39,0x20}, /*32 `*/ {0x29,0xC0}, /*33 Backspace*/ {0x0E,0x08},
	/*34*/ {0,0}, /*35 Esc*/ {0x01,0x1B}, /*36 RCmd*/ {0xDC,0x5C}, /*37 LCmd*/ {0xDB,0x5B},
	/*38 LShift*/ {0x2A,0xA0}, /*39 Caps*/ {0x3A,0x14}, /*3A LOpt*/ {0x38,0xA4}, /*3B LCtrl*/ {0x1D,0xA2},
	/*3C RShift*/ {0x36,0xA1}, /*3D ROpt*/ {0xB8,0xA5}, /*3E RCtrl*/ {0x9D,0xA3}, /*3F Fn*/ {0,0},
	/*40 F17*/ {0,0}, /*41 KP.*/ {0x53,0x6E}, /*42*/ {0,0}, /*43 KP**/ {0x37,0x6A},
	/*44*/ {0,0}, /*45 KP+*/ {0x4E,0x6B}, /*46*/ {0,0}, /*47 Clear*/ {0x45,0x90},
	/*48 VolUp*/ {0,0}, /*49 VolDn*/ {0,0}, /*4A Mute*/ {0,0}, /*4B KP/*/ {0xB5,0x6F},
	/*4C KPEnter*/ {0x9C,0x0D}, /*4D*/ {0,0}, /*4E KP-*/ {0x4A,0x6D}, /*4F F18*/ {0,0},
	/*50 F19*/ {0,0}, /*51 KP=*/ {0x8D,0x92}, /*52 KP0*/ {0x52,0x60}, /*53 KP1*/ {0x4F,0x61},
	/*54 KP2*/ {0x50,0x62}, /*55 KP3*/ {0x51,0x63}, /*56 KP4*/ {0x4B,0x64}, /*57 KP5*/ {0x4C,0x65},
	/*58 KP6*/ {0x4D,0x66}, /*59 KP7*/ {0x47,0x67}, /*5A F20*/ {0,0}, /*5B KP8*/ {0x48,0x68},
	/*5C KP9*/ {0x49,0x69}, /*5D Yen*/ {0x7D,0xDC}, /*5E _*/ {0x73,0xE2}, /*5F KP,*/ {0xB3,0x6C},
	/*60 F5*/ {0x3F,0x74}, /*61 F6*/ {0x40,0x75}, /*62 F7*/ {0x41,0x76}, /*63 F3*/ {0x3D,0x72},
	/*64 F8*/ {0x42,0x77}, /*65 F9*/ {0x43,0x78}, /*66 Eisu*/ {0x7B,0x1D}, /*67 F11*/ {0x57,0x7A},
	/*68 Kana*/ {0x70,0x15}, /*69 F13*/ {0x64,0x7C}, /*6A F16*/ {0x67,0x7F}, /*6B F14*/ {0x65,0x7D},
	/*6C*/ {0,0}, /*6D F10*/ {0x44,0x79}, /*6E Menu*/ {0xDD,0x5D}, /*6F F12*/ {0x58,0x7B},
	/*70*/ {0,0}, /*71 F15*/ {0x66,0x7E}, /*72 Help/Ins*/ {0xD2,0x2D}, /*73 Home*/ {0xC7,0x24},
	/*74 PgUp*/ {0xC9,0x21}, /*75 Del*/ {0xD3,0x2E}, /*76 F4*/ {0x3E,0x73}, /*77 End*/ {0xCF,0x23},
	/*78 F2*/ {0x3C,0x71}, /*79 PgDn*/ {0xD1,0x22}, /*7A F1*/ {0x3B,0x70}, /*7B Left*/ {0xCB,0x25},
	/*7C Right*/ {0xCD,0x27}, /*7D Down*/ {0xD0,0x28}, /*7E Up*/ {0xC8,0x26}, /*7F*/ {0,0},
};
static const KeyInfo s_none = {0, 0};

const KeyInfo &KeyFromMac(unsigned short keyCode) { return keyCode < 128 ? s_macKeys[keyCode] : s_none; }

unsigned DikToVk(unsigned dik)
{
	for (const KeyInfo &k : s_macKeys) if (k.dik && k.dik == dik) return k.vk;
	return 0;
}
unsigned VkToDik(unsigned vk)
{
	switch (vk)	// generic modifiers map to the left key
	{
	case VK_SHIFT: vk = VK_LSHIFT; break;
	case VK_CONTROL: vk = VK_LCONTROL; break;
	case VK_MENU: vk = VK_LMENU; break;
	}
	for (const KeyInfo &k : s_macKeys) if (k.vk && k.vk == vk) return k.dik;
	return 0;
}

// ---------------------------------------------------------------- state
static std::atomic<uint8_t> s_vk[256];
static std::atomic<uint8_t> s_dik[256];
static std::atomic<bool> s_caps{false};

static const uint32_t kDikRing = 1024;
static std::mutex s_dikLock;
static DikEvent s_dikEvents[kDikRing];
static uint32_t s_dikSeq = 0;		// sequence number of the next event

static void UpdateGeneric()
{
	s_vk[VK_SHIFT] = (s_vk[VK_LSHIFT] | s_vk[VK_RSHIFT]) ? 1 : 0;
	s_vk[VK_CONTROL] = (s_vk[VK_LCONTROL] | s_vk[VK_RCONTROL]) ? 1 : 0;
	s_vk[VK_MENU] = (s_vk[VK_LMENU] | s_vk[VK_RMENU]) ? 1 : 0;
}

void KeyEvent(const KeyInfo &k, bool down, uint32_t timeMs)
{
	if (!k.vk && !k.dik) return;
	if (k.vk) s_vk[k.vk] = down ? 1 : 0;
	UpdateGeneric();
	if (k.dik)
	{
		bool was = s_dik[k.dik] != 0;
		s_dik[k.dik] = down ? 0x80 : 0;
		if (was != down)
		{
			std::lock_guard<std::mutex> g(s_dikLock);
			DikEvent &e = s_dikEvents[s_dikSeq % kDikRing];
			e.ofs = k.dik; e.data = down ? 0x80 : 0; e.timeMs = timeMs; e.seq = s_dikSeq++;
		}
	}
}

bool VkDown(unsigned vk) { return vk < 256 && s_vk[vk] != 0; }
bool VkToggled(unsigned vk) { return vk == VK_CAPITAL ? s_caps.load() : false; }
void SetCapsLock(bool on) { s_caps = on; }

void ReleaseAllKeys(uint32_t timeMs)
{
	for (const KeyInfo &k : s_macKeys)
		if (k.dik && s_dik[k.dik]) KeyEvent(k, false, timeMs);
	for (auto &v : s_vk) v = 0;
}

void DikSnapshot(uint8_t out[256])
{
	for (int i = 0; i < 256; i++) out[i] = s_dik[i];
}

bool DikRead(uint32_t &readerSeq, DikEvent *out, uint32_t *count, bool peek)
{
	std::lock_guard<std::mutex> g(s_dikLock);
	bool overflow = false;
	if (s_dikSeq - readerSeq > kDikRing) { readerSeq = s_dikSeq - kDikRing; overflow = true; }
	uint32_t avail = s_dikSeq - readerSeq;
	uint32_t n = out ? (avail < *count ? avail : *count) : (avail < *count ? avail : *count);
	if (out) for (uint32_t i = 0; i < n; i++) out[i] = s_dikEvents[(readerSeq + i) % kDikRing];
	if (!peek) readerSeq += n;
	*count = n;
	return !overflow;
}

// ---------------------------------------------------------------- mouse
static std::mutex s_mouseLock;
static int s_mdx, s_mdy, s_mwheel;
static uint8_t s_mbuttons[8];

void MouseMotion(int dx, int dy, int wheel)
{
	std::lock_guard<std::mutex> g(s_mouseLock);
	s_mdx += dx; s_mdy += dy; s_mwheel += wheel;
}
void MouseButton(int index, bool down)
{
	if (index < 0 || index >= 8) return;
	std::lock_guard<std::mutex> g(s_mouseLock);
	s_mbuttons[index] = down ? 0x80 : 0;
}
void MouseTake(int *dx, int *dy, int *wheel, uint8_t buttons[8])
{
	std::lock_guard<std::mutex> g(s_mouseLock);
	*dx = s_mdx; *dy = s_mdy; *wheel = s_mwheel;
	s_mdx = s_mdy = s_mwheel = 0;
	memcpy(buttons, s_mbuttons, 8);
}

// ---------------------------------------------------------------- raw input
bool g_rawMouse = false, g_rawKeyboard = false;
static const uint32_t kRawRing = 4096;
static RAWINPUT s_raw[kRawRing];
static std::atomic<uint32_t> s_rawNext{0};

HRAWINPUT StoreRawInput(const RAWINPUT &ri)
{
	uint32_t i = s_rawNext.fetch_add(1);
	s_raw[i % kRawRing] = ri;
	return (HRAWINPUT)(uintptr_t)(i + 1);		// never 0
}
const RAWINPUT *FetchRawInput(HRAWINPUT h)
{
	uint32_t i = (uint32_t)(uintptr_t)h;
	if (!i) return nullptr;
	i -= 1;
	if (s_rawNext.load() - i > kRawRing) return nullptr;	// overwritten
	return &s_raw[i % kRawRing];
}

} // namespace compat

// ---------------------------------------------------------------- pinch to zoom the pause map
// 2026-10-29 (the user's list: "pinch to zoom in maps"): two fingers on iOS (user32_uikit.mm, in the menus, where the
// game's view has the touches) and a trackpad's pinch on the Mac (user32_cocoa.mm) add the log of their scale here;
// the pause map (game batch 101, CMapMenu) takes it every frame it shows. A pinch it didn't take within half a second
// (another screen of the menu) is dropped, so it can't jump the map when the map opens later.
#include <math.h>
#include <time.h>

static std::mutex s_zoomLock;
static float s_zoomLog;
static double s_zoomTime;

static double ZoomNow()
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}
extern "C" __attribute__((visibility("default"))) void compat_MapZoomAdd(float logScale)
{
	if (!isfinite(logScale)) return;
	std::lock_guard<std::mutex> g(s_zoomLock);
	s_zoomLog += logScale;
	s_zoomTime = ZoomNow();
}
// The scale since the last call (1: no pinch)
extern "C" __attribute__((visibility("default"))) float compat_MapZoomTake(void)
{
	std::lock_guard<std::mutex> g(s_zoomLock);
	const float z = ZoomNow() - s_zoomTime < 0.5 ? expf(s_zoomLog) : 1.0f;
	s_zoomLog = 0;
	return z;
}

// ---------------------------------------------------------------- crouch and prone (game batch 135, macport_stance.cpp)
// 2026-11-05 (the user's list): the touch screen's Crouch and Prone buttons (touchpad.mm) leave their presses here; the
// game takes them every frame it runs (1 Crouch, 2 Prone) and says what the player is now (0 standing, 1 crouched,
// 2 prone or on the way), which lights the buttons' rims.
static std::atomic<int> s_stanceTaps{0};
static std::atomic<int> s_stance{0};
extern "C" __attribute__((visibility("default"))) void compat_StanceTap(int which) { s_stanceTaps.fetch_or(which); }
extern "C" __attribute__((visibility("default"))) int compat_StanceTake(void) { return s_stanceTaps.exchange(0); }
extern "C" __attribute__((visibility("default"))) void compat_SetStance(int stance) { s_stance.store(stance); }
extern "C" __attribute__((visibility("default"))) int compat_Stance(void) { return s_stance.load(); }
