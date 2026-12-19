// Audio output for the native macOS build (implemented in compat/src/macaudio.c with AudioToolbox).
// Kept as a narrow C API so rage translation units never include Apple framework headers.
#pragma once
#ifdef __cplusplus
extern "C" {
#endif

// Called on CoreAudio's output thread: fill `frames` interleaved float frames.
typedef void (*macport_audio_render_fn)(void *user, float *out, unsigned frames);

// Opens the default output device for interleaved float32 at `rate` Hz with `channels` channels.
// CoreAudio converts to the device's rate and layout. Returns NULL on failure.
void *macport_audio_open(unsigned rate, unsigned channels, macport_audio_render_fn render, void *user);
int macport_audio_start(void *stream);
void macport_audio_stop(void *stream);
void macport_audio_close(void *stream);
// The app side (compat, main thread; iOS interruptions): start the open stream's unit again if the game started it and
// it stopped or went silent; `rebuild` makes a new unit first (the media server was reset). 1: running, 0: failed.
int macport_audio_resume(int rebuild, const char *why);
int macport_audio_needs_resume(void);

#ifdef __cplusplus
}
#endif
