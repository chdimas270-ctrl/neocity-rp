// The JNI side of the touch controls: TouchOverlay.java forwards fingers here and draws what touch_core says.
#include "touch_core.h"

#include "../macpad.h"
#include "../macwin.h"

#include <jni.h>

extern "C" void macwin_android_post_mouse(int type, float nx, float ny, float dx, float dy);	// macwin_android.cpp

static float s_width = 760, s_height = 360;

static void PostMouse(int type, float x, float y, float dx, float dy)
{
	macwin_android_post_mouse(type, x / s_width, y / s_height, dx / s_width, dy / s_height);
}

extern "C" {

JNIEXPORT void JNICALL Java_com_macport_gtav_TouchOverlay_nativeAttach(JNIEnv *, jclass, jfloat width, jfloat height)
{
	s_width = width;
	s_height = height;
	touchcore::attach(PostMouse);
	touchcore::set_size(width, height);
	compat_post_device_change();		// pad 0 (the touch controls) is there now
}

JNIEXPORT void JNICALL Java_com_macport_gtav_TouchOverlay_nativeTouch(JNIEnv *, jclass, jint action, jint id, jfloat x, jfloat y)
{
	touchcore::touch(action, id, x, y);
}

JNIEXPORT jint JNICALL Java_com_macport_gtav_TouchOverlay_nativeTick(JNIEnv *, jclass)
{
	touchcore::tick();
	return touchcore::version();
}

// Bytes, not a string: the game's words are UTF-8, which JNI's NewStringUTF (modified UTF-8) doesn't always accept
JNIEXPORT jbyteArray JNICALL Java_com_macport_gtav_TouchOverlay_nativeDrawList(JNIEnv *env, jclass)
{
	const std::string list = touchcore::draw_list();
	jbyteArray out = env->NewByteArray((jsize)list.size());
	if (out) env->SetByteArrayRegion(out, 0, (jsize)list.size(), (const jbyte *)list.data());
	return out;
}

} // extern "C"
