// XInput on GameController.framework (macpad.mm).
#include "kobject.h"
#include "macpad.h"

#include <xinput.h>
#include <string.h>

#ifndef ERROR_DEVICE_NOT_CONNECTED
#define ERROR_DEVICE_NOT_CONNECTED 1167
#endif

static DWORD s_packet[XUSER_MAX_COUNT];
static macpad_state s_last[XUSER_MAX_COUNT];
static bool s_enabled = true;

extern "C" {

DWORD WINAPI XInputGetState(DWORD user, XINPUT_STATE *state)
{
	if (user >= XUSER_MAX_COUNT) return ERROR_BAD_ARGUMENTS;
	macpad_state p;
	if (!macpad_get((int)user, &p)) return ERROR_DEVICE_NOT_CONNECTED;
	if (!s_enabled) memset(&p, 0, sizeof(p)), p.connected = true;
	if (memcmp(&p, &s_last[user], sizeof(p))) { s_packet[user]++; s_last[user] = p; }
	state->dwPacketNumber = s_packet[user];
	state->Gamepad.wButtons = p.buttons;
	state->Gamepad.bLeftTrigger = p.lt;
	state->Gamepad.bRightTrigger = p.rt;
	state->Gamepad.sThumbLX = p.lx;
	state->Gamepad.sThumbLY = p.ly;
	state->Gamepad.sThumbRX = p.rx;
	state->Gamepad.sThumbRY = p.ry;
	return ERROR_SUCCESS;
}

DWORD WINAPI XInputSetState(DWORD user, XINPUT_VIBRATION *v)
{
	if (user >= XUSER_MAX_COUNT) return ERROR_BAD_ARGUMENTS;
	macpad_state p;
	if (!macpad_get((int)user, &p)) return ERROR_DEVICE_NOT_CONNECTED;
	macpad_rumble((int)user, v->wLeftMotorSpeed, v->wRightMotorSpeed);
	return ERROR_SUCCESS;
}

DWORD WINAPI XInputGetCapabilities(DWORD user, DWORD, XINPUT_CAPABILITIES *caps)
{
	if (user >= XUSER_MAX_COUNT) return ERROR_BAD_ARGUMENTS;
	macpad_state p;
	if (!macpad_get((int)user, &p)) return ERROR_DEVICE_NOT_CONNECTED;
	memset(caps, 0, sizeof(*caps));
	caps->Type = XINPUT_DEVTYPE_GAMEPAD;
	caps->SubType = XINPUT_DEVSUBTYPE_GAMEPAD;
	caps->Gamepad.wButtons = 0xF3FF;
	caps->Gamepad.bLeftTrigger = caps->Gamepad.bRightTrigger = 0xFF;
	caps->Gamepad.sThumbLX = caps->Gamepad.sThumbLY = caps->Gamepad.sThumbRX = caps->Gamepad.sThumbRY = (SHORT)0xFFC0;
	caps->Vibration.wLeftMotorSpeed = caps->Vibration.wRightMotorSpeed = 0xFFFF;
	return ERROR_SUCCESS;
}

DWORD WINAPI XInputGetKeystroke(DWORD, DWORD, PXINPUT_KEYSTROKE) { return ERROR_EMPTY; }

DWORD WINAPI XInputGetBatteryInformation(DWORD user, BYTE, XINPUT_BATTERY_INFORMATION *info)
{
	if (user >= XUSER_MAX_COUNT) return ERROR_BAD_ARGUMENTS;
	macpad_state p;
	if (!macpad_get((int)user, &p)) return ERROR_DEVICE_NOT_CONNECTED;
	info->BatteryType = BATTERY_TYPE_WIRED;
	info->BatteryLevel = BATTERY_LEVEL_FULL;
	return ERROR_SUCCESS;
}

void WINAPI XInputEnable(BOOL enable) { s_enabled = enable != FALSE; }

} // extern "C"
