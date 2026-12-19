// CoreAudio output for the macOS audio mixer device (see compat/include/macport/macport_audio.h):
// the default output AudioUnit pulling interleaved float32 from the game's render callback.
//
// 2026-10-25: iOS stops the output unit for an interruption (a call, the Clock app's timer or alarm, Siri, another
// app's non-mixable audio) and nothing started it again: the game's mixer waited on its callback and the game froze
// (game batch 86 now mixes on its own clock meanwhile). The one stream is kept here so the app (user32_uikit.mm)
// can start it again when the interruption ends, and build a new unit after the media server resets.
#include <AudioToolbox/AudioToolbox.h>
#include <atomic>
#include <mutex>
#include <pthread.h>
#include <thread>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <macport/macport_audio.h>

struct MacAudioStream
{
	AudioUnit unit;
	macport_audio_render_fn render;
	void *user;
	unsigned rate, channels;
	bool started;							// the game started it (and hasn't stopped it)
	std::atomic<uint64_t> lastRenderMs;	// the callback's last run (uptime ms), to see a unit that stopped
};

static std::mutex s_lock;				// the stream's unit, against a restart from the main thread
static MacAudioStream *s_stream;

static uint64_t NowMs() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull; }

static OSStatus RenderCallback(void *ref, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32 frames, AudioBufferList *io)
{
	MacAudioStream *s = (MacAudioStream *)ref;
	s->lastRenderMs.store(NowMs(), std::memory_order_relaxed);
	float *out = (float *)io->mBuffers[0].mData;
	if (out) s->render(s->user, out, frames);
	return noErr;
}

// A new output unit for the stream's format and callback (at open, and after the media server reset)
static OSStatus MakeUnit(MacAudioStream *s)
{
	AudioComponentDescription desc;
	memset(&desc, 0, sizeof(desc));
	desc.componentType = kAudioUnitType_Output;
#if MACPORT_IOS
	desc.componentSubType = kAudioUnitSubType_RemoteIO;	// the audio session is set up at launch (user32_uikit.mm)
#else
	desc.componentSubType = kAudioUnitSubType_DefaultOutput;
#endif
	desc.componentManufacturer = kAudioUnitManufacturer_Apple;
	AudioComponent comp = AudioComponentFindNext(NULL, &desc);
	if (!comp) { fprintf(stderr, "macaudio: no default output unit\n"); return -1; }
	OSStatus err = AudioComponentInstanceNew(comp, &s->unit);
	if (err != noErr) { s->unit = NULL; return err; }

	AudioStreamBasicDescription fmt;
	memset(&fmt, 0, sizeof(fmt));
	fmt.mSampleRate = s->rate;
	fmt.mFormatID = kAudioFormatLinearPCM;
	fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
	fmt.mChannelsPerFrame = s->channels;
	fmt.mBitsPerChannel = 32;
	fmt.mFramesPerPacket = 1;
	fmt.mBytesPerFrame = 4 * s->channels;
	fmt.mBytesPerPacket = fmt.mBytesPerFrame;
	err = AudioUnitSetProperty(s->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, sizeof(fmt));

	AURenderCallbackStruct cb;
	cb.inputProc = RenderCallback;
	cb.inputProcRefCon = s;
	if (err == noErr) err = AudioUnitSetProperty(s->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));
	if (err == noErr) err = AudioUnitInitialize(s->unit);
	if (err != noErr)
	{
		fprintf(stderr, "macaudio: output unit setup failed (%d)\n", (int)err);
		AudioComponentInstanceDispose(s->unit);
		s->unit = NULL;
	}
	return err;
}

static bool Running(AudioUnit unit)
{
	UInt32 running = 0, size = sizeof(running);
	return unit && AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size) == noErr && running;
}

extern "C" {

void *macport_audio_open(unsigned rate, unsigned channels, macport_audio_render_fn render, void *user)
{
	MacAudioStream *s = new MacAudioStream();
	s->render = render;
	s->user = user;
	s->rate = rate;
	s->channels = channels;
	// [macport] batch 166: no unit yet is no failure. iOS refuses one while the audio session is interrupted (a call, an
	// alarm, the app sent to the background while loading): the game quit at its start with "Error initializing audio
	// mixer". The stream is kept without a unit and macport_audio_resume makes one when the app is back.
	OSStatus err = MakeUnit(s);
	if (err != noErr)
		fprintf(stderr, "[macport] audio: no output unit yet (%d); made when the app is active again\n", (int)err);
	std::lock_guard<std::mutex> g(s_lock);
	s_stream = s;
	return s;
}

// MACPORT_AUDIO_STALL_TEST=<at>,<for> (seconds; a test, Mac or phone): the output unit stopped <at> s after the game
// starts it, for <for> s, as an interruption stops it on the phone, then started again as the app does when it ends
static void StartStallTest()
{
	const char *env = getenv("MACPORT_AUDIO_STALL_TEST");
	double at = 0, length = 0;
	if (!env || sscanf(env, "%lf,%lf", &at, &length) != 2 || length <= 0) return;
	std::thread([at, length] {
		pthread_setname_np("macport audio stall test");
		usleep((useconds_t)(at * 1e6));
		{
			std::lock_guard<std::mutex> g(s_lock);
			if (s_stream && s_stream->unit) AudioOutputUnitStop(s_stream->unit);
		}
		fprintf(stderr, "[macport] audio: stall test: output stopped for %.0f s\n", length);
		usleep((useconds_t)(length * 1e6));
		macport_audio_resume(0, "stall test over");
	}).detach();
}

int macport_audio_start(void *stream)
{
	MacAudioStream *s = (MacAudioStream *)stream;
	if (!s) return 0;
	static bool s_testStarted;
	if (!s_testStarted) { s_testStarted = true; StartStallTest(); }
	std::lock_guard<std::mutex> g(s_lock);
	s->started = true;
	s->lastRenderMs = NowMs();
	OSStatus err = s->unit ? AudioOutputUnitStart(s->unit) : -1;
	if (err != noErr) fprintf(stderr, "[macport] audio: output didn't start (%d); trying again later\n", (int)err);
	return err == noErr;
}

void macport_audio_stop(void *stream)
{
	MacAudioStream *s = (MacAudioStream *)stream;
	if (!s) return;
	std::lock_guard<std::mutex> g(s_lock);
	s->started = false;
	if (s->unit) AudioOutputUnitStop(s->unit);
}

void macport_audio_close(void *stream)
{
	MacAudioStream *s = (MacAudioStream *)stream;
	if (!s) return;
	std::lock_guard<std::mutex> g(s_lock);
	if (s_stream == s) s_stream = NULL;
	if (s->unit)
	{
		AudioUnitUninitialize(s->unit);
		AudioComponentInstanceDispose(s->unit);
	}
	delete s;
}

// Whether the game's output unit needs macport_audio_resume: started by the game, and stopped or silent for 1.5 s
int macport_audio_needs_resume(void)
{
	std::lock_guard<std::mutex> g(s_lock);
	MacAudioStream *s = s_stream;
	if (!s || !s->started) return 0;
	return !Running(s->unit) || NowMs() - s->lastRenderMs.load(std::memory_order_relaxed) >= 1500;
}

// The app (main thread): the game's output unit going again, if the game started it and it isn't running, or runs
// with no callback for 1.5 s (a route that went away under it). `rebuild`: the media server was reset, the old unit
// is dead: a new one. Returns 1 when it's running (or the game hasn't started it), 0 when starting failed.
int macport_audio_resume(int rebuild, const char *why)
{
	std::lock_guard<std::mutex> g(s_lock);
	MacAudioStream *s = s_stream;
	if (!s || !s->started) return 1;
	if (rebuild || !s->unit)	// batch 166: also when the open couldn't make one
	{
		if (s->unit)
		{
			AudioOutputUnitStop(s->unit);
			AudioUnitUninitialize(s->unit);
			AudioComponentInstanceDispose(s->unit);
			s->unit = NULL;
		}
		if (MakeUnit(s) != noErr) return 0;
		fprintf(stderr, "[macport] audio: new output unit (%s)\n", why);
	}
	const bool running = Running(s->unit);
	const uint64_t silentMs = NowMs() - s->lastRenderMs.load(std::memory_order_relaxed);
	if (running && silentMs < 1500) return 1;
	if (running) AudioOutputUnitStop(s->unit);	// running, but no callbacks
	OSStatus err = AudioOutputUnitStart(s->unit);
	if (err == noErr) s->lastRenderMs = NowMs();	// a fresh 1.5 s before it counts as silent again
	fprintf(stderr, "[macport] audio: output %s (%s; %s, no callback for %llu ms)%s\n", err == noErr ? "started again" : "didn't start",
	        why, running ? "was running" : "was stopped", (unsigned long long)silentMs, err == noErr ? "" : " - trying again later");
	return err == noErr;
}

} // extern "C"
