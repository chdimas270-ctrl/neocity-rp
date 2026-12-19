// DirectSound subset so voice chat (rage/suite/src/avchat/voice) compiles on macOS.
// compat/src reports no DirectSound driver, so voice devices simply don't exist.
#pragma once
#include <windows.h>
#include <mmreg.h>

#ifndef DIRECTSOUND_VERSION
#define DIRECTSOUND_VERSION 0x0900
#endif

#define DS_OK                   S_OK
#define DSERR_NODRIVER          ((HRESULT)0x88780078L)
#define DSERR_BUFFERLOST        ((HRESULT)0x88780096L)
#define DSERR_INVALIDPARAM      E_INVALIDARG
#define DSSCL_NORMAL            0x00000001
#define DSSCL_PRIORITY          0x00000002
#define DSSCL_EXCLUSIVE         0x00000003
#define DSBCAPS_PRIMARYBUFFER   0x00000001
#define DSBCAPS_STATIC          0x00000002
#define DSBCAPS_LOCSOFTWARE     0x00000008
#define DSBCAPS_CTRLFREQUENCY   0x00000020
#define DSBCAPS_CTRLPAN         0x00000040
#define DSBCAPS_CTRLVOLUME      0x00000080
#define DSBCAPS_CTRLPOSITIONNOTIFY 0x00000100
#define DSBCAPS_GETCURRENTPOSITION2 0x00010000
#define DSBCAPS_GLOBALFOCUS     0x00008000
#define DSBPLAY_LOOPING         0x00000001
#define DSBSTATUS_PLAYING       0x00000001
#define DSBSTATUS_BUFFERLOST    0x00000002
#define DSBSTATUS_LOOPING       0x00000004
#define DSBLOCK_FROMWRITECURSOR 0x00000001
#define DSBLOCK_ENTIREBUFFER    0x00000002
#define DSCBSTART_LOOPING       0x00000001
#define DSCBLOCK_ENTIREBUFFER   0x00000001
#define DSCBSTATUS_CAPTURING    0x00000001
#define DSCBSTATUS_LOOPING      0x00000002
#define DSBVOLUME_MIN           (-10000)
#define DSBVOLUME_MAX           0

typedef struct _DSBUFFERDESC { DWORD dwSize, dwFlags, dwBufferBytes, dwReserved; LPWAVEFORMATEX lpwfxFormat; GUID guid3DAlgorithm; } DSBUFFERDESC, *LPDSBUFFERDESC;
typedef const DSBUFFERDESC *LPCDSBUFFERDESC;
typedef struct _DSCEFFECTDESC { DWORD dwSize, dwFlags; GUID guidDSCFXClass, guidDSCFXInstance; DWORD dwReserved1, dwReserved2; } DSCEFFECTDESC, *LPDSCEFFECTDESC;
typedef struct _DSCBUFFERDESC { DWORD dwSize, dwFlags, dwBufferBytes, dwReserved; LPWAVEFORMATEX lpwfxFormat; DWORD dwFXCount; LPDSCEFFECTDESC lpDSCFXDesc; } DSCBUFFERDESC, *LPDSCBUFFERDESC;
typedef const DSCBUFFERDESC *LPCDSCBUFFERDESC;
typedef struct _DSBPOSITIONNOTIFY { DWORD dwOffset; HANDLE hEventNotify; } DSBPOSITIONNOTIFY, *LPDSBPOSITIONNOTIFY;
typedef const DSBPOSITIONNOTIFY *LPCDSBPOSITIONNOTIFY;
typedef struct _DSCAPS { DWORD dwSize, dwFlags; } DSCAPS, *LPDSCAPS;
typedef struct _DSBCAPS { DWORD dwSize, dwFlags, dwBufferBytes, dwUnlockTransferRate, dwPlayCpuOverhead; } DSBCAPS, *LPDSBCAPS;

struct IDirectSoundBuffer : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE GetCaps(LPDSBCAPS caps) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetCurrentPosition(LPDWORD play, LPDWORD write) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetFormat(LPWAVEFORMATEX fmt, DWORD size, LPDWORD written) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetVolume(LPLONG volume) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetPan(LPLONG pan) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetFrequency(LPDWORD freq) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetStatus(LPDWORD status) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(void *ds, LPCDSBUFFERDESC desc) = 0;
	virtual HRESULT STDMETHODCALLTYPE Lock(DWORD offset, DWORD bytes, LPVOID *p1, LPDWORD b1, LPVOID *p2, LPDWORD b2, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Play(DWORD reserved, DWORD priority, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetCurrentPosition(DWORD pos) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetFormat(const WAVEFORMATEX *fmt) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetVolume(LONG volume) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetPan(LONG pan) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetFrequency(DWORD freq) = 0;
	virtual HRESULT STDMETHODCALLTYPE Stop() = 0;
	virtual HRESULT STDMETHODCALLTYPE Unlock(LPVOID p1, DWORD b1, LPVOID p2, DWORD b2) = 0;
	virtual HRESULT STDMETHODCALLTYPE Restore() = 0;
};
typedef IDirectSoundBuffer IDirectSoundBuffer8, *LPDIRECTSOUNDBUFFER, *LPDIRECTSOUNDBUFFER8;

struct IDirectSound : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE CreateSoundBuffer(LPCDSBUFFERDESC desc, LPDIRECTSOUNDBUFFER *out, IUnknown *outer) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetCaps(LPDSCAPS caps) = 0;
	virtual HRESULT STDMETHODCALLTYPE DuplicateSoundBuffer(LPDIRECTSOUNDBUFFER orig, LPDIRECTSOUNDBUFFER *dup) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetCooperativeLevel(HWND hwnd, DWORD level) = 0;
	virtual HRESULT STDMETHODCALLTYPE Compact() = 0;
	virtual HRESULT STDMETHODCALLTYPE GetSpeakerConfig(LPDWORD config) = 0;
	virtual HRESULT STDMETHODCALLTYPE SetSpeakerConfig(DWORD config) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(const GUID *device) = 0;
};
typedef IDirectSound IDirectSound8, *LPDIRECTSOUND, *LPDIRECTSOUND8;

struct IDirectSoundCaptureBuffer : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE GetCaps(LPVOID caps) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetCurrentPosition(LPDWORD capture, LPDWORD read) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetFormat(LPWAVEFORMATEX fmt, DWORD size, LPDWORD written) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetStatus(LPDWORD status) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(void *capture, LPCDSCBUFFERDESC desc) = 0;
	virtual HRESULT STDMETHODCALLTYPE Lock(DWORD offset, DWORD bytes, LPVOID *p1, LPDWORD b1, LPVOID *p2, LPDWORD b2, DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Start(DWORD flags) = 0;
	virtual HRESULT STDMETHODCALLTYPE Stop() = 0;
	virtual HRESULT STDMETHODCALLTYPE Unlock(LPVOID p1, DWORD b1, LPVOID p2, DWORD b2) = 0;
};
typedef IDirectSoundCaptureBuffer IDirectSoundCaptureBuffer8, *LPDIRECTSOUNDCAPTUREBUFFER, *LPDIRECTSOUNDCAPTUREBUFFER8;

struct IDirectSoundCapture : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE CreateCaptureBuffer(LPCDSCBUFFERDESC desc, LPDIRECTSOUNDCAPTUREBUFFER *out, IUnknown *outer) = 0;
	virtual HRESULT STDMETHODCALLTYPE GetCaps(LPVOID caps) = 0;
	virtual HRESULT STDMETHODCALLTYPE Initialize(const GUID *device) = 0;
};
typedef IDirectSoundCapture IDirectSoundCapture8, *LPDIRECTSOUNDCAPTURE, *LPDIRECTSOUNDCAPTURE8;

struct IDirectSoundNotify : public IUnknown {
	virtual HRESULT STDMETHODCALLTYPE SetNotificationPositions(DWORD n, LPCDSBPOSITIONNOTIFY positions) = 0;
};
typedef IDirectSoundNotify IDirectSoundNotify8, *LPDIRECTSOUNDNOTIFY, *LPDIRECTSOUNDNOTIFY8;

typedef BOOL (CALLBACK *LPDSENUMCALLBACKW)(LPGUID, LPCWSTR, LPCWSTR, LPVOID);
typedef BOOL (CALLBACK *LPDSENUMCALLBACKA)(LPGUID, LPCSTR, LPCSTR, LPVOID);

DEFINE_GUID(IID_IDirectSoundNotify, 0xB0210783,0x89CD,0x11D0,0xAF,0x08,0x00,0xA0,0xC9,0x25,0xCD,0x16)
DEFINE_GUID(DSDEVID_DefaultPlayback, 0xDEF00000,0x9C6D,0x47ED,0xAA,0xF1,0x4D,0xDA,0x8F,0x2B,0x5C,0x03)
DEFINE_GUID(DSDEVID_DefaultCapture, 0xDEF00001,0x9C6D,0x47ED,0xAA,0xF1,0x4D,0xDA,0x8F,0x2B,0x5C,0x03)
DEFINE_GUID(DSDEVID_DefaultVoicePlayback, 0xDEF00002,0x9C6D,0x47ED,0xAA,0xF1,0x4D,0xDA,0x8F,0x2B,0x5C,0x03)
DEFINE_GUID(DSDEVID_DefaultVoiceCapture, 0xDEF00003,0x9C6D,0x47ED,0xAA,0xF1,0x4D,0xDA,0x8F,0x2B,0x5C,0x03)
WINCOMPAT_BEGIN
HRESULT WINAPI GetDeviceID(const GUID *src, GUID *dest);
WINCOMPAT_END

WINCOMPAT_BEGIN
HRESULT WINAPI DirectSoundCreate(const GUID *device, LPDIRECTSOUND *out, IUnknown *outer);
HRESULT WINAPI DirectSoundCreate8(const GUID *device, LPDIRECTSOUND8 *out, IUnknown *outer);
HRESULT WINAPI DirectSoundCaptureCreate(const GUID *device, LPDIRECTSOUNDCAPTURE *out, IUnknown *outer);
HRESULT WINAPI DirectSoundCaptureCreate8(const GUID *device, LPDIRECTSOUNDCAPTURE8 *out, IUnknown *outer);
HRESULT WINAPI DirectSoundEnumerateW(LPDSENUMCALLBACKW cb, LPVOID ctx);
HRESULT WINAPI DirectSoundCaptureEnumerateW(LPDSENUMCALLBACKW cb, LPVOID ctx);
WINCOMPAT_END

// C-style helper macros used by the voice code
#define IDirectSound_SetCooperativeLevel(p, a, b)           (p)->SetCooperativeLevel(a, b)
#define IDirectSound_CreateSoundBuffer(p, a, b, c)          (p)->CreateSoundBuffer(a, b, c)
#define IDirectSound_Release(p)                             (p)->Release()
#define IDirectSoundBuffer_Lock(p, a, b, c, d, e, f, g)     (p)->Lock(a, b, c, d, e, f, g)
#define IDirectSoundBuffer_Unlock(p, a, b, c, d)            (p)->Unlock(a, b, c, d)
#define IDirectSoundBuffer_Play(p, a, b, c)                 (p)->Play(a, b, c)
#define IDirectSoundBuffer_Stop(p)                          (p)->Stop()
#define IDirectSoundBuffer_GetStatus(p, a)                  (p)->GetStatus(a)
#define IDirectSoundBuffer_GetCurrentPosition(p, a, b)      (p)->GetCurrentPosition(a, b)
#define IDirectSoundBuffer_SetCurrentPosition(p, a)         (p)->SetCurrentPosition(a)
#define IDirectSoundBuffer_SetVolume(p, a)                  (p)->SetVolume(a)
#define IDirectSoundBuffer_GetVolume(p, a)                  (p)->GetVolume(a)
#define IDirectSoundBuffer_Release(p)                       (p)->Release()
#define IDirectSoundCapture_CreateCaptureBuffer(p, a, b, c) (p)->CreateCaptureBuffer(a, b, c)
#define IDirectSoundCapture_Release(p)                      (p)->Release()
#define IDirectSoundCaptureBuffer_Lock(p, a, b, c, d, e, f, g) (p)->Lock(a, b, c, d, e, f, g)
#define IDirectSoundCaptureBuffer_Unlock(p, a, b, c, d)     (p)->Unlock(a, b, c, d)
#define IDirectSoundCaptureBuffer_Start(p, a)               (p)->Start(a)
#define IDirectSoundCaptureBuffer_Stop(p)                   (p)->Stop()
#define IDirectSoundCaptureBuffer_GetStatus(p, a)           (p)->GetStatus(a)
#define IDirectSoundCaptureBuffer_GetCurrentPosition(p, a, b) (p)->GetCurrentPosition(a, b)
#define IDirectSoundCaptureBuffer_Release(p)                (p)->Release()
