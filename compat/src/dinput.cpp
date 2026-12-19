// DirectInput 8: system keyboard and mouse devices backed by the shared input state (input_state.h).
// No DirectInput game controllers are enumerated; gamepads come through XInput (GameController).
#include "kobject.h"
#include "input_state.h"

#include <dinput.h>
#include <string.h>
#include <atomic>

using namespace compat;

extern "C" {
const DIDATAFORMAT c_dfDIKeyboard = { sizeof(DIDATAFORMAT), sizeof(DIOBJECTDATAFORMAT), DIDF_RELAXIS, 256, 0, NULL };
const DIDATAFORMAT c_dfDIMouse = { sizeof(DIDATAFORMAT), sizeof(DIOBJECTDATAFORMAT), DIDF_RELAXIS, sizeof(DIMOUSESTATE), 0, NULL };
const DIDATAFORMAT c_dfDIMouse2 = { sizeof(DIDATAFORMAT), sizeof(DIOBJECTDATAFORMAT), DIDF_RELAXIS, sizeof(DIMOUSESTATE2), 0, NULL };
const DIDATAFORMAT c_dfDIJoystick = { sizeof(DIDATAFORMAT), sizeof(DIOBJECTDATAFORMAT), DIDF_ABSAXIS, sizeof(DIJOYSTATE), 0, NULL };
const DIDATAFORMAT c_dfDIJoystick2 = { sizeof(DIDATAFORMAT), sizeof(DIOBJECTDATAFORMAT), DIDF_ABSAXIS, sizeof(DIJOYSTATE2), 0, NULL };
}

namespace {

template <class T> static bool Is(REFGUID a, const GUID &b) { return !memcmp(&a, &b, sizeof(GUID)); }

class Device final : public IDirectInputDevice8W
{
public:
	enum Kind { Keyboard, Mouse };
	explicit Device(Kind k) : m_kind(k) {}

	// IUnknown
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void **out) override { AddRef(); *out = this; return S_OK; }
	ULONG STDMETHODCALLTYPE AddRef() override { return ++m_refs; }
	ULONG STDMETHODCALLTYPE Release() override { ULONG r = --m_refs; if (!r) delete this; return r; }

	// IDirectInputDeviceW
	HRESULT STDMETHODCALLTYPE GetCapabilities(LPDIDEVCAPS caps) override
	{
		DWORD size = caps->dwSize;
		memset(caps, 0, size);
		caps->dwSize = size;
		caps->dwFlags = DIDC_ATTACHED;
		if (m_kind == Keyboard) { caps->dwDevType = DI8DEVTYPE_KEYBOARD | (4 << 8); caps->dwButtons = 128; }
		else { caps->dwDevType = DI8DEVTYPE_MOUSE | (1 << 8); caps->dwAxes = 3; caps->dwButtons = 5; }
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE EnumObjects(LPDIENUMDEVICEOBJECTSCALLBACKW, LPVOID, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE GetProperty(REFGUID prop, LPDIPROPHEADER ph) override
	{
		if (&prop == &DIPROP_BUFFERSIZE) { ((LPDIPROPDWORD)ph)->dwData = m_bufferSize; return DI_OK; }
		return DIERR_UNSUPPORTED;
	}
	HRESULT STDMETHODCALLTYPE SetProperty(REFGUID prop, LPCDIPROPHEADER ph) override
	{
		if (&prop == &DIPROP_BUFFERSIZE) m_bufferSize = ((const DIPROPDWORD *)ph)->dwData;
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE Acquire() override
	{
		if (m_acquired) return S_FALSE;
		m_acquired = true;
		if (m_kind == Keyboard) { uint32_t n = 0; m_readSeq = 0; DikRead(m_readSeq, nullptr, &n, true); SkipToNewest(); }
		else { int dx, dy, dz; uint8_t b[8]; MouseTake(&dx, &dy, &dz, b); memcpy(m_lastButtons, b, 8); }
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE Unacquire() override { if (!m_acquired) return DI_NOEFFECT; m_acquired = false; return DI_OK; }
	HRESULT STDMETHODCALLTYPE GetDeviceState(DWORD size, LPVOID data) override
	{
		if (!m_acquired) return DIERR_NOTACQUIRED;
		if (m_kind == Keyboard)
		{
			uint8_t keys[256];
			DikSnapshot(keys);
			memcpy(data, keys, size < 256 ? size : 256);
			return DI_OK;
		}
		int dx, dy, dz; uint8_t b[8];
		MouseTake(&dx, &dy, &dz, b);
		DIMOUSESTATE2 st;
		memset(&st, 0, sizeof(st));
		st.lX = dx; st.lY = dy; st.lZ = dz;
		memcpy(st.rgbButtons, b, 8);
		memcpy(m_lastButtons, b, 8);
		memcpy(data, &st, size < sizeof(st) ? size : sizeof(st));
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE GetDeviceData(DWORD objSize, LPDIDEVICEOBJECTDATA rgdod, LPDWORD inOut, DWORD flags) override
	{
		if (!m_acquired) return DIERR_NOTACQUIRED;
		DWORD want = *inOut;
		if (m_kind == Keyboard)
		{
			DikEvent ev[256];
			uint32_t n = want < 256 ? want : 256;
			bool ok = DikRead(m_readSeq, rgdod ? ev : nullptr, &n, (flags & DIGDD_PEEK) != 0);
			if (rgdod)
				for (uint32_t i = 0; i < n; i++)
				{
					DIDEVICEOBJECTDATA *d = (DIDEVICEOBJECTDATA *)((char *)rgdod + i * objSize);
					memset(d, 0, objSize);
					d->dwOfs = ev[i].ofs; d->dwData = ev[i].data; d->dwTimeStamp = ev[i].timeMs; d->dwSequence = ev[i].seq;
				}
			*inOut = n;
			return ok ? DI_OK : DI_BUFFEROVERFLOW;
		}
		// mouse: synthesize axis and button events from the accumulated state
		int dx, dy, dz; uint8_t b[8];
		MouseTake(&dx, &dy, &dz, b);
		DWORD n = 0;
		auto put = [&](DWORD ofs, DWORD data)
		{
			if (n >= want) return;
			if (rgdod)
			{
				DIDEVICEOBJECTDATA *d = (DIDEVICEOBJECTDATA *)((char *)rgdod + n * objSize);
				memset(d, 0, objSize);
				d->dwOfs = ofs; d->dwData = data; d->dwTimeStamp = (DWORD)NowMs(); d->dwSequence = ++m_mouseSeq;
			}
			n++;
		};
		if (dx) put(DIMOFS_X, (DWORD)dx);
		if (dy) put(DIMOFS_Y, (DWORD)dy);
		if (dz) put(DIMOFS_Z, (DWORD)dz);
		for (int i = 0; i < 8; i++) if (b[i] != m_lastButtons[i]) put(DIMOFS_BUTTON0 + (DWORD)i, b[i]);
		memcpy(m_lastButtons, b, 8);
		*inOut = n;
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE SetDataFormat(LPCDIDATAFORMAT) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE SetEventNotification(HANDLE) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE SetCooperativeLevel(HWND, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE GetObjectInfo(LPDIDEVICEOBJECTINSTANCEW, DWORD, DWORD) override { return DIERR_OBJECTNOTFOUND; }
	HRESULT STDMETHODCALLTYPE GetDeviceInfo(LPDIDEVICEINSTANCEW info) override
	{
		DWORD size = info->dwSize;
		memset(info, 0, size);
		info->dwSize = size;
		info->guidInstance = info->guidProduct = m_kind == Keyboard ? GUID_SysKeyboard : GUID_SysMouse;
		info->dwDevType = m_kind == Keyboard ? DI8DEVTYPE_KEYBOARD : DI8DEVTYPE_MOUSE;
		const char *name = m_kind == Keyboard ? "Keyboard" : "Mouse";
		for (int i = 0; name[i]; i++) info->tszInstanceName[i] = info->tszProductName[i] = (WCHAR)name[i];
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE RunControlPanel(HWND, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE, DWORD, REFGUID) override { return DI_OK; }
	// 2W
	HRESULT STDMETHODCALLTYPE CreateEffect(REFGUID, LPCDIEFFECT, LPDIRECTINPUTEFFECT *out, IUnknown *) override { *out = nullptr; return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE EnumEffects(LPDIENUMEFFECTSCALLBACKW, LPVOID, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE GetEffectInfo(LPDIEFFECTINFOW, REFGUID) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE GetForceFeedbackState(LPDWORD) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE SendForceFeedbackCommand(DWORD) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE EnumCreatedEffectObjects(LPDIENUMCREATEDEFFECTOBJECTSCALLBACK, LPVOID, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE Escape(LPDIEFFESCAPE) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE Poll() override { return m_acquired ? DI_NOEFFECT : DIERR_NOTACQUIRED; }
	HRESULT STDMETHODCALLTYPE SendDeviceData(DWORD, LPCDIDEVICEOBJECTDATA, LPDWORD, DWORD) override { return DIERR_UNSUPPORTED; }
	// 7W
	HRESULT STDMETHODCALLTYPE EnumEffectsInFile(LPCWSTR, LPVOID, LPVOID, DWORD) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE WriteEffectToFile(LPCWSTR, DWORD, LPVOID, DWORD) override { return DIERR_UNSUPPORTED; }
	// 8W
	HRESULT STDMETHODCALLTYPE BuildActionMap(LPVOID, LPCWSTR, DWORD) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE SetActionMap(LPVOID, LPCWSTR, DWORD) override { return DIERR_UNSUPPORTED; }
	HRESULT STDMETHODCALLTYPE GetImageInfo(LPVOID) override { return DIERR_UNSUPPORTED; }

private:
	void SkipToNewest()
	{
		// start reading at the newest event: earlier key presses aren't this device's to report
		DikEvent tmp[1024];
		for (;;) { uint32_t n = 1024; DikRead(m_readSeq, tmp, &n, false); if (n < 1024) break; }
	}
	std::atomic<ULONG> m_refs{1};
	Kind m_kind;
	bool m_acquired = false;
	DWORD m_bufferSize = 0;
	uint32_t m_readSeq = 0;
	uint32_t m_mouseSeq = 0;
	uint8_t m_lastButtons[8] = {};
};

class DirectInput final : public IDirectInput8W
{
public:
	HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void **out) override { AddRef(); *out = this; return S_OK; }
	ULONG STDMETHODCALLTYPE AddRef() override { return ++m_refs; }
	ULONG STDMETHODCALLTYPE Release() override { ULONG r = --m_refs; if (!r) delete this; return r; }

	HRESULT STDMETHODCALLTYPE CreateDevice(REFGUID guid, LPDIRECTINPUTDEVICE8W *out, IUnknown *) override
	{
		if (!memcmp(&guid, &GUID_SysKeyboard, sizeof(GUID))) { *out = new Device(Device::Keyboard); return DI_OK; }
		if (!memcmp(&guid, &GUID_SysMouse, sizeof(GUID))) { *out = new Device(Device::Mouse); return DI_OK; }
		*out = nullptr;
		return DIERR_DEVICENOTREG;
	}
	HRESULT STDMETHODCALLTYPE EnumDevices(DWORD devType, LPDIENUMDEVICESCALLBACKW cb, LPVOID ref, DWORD) override
	{
		if (devType != DI8DEVCLASS_ALL && devType != DI8DEVCLASS_KEYBOARD && devType != DI8DEVCLASS_POINTER) return DI_OK;
		for (int k = 0; k < 2; k++)
		{
			bool kb = k == 0;
			if ((devType == DI8DEVCLASS_KEYBOARD && !kb) || (devType == DI8DEVCLASS_POINTER && kb)) continue;
			DIDEVICEINSTANCEW di;
			memset(&di, 0, sizeof(di));
			di.dwSize = sizeof(di);
			Device d(kb ? Device::Keyboard : Device::Mouse);
			d.GetDeviceInfo(&di);
			if (cb(&di, ref) == DIENUM_STOP) break;
		}
		return DI_OK;
	}
	HRESULT STDMETHODCALLTYPE GetDeviceStatus(REFGUID guid) override
	{
		return (!memcmp(&guid, &GUID_SysKeyboard, sizeof(GUID)) || !memcmp(&guid, &GUID_SysMouse, sizeof(GUID))) ? DI_OK : DI_NOTATTACHED;
	}
	HRESULT STDMETHODCALLTYPE RunControlPanel(HWND, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE FindDevice(REFGUID, LPCWSTR, GUID *) override { return DIERR_DEVICENOTREG; }
	HRESULT STDMETHODCALLTYPE EnumDevicesBySemantics(LPCWSTR, LPVOID, LPVOID, LPVOID, DWORD) override { return DI_OK; }
	HRESULT STDMETHODCALLTYPE ConfigureDevices(LPVOID, LPVOID, DWORD, LPVOID) override { return DIERR_UNSUPPORTED; }

private:
	std::atomic<ULONG> m_refs{1};
};

} // namespace

extern "C" {

HRESULT WINAPI DirectInput8Create(HINSTANCE, DWORD, REFIID, LPVOID *out, IUnknown *)
{
	*out = static_cast<IDirectInput8W *>(new DirectInput());
	return DI_OK;
}
HRESULT WINAPI DirectInputCreateW(HINSTANCE, DWORD, LPDIRECTINPUTW *out, IUnknown *)
{
	*out = (LPDIRECTINPUTW) static_cast<IDirectInput8W *>(new DirectInput());	// same first slots (see dinput.h)
	return DI_OK;
}

} // extern "C"
