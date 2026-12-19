// User music for the game's Self Radio (2026-10-25, game batch 86: the macOS reader in wmfstreamreader.h). The PC
// decodes the files in Documents\Rockstar Games\GTA V\User Music with Media Foundation; here AudioToolbox's
// ExtAudioFile does: MP3, AAC / M4A, WAV as on the PC, and FLAC, ALAC, AIFF and CAF besides (not WMA). The radio gets
// what the PC reader gave it: interleaved 16-bit stereo at the file's own rate (a mono file comes out on both sides;
// the PC turned those down).
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <algorithm>
#include <cstdlib>

#include "paths.h"

namespace {

struct MediaFile
{
	ExtAudioFileRef file;
	double rate;			// the output's frames per second (the file's, at most 48 kHz)
	double fileRate;		// 2026-11-05: the file's (ExtAudioFileSeek counts its frames, not the output's)
	int64_t frames;			// the file's length, frames (an estimate for some MP3s)
	int64_t position;		// the next frame read
	bool logged;			// its first read went to the log
	int64_t skipped;		// frames skipped over damaged audio
	int64_t damageFrom;		// where the damage being skipped began (with inDamage)
	OSStatus damageErr;
	bool inDamage;
	bool broken;			// too much of it: the rest of the track is silence
};

void CopyString(CFDictionaryRef info, const char *key, char *out, int size)
{
	if (!out || size <= 0) return;
	out[0] = 0;
	if (!info) return;
	CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
	CFTypeRef v = CFDictionaryGetValue(info, k);
	CFRelease(k);
	if (v && CFGetTypeID(v) == CFStringGetTypeID()) CFStringGetCString((CFStringRef)v, out, size, kCFStringEncodingUTF8);
}

} // namespace

extern "C" {

// Opens a user track (its Windows-style path, UTF-8, as the game has it). Returns NULL if AudioToolbox can't decode
// it; else rate, channels (2), length in ms, and its artist and title tags ("" when it has none).
__attribute__((visibility("default"))) void *compat_MediaOpen(const char *winPathUtf8, int *rate, int *channels, int *lengthMs,
                                                              char *artist, int artistSize, char *title, int titleSize)
{
	const std::string path = compat::MapPath(winPathUtf8);
	CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path.c_str(), (CFIndex)path.size(), false);
	if (!url) return NULL;
	ExtAudioFileRef file = NULL;
	OSStatus err = ExtAudioFileOpenURL(url, &file);
	CFRelease(url);
	if (err != noErr || !file)
	{
		fprintf(stderr, "[macport] user music: can't open %s (%d)\n", path.c_str(), (int)err);
		return NULL;
	}
	AudioStreamBasicDescription in = {};
	UInt32 size = sizeof(in);
	err = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &in);
	SInt64 frames = 0;
	size = sizeof(frames);
	if (err == noErr) err = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
	if (err != noErr || in.mSampleRate < 8000 || in.mChannelsPerFrame < 1)
	{
		fprintf(stderr, "[macport] user music: %s isn't audio it can play (%d)\n", path.c_str(), (int)err);
		ExtAudioFileDispose(file);
		return NULL;
	}
	if (frames <= 0)	// 2026-11-05: a stream that doesn't say its length (some FLAC encoders): the file's own estimate
	{
		AudioFileID af0 = NULL;
		UInt32 s0 = sizeof(af0);
		Float64 seconds = 0;
		if (ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &s0, &af0) == noErr && af0)
		{
			s0 = sizeof(seconds);
			if (AudioFileGetProperty(af0, kAudioFilePropertyEstimatedDuration, &s0, &seconds) == noErr && seconds > 0)
				frames = (SInt64)(seconds * in.mSampleRate);
		}
	}
	AudioStreamBasicDescription out = {};
	// 2026-11-05 (testers: "Self radio ... FLAC music files it no longer recognizes"): hi-res FLAC (88.2-192 kHz) comes
	// out at 48 kHz, the rate the game's mixer and the PC's tracks have (it was the file's own up to 192 kHz)
	out.mSampleRate = in.mSampleRate <= 48000 ? in.mSampleRate : 48000;
	out.mFormatID = kAudioFormatLinearPCM;
	out.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
	out.mChannelsPerFrame = 2;
	out.mBitsPerChannel = 16;
	out.mFramesPerPacket = 1;
	out.mBytesPerFrame = 4;
	out.mBytesPerPacket = 4;
	err = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(out), &out);
	if (err != noErr)
	{
		fprintf(stderr, "[macport] user music: no 16-bit stereo from %s (%d)\n", path.c_str(), (int)err);
		ExtAudioFileDispose(file);
		return NULL;
	}
	if (in.mChannelsPerFrame == 1)
	{
		// the converter's default for 1 -> 2 is the left side only: the one channel to both
		SInt32 map[2] = { 0, 0 };
		AudioConverterRef conv = NULL;
		size = sizeof(conv);
		if (ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &conv) == noErr && conv)
		{
			AudioConverterSetProperty(conv, kAudioConverterChannelMap, sizeof(map), map);
			CFArrayRef none = NULL;	// tell ExtAudioFile the converter changed
			ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, sizeof(none), &none);
		}
	}
	if (artist && artistSize > 0) artist[0] = 0;
	if (title && titleSize > 0) title[0] = 0;
	AudioFileID af = NULL;
	size = sizeof(af);
	if (ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &size, &af) == noErr && af)
	{
		CFDictionaryRef info = NULL;
		size = sizeof(info);
		if (AudioFileGetProperty(af, kAudioFilePropertyInfoDictionary, &size, &info) == noErr && info)
		{
			CopyString(info, kAFInfoDictionary_Artist, artist, artistSize);
			CopyString(info, kAFInfoDictionary_Title, title, titleSize);
			CFRelease(info);
		}
	}
	MediaFile *m = new MediaFile();
	m->file = file;
	m->rate = out.mSampleRate;
	m->fileRate = in.mSampleRate;
	m->frames = (int64_t)(frames * out.mSampleRate / in.mSampleRate);	// in output frames, as reads and seeks count them
	fprintf(stderr, "[macport] user music: %s: %.0f Hz, %u channel%s, %.1f s, \"%s\" by \"%s\"\n", path.c_str(), in.mSampleRate,
	        (unsigned)in.mChannelsPerFrame, in.mChannelsPerFrame == 1 ? "" : "s", frames / in.mSampleRate, title ? title : "", artist ? artist : "");
	if (rate) *rate = (int)lround(out.mSampleRate);
	if (channels) *channels = 2;
	if (lengthMs) *lengthMs = (int)(frames * 1000 / in.mSampleRate);
	return m;
}

// Up to `frames` frames into `out` (16-bit stereo); returns the frames read, 0 at the end, -1 without a file.
// 2026-11-01: damaged audio (a DJ-site MP3 rip on a tester's iPhone 13: the MP3 decoder's 'bada', after which every
// read fails) is skipped a quarter second at a time, as Media Foundation steps over bad frames on the PC; after 5 s of
// it the track ends (0: the radio plays silence to the track's length, as at its real end).
__attribute__((visibility("default"))) int compat_MediaRead(void *media, void *out, int frames)
{
	MediaFile *m = (MediaFile *)media;
	if (!m || frames <= 0) return m ? 0 : -1;
	if (m->broken) return 0;
	int total = 0;
	while (total < frames)
	{
		AudioBufferList abl;
		abl.mNumberBuffers = 1;
		abl.mBuffers[0].mNumberChannels = 2;
		abl.mBuffers[0].mDataByteSize = (UInt32)(frames - total) * 4;
		abl.mBuffers[0].mData = (char *)out + total * 4;
		UInt32 n = (UInt32)(frames - total);
		OSStatus err = ExtAudioFileRead(m->file, &n, &abl);
		if (err != noErr)
		{
			if (total) break;	// what was read first; the next call meets the damage
			if (!m->inDamage)
			{
				m->inDamage = true;
				m->damageFrom = m->position;
				m->damageErr = err;
			}
			const int64_t to = m->position + (int64_t)(m->rate / 4);
			m->skipped += to - m->position;
			if (m->skipped > (int64_t)(m->rate * 5) || (m->frames > 0 && to >= m->frames) ||
			    ExtAudioFileSeek(m->file, (SInt64)(to * m->fileRate / m->rate)) != noErr)
			{
				fprintf(stderr, "[macport] user music: damaged audio from %.1f s (%d), the track ends there\n", m->damageFrom / m->rate, (int)err);
				m->broken = true;
				return 0;
			}
			m->position = to;
			continue;
		}
		if (n == 0) break;	// the end
		if (m->inDamage)
		{
			fprintf(stderr, "[macport] user music: damaged audio from %.1f s to %.2f s skipped (%d)\n", m->damageFrom / m->rate,
			        m->position / m->rate, (int)m->damageErr);
			m->inDamage = false;
		}
		total += (int)n;
	}
	if (!m->logged && total > 0)	// the first block's loudest sample: decoded sound, not silence
	{
		m->logged = true;
		int peak = 0;
		for (int i = 0; i < total * 2; i++) peak = std::max(peak, std::abs((int)((const int16_t *)out)[i]));
		fprintf(stderr, "[macport] user music: decoding at %.1f s, first %d frames peak %d of 32767\n", m->position / m->rate, total, peak);
	}
	m->position += total;
	return total;
}

__attribute__((visibility("default"))) void compat_MediaSeek(void *media, int ms)
{
	MediaFile *m = (MediaFile *)media;
	if (!m) return;
	int64_t frame = (int64_t)((double)(ms > 0 ? ms : 0) * m->rate / 1000.0);
	if (m->frames > 0 && frame > m->frames) frame = m->frames;
	if (ExtAudioFileSeek(m->file, (SInt64)(frame * m->fileRate / m->rate)) == noErr) m->position = frame;	// in the file's frames
}

// where reading is, ms
__attribute__((visibility("default"))) int compat_MediaPosition(void *media)
{
	MediaFile *m = (MediaFile *)media;
	return m ? (int)(m->position * 1000 / m->rate) : -1;
}

__attribute__((visibility("default"))) void compat_MediaClose(void *media)
{
	MediaFile *m = (MediaFile *)media;
	if (!m) return;
	ExtAudioFileDispose(m->file);
	delete m;
}

} // extern "C"
