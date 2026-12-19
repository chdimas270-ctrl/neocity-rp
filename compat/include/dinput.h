// DirectInput 8 subset for the native macOS build. compat/src implements IDirectInput8W with a
// system keyboard and mouse fed by Cocoa events (game controllers go through XInput instead).
#pragma once
#include <windows.h>

#ifndef DIRECTINPUT_VERSION
#define DIRECTINPUT_VERSION 0x0800
#endif

// ---------------------------------------------------------------- results
#define DI_OK                   S_OK
#define DI_NOTATTACHED          S_FALSE
#define DI_BUFFEROVERFLOW       S_FALSE
#define DI_PROPNOEFFECT         S_FALSE
#define DI_NOEFFECT             S_FALSE
#define DI_POLLEDDEVICE         ((HRESULT)0x00000002L)
#define DIERR_INPUTLOST         ((HRESULT)0x8007001EL)
#define DIERR_NOTACQUIRED       ((HRESULT)0x8007000CL)
#define DIERR_ACQUIRED          ((HRESULT)0x800700AAL)
#define DIERR_NOTINITIALIZED    ((HRESULT)0x80070015L)
#define DIERR_OTHERAPPHASPRIO   ((HRESULT)0x80070005L)
#define DIERR_INVALIDPARAM      E_INVALIDARG
#define DIERR_UNSUPPORTED       E_NOTIMPL
#define DIERR_NOTFOUND          ((HRESULT)0x80070002L)
#define DIERR_OBJECTNOTFOUND    ((HRESULT)0x80070002L)
#define DIERR_DEVICENOTREG      ((HRESULT)0x80040154L)
#define DIERR_GENERIC           E_FAIL

// ---------------------------------------------------------------- flags
#define DISCL_EXCLUSIVE         0x00000001
#define DISCL_NONEXCLUSIVE      0x00000002
#define DISCL_FOREGROUND        0x00000004
#define DISCL_BACKGROUND        0x00000008
#define DISCL_NOWINKEY          0x00000010
#define DIPH_DEVICE             0
#define DIPH_BYOFFSET           1
#define DIPH_BYID               2
#define DIPH_BYUSAGE            3
#define DIDFT_ALL               0x00000000
#define DIDFT_RELAXIS           0x00000001
#define DIDFT_ABSAXIS           0x00000002
#define DIDFT_AXIS              0x00000003
#define DIDFT_PSHBUTTON         0x00000004
#define DIDFT_TGLBUTTON         0x00000008
#define DIDFT_BUTTON            0x0000000C
#define DIDFT_POV               0x00000010
#define DIDFT_COLLECTION        0x00000040
#define DIDFT_NODATA            0x00000080
#define DIDFT_ANYINSTANCE       0x00FFFF00
#define DIDFT_OPTIONAL          0x80000000
#define DIDFT_MAKEINSTANCE(n)   ((WORD)(n) << 8)
#define DIDFT_GETTYPE(n)        LOBYTE(n)
#define DIDFT_GETINSTANCE(n)    LOWORD((n) >> 8)
#define DIDOI_FFACTUATOR        0x00000001
#define DIDOI_ASPECTPOSITION    0x00000100
#define DIDC_ATTACHED           0x00000001
#define DIDC_POLLEDDEVICE       0x00000002
#define DIDC_EMULATED           0x00000004
#define DIDC_FORCEFEEDBACK      0x00000100
#define DIDC_POLLEDDATAFORMAT   0x00000008
#define DIDC_ALIAS              0x00010000
#define DIDC_PHANTOM            0x00020000
#define DIDC_HIDDEN             0x00040000
#define DIDC_FFATTACK           0x00000200
#define DIDC_FFFADE             0x00000400
#define DIDC_SATURATION         0x00000800
#define DIDC_POSNEGCOEFFICIENTS 0x00001000
#define DIDC_POSNEGSATURATION   0x00002000
#define DIDC_DEADBAND           0x00004000
#define DIDC_STARTDELAY         0x00008000
#define DIEDFL_ALLDEVICES       0x00000000
#define DIEDFL_ATTACHEDONLY     0x00000001
#define DIEDFL_FORCEFEEDBACK    0x00000100
#define DIENUM_STOP             0
#define DIENUM_CONTINUE         1
#define DIGDD_PEEK              0x00000001
#define DI8DEVCLASS_ALL         0
#define DI8DEVCLASS_DEVICE      1
#define DI8DEVCLASS_POINTER     2
#define DI8DEVCLASS_KEYBOARD    3
#define DI8DEVCLASS_GAMECTRL    4
#define DI8DEVTYPE_DEVICE       0x11
#define DI8DEVTYPE_MOUSE        0x12
#define DI8DEVTYPE_KEYBOARD     0x13
#define DI8DEVTYPE_JOYSTICK     0x14
#define DI8DEVTYPE_GAMEPAD      0x15
#define DI8DEVTYPE_DRIVING      0x16
#define DI8DEVTYPE_FLIGHT       0x17
#define DI8DEVTYPE_1STPERSON    0x18
#define DIDEVTYPE_DEVICE        1
#define DIDEVTYPE_MOUSE         2
#define DIDEVTYPE_KEYBOARD      3
#define DIDEVTYPE_JOYSTICK      4
#define DIDEVTYPE_HID           0x00010000
#define DIDEVTYPEJOYSTICK_UNKNOWN       1
#define DIDEVTYPEJOYSTICK_TRADITIONAL   2
#define DIDEVTYPEJOYSTICK_FLIGHTSTICK   3
#define DIDEVTYPEJOYSTICK_GAMEPAD       4
#define DIDEVTYPEJOYSTICK_RUDDER        5
#define DIDEVTYPEJOYSTICK_WHEEL         6
#define DIDEVTYPEJOYSTICK_HEADTRACKER   7
#define GET_DIDEVICE_TYPE(t)    LOBYTE(t)
#define GET_DIDEVICE_SUBTYPE(t) HIBYTE(t)
#define DIEFF_OBJECTIDS         0x00000001
#define DIEFF_OBJECTOFFSETS     0x00000002
#define DIEFF_CARTESIAN         0x00000010
#define DIEFF_POLAR             0x00000020
#define DIEFF_SPHERICAL         0x00000040
#define DIEP_DURATION           0x00000001
#define DIEP_SAMPLEPERIOD       0x00000002
#define DIEP_GAIN               0x00000004
#define DIEP_TRIGGERBUTTON      0x00000008
#define DIEP_TRIGGERREPEATINTERVAL 0x00000010
#define DIEP_AXES               0x00000020
#define DIEP_DIRECTION          0x00000040
#define DIEP_ENVELOPE           0x00000080
#define DIEP_TYPESPECIFICPARAMS 0x00000100
#define DIEP_STARTDELAY         0x00000200
#define DIEP_START              0x20000000
#define DIEP_NORESTART          0x40000000
#define DIEP_NODOWNLOAD         0x80000000
#define DIES_SOLO               0x00000001
#define DIES_NODOWNLOAD         0x80000000
#define DIEB_NOTRIGGER          0xFFFFFFFF
#define DI_FFNOMINALMAX         10000
#define DI_SECONDS              1000000
#define INFINITE_DURATION_DI    INFINITE
#define DIPROPRANGE_NOMIN       ((LONG)0x80000000)
#define DIPROPRANGE_NOMAX       ((LONG)0x7FFFFFFF)
#define DISFFC_RESET            0x00000001
#define DISFFC_STOPALL          0x00000002
#define DISFFC_SETACTUATORSON   0x00000010
#define DISFFC_SETACTUATORSOFF  0x00000020

// DIPROP_* are small integers disguised as GUID references, as in the real header.
#define MAKEDIPROP(prop)        (*(const GUID *)(prop))
#define DIPROP_BUFFERSIZE       MAKEDIPROP(1)
#define DIPROP_AXISMODE         MAKEDIPROP(2)
#define DIPROP_GRANULARITY      MAKEDIPROP(3)
#define DIPROP_RANGE            MAKEDIPROP(4)
#define DIPROP_DEADZONE         MAKEDIPROP(5)
#define DIPROP_SATURATION       MAKEDIPROP(6)
#define DIPROP_FFGAIN           MAKEDIPROP(7)
#define DIPROP_AUTOCENTER       MAKEDIPROP(9)
#define DIPROP_PRODUCTNAME      MAKEDIPROP(19)
#define DIPROPAXISMODE_ABS      0
#define DIPROPAXISMODE_REL      1
#define DIPROPAUTOCENTER_OFF    0
#define DIPROPAUTOCENTER_ON     1

// ---------------------------------------------------------------- structures
typedef struct _DIOBJECTDATAFORMAT { const GUID *pguid; DWORD dwOfs, dwType, dwFlags; } DIOBJECTDATAFORMAT, *LPDIOBJECTDATAFORMAT;
typedef const DIOBJECTDATAFORMAT *LPCDIOBJECTDATAFORMAT;
typedef struct _DIDATAFORMAT { DWORD dwSize, dwObjSize, dwFlags, dwDataSize, dwNumObjs; LPDIOBJECTDATAFORMAT rgodf; } DIDATAFORMAT, *LPDIDATAFORMAT;
typedef const DIDATAFORMAT *LPCDIDATAFORMAT;
#define DIDF_ABSAXIS 0x00000001
#define DIDF_RELAXIS 0x00000002

typedef struct DIDEVCAPS_DX3 { DWORD dwSize, dwFlags, dwDevType, dwAxes, dwButtons, dwPOVs; } DIDEVCAPS_DX3, *LPDIDEVCAPS_DX3;
typedef struct DIDEVCAPS {
	DWORD dwSize, dwFlags, dwDevType, dwAxes, dwButtons, dwPOVs, dwFFSamplePeriod, dwFFMinTimeResolution,
	      dwFirmwareRevision, dwHardwareRevision, dwFFDriverVersion;
} DIDEVCAPS, *LPDIDEVCAPS;
typedef struct DIDEVICEINSTANCEW {
	DWORD dwSize; GUID guidInstance, guidProduct; DWORD dwDevType; WCHAR tszInstanceName[MAX_PATH], tszProductName[MAX_PATH];
	GUID guidFFDriver; WORD wUsagePage, wUsage;
} DIDEVICEINSTANCEW, *LPDIDEVICEINSTANCEW;
typedef const DIDEVICEINSTANCEW *LPCDIDEVICEINSTANCEW;
typedef struct DIDEVICEINSTANCEA {
	DWORD dwSize; GUID guidInstance, guidProduct; DWORD dwDevType; CHAR tszInstanceName[MAX_PATH], tszProductName[MAX_PATH];
	GUID guidFFDriver; WORD wUsagePage, wUsage;
} DIDEVICEINSTANCEA, *LPDIDEVICEINSTANCEA;
typedef const DIDEVICEINSTANCEA *LPCDIDEVICEINSTANCEA;
typedef struct DIDEVICEOBJECTINSTANCEW {
	DWORD dwSize; GUID guidType; DWORD dwOfs, dwType, dwFlags; WCHAR tszName[MAX_PATH]; DWORD dwFFMaxForce, dwFFForceResolution;
	WORD wCollectionNumber, wDesignatorIndex, wUsagePage, wUsage; DWORD dwDimension; WORD wExponent, wReportId;
} DIDEVICEOBJECTINSTANCEW, *LPDIDEVICEOBJECTINSTANCEW;
typedef const DIDEVICEOBJECTINSTANCEW *LPCDIDEVICEOBJECTINSTANCEW;
typedef struct DIDEVICEOBJECTDATA { DWORD dwOfs, dwData, dwTimeStamp, dwSequence; UINT_PTR uAppData; } DIDEVICEOBJECTDATA, *LPDIDEVICEOBJECTDATA;
typedef const DIDEVICEOBJECTDATA *LPCDIDEVICEOBJECTDATA;
typedef struct DIPROPHEADER { DWORD dwSize, dwHeaderSize, dwObj, dwHow; } DIPROPHEADER, *LPDIPROPHEADER;
typedef const DIPROPHEADER *LPCDIPROPHEADER;
typedef struct DIPROPDWORD { DIPROPHEADER diph; DWORD dwData; } DIPROPDWORD, *LPDIPROPDWORD;
typedef struct DIPROPRANGE { DIPROPHEADER diph; LONG lMin, lMax; } DIPROPRANGE, *LPDIPROPRANGE;
typedef struct DIPROPSTRING { DIPROPHEADER diph; WCHAR wsz[MAX_PATH]; } DIPROPSTRING, *LPDIPROPSTRING;
typedef struct _DIMOUSESTATE { LONG lX, lY, lZ; BYTE rgbButtons[4]; } DIMOUSESTATE, *LPDIMOUSESTATE;
typedef struct _DIMOUSESTATE2 { LONG lX, lY, lZ; BYTE rgbButtons[8]; } DIMOUSESTATE2, *LPDIMOUSESTATE2;
typedef struct DIJOYSTATE {
	LONG lX, lY, lZ, lRx, lRy, lRz, rglSlider[2]; DWORD rgdwPOV[4]; BYTE rgbButtons[32];
} DIJOYSTATE, *LPDIJOYSTATE;
typedef struct DIJOYSTATE2 {
	LONG lX, lY, lZ, lRx, lRy, lRz, rglSlider[2]; DWORD rgdwPOV[4]; BYTE rgbButtons[128];
	LONG lVX, lVY, lVZ, lVRx, lVRy, lVRz, rglVSlider[2];
	LONG lAX, lAY, lAZ, lARx, lARy, lARz, rglASlider[2];
	LONG lFX, lFY, lFZ, lFRx, lFRy, lFRz, rglFSlider[2];
} DIJOYSTATE2, *LPDIJOYSTATE2;
#define DIMOFS_X        0
#define DIMOFS_Y        4
#define DIMOFS_Z        8
#define DIMOFS_BUTTON0  12
#define DIMOFS_BUTTON1  13
#define DIMOFS_BUTTON2  14
#define DIMOFS_BUTTON3  15
#define DIMOFS_BUTTON4  16
#define DIMOFS_BUTTON5  17
#define DIMOFS_BUTTON6  18
#define DIMOFS_BUTTON7  19
#define DIJOFS_X        0
#define DIJOFS_Y        4
#define DIJOFS_Z        8
#define DIJOFS_RX       12
#define DIJOFS_RY       16
#define DIJOFS_RZ       20
#define DIJOFS_SLIDER(n) (24 + (n) * 4)
#define DIJOFS_POV(n)   (32 + (n) * 4)
#define DIJOFS_BUTTON(n) (48 + (n))

typedef struct DIENVELOPE { DWORD dwSize, dwAttackLevel, dwAttackTime, dwFadeLevel, dwFadeTime; } DIENVELOPE, *LPDIENVELOPE;
typedef struct DIEFFECT {
	DWORD dwSize, dwFlags, dwDuration, dwSamplePeriod, dwGain, dwTriggerButton, dwTriggerRepeatInterval, cAxes;
	LPDWORD rgdwAxes; LPLONG rglDirection; LPDIENVELOPE lpEnvelope; DWORD cbTypeSpecificParams; LPVOID lpvTypeSpecificParams;
	DWORD dwStartDelay;
} DIEFFECT, *LPDIEFFECT;
typedef const DIEFFECT *LPCDIEFFECT;
typedef struct DICONSTANTFORCE { LONG lMagnitude; } DICONSTANTFORCE, *LPDICONSTANTFORCE;
typedef struct DIPERIODIC { DWORD dwMagnitude; LONG lOffset; DWORD dwPhase, dwPeriod; } DIPERIODIC, *LPDIPERIODIC;
typedef struct DIEFFECTINFOW { DWORD dwSize; GUID guid; DWORD dwEffType, dwStaticParams, dwDynamicParams; WCHAR tszName[MAX_PATH]; } DIEFFECTINFOW, *LPDIEFFECTINFOW;
typedef const DIEFFECTINFOW *LPCDIEFFECTINFOW;
typedef struct DIEFFESCAPE { DWORD dwSize, dwCommand; LPVOID lpvInBuffer; DWORD cbInBuffer; LPVOID lpvOutBuffer; DWORD cbOutBuffer; } DIEFFESCAPE, *LPDIEFFESCAPE;

typedef BOOL (CALLBACK *LPDIENUMDEVICESCALLBACKW)(LPCDIDEVICEINSTANCEW, LPVOID);
typedef BOOL (CALLBACK *LPDIENUMDEVICEOBJECTSCALLBACKW)(LPCDIDEVICEOBJECTINSTANCEW, LPVOID);
typedef BOOL (CALLBACK *LPDIENUMEFFECTSCALLBACKW)(LPCDIEFFECTINFOW, LPVOID);

// ---------------------------------------------------------------- GUIDs
DEFINE_GUID(IID_IDirectInput8W,     0xBF798031,0x483A,0x4DA2,0xAA,0x99,0x5D,0x64,0xED,0x36,0x97,0x00)
DEFINE_GUID(IID_IDirectInput8A,     0xBF798030,0x483A,0x4DA2,0xAA,0x99,0x5D,0x64,0xED,0x36,0x97,0x00)
DEFINE_GUID(IID_IDirectInputDevice8W, 0x54D41081,0xDC15,0x4833,0xA4,0x1B,0x74,0x8F,0x73,0xA3,0x81,0x79)
DEFINE_GUID(GUID_SysMouse,          0x6F1D2B60,0xD5A0,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_SysKeyboard,       0x6F1D2B61,0xD5A0,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_XAxis,             0xA36D02E0,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_YAxis,             0xA36D02E1,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_ZAxis,             0xA36D02E2,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_RxAxis,            0xA36D02F4,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_RyAxis,            0xA36D02F5,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_RzAxis,            0xA36D02E3,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_Slider,            0xA36D02E4,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_Button,            0xA36D02F0,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_Key,               0x55728220,0xD33C,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_POV,               0xA36D02F2,0xC9F3,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00)
DEFINE_GUID(GUID_ConstantForce,     0x13541C20,0x8E33,0x11D0,0x9A,0xD0,0x00,0xA0,0xC9,0xA0,0x6E,0x35)
DEFINE_GUID(GUID_Sine,              0x13541C23,0x8E33,0x11D0,0x9A,0xD0,0x00,0xA0,0xC9,0xA0,0x6E,0x35)

// ---------------------------------------------------------------- interfaces
struct IDirectInputEffect : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE inst, DWORD version, REFGUID guid) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetEffectGuid(GUID *guid) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetParameters(LPDIEFFECT eff, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetParameters(LPCDIEFFECT eff, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Start(DWORD iterations, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Stop() = 0;
	virtual HRESULT STDMETHODCALLTYPE GetEffectStatus(LPDWORD status) = 0;
	virtual HRESULT STDMETHODCALLTYPE Download() = 0;
	virtual HRESULT STDMETHODCALLTYPE Unload() = 0;
	virtual HRESULT STDMETHODCALLTYPE Escape(LPDIEFFESCAPE esc) = 0;
};
typedef IDirectInputEffect *LPDIRECTINPUTEFFECT;
typedef BOOL (CALLBACK *LPDIENUMCREATEDEFFECTOBJECTSCALLBACK)(LPDIRECTINPUTEFFECT, LPVOID);

// Interface chain as in the real header: W -> 2W -> 7W -> 8W (one object implements all).
struct IDirectInputDeviceW : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE GetCapabilities(LPDIDEVCAPS caps) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumObjects(LPDIENUMDEVICEOBJECTSCALLBACKW cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetProperty(REFGUID prop, LPDIPROPHEADER ph) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetProperty(REFGUID prop, LPCDIPROPHEADER ph) = 0;
	virtual HRESULT STDMETHODCALLTYPE Acquire() = 0;
	virtual HRESULT STDMETHODCALLTYPE Unacquire() = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDeviceState(DWORD size, LPVOID data) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDeviceData(DWORD objSize, LPDIDEVICEOBJECTDATA rgdod, LPDWORD inOut, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetDataFormat(LPCDIDATAFORMAT df) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetEventNotification(HANDLE ev) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetCooperativeLevel(HWND hwnd, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetObjectInfo(LPDIDEVICEOBJECTINSTANCEW info, DWORD obj, DWORD how) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDeviceInfo(LPDIDEVICEINSTANCEW info) = 0;
	virtual HRESULT STDMETHODCALLTYPE RunControlPanel(HWND owner, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE inst, DWORD version, REFGUID guid) = 0;
};
struct IDirectInputDevice2W : public IDirectInputDeviceW {
	virtual HRESULT STDMETHODCALLTYPE CreateEffect(REFGUID guid, LPCDIEFFECT eff, LPDIRECTINPUTEFFECT *out, IUnknown *outer) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumEffects(LPDIENUMEFFECTSCALLBACKW cb, LPVOID ref, DWORD type) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetEffectInfo(LPDIEFFECTINFOW info, REFGUID guid) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetForceFeedbackState(LPDWORD state) = 0;
	virtual HRESULT STDMETHODCALLTYPE SendForceFeedbackCommand(DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumCreatedEffectObjects(LPDIENUMCREATEDEFFECTOBJECTSCALLBACK cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Escape(LPDIEFFESCAPE esc) = 0;
	virtual HRESULT STDMETHODCALLTYPE Poll() = 0;
	virtual HRESULT STDMETHODCALLTYPE SendDeviceData(DWORD objSize, LPCDIDEVICEOBJECTDATA data, LPDWORD inOut, DWORD flags) = 0;
};
struct IDirectInputDevice7W : public IDirectInputDevice2W {
	virtual HRESULT STDMETHODCALLTYPE EnumEffectsInFile(LPCWSTR file, LPVOID cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE WriteEffectToFile(LPCWSTR file, DWORD n, LPVOID effects, DWORD flags) = 0;
};
struct IDirectInputDevice8W : public IDirectInputDevice7W {
	virtual HRESULT STDMETHODCALLTYPE BuildActionMap(LPVOID map, LPCWSTR user, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetActionMap(LPVOID map, LPCWSTR user, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetImageInfo(LPVOID header) = 0;
};
typedef IDirectInputDevice8W IDirectInputDevice8;
typedef IDirectInputDeviceW *LPDIRECTINPUTDEVICEW, *LPDIRECTINPUTDEVICE;
typedef IDirectInputDevice2W *LPDIRECTINPUTDEVICE2W, *LPDIRECTINPUTDEVICE2;
typedef IDirectInputDevice7W *LPDIRECTINPUTDEVICE7W;
typedef IDirectInputDevice8W *LPDIRECTINPUTDEVICE8W, *LPDIRECTINPUTDEVICE8;

struct IDirectInputW : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE CreateDevice(REFGUID guid, LPDIRECTINPUTDEVICEW *out, IUnknown *outer) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumDevices(DWORD devType, LPDIENUMDEVICESCALLBACKW cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDeviceStatus(REFGUID guid) = 0;
	virtual HRESULT STDMETHODCALLTYPE RunControlPanel(HWND owner, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE inst, DWORD version) = 0;
};
// IDirectInput8W's first five slots match IDirectInputW (CreateDevice hands out an 8W device,
// which is-a DeviceW), so the game can keep calling it through LPDIRECTINPUTW as on Windows.
struct IDirectInput8W : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE CreateDevice(REFGUID guid, LPDIRECTINPUTDEVICE8W *out, IUnknown *outer) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumDevices(DWORD devType, LPDIENUMDEVICESCALLBACKW cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetDeviceStatus(REFGUID guid) = 0;
	virtual HRESULT STDMETHODCALLTYPE RunControlPanel(HWND owner, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(HINSTANCE inst, DWORD version) = 0;
	virtual HRESULT STDMETHODCALLTYPE FindDevice(REFGUID guidClass, LPCWSTR name, GUID *guidInstance) = 0;
	virtual HRESULT STDMETHODCALLTYPE EnumDevicesBySemantics(LPCWSTR user, LPVOID format, LPVOID cb, LPVOID ref, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE ConfigureDevices(LPVOID cb, LPVOID params, DWORD flags, LPVOID ref) = 0;
};
typedef IDirectInput8W IDirectInput8;
typedef IDirectInputW IDirectInput;
typedef IDirectInputW *LPDIRECTINPUTW, *LPDIRECTINPUT;
typedef IDirectInput8W *LPDIRECTINPUT8W, *LPDIRECTINPUT8;

WINCOMPAT_BEGIN
extern const DIDATAFORMAT c_dfDIKeyboard;
extern const DIDATAFORMAT c_dfDIMouse;
extern const DIDATAFORMAT c_dfDIMouse2;
extern const DIDATAFORMAT c_dfDIJoystick;
extern const DIDATAFORMAT c_dfDIJoystick2;
HRESULT WINAPI DirectInput8Create(HINSTANCE inst, DWORD version, REFIID riid, LPVOID *out, IUnknown *outer);
HRESULT WINAPI DirectInputCreateW(HINSTANCE inst, DWORD version, LPDIRECTINPUTW *out, IUnknown *outer);
WINCOMPAT_END
#define DirectInputCreate DirectInputCreateW

// ---------------------------------------------------------------- DIK scan codes (set 1)
#define DIK_ESCAPE          0x01
#define DIK_1               0x02
#define DIK_2               0x03
#define DIK_3               0x04
#define DIK_4               0x05
#define DIK_5               0x06
#define DIK_6               0x07
#define DIK_7               0x08
#define DIK_8               0x09
#define DIK_9               0x0A
#define DIK_0               0x0B
#define DIK_MINUS           0x0C
#define DIK_EQUALS          0x0D
#define DIK_BACK            0x0E
#define DIK_TAB             0x0F
#define DIK_Q               0x10
#define DIK_W               0x11
#define DIK_E               0x12
#define DIK_R               0x13
#define DIK_T               0x14
#define DIK_Y               0x15
#define DIK_U               0x16
#define DIK_I               0x17
#define DIK_O               0x18
#define DIK_P               0x19
#define DIK_LBRACKET        0x1A
#define DIK_RBRACKET        0x1B
#define DIK_RETURN          0x1C
#define DIK_LCONTROL        0x1D
#define DIK_A               0x1E
#define DIK_S               0x1F
#define DIK_D               0x20
#define DIK_F               0x21
#define DIK_G               0x22
#define DIK_H               0x23
#define DIK_J               0x24
#define DIK_K               0x25
#define DIK_L               0x26
#define DIK_SEMICOLON       0x27
#define DIK_APOSTROPHE      0x28
#define DIK_GRAVE           0x29
#define DIK_LSHIFT          0x2A
#define DIK_BACKSLASH       0x2B
#define DIK_Z               0x2C
#define DIK_X               0x2D
#define DIK_C               0x2E
#define DIK_V               0x2F
#define DIK_B               0x30
#define DIK_N               0x31
#define DIK_M               0x32
#define DIK_COMMA           0x33
#define DIK_PERIOD          0x34
#define DIK_SLASH           0x35
#define DIK_RSHIFT          0x36
#define DIK_MULTIPLY        0x37
#define DIK_LMENU           0x38
#define DIK_SPACE           0x39
#define DIK_CAPITAL         0x3A
#define DIK_F1              0x3B
#define DIK_F2              0x3C
#define DIK_F3              0x3D
#define DIK_F4              0x3E
#define DIK_F5              0x3F
#define DIK_F6              0x40
#define DIK_F7              0x41
#define DIK_F8              0x42
#define DIK_F9              0x43
#define DIK_F10             0x44
#define DIK_NUMLOCK         0x45
#define DIK_SCROLL          0x46
#define DIK_NUMPAD7         0x47
#define DIK_NUMPAD8         0x48
#define DIK_NUMPAD9         0x49
#define DIK_SUBTRACT        0x4A
#define DIK_NUMPAD4         0x4B
#define DIK_NUMPAD5         0x4C
#define DIK_NUMPAD6         0x4D
#define DIK_ADD             0x4E
#define DIK_NUMPAD1         0x4F
#define DIK_NUMPAD2         0x50
#define DIK_NUMPAD3         0x51
#define DIK_NUMPAD0         0x52
#define DIK_DECIMAL         0x53
#define DIK_OEM_102         0x56
#define DIK_F11             0x57
#define DIK_F12             0x58
#define DIK_F13             0x64
#define DIK_F14             0x65
#define DIK_F15             0x66
#define DIK_KANA            0x70
#define DIK_ABNT_C1         0x73
#define DIK_CONVERT         0x79
#define DIK_NOCONVERT       0x7B
#define DIK_YEN             0x7D
#define DIK_ABNT_C2         0x7E
#define DIK_NUMPADEQUALS    0x8D
#define DIK_PREVTRACK       0x90
#define DIK_CIRCUMFLEX      0x90
#define DIK_AT              0x91
#define DIK_COLON           0x92
#define DIK_UNDERLINE       0x93
#define DIK_KANJI           0x94
#define DIK_STOP            0x95
#define DIK_AX              0x96
#define DIK_UNLABELED       0x97
#define DIK_NEXTTRACK       0x99
#define DIK_NUMPADENTER     0x9C
#define DIK_RCONTROL        0x9D
#define DIK_MUTE            0xA0
#define DIK_CALCULATOR      0xA1
#define DIK_PLAYPAUSE       0xA2
#define DIK_MEDIASTOP       0xA4
#define DIK_VOLUMEDOWN      0xAE
#define DIK_VOLUMEUP        0xB0
#define DIK_WEBHOME         0xB2
#define DIK_NUMPADCOMMA     0xB3
#define DIK_DIVIDE          0xB5
#define DIK_SYSRQ           0xB7
#define DIK_RMENU           0xB8
#define DIK_PAUSE           0xC5
#define DIK_HOME            0xC7
#define DIK_UP              0xC8
#define DIK_PRIOR           0xC9
#define DIK_LEFT            0xCB
#define DIK_RIGHT           0xCD
#define DIK_END             0xCF
#define DIK_DOWN            0xD0
#define DIK_NEXT            0xD1
#define DIK_INSERT          0xD2
#define DIK_DELETE          0xD3
#define DIK_LWIN            0xDB
#define DIK_RWIN            0xDC
#define DIK_APPS            0xDD
#define DIK_POWER           0xDE
#define DIK_SLEEP           0xDF
#define DIK_WAKE            0xE3
#define DIK_WEBSEARCH       0xE5
#define DIK_WEBFAVORITES    0xE6
#define DIK_WEBREFRESH      0xE7
#define DIK_WEBSTOP         0xE8
#define DIK_WEBFORWARD      0xE9
#define DIK_WEBBACK         0xEA
#define DIK_MYCOMPUTER      0xEB
#define DIK_MAIL            0xEC
#define DIK_MEDIASELECT     0xED
#define DIK_BACKSPACE       DIK_BACK
#define DIK_NUMPADSTAR      DIK_MULTIPLY
#define DIK_LALT            DIK_LMENU
#define DIK_CAPSLOCK        DIK_CAPITAL
#define DIK_NUMPADMINUS     DIK_SUBTRACT
#define DIK_NUMPADPLUS      DIK_ADD
#define DIK_NUMPADPERIOD    DIK_DECIMAL
#define DIK_NUMPADSLASH     DIK_DIVIDE
#define DIK_RALT            DIK_RMENU
#define DIK_UPARROW         DIK_UP
#define DIK_PGUP            DIK_PRIOR
#define DIK_LEFTARROW       DIK_LEFT
#define DIK_RIGHTARROW      DIK_RIGHT
#define DIK_DOWNARROW       DIK_DOWN
#define DIK_PGDN            DIK_NEXT
