// The audio output behind macport_audio.h on Android: an AAudio stream pulling float frames from the game's mixer.
#include <aaudio/AAudio.h>
#include <macport/macport_audio.h>

#include <atomic>
#include <mutex>
#include <stdio.h>
#include <stdlib.h>

struct AndroidAudioStream
{
	AAudioStream *stream = nullptr;
	macport_audio_render_fn render = nullptr;
	void *user = nullptr;
	unsigned rate = 0, channels = 0;
	bool started = false;			// the game started it (and hasn't stopped it)
	std::atomic<bool> lost{false};	// the output device went away: open a new stream
};

static std::mutex s_lock;
static AndroidAudioStream *s_stream;

static aaudio_data_callback_result_t DataCallback(AAudioStream *, void *user, void *audioData, int32_t frames)
{
	AndroidAudioStream *s = (AndroidAudioStream *)user;
	s->render(s->user, (float *)audioData, (unsigned)frames);
	return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

static void ErrorCallback(AAudioStream *, void *user, aaudio_result_t error)
{
	fprintf(stderr, "[macport] audio: stream error %s\n", AAudio_convertResultToText(error));
	((AndroidAudioStream *)user)->lost.store(true);
}

static bool MakeStream(AndroidAudioStream *s)
{
	AAudioStreamBuilder *b = nullptr;
	if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) return false;
	AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_FLOAT);
	AAudioStreamBuilder_setChannelCount(b, (int32_t)s->channels);
	AAudioStreamBuilder_setSampleRate(b, (int32_t)s->rate);
	AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
	AAudioStreamBuilder_setDataCallback(b, DataCallback, s);
	AAudioStreamBuilder_setErrorCallback(b, ErrorCallback, s);
	const aaudio_result_t r = AAudioStreamBuilder_openStream(b, &s->stream);
	AAudioStreamBuilder_delete(b);
	if (r != AAUDIO_OK)
	{
		fprintf(stderr, "[macport] audio: can't open %u Hz, %u channels: %s\n", s->rate, s->channels, AAudio_convertResultToText(r));
		s->stream = nullptr;
		return false;
	}
	s->lost.store(false);
	return true;
}

extern "C" {

void *macport_audio_open(unsigned rate, unsigned channels, macport_audio_render_fn render, void *user)
{
	AndroidAudioStream *s = new AndroidAudioStream();
	s->rate = rate;
	s->channels = channels;
	s->render = render;
	s->user = user;
	if (!MakeStream(s)) { delete s; return nullptr; }
	std::lock_guard<std::mutex> hold(s_lock);
	s_stream = s;
	return s;
}

int macport_audio_start(void *stream)
{
	AndroidAudioStream *s = (AndroidAudioStream *)stream;
	std::lock_guard<std::mutex> hold(s_lock);
	s->started = true;
	return s->stream && AAudioStream_requestStart(s->stream) == AAUDIO_OK;
}

void macport_audio_stop(void *stream)
{
	AndroidAudioStream *s = (AndroidAudioStream *)stream;
	std::lock_guard<std::mutex> hold(s_lock);
	s->started = false;
	if (s->stream) AAudioStream_requestStop(s->stream);
}

void macport_audio_close(void *stream)
{
	AndroidAudioStream *s = (AndroidAudioStream *)stream;
	std::lock_guard<std::mutex> hold(s_lock);
	if (s->stream) AAudioStream_close(s->stream);
	if (s_stream == s) s_stream = nullptr;
	delete s;
}

int macport_audio_resume(int rebuild, const char *why)
{
	std::lock_guard<std::mutex> hold(s_lock);
	AndroidAudioStream *s = s_stream;
	if (!s || !s->started) return 0;
	if (rebuild || s->lost.load() || !s->stream)
	{
		if (s->stream) AAudioStream_close(s->stream);
		s->stream = nullptr;
		if (!MakeStream(s)) return 0;
	}
	fprintf(stderr, "[macport] audio: starting again (%s)\n", why ? why : "");
	return AAudioStream_requestStart(s->stream) == AAUDIO_OK;
}

int macport_audio_needs_resume(void)
{
	std::lock_guard<std::mutex> hold(s_lock);
	return s_stream && s_stream->started && s_stream->lost.load();
}

// The activity went to the background / came back (macwin_android.cpp)
void macport_audio_pause_for_background(int paused)
{
	std::lock_guard<std::mutex> hold(s_lock);
	if (!s_stream || !s_stream->stream || !s_stream->started) return;
	if (paused) AAudioStream_requestPause(s_stream->stream);
	else AAudioStream_requestStart(s_stream->stream);
}

} // extern "C"
