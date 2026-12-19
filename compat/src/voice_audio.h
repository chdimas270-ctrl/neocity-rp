// Voice chat's audio (2026-11-01, game batch 115): the rings dsound_voice.cpp's DirectSound buffers share with the audio
// engine (voice_audio.mm). 16-bit mono samples at the voice's rate.
#pragma once
#include <atomic>
#include <stdint.h>

struct VoiceRing
{
	uint8_t *data = nullptr;
	uint32_t size = 0;
	std::atomic<uint32_t> cursor{0};	// capture: where the next sample goes; playback: the next byte played
	std::atomic<float> gain{1.0f};		// playback
	std::atomic<int> peak{0};			// playback, Mac tests: the loudest sample since the last look
};

bool voice_playback_start(VoiceRing *ring, double rate);	// the engine plays it (one ring at a time)
void voice_playback_stop(VoiceRing *ring);				// back once the engine has let go of it
bool voice_capture_start(VoiceRing *ring, double rate);	// the microphone (or a Mac test's tone) fills it
void voice_capture_stop(VoiceRing *ring);
extern "C" int compat_VoiceMicOn(void);					// the player turned the microphone on (and iOS allowed it)
void voice_push_to_talk(bool held);						// the touch screen's Talk button (the game reads compat_VoicePushToTalk)
extern "C" int compat_VoicePushToTalk(void);			// talking: Talk held, or toggled on
// 2026-11-02 (game batch 120): the game's capture mode. Since game batch 124 always push to talk (1): a toggle latches it
enum { VOICE_MIC_OFF = 0, VOICE_MIC_PUSH = 1, VOICE_MIC_OPEN = 2 };
extern "C" int compat_VoiceMicMode(void);
extern "C" int compat_VoiceMicGeneration(void);			// changes with the talk mode (the game applies its settings again)
// 2026-11-03 (game batch 124; the user: "Switch between push to voice chat and a toggle in the launcher settings in GTA
// Online section and not 2 buttons in the game"): launcher › Settings › GTA Online › Talk Mode, NSUserDefaults
// "voiceTalkMode". Push to talk: Talk (N on a keyboard) held; toggle: a tap starts talking, the next one stops.
enum { VOICE_TALK_PUSH = 0, VOICE_TALK_TOGGLE = 1 };
extern "C" int compat_VoiceTalkMode(void);
void voice_set_talk_mode(int mode);
const char *voice_talk_mode_name(int mode);				// "Push to talk", "Toggle"
extern "C" void compat_VoiceTalkToggle(void);			// toggle mode's tap (the HUD's Talk, the game's N): talking on / off
void voice_talk_reset(void);							// the session ended: a toggle doesn't stay on for the next one
// 2026-11-03 (game batch 124; the user: "Proximity based voice chat"): launcher › Settings › GTA Online › Voice Range,
// NSUserDefaults "voiceRange": how far the others are heard, in metres (they fade out towards it); 0 = everyone
extern "C" int compat_VoiceRange(void);
void voice_set_range(int metres);
extern const int kVoiceRanges[4];						// the launcher's choices: 0 (everyone), 25, 50 (the default), 100
// 2026-11-13 (game batch 154; the Chinese players: "an indicator showing who is currently speaking in the match ... a small
// voice/microphone icon in the top-right corner together with the player's name"): the game's list of those talking, every
// frame of a session (NetworkVoice.cpp: '\n' after each name, "\1" before the local player's); the window shows it
// (macwin_set_talkers). A list nobody renews for a second (the session ended) goes.
extern "C" void compat_VoiceTalkers(const char *utf8);
