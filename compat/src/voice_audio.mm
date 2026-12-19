// Voice chat's audio (2026-11-01, game batch 115; the user's list: "voice chat/text chat - chat logs not gonna be saved
// anywhere"): an AVAudioEngine of its own for the PC voice chat's DirectSound buffers (dsound_voice.cpp). The input
// node's tap fills the capture ring, converted to the voice's rate; a source node plays the playback ring (the engine's
// mixer converts it for the output). Started while a ring plays or captures. Nothing is recorded or kept: the rings
// are overwritten as they go round.
// - The microphone is the game's only when the player turned it on (launcher › Settings › GTA Online › Voice Chat
//   Microphone, NSUserDefaults "voiceMic"; iOS asks for the permission there): dsound_voice.cpp lists no capture device
//   otherwise, and the game only plays the others. iOS: with it on, the audio session is PlayAndRecord (user32_uikit.mm).
// - Mac tests: MACPORT_VOICE_TONE=<Hz> fills the capture ring with a tone instead (no input device, no permission) and
//   counts as the microphone on; MACPORT_VOICE_TEST=1 logs how loud the playback ring plays, every 2 s.
#import <AVFoundation/AVFoundation.h>
#include <algorithm>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "voice_audio.h"
#include "macwin.h"	// macwin_set_talkers (2026-11-13)
#include <mutex>
#include <string>

static int ToneHz() { static const int s_hz = getenv("MACPORT_VOICE_TONE") ? atoi(getenv("MACPORT_VOICE_TONE")) : 0; return s_hz; }

static AVAudioEngine *s_engine;
static AVAudioSourceNode *s_source;
static double s_rate;
static std::atomic<VoiceRing *> s_playing{nullptr};	// the ring the source node plays
static std::atomic<int> s_rendering{0};				// the render block is reading it
static VoiceRing *s_capturing;
static bool s_tapped;
static dispatch_source_t s_tone;

static void MakeEngine(double rate)
{
	if (s_engine) return;
	s_rate = rate;
	s_engine = [AVAudioEngine new];
	AVAudioFormat *voice = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:1];
	s_source = [[AVAudioSourceNode alloc] initWithFormat:voice renderBlock:^OSStatus(BOOL *silence, const AudioTimeStamp *, AVAudioFrameCount frames, AudioBufferList *out) {
		float *dst = (float *)out->mBuffers[0].mData;
		s_rendering++;
		VoiceRing *r = s_playing.load();
		if (!r || !r->size)
		{
			memset(dst, 0, frames * sizeof(float));
			*silence = YES;
			s_rendering--;
			return noErr;
		}
		uint32_t at = r->cursor.load() & ~1u;
		const float gain = r->gain.load() / 32768.0f;
		int peak = 0;
		for (AVAudioFrameCount i = 0; i < frames; i++)
		{
			int16_t s;
			memcpy(&s, r->data + at, 2);
			dst[i] = s * gain;
			peak = std::max(peak, abs((int)s));
			at = (at + 2) % r->size;
		}
		r->cursor = at;
		if (peak > r->peak.load()) r->peak = peak;
		s_rendering--;
		return noErr;
	}];
	[s_engine attachNode:s_source];
	[s_engine connect:s_source to:s_engine.mainMixerNode format:voice];
	if (getenv("MACPORT_VOICE_TEST"))	// Mac tests: how loud the others' voices play (never what they say)
	{
		static dispatch_source_t t;	// kept: a source nobody holds goes away
		t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
		dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 10);
		dispatch_source_set_event_handler(t, ^{
			if (VoiceRing *r = s_playing.load()) fprintf(stderr, "[voice] test: playing, peak %d of 32767\n", r->peak.exchange(0));
		});
		dispatch_resume(t);
	}
}

static bool StartEngine()
{
	if (s_engine.running) return true;
	NSError *error = nil;
	[s_engine prepare];
	if (![s_engine startAndReturnError:&error])
	{
		fprintf(stderr, "[voice] audio didn't start (%s)\n", error.localizedDescription.UTF8String);
		return false;
	}
	fprintf(stderr, "[voice] audio started (%.0f Hz voice)\n", s_rate);
	return true;
}
static void StopEngineIfIdle()
{
	if (s_engine.running && !s_playing.load() && !s_capturing)
	{
		[s_engine stop];
		fprintf(stderr, "[voice] audio stopped\n");
	}
}

bool voice_playback_start(VoiceRing *ring, double rate)
{
	MakeEngine(rate);
	VoiceRing *expected = nullptr;
	if (!s_playing.compare_exchange_strong(expected, ring)) return expected == ring;
	if (StartEngine()) return true;
	s_playing = nullptr;
	return false;
}
void voice_playback_stop(VoiceRing *ring)
{
	VoiceRing *expected = ring;
	if (!s_playing.compare_exchange_strong(expected, nullptr)) return;
	while (s_rendering.load()) usleep(500);	// the render block is done with the ring
	StopEngineIfIdle();
}

static void Write(VoiceRing *r, const int16_t *samples, uint32_t count)
{
	if (!r->size) return;
	uint32_t at = r->cursor.load();
	for (uint32_t i = 0; i < count; i++)
	{
		memcpy(r->data + at, &samples[i], 2);
		at = (at + 2) % r->size;
	}
	r->cursor = at;
}

bool voice_capture_start(VoiceRing *ring, double rate)
{
	if (s_capturing) return s_capturing == ring;
	MakeEngine(rate);
	if (ToneHz() > 0)	// Mac tests: a tone, 20 ms at a time on a queue of its own
	{
		s_capturing = ring;
		__block double phase = 0;
		s_tone = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
		dispatch_source_set_timer(s_tone, dispatch_time(DISPATCH_TIME_NOW, 0), 20 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
		dispatch_source_set_event_handler(s_tone, ^{
			int16_t block[1024];
			const uint32_t n = (uint32_t)std::min(rate * 0.02, 1024.0);
			for (uint32_t i = 0; i < n; i++)
			{
				block[i] = (int16_t)(12000 * sin(phase));
				phase = fmod(phase + 2 * M_PI * ToneHz() / rate, 2 * M_PI);
			}
			Write(ring, block, n);
		});
		dispatch_resume(s_tone);
		fprintf(stderr, "[voice] capture: a %d Hz test tone\n", ToneHz());
		return true;
	}
	AVAudioInputNode *input = s_engine.inputNode;
	AVAudioFormat *hw = [input outputFormatForBus:0];
	AVAudioFormat *want = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:rate channels:1 interleaved:YES];
	if (!hw || hw.sampleRate <= 0 || !want)
	{
		fprintf(stderr, "[voice] capture: no microphone\n");
		return false;
	}
	AVAudioConverter *conv = [[AVAudioConverter alloc] initFromFormat:hw toFormat:want];
	[input installTapOnBus:0 bufferSize:1024 format:hw block:^(AVAudioPCMBuffer *buffer, AVAudioTime *) {
		const AVAudioFrameCount room = (AVAudioFrameCount)ceil(buffer.frameLength * rate / hw.sampleRate) + 16;
		AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:want frameCapacity:room];
		__block bool given = false;
		NSError *error = nil;
		[conv convertToBuffer:out error:&error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount, AVAudioConverterInputStatus *status) {
			if (given) { *status = AVAudioConverterInputStatus_NoDataNow; return nil; }
			given = true;
			*status = AVAudioConverterInputStatus_HaveData;
			return buffer;
		}];
		if (out.frameLength && out.int16ChannelData) Write(ring, out.int16ChannelData[0], out.frameLength);
	}];
	s_tapped = true;
	s_capturing = ring;
	if (!StartEngine())
	{
		voice_capture_stop(ring);
		return false;
	}
	fprintf(stderr, "[voice] capture: the microphone (%.0f Hz, %u channel%s)\n", hw.sampleRate, (unsigned)hw.channelCount, hw.channelCount == 1 ? "" : "s");
	return true;
}

void voice_capture_stop(VoiceRing *ring)
{
	if (s_capturing != ring) return;
	if (s_tone)
	{
		dispatch_source_cancel(s_tone);
		s_tone = nil;
		usleep(25000);	// its last block written
	}
	if (s_tapped)
	{
		[s_engine.inputNode removeTapOnBus:0];
		s_tapped = false;
	}
	s_capturing = nullptr;
	StopEngineIfIdle();
	fprintf(stderr, "[voice] capture stopped\n");
}

static std::atomic<bool> s_pushToTalk{false};
void voice_push_to_talk(bool held) { s_pushToTalk = held; }
extern "C" __attribute__((visibility("default"))) int compat_VoicePushToTalk(void) { return s_pushToTalk.load() ? 1 : 0; }

// 2026-11-02 (game batch 120; the user: the microphone turned on in the launcher "can't be toggled in-game and causes
// background noise"): the game's capture mode. It was off / push to talk / open from the HUD's mic button; since game
// batch 124 always push to talk: the launcher's Talk Mode picks holding Talk or tapping it on and off (a latched push to
// talk, never the voice-activated mode that sent the room's noise), and the microphone itself is the launcher's switch.
static std::atomic<int> s_talkMode{-1}, s_micGeneration{0};
extern "C" __attribute__((visibility("default"))) int compat_VoiceMicMode(void) { return VOICE_MIC_PUSH; }
extern "C" __attribute__((visibility("default"))) int compat_VoiceMicGeneration(void) { return s_micGeneration.load(); }
extern "C" __attribute__((visibility("default"))) int compat_VoiceTalkMode(void)
{
	int mode = s_talkMode.load();
	if (mode < 0)
	{
		mode = [NSUserDefaults.standardUserDefaults integerForKey:@"voiceTalkMode"] == VOICE_TALK_TOGGLE ? VOICE_TALK_TOGGLE : VOICE_TALK_PUSH;
		s_talkMode = mode;
	}
	return mode;
}
void voice_set_talk_mode(int mode)
{
	mode = mode == VOICE_TALK_TOGGLE ? VOICE_TALK_TOGGLE : VOICE_TALK_PUSH;
	s_talkMode = mode;
	[NSUserDefaults.standardUserDefaults setInteger:mode forKey:@"voiceTalkMode"];
	s_pushToTalk = false;
	s_micGeneration++;
	fprintf(stderr, "[voice] talk mode: %s\n", voice_talk_mode_name(mode));
}
const char *voice_talk_mode_name(int mode) { return mode == VOICE_TALK_TOGGLE ? "Toggle" : "Push to talk"; }
extern "C" __attribute__((visibility("default"))) void compat_VoiceTalkToggle(void)
{
	const bool on = !s_pushToTalk.load();
	s_pushToTalk = on;
	fprintf(stderr, "[voice] talking: %s\n", on ? "on" : "off");
}
void voice_talk_reset(void) { s_pushToTalk = false; }

const int kVoiceRanges[4] = { 0, 25, 50, 100 };
static std::atomic<int> s_range{-1};
extern "C" __attribute__((visibility("default"))) int compat_VoiceRange(void)
{
	int metres = s_range.load();
	if (metres < 0)
	{
		id saved = [NSUserDefaults.standardUserDefaults objectForKey:@"voiceRange"];
		metres = [saved isKindOfClass:NSNumber.class] ? std::clamp([saved intValue], 0, 1000) : 50;
		s_range = metres;
	}
	return metres;
}
void voice_set_range(int metres)
{
	s_range = std::clamp(metres, 0, 1000);
	[NSUserDefaults.standardUserDefaults setInteger:s_range.load() forKey:@"voiceRange"];
	fprintf(stderr, "[voice] range: %d m\n", s_range.load());
}

extern "C" __attribute__((visibility("default"))) int compat_VoiceMicOn(void)
{
	if (ToneHz() > 0) return 1;
	if (![NSUserDefaults.standardUserDefaults boolForKey:@"voiceMic"]) return 0;
#if TARGET_OS_IPHONE
	return AVAudioSession.sharedInstance.recordPermission == AVAudioSessionRecordPermissionGranted ? 1 : 0;
#else
	return 1;
#endif
}

// ---------------------------------------------------------------- who is talking (2026-11-13, game batch 154)
static std::mutex s_talkersLock;
static std::string s_talkers;						// as last handed to the window
static std::atomic<double> s_talkersAt{0};			// the game's last call (uptime, s)
static std::atomic<bool> s_talkersWatched{false};
static double UptimeSeconds() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
// main queue, while a list is up: once the game stops renewing it (out of the session, a loading screen), it goes
static void WatchTalkers()
{
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 2)), dispatch_get_main_queue(), ^{
		{
			std::lock_guard<std::mutex> g(s_talkersLock);
			if (s_talkers.empty()) { s_talkersWatched = false; return; }
			if (UptimeSeconds() - s_talkersAt.load() < 1.0) { WatchTalkers(); return; }
			s_talkers.clear();
		}
		s_talkersWatched = false;
		macwin_set_talkers("");
	});
}
extern "C" __attribute__((visibility("default"))) void compat_VoiceTalkers(const char *utf8)
{
	s_talkersAt = UptimeSeconds();
	const char *list = utf8 ? utf8 : "";
	{
		std::lock_guard<std::mutex> g(s_talkersLock);
		if (s_talkers == list) return;
		s_talkers = list;
	}
	macwin_set_talkers(list);
	if (*list && !s_talkersWatched.exchange(true)) WatchTalkers();
}
