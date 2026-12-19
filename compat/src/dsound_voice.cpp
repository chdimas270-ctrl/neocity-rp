// DirectSound for voice chat (2026-11-01, game batch 115; the user's list: "voice chat/text chat"). The PC's voice chat
// (rage avchat/voice: RVoice, Speex; CNetworkVoice) reads the microphone from one looping capture buffer and writes the
// other players' voices into one looping playback buffer, 16-bit mono at the codec's rate, through DirectSound (it
// had no devices here: DSERR_NODRIVER). These buffers are rings the audio engine fills or plays (voice_audio.mm); the
// game locks them and reads or writes behind the cursor as it does on the PC.
// The capture device is listed only when the player turned the microphone on (compat_VoiceMicOn); playback always.
#include "voice_audio.h"
#include "macwin.h"

#include <algorithm>
#include <math.h>
#include <string.h>

#include <dsound.h>

namespace {

constexpr GUID kPlaybackDevice = {0x6d61636f, 0x7270, 0x6c61, {0x79, 0x62, 0x61, 0x63, 0x6b, 0x30, 0x30, 0x31}};
constexpr GUID kCaptureDevice = {0x6d61636f, 0x6361, 0x7074, {0x75, 0x72, 0x65, 0x30, 0x30, 0x30, 0x30, 0x31}};

HRESULT LockRing(VoiceRing &r, DWORD offset, DWORD bytes, LPVOID *p1, LPDWORD b1, LPVOID *p2, LPDWORD b2, bool entire)
{
	if (!r.size || !p1 || !b1) return DSERR_INVALIDPARAM;
	if (entire) { offset = 0; bytes = r.size; }
	offset %= r.size;
	bytes = std::min<DWORD>(bytes, r.size);
	const DWORD first = std::min<DWORD>(bytes, r.size - offset);
	*p1 = r.data + offset;
	*b1 = first;
	if (p2) *p2 = bytes > first ? r.data : NULL;
	if (b2) *b2 = bytes - first;
	return DS_OK;
}

template <class I> struct Com : I
{
	std::atomic<ULONG> refs{1};
	HRESULT QueryInterface(REFIID, void **out) override { if (out) { *out = this; this->AddRef(); } return S_OK; }
	ULONG AddRef() override { return ++refs; }
	ULONG Release() override { const ULONG n = --refs; if (!n) delete this; return n; }
	virtual ~Com() {}
};

struct PlaybackBuffer : Com<IDirectSoundBuffer>
{
	VoiceRing ring;
	WAVEFORMATEX format = {};
	bool playing = false;
	LONG volume = 0;

	~PlaybackBuffer() override { Stop(); delete[] ring.data; }
	HRESULT STDMETHODCALLTYPE GetCaps(LPDSBCAPS caps) override { if (caps) caps->dwBufferBytes = ring.size; return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetCurrentPosition(LPDWORD play, LPDWORD write) override
	{
		const uint32_t p = ring.cursor.load();
		if (play) *play = p;
		if (write) *write = p;
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetFormat(LPWAVEFORMATEX fmt, DWORD size, LPDWORD written) override
	{
		if (fmt) memcpy(fmt, &format, std::min<DWORD>(size, sizeof(format)));
		if (written) *written = sizeof(format);
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetVolume(LPLONG v) override { if (v) *v = volume; return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetPan(LPLONG pan) override { if (pan) *pan = 0; return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetFrequency(LPDWORD freq) override { if (freq) *freq = format.nSamplesPerSec; return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetStatus(LPDWORD status) override { if (status) *status = playing ? DSBSTATUS_PLAYING | DSBSTATUS_LOOPING : 0; return DS_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(void *, LPCDSBUFFERDESC) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Lock(DWORD offset, DWORD bytes, LPVOID *p1, LPDWORD b1, LPVOID *p2, LPDWORD b2, DWORD flags) override
	{
		return LockRing(ring, offset, bytes, p1, b1, p2, b2, (flags & DSBLOCK_ENTIREBUFFER) != 0);
	}
	HRESULT STDMETHODCALLTYPE Play(DWORD, DWORD, DWORD) override
	{
		if (!playing) playing = voice_playback_start(&ring, format.nSamplesPerSec ? format.nSamplesPerSec : 16000);
		return playing ? DS_OK : DSERR_NODRIVER;
	}
	HRESULT STDMETHODCALLTYPE SetCurrentPosition(DWORD pos) override { ring.cursor = ring.size ? (pos % ring.size) & ~1u : 0; return DS_OK; }
	HRESULT STDMETHODCALLTYPE SetFormat(const WAVEFORMATEX *) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE SetVolume(LONG v) override
	{
		volume = std::max<LONG>(DSBVOLUME_MIN, std::min<LONG>(DSBVOLUME_MAX, v));
		ring.gain = volume <= DSBVOLUME_MIN ? 0.0f : powf(10.0f, volume / 2000.0f);	// hundredths of a decibel
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE SetPan(LONG) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE SetFrequency(DWORD) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Stop() override
	{
		if (playing) voice_playback_stop(&ring);
		playing = false;
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE Unlock(LPVOID, DWORD, LPVOID, DWORD) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Restore() override { return DS_OK; }
};

struct CaptureBuffer : Com<IDirectSoundCaptureBuffer>
{
	VoiceRing ring;
	WAVEFORMATEX format = {};
	bool capturing = false;

	~CaptureBuffer() override { Stop(); delete[] ring.data; }
	HRESULT STDMETHODCALLTYPE GetCaps(LPVOID) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetCurrentPosition(LPDWORD capture, LPDWORD read) override
	{
		const uint32_t c = ring.cursor.load();
		if (capture) *capture = c;
		if (read) *read = c;
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetFormat(LPWAVEFORMATEX fmt, DWORD size, LPDWORD written) override
	{
		if (fmt) memcpy(fmt, &format, std::min<DWORD>(size, sizeof(format)));
		if (written) *written = sizeof(format);
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetStatus(LPDWORD status) override { if (status) *status = capturing ? DSCBSTATUS_CAPTURING | DSCBSTATUS_LOOPING : 0; return DS_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(void *, LPCDSCBUFFERDESC) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Lock(DWORD offset, DWORD bytes, LPVOID *p1, LPDWORD b1, LPVOID *p2, LPDWORD b2, DWORD flags) override
	{
		return LockRing(ring, offset, bytes, p1, b1, p2, b2, (flags & DSCBLOCK_ENTIREBUFFER) != 0);
	}
	HRESULT STDMETHODCALLTYPE Start(DWORD) override
	{
		if (!capturing) capturing = voice_capture_start(&ring, format.nSamplesPerSec ? format.nSamplesPerSec : 16000);
		return capturing ? DS_OK : DSERR_NODRIVER;
	}
	HRESULT STDMETHODCALLTYPE Stop() override
	{
		if (capturing) voice_capture_stop(&ring);
		capturing = false;
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE Unlock(LPVOID, DWORD, LPVOID, DWORD) override { return DS_OK; }
};

template <class B, class D> B *NewBuffer(const D *desc)
{
	B *b = new B();
	b->format = *desc->lpwfxFormat;
	b->ring.data = new uint8_t[desc->dwBufferBytes]();
	b->ring.size = desc->dwBufferBytes & ~1u;
	return b;
}

struct Device : Com<IDirectSound>
{
	HRESULT STDMETHODCALLTYPE CreateSoundBuffer(LPCDSBUFFERDESC desc, LPDIRECTSOUNDBUFFER *out, IUnknown *) override
	{
		if (!desc || !out || !desc->lpwfxFormat || desc->dwBufferBytes < 2 || (desc->dwFlags & DSBCAPS_PRIMARYBUFFER)) return DSERR_INVALIDPARAM;
		*out = NewBuffer<PlaybackBuffer>(desc);
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetCaps(LPDSCAPS) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE DuplicateSoundBuffer(LPDIRECTSOUNDBUFFER, LPDIRECTSOUNDBUFFER *) override { return DSERR_INVALIDPARAM; }
	HRESULT STDMETHODCALLTYPE SetCooperativeLevel(HWND, DWORD) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Compact() override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE GetSpeakerConfig(LPDWORD c) override { if (c) *c = 0; return DS_OK; }
	HRESULT STDMETHODCALLTYPE SetSpeakerConfig(DWORD) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(const GUID *) override { return DS_OK; }
};

struct CaptureDevice : Com<IDirectSoundCapture>
{
	HRESULT STDMETHODCALLTYPE CreateCaptureBuffer(LPCDSCBUFFERDESC desc, LPDIRECTSOUNDCAPTUREBUFFER *out, IUnknown *) override
	{
		if (!desc || !out || !desc->lpwfxFormat || desc->dwBufferBytes < 2) return DSERR_INVALIDPARAM;
		*out = NewBuffer<CaptureBuffer>(desc);
		return DS_OK;
	}
	HRESULT STDMETHODCALLTYPE GetCaps(LPVOID) override { return DS_OK; }
	HRESULT STDMETHODCALLTYPE Initialize(const GUID *) override { return DS_OK; }
};

// A device's name for the game's Voice Chat settings (16-bit characters)
void WideName(const char *ascii, WCHAR *out, size_t n)
{
	size_t i = 0;
	for (; ascii[i] && i + 1 < n; i++) out[i] = (WCHAR)ascii[i];
	out[i] = 0;
}

} // namespace

extern "C" {

HRESULT WINAPI GetDeviceID(const GUID *src, GUID *dest)
{
	if (!src || !dest) return DSERR_INVALIDPARAM;
	if (IsEqualGUID(*src, DSDEVID_DefaultVoiceCapture) || IsEqualGUID(*src, DSDEVID_DefaultCapture)) *dest = kCaptureDevice;
	else if (IsEqualGUID(*src, DSDEVID_DefaultVoicePlayback) || IsEqualGUID(*src, DSDEVID_DefaultPlayback)) *dest = kPlaybackDevice;
	else *dest = *src;
	return DS_OK;
}
HRESULT WINAPI DirectSoundCreate8(const GUID *, LPDIRECTSOUND8 *out, IUnknown *)
{
	if (!out) return DSERR_INVALIDPARAM;
	*out = new Device();
	return DS_OK;
}
HRESULT WINAPI DirectSoundCreate(const GUID *device, LPDIRECTSOUND *out, IUnknown *outer) { return DirectSoundCreate8(device, out, outer); }
HRESULT WINAPI DirectSoundCaptureCreate8(const GUID *, LPDIRECTSOUNDCAPTURE8 *out, IUnknown *)
{
	if (!out) return DSERR_INVALIDPARAM;
	*out = NULL;
	if (!compat_VoiceMicOn()) return DSERR_NODRIVER;
	*out = new CaptureDevice();
	return DS_OK;
}
HRESULT WINAPI DirectSoundCaptureCreate(const GUID *device, LPDIRECTSOUNDCAPTURE *out, IUnknown *outer) { return DirectSoundCaptureCreate8(device, out, outer); }
HRESULT WINAPI DirectSoundEnumerateW(LPDSENUMCALLBACKW cb, LPVOID ctx)
{
	WCHAR name[32], module[4];
	WideName("Speakers", name, 32);
	WideName("", module, 4);
	GUID id = kPlaybackDevice;
	if (cb) cb(&id, name, module, ctx);
	return DS_OK;
}
HRESULT WINAPI DirectSoundCaptureEnumerateW(LPDSENUMCALLBACKW cb, LPVOID ctx)
{
	if (!compat_VoiceMicOn()) return DS_OK;	// no microphone for the game unless the player turned it on
	WCHAR name[32], module[4];
	WideName("Microphone", name, 32);
	WideName("", module, 4);
	GUID id = kCaptureDevice;
	if (cb) cb(&id, name, module, ctx);
	return DS_OK;
}

} // extern "C"
