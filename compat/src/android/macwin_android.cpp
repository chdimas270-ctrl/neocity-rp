// The window, event and pad backend behind macwin.h / macpad.h on Android, and the process's entry point.
//
// NativeActivity calls in on the Java main thread. The port's "main thread" (the one iOS gives to UIKit) is a thread of its own
// here: it loads libgta5.so, runs the game's main(), and through macwin_run_app pumps input and ticks the Win32 queue, like the
// display link on iOS. "Game pixels" are the surface shrunk to MACPORT_ANDROID_SCREEN_H lines (720 by default): the game's screen is
// that size, the window's buffers too, and the display hardware scales them to the panel.
#include "touch_core.h"

#include "../macpad.h"
#include "../macwin.h"
#include "../touchpad.h"

#include <android/input.h>
#include <android/keycodes.h>
#include <android/log.h>
#include <android/looper.h>
#include <android/native_activity.h>
#include <android/native_window.h>
#include <android/window.h>
#include <jni.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <vector>

extern "C" {
void compat_AndroidStartup(void);
void macport_audio_pause_for_background(int paused);
extern int g_macportArgc;
extern char **g_macportArgv;
extern char g_macportLibDir[512];
}

struct macwin_window { void *userdata; unsigned style; };

static ANativeActivity *s_activity;
static std::mutex s_lock;								// the fields the activity's callbacks and the main thread share
static std::condition_variable s_windowReady;
static ANativeWindow *s_window, *s_retired;				// the surface; the last one, kept alive for a swap chain still using it
static AInputQueue *s_queue;
static AInputQueue *s_attached;							// main thread only
static std::atomic<bool> s_suspended{false}, s_focused{true};
static std::atomic<long long> s_foregroundAt{0};		// CLOCK_MONOTONIC ms when the app last came to the front
static long long NowMs()
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
// The hang detector and the performance log ask: nothing can be concluded from a frame loop Android has stopped.
extern "C" __attribute__((visibility("default"))) int macport_android_in_background(void) { return s_suspended.load() || !s_focused.load(); }
extern "C" __attribute__((visibility("default"))) double macport_android_foreground_seconds(void)
{
	return macport_android_in_background() ? 0.0 : (double)(NowMs() - s_foregroundAt.load()) / 1000.0;
}
extern "C" void macport_perf_start(int mainTid);
static pthread_t s_mainThread;
static ALooper *s_looper;
static macwin_window *s_main;
static std::vector<macwin_event> s_pending;				// main thread only
static int s_screenW = 1280, s_screenH = 720, s_surfaceW = 1280, s_surfaceH = 720;
static int s_touchX, s_touchY, s_touchPointer = -1;
static float s_lastX, s_lastY;

static macwin_event MakeEvent(int type, macwin_window *w)
{
	macwin_event e;
	memset(&e, 0, sizeof(e));
	e.type = type;
	e.window = w;
	e.userdata = w ? w->userdata : nullptr;
	e.timeMs = (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull);
	return e;
}

static void UpdateScreenSize(ANativeWindow *w)
{
	s_surfaceW = ANativeWindow_getWidth(w);
	s_surfaceH = ANativeWindow_getHeight(w);
	if (s_surfaceW < s_surfaceH) std::swap(s_surfaceW, s_surfaceH);		// the activity is landscape; before it has turned the surface may not be
	const char *env = getenv("MACPORT_ANDROID_SCREEN_H");
	const int lines = env && atoi(env) > 0 ? atoi(env) : 720;
	s_screenH = lines < s_surfaceH ? lines : s_surfaceH;
	s_screenW = (int)lround((double)s_surfaceW * s_screenH / s_surfaceH) & ~1;
	ANativeWindow_setBuffersGeometry(w, s_screenW, s_screenH, 0);
	fprintf(stderr, "[macport] surface %dx%d, game screen %dx%d\n", s_surfaceW, s_surfaceH, s_screenW, s_screenH);
	// for the launcher's Resolution list, which is the game's (ModesFor): the window is smaller than the display around a camera cutout
	char path[640];
	snprintf(path, sizeof(path), "%s/surface.txt", getenv("HOME") ? getenv("HOME") : ".");
	if (FILE *f = fopen(path, "w"))
	{
		fprintf(f, "%d %d\n", s_surfaceW, s_surfaceH);
		fclose(f);
	}
}

// ---------------------------------------------------------------- input (main thread)
static macpad_state s_pad;
static std::mutex s_padLock;

static void PadButton(uint16_t bit, bool down)
{
	std::lock_guard<std::mutex> hold(s_padLock);
	if (down) s_pad.buttons |= bit; else s_pad.buttons &= (uint16_t)~bit;
}

static int16_t AxisToStick(float v) { return (int16_t)lround(fmaxf(-1.f, fminf(1.f, v)) * 32767.f); }

static void PadConnected()
{
	bool first = false;
	{
		std::lock_guard<std::mutex> hold(s_padLock);
		first = !s_pad.connected;
		s_pad.connected = true;
	}
	touchcore::controller_used();		// the touch controls hide until a finger comes back
	if (first) compat_post_device_change();
}

static bool HandlePadKey(int32_t code, bool down)
{
	uint16_t bit = 0;
	switch (code)
	{
	case AKEYCODE_BUTTON_A: bit = MACPAD_A; break;
	case AKEYCODE_BUTTON_B: bit = MACPAD_B; break;
	case AKEYCODE_BUTTON_X: bit = MACPAD_X; break;
	case AKEYCODE_BUTTON_Y: bit = MACPAD_Y; break;
	case AKEYCODE_BUTTON_L1: bit = MACPAD_LEFT_SHOULDER; break;
	case AKEYCODE_BUTTON_R1: bit = MACPAD_RIGHT_SHOULDER; break;
	case AKEYCODE_BUTTON_THUMBL: bit = MACPAD_LEFT_THUMB; break;
	case AKEYCODE_BUTTON_THUMBR: bit = MACPAD_RIGHT_THUMB; break;
	case AKEYCODE_BUTTON_START: bit = MACPAD_START; break;
	case AKEYCODE_BUTTON_SELECT: bit = MACPAD_BACK; break;
	case AKEYCODE_DPAD_UP: bit = MACPAD_DPAD_UP; break;
	case AKEYCODE_DPAD_DOWN: bit = MACPAD_DPAD_DOWN; break;
	case AKEYCODE_DPAD_LEFT: bit = MACPAD_DPAD_LEFT; break;
	case AKEYCODE_DPAD_RIGHT: bit = MACPAD_DPAD_RIGHT; break;
	default: return false;
	}
	PadConnected();
	PadButton(bit, down);
	return true;
}

static void HandlePadMotion(const AInputEvent *e)
{
	// a resting stick's noise isn't the player picking the controller up
	const bool moved = fabsf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_X, 0)) > 0.3f || fabsf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_Y, 0)) > 0.3f
	                || fabsf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_Z, 0)) > 0.3f || fabsf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_RZ, 0)) > 0.3f
	                || AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_LTRIGGER, 0) > 0.3f || AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_RTRIGGER, 0) > 0.3f;
	if (moved) PadConnected();
	std::lock_guard<std::mutex> hold(s_padLock);
	s_pad.lx = AxisToStick(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_X, 0));
	s_pad.ly = (int16_t)-AxisToStick(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_Y, 0));
	s_pad.rx = AxisToStick(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_Z, 0));
	s_pad.ry = (int16_t)-AxisToStick(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_RZ, 0));
	const float lt = fmaxf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_LTRIGGER, 0), AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_BRAKE, 0));
	const float rt = fmaxf(AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_RTRIGGER, 0), AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_GAS, 0));
	s_pad.lt = (uint8_t)lround(fminf(1.f, lt) * 255.f);
	s_pad.rt = (uint8_t)lround(fminf(1.f, rt) * 255.f);
	const float hx = AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_HAT_X, 0), hy = AMotionEvent_getAxisValue(e, AMOTION_EVENT_AXIS_HAT_Y, 0);
	uint16_t b = s_pad.buttons & (uint16_t)~(MACPAD_DPAD_UP | MACPAD_DPAD_DOWN | MACPAD_DPAD_LEFT | MACPAD_DPAD_RIGHT);
	if (hx < -0.5f) b |= MACPAD_DPAD_LEFT;
	if (hx > 0.5f) b |= MACPAD_DPAD_RIGHT;
	if (hy < -0.5f) b |= MACPAD_DPAD_UP;
	if (hy > 0.5f) b |= MACPAD_DPAD_DOWN;
	s_pad.buttons = b;
}

// A finger is the mouse (absolute): the menus work by touch. On-screen game controls are a later step (ANDROID.md).
static void HandleTouch(const AInputEvent *e)
{
	const int32_t action = AMotionEvent_getAction(e) & AMOTION_EVENT_ACTION_MASK;
	const int32_t index = (AMotionEvent_getAction(e) & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;
	auto toGame = [&](size_t i, float &x, float &y) {
		x = AMotionEvent_getX(e, i) * (float)s_screenW / (float)s_surfaceW;
		y = AMotionEvent_getY(e, i) * (float)s_screenH / (float)s_surfaceH;
	};
	auto push = [&](int type, float x, float y, float dx, float dy) {
		macwin_event m = MakeEvent(type, s_main);
		m.x = s_touchX = (int)lroundf(x);
		m.y = s_touchY = (int)lroundf(y);
		m.dx = dx;
		m.dy = dy;
		m.button = 0;
		m.absolute = true;
		s_pending.push_back(m);
	};
	float x, y;
	switch (action)
	{
	case AMOTION_EVENT_ACTION_DOWN:
		s_touchPointer = AMotionEvent_getPointerId(e, 0);
		toGame(0, x, y);
		s_lastX = x; s_lastY = y;
		push(MW_MOUSEMOVE, x, y, 0, 0);
		push(MW_MOUSEDOWN, x, y, 0, 0);
		break;
	case AMOTION_EVENT_ACTION_MOVE:
		for (size_t i = 0; i < AMotionEvent_getPointerCount(e); i++)
			if (AMotionEvent_getPointerId(e, i) == s_touchPointer)
			{
				toGame(i, x, y);
				push(MW_MOUSEMOVE, x, y, x - s_lastX, y - s_lastY);
				s_lastX = x; s_lastY = y;
			}
		break;
	case AMOTION_EVENT_ACTION_POINTER_UP:
		if (AMotionEvent_getPointerId(e, (size_t)index) != s_touchPointer) break;
		[[fallthrough]];
	case AMOTION_EVENT_ACTION_UP:
	case AMOTION_EVENT_ACTION_CANCEL:
		if (s_touchPointer >= 0)
		{
			push(MW_MOUSEUP, s_lastX, s_lastY, 0, 0);
			s_touchPointer = -1;
		}
		break;
	}
}

// Android key -> macOS virtual key code (what macwin_event carries; user32_window.cpp turns it into a VK_ code)
static int MacKey(int32_t code)
{
	static const unsigned char kLetters[26] = { 0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6 };	// A..Z
	static const unsigned char kDigits[10] = { 29,18,19,20,21,23,22,26,28,25 };		// 0..9
	if (code >= AKEYCODE_A && code <= AKEYCODE_Z) return kLetters[code - AKEYCODE_A];
	if (code >= AKEYCODE_0 && code <= AKEYCODE_9) return kDigits[code - AKEYCODE_0];
	switch (code)
	{
	case AKEYCODE_BACK: case AKEYCODE_ESCAPE: return 53;
	case AKEYCODE_ENTER: return 36;
	case AKEYCODE_SPACE: return 49;
	case AKEYCODE_TAB: return 48;
	case AKEYCODE_DEL: return 51;
	case AKEYCODE_SHIFT_LEFT: return 56;
	case AKEYCODE_SHIFT_RIGHT: return 60;
	case AKEYCODE_CTRL_LEFT: return 59;
	case AKEYCODE_CTRL_RIGHT: return 62;
	case AKEYCODE_ALT_LEFT: return 58;
	case AKEYCODE_ALT_RIGHT: return 61;
	default: return -1;
	}
}

static int32_t HandleEvent(const AInputEvent *e)
{
	const int32_t source = AInputEvent_getSource(e);
	if (AInputEvent_getType(e) == AINPUT_EVENT_TYPE_KEY)
	{
		const int32_t code = AKeyEvent_getKeyCode(e), action = AKeyEvent_getAction(e);
		if (action == AKEY_EVENT_ACTION_MULTIPLE) return 0;
		const bool down = action == AKEY_EVENT_ACTION_DOWN;
		if ((source & (AINPUT_SOURCE_GAMEPAD | AINPUT_SOURCE_DPAD)) && HandlePadKey(code, down)) return 1;
		const int key = MacKey(code);
		if (key < 0) return 0;			// volume and the like stay the system's
		macwin_event m = MakeEvent(down ? MW_KEYDOWN : MW_KEYUP, s_main);
		m.keyCode = (unsigned short)key;
		m.isRepeat = AKeyEvent_getRepeatCount(e) > 0;
		s_pending.push_back(m);
		return 1;
	}
	if (AInputEvent_getType(e) == AINPUT_EVENT_TYPE_MOTION)
	{
		if ((source & AINPUT_SOURCE_CLASS_JOYSTICK) && (source & AINPUT_SOURCE_JOYSTICK) == AINPUT_SOURCE_JOYSTICK) { HandlePadMotion(e); return 1; }
		if (source & AINPUT_SOURCE_TOUCHSCREEN) { HandleTouch(e); return 1; }
	}
	return 0;
}

static void DrainInput()
{
	AInputQueue *queue;
	{
		std::lock_guard<std::mutex> hold(s_lock);
		queue = s_queue;
		if (queue != s_attached)
		{
			if (s_attached) AInputQueue_detachLooper(s_attached);
			if (queue && s_looper) AInputQueue_attachLooper(queue, s_looper, 1, nullptr, nullptr);
			s_attached = queue;
		}
	}
	if (!queue) return;
	AInputEvent *e = nullptr;
	while (AInputQueue_getEvent(queue, &e) >= 0)
	{
		if (AInputQueue_preDispatchEvent(queue, e)) continue;
		AInputQueue_finishEvent(queue, e, HandleEvent(e));
	}
}

// The overlay's fingers on the game itself (the menus): from the UI thread, picked up by macwin_poll
static std::mutex s_overlayMouseLock;
static std::vector<macwin_event> s_overlayMouse;
extern "C" void macwin_android_post_mouse(int type, float nx, float ny, float dx, float dy)
{
	macwin_event m = MakeEvent(type, s_main);
	m.x = s_touchX = (int)lroundf(nx * (float)s_screenW);
	m.y = s_touchY = (int)lroundf(ny * (float)s_screenH);
	m.dx = dx * (float)s_screenW;
	m.dy = dy * (float)s_screenH;
	m.button = 0;
	m.absolute = true;
	std::lock_guard<std::mutex> hold(s_overlayMouseLock);
	s_overlayMouse.push_back(m);
}

static void PushAppEvent(int type)
{
	s_pending.push_back(MakeEvent(type, s_main));
}

// ---------------------------------------------------------------- macwin.h
extern "C" {

void macwin_init(void) {}
bool macwin_is_main_thread(void) { return pthread_equal(pthread_self(), s_mainThread); }
double macwin_pixel_scale(void) { return 1.0; }

int macwin_poll(macwin_event *out, int max, double timeout)
{
	if (!macwin_is_main_thread()) return 0;
	(void)timeout;			// the tick in macwin_run_app sets the pace
	DrainInput();
	{
		std::lock_guard<std::mutex> hold(s_overlayMouseLock);
		for (macwin_event &m : s_overlayMouse)
		{
			m.window = s_main;
			m.userdata = s_main ? s_main->userdata : nullptr;
			s_pending.push_back(m);
		}
		s_overlayMouse.clear();
	}
	static bool s_wasFocused = true;
	const bool focused = s_focused.load();
	if (focused != s_wasFocused) { s_wasFocused = focused; PushAppEvent(focused ? MW_ACTIVATE : MW_DEACTIVATE); }
	int n = (int)s_pending.size() < max ? (int)s_pending.size() : max;
	for (int i = 0; i < n; i++) out[i] = s_pending[(size_t)i];
	s_pending.erase(s_pending.begin(), s_pending.begin() + n);
	return n;
}
void macwin_wake(void) {}
void macwin_quit_requested_reset(void) {}
bool macwin_app_suspended(void) { return s_suspended.load(); }

void macwin_run_app(void (*onLaunched)(void), void (*onTick)(void))
{
	s_looper = ALooper_prepare(ALOOPER_PREPARE_ALLOW_NON_CALLBACKS);
	{
		std::unique_lock<std::mutex> hold(s_lock);
		s_windowReady.wait(hold, [] { return s_window != nullptr; });
	}
	fprintf(stderr, "[macport] the window is there, starting the game thread\n");
	onLaunched();
	for (;;)
	{
		onTick();		// pumps the Win32 queue (macwin_poll)
		int events;
		void *data;
		ALooper_pollOnce(8, nullptr, &events, &data);
	}
}

void macwin_set_status(const char *utf8) { if (utf8 && *utf8) fprintf(stderr, "[macport] status: %s\n", utf8); }		// run.log, which the setup screen shows
void macwin_boot_logo(void) {}
// The FPS counter (-fpsCounter): to logcat, once a second (adb logcat -s GTA5-FPS); on-screen text is a later step
void macwin_set_overlay(const char *utf8)
{
	static uint64_t s_lastMs;
	const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull;
	if (!utf8 || !*utf8 || now - s_lastMs < 1000) return;
	s_lastMs = now;
	__android_log_write(ANDROID_LOG_INFO, "GTA5-FPS", utf8);
}
void macwin_touch_mouse(int, double, double, double, double) {}
int macwin_set_frame_rate_limit(int) { return 60; }
macwin_power macwin_power_sample(void) { macwin_power p; p.thermal = 0; p.temp_c = p.cpu_w = p.total_w = p.pcore_w = p.task_w = p.cores = NAN; return p; }
int macwin_thermal_cached(void) { return 0; }
const char *macwin_thermal_name(int) { return "nominal"; }
void macwin_power_text(char *buf, size_t size) { if (size) buf[0] = 0; }
void macwin_power_detail(char *buf, size_t size) { if (size) buf[0] = 0; }

macwin_window *macwin_create(int, int, int, int, unsigned style, const char *, void *userdata)
{
	macwin_window *w = (macwin_window *)calloc(1, sizeof(macwin_window));
	w->userdata = userdata;
	w->style = style;
	if (!s_main) s_main = w;
	return w;
}
void macwin_destroy(macwin_window *w)
{
	if (!w) return;
	if (s_main == w) s_main = nullptr;
	free(w);
}
void macwin_show(macwin_window *, int) {}
void macwin_set_title(macwin_window *, const char *) {}
void macwin_set_style(macwin_window *w, unsigned style) { if (w) w->style = style; }
void macwin_set_client_rect(macwin_window *, int, int, int, int) {}
void macwin_get_client_rect(macwin_window *, int *x, int *y, int *cw, int *ch)
{
	if (x) *x = 0;
	if (y) *y = 0;
	if (cw) *cw = s_screenW;
	if (ch) *ch = s_screenH;
}
int macwin_title_height(void) { return 0; }
void macwin_activate(macwin_window *) {}
bool macwin_is_key(macwin_window *w) { return w && w == s_main && s_focused.load(); }
bool macwin_is_minimized(macwin_window *) { return s_suspended.load(); }
void *macwin_metal_layer(macwin_window *) { return nullptr; }
void *macwin_view(macwin_window *) { return nullptr; }

void macwin_cursor_show(bool) {}
void macwin_cursor_lock(bool) {}
void macwin_cursor_warp(int x, int y) { s_touchX = x; s_touchY = y; }
void macwin_cursor_pos(int *x, int *y) { *x = s_touchX; *y = s_touchY; }

int macwin_screen_count(void) { return 1; }
bool macwin_screen_info(int index, int *x, int *y, int *w, int *h, int *wx, int *wy, int *ww, int *wh, int *hz, char *name, int nameSize)
{
	if (index != 0) return false;
	if (x) *x = 0;
	if (y) *y = 0;
	if (w) *w = s_screenW;
	if (h) *h = s_screenH;
	if (wx) *wx = 0;
	if (wy) *wy = 0;
	if (ww) *ww = s_screenW;
	if (wh) *wh = s_screenH;
	if (hz) *hz = 60;
	if (name && nameSize > 0) snprintf(name, (size_t)nameSize, "Android");
	return true;
}
bool macwin_screen_pixels(int *w, int *h)
{
	*w = s_surfaceW;
	*h = s_surfaceH;
	return true;
}

int macwin_message_box(const char *text, const char *caption, int, int)
{
	__android_log_print(ANDROID_LOG_ERROR, "GTA5", "%s: %s", caption ? caption : "message", text ? text : "");
	return 0;
}
bool macwin_choose_folder(const char *, const char *, char *, size_t) { return false; }
void macwin_clipboard_set(const char *) {}
char *macwin_clipboard_get(void) { return nullptr; }
void macwin_open_url(const char *utf8) { __android_log_print(ANDROID_LOG_INFO, "GTA5", "open url: %s", utf8 ? utf8 : ""); }

__attribute__((visibility("default"))) ANativeWindow *compat_GetANativeWindow(void *)
{
	std::lock_guard<std::mutex> hold(s_lock);
	return s_window;
}

// ---------------------------------------------------------------- macpad.h
void macpad_init(void) {}
bool macpad_get(int index, macpad_state *out)
{
	if (index != 0) { memset(out, 0, sizeof(*out)); return false; }
	if (!touchcore::controller_in_use() && touchpad_get(out)) return true;	// the touch controls are pad 0 unless a controller is being used
	std::lock_guard<std::mutex> hold(s_padLock);
	if (!s_pad.connected) { memset(out, 0, sizeof(*out)); return false; }
	*out = s_pad;
	return true;
}
void macpad_rumble(int, uint16_t, uint16_t) {}

} // extern "C"

// ---------------------------------------------------------------- the activity
static void OnWindowCreated(ANativeActivity *, ANativeWindow *window)
{
	ANativeWindow_acquire(window);
	std::lock_guard<std::mutex> hold(s_lock);
	if (s_retired) { ANativeWindow_release(s_retired); s_retired = nullptr; }
	s_window = window;
	UpdateScreenSize(window);
	if (s_suspended.load()) s_foregroundAt.store(NowMs());
	s_suspended.store(false);
	s_windowReady.notify_all();
}
static void OnWindowDestroyed(ANativeActivity *, ANativeWindow *window)
{
	{
		std::lock_guard<std::mutex> hold(s_lock);
		s_suspended.store(true);		// the game's frame loop stops at its next PeekMessage
		if (s_window == window) s_window = nullptr;
		s_retired = window;				// a reference, until the next surface: a swap chain mid-frame gets errors instead of a dangling window
	}
	usleep(100000);						// let the frame in flight reach PeekMessage
}
static void OnInputCreated(ANativeActivity *, AInputQueue *queue) { std::lock_guard<std::mutex> hold(s_lock); s_queue = queue; }
static void OnInputDestroyed(ANativeActivity *, AInputQueue *)
{
	{
		std::lock_guard<std::mutex> hold(s_lock);
		s_queue = nullptr;
	}
	usleep(30000);						// the main thread detaches it at its next tick
}
// Full screen with the navigation bar hidden; Android shows it again after other windows, so this runs on every return.
static void GoImmersive(ANativeActivity *a)
{
	JNIEnv *env = a->env;
	jclass activityClass = env->GetObjectClass(a->clazz);
	jobject window = env->CallObjectMethod(a->clazz, env->GetMethodID(activityClass, "getWindow", "()Landroid/view/Window;"));
	jobject decor = env->CallObjectMethod(window, env->GetMethodID(env->GetObjectClass(window), "getDecorView", "()Landroid/view/View;"));
	env->CallVoidMethod(decor, env->GetMethodID(env->GetObjectClass(decor), "setSystemUiVisibility", "(I)V"), 0x1706);	// immersive sticky, no bars
	if (env->ExceptionCheck()) env->ExceptionClear();
}
static void OnFocus(ANativeActivity *a, int focused)
{
	if (focused && !s_focused.load()) s_foregroundAt.store(NowMs());
	s_focused.store(focused != 0);
	if (focused) GoImmersive(a);
}
static void OnResume(ANativeActivity *) { macport_audio_pause_for_background(0); }
static void OnPause(ANativeActivity *) { macport_audio_pause_for_background(1); }
static void OnDestroy(ANativeActivity *) { fflush(NULL); _exit(0); }		// no way back into a game that has lost its activity

static void *ProcessMain(void *)
{
	s_mainThread = pthread_self();
	compat_AndroidStartup();
	macport_perf_start(gettid());
	fprintf(stderr, "[macport] data folder %s, HOME %s\n", getenv("GTA5_DATA_DIR") ? getenv("GTA5_DATA_DIR") : "(not set)", getenv("HOME") ? getenv("HOME") : "(not set)");
	fprintf(stderr, "[macport] loading libgta5.so\n");
	void *game = dlopen("libgta5.so", RTLD_NOW);
	if (!game)
	{
		__android_log_print(ANDROID_LOG_FATAL, "GTA5", "can't load libgta5.so: %s", dlerror());
		fprintf(stderr, "can't load libgta5.so: %s\n", dlerror());
		return nullptr;
	}
	auto mainFn = (int (*)(int, char **))dlsym(game, "macport_android_game_main");
	if (!mainFn)
	{
		__android_log_print(ANDROID_LOG_FATAL, "GTA5", "libgta5.so has no entry point");
		return nullptr;
	}
	fprintf(stderr, "[macport] libgta5.so loaded, starting the game\n");
	const int code = mainFn(g_macportArgc, g_macportArgv);
	fflush(NULL);
	_exit(code);
}

extern "C" __attribute__((visibility("default"))) void ANativeActivity_onCreate(ANativeActivity *activity, void *, size_t)
{
	s_activity = activity;
	activity->callbacks->onNativeWindowCreated = OnWindowCreated;
	activity->callbacks->onNativeWindowDestroyed = OnWindowDestroyed;
	activity->callbacks->onInputQueueCreated = OnInputCreated;
	activity->callbacks->onInputQueueDestroyed = OnInputDestroyed;
	activity->callbacks->onWindowFocusChanged = OnFocus;
	activity->callbacks->onResume = OnResume;
	activity->callbacks->onPause = OnPause;
	activity->callbacks->onDestroy = OnDestroy;
	ANativeActivity_setWindowFlags(activity, AWINDOW_FLAG_KEEP_SCREEN_ON | AWINDOW_FLAG_FULLSCREEN, 0);
	static bool s_started;
	if (s_started) return;
	s_started = true;
	// iOS's layout under the app's external files folder: Documents/GTAV is the game data, Documents/Logs the logs
	setenv("HOME", activity->externalDataPath, 1);
	setenv("TMPDIR", activity->internalDataPath, 1);
	Dl_info self;
	if (dladdr((void *)ANativeActivity_onCreate, &self) && self.dli_fname)
	{
		snprintf(g_macportLibDir, sizeof(g_macportLibDir), "%s", self.dli_fname);
		if (char *slash = strrchr(g_macportLibDir, '/')) *slash = 0;
	}
	// the game's D3D layer: no Vulkan-1.3 features, the DirectX 10 path the iPhone XR takes (ANDROID.md)
	char conf[640];
	snprintf(conf, sizeof(conf), "%s/dxvk.conf", activity->externalDataPath);
	if (access(conf, R_OK) != 0)
		if (FILE *f = fopen(conf, "w"))
		{
			fputs("d3d11.maxFeatureLevel = 10_0\ndxvk.enableStateCache = True\ndxvk.numCompilerThreads = 3\ndxgi.maxFrameLatency = 1\ndxgi.syncInterval = 1\n", f);
			fclose(f);
		}
	setenv("DXVK_CONFIG_FILE", conf, 0);
	setenv("DXVK_STATE_CACHE_PATH", activity->externalDataPath, 0);
	setenv("DXVK_LOG_PATH", "none", 0);
	setenv("DXVK_HUD", "fps", 0);	// the frame rate on screen while this is being brought up
	pthread_attr_t attr;
	pthread_attr_init(&attr);
	pthread_attr_setstacksize(&attr, 8u << 20);
	pthread_t t;
	pthread_create(&t, &attr, ProcessMain, nullptr);
	pthread_detach(t);
	pthread_attr_destroy(&attr);
}
