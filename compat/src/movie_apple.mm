// Movies for the game's Bink player (rage bink/movie.cpp, game batch 62). The port has no Bink decoder (RAD's library
// is Windows/console only), so the movies are converted ahead of time (tools/convert_movies.sh: Bink 1 and Bink 2 ->
// HEVC + AAC, with Librempeg's decoders) and read here with AVFoundation, which decodes HEVC in hardware:
// <DataDir>/movies/<name>.mp4 (or the app bundle's movies/<name>.mp4), <name> being the movie's file name without its
// folder or extension (lester1b_1). A movie without one fails to open as before (the TV or screen stays black).
//
// The planes are Bink's: Y, then Cr and Cb at half size. The conversion keeps the samples (yuv420p in, yuv420p out),
// so the game's own YCrCb shader (rage_bink) shows the colours it always did; the decoder's 4:2:0 video-range
// biplanar output is copied, its interleaved CbCr split.
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <math.h>
#include <os/lock.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include <mutex>
#include <set>
#include <string>

#include "paths.h"

extern "C" {
struct compat_movie_info
{
	uint32_t width, height;
	uint32_t frames;			// frame count
	uint32_t rateNum, rateDiv;	// frames per second = rateNum / rateDiv
	uint32_t audioRate, audioChannels;	// 0 without sound
};
}

@interface MPMovie : NSObject
@end
@implementation MPMovie
{
@public
	AVURLAsset *_asset;
	AVAssetTrack *_video, *_audio;
	double _fps;
	uint32_t _width, _height, _frames;
	// video, game thread
	AVAssetReader *_vreader;
	AVAssetReaderTrackOutput *_vout;
	uint32_t _vnext;			// 1-based frame _vout gives next; 0: no reader
	// sound, Bink's sound thread (and a seek from the game thread)
	os_unfair_lock _alock;
	AVAssetReader *_areader;
	AVAssetReaderTrackOutput *_aout;
	CMSampleBufferRef _apending;	// retained; read up to _aoffset bytes
	size_t _aoffset;
	uint32_t _achannels, _arate;
	double _astart;				// where the next sound reader starts, seconds
	bool _aended;
}
- (void)dealloc
{
	[_vreader cancelReading];
	[_areader cancelReading];
	if (_apending) CFRelease(_apending);
}
@end

static double FrameTime(MPMovie *m, uint32_t frame) { return (frame - 1) / m->_fps; }

static bool StartVideo(MPMovie *m, uint32_t frame)
{
	[m->_vreader cancelReading];
	m->_vreader = nil;
	m->_vout = nil;
	m->_vnext = 0;
	NSError *err = nil;
	AVAssetReader *r = [[AVAssetReader alloc] initWithAsset:m->_asset error:&err];
	if (!r) return false;
	// half a frame early, so rounding never skips the frame asked for
	const double start = fmax(0.0, FrameTime(m, frame) - 0.5 / m->_fps);
	r.timeRange = CMTimeRangeMake(CMTimeMakeWithSeconds(start, 90000), kCMTimePositiveInfinity);
	AVAssetReaderTrackOutput *o = [[AVAssetReaderTrackOutput alloc] initWithTrack:m->_video outputSettings:@{
		(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) }];
	o.alwaysCopiesSampleData = NO;
	if (![r canAddOutput:o]) return false;
	[r addOutput:o];
	if (![r startReading]) return false;
	m->_vreader = r;
	m->_vout = o;
	m->_vnext = frame;
	return true;
}

static bool StartAudio(MPMovie *m, double seconds)
{
	[m->_areader cancelReading];
	m->_areader = nil;
	m->_aout = nil;
	if (m->_apending) CFRelease(m->_apending);
	m->_apending = nullptr;
	m->_aoffset = 0;
	m->_aended = false;
	NSError *err = nil;
	AVAssetReader *r = [[AVAssetReader alloc] initWithAsset:m->_asset error:&err];
	if (!r) return false;
	r.timeRange = CMTimeRangeMake(CMTimeMakeWithSeconds(fmax(0.0, seconds), 90000), kCMTimePositiveInfinity);
	AVAssetReaderTrackOutput *o = [[AVAssetReaderTrackOutput alloc] initWithTrack:m->_audio outputSettings:@{
		AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @16, AVLinearPCMIsFloatKey: @NO,
		AVLinearPCMIsBigEndianKey: @NO, AVLinearPCMIsNonInterleaved: @NO,
		AVSampleRateKey: @(m->_arate), AVNumberOfChannelsKey: @(m->_achannels) }];
	if (![r canAddOutput:o]) return false;
	[r addOutput:o];
	if (![r startReading]) return false;
	m->_areader = r;
	m->_aout = o;
	return true;
}

extern "C" {

// NULL when the movie has no converted file (or it can't be read). info gets its size, frames, rate and sound.
__attribute__((visibility("default"))) void *compat_MovieOpen(const char *name, compat_movie_info *info)
{
	if (!name || !*name) return nullptr;
	const char *base = strrchr(name, '/');
	base = base ? base + 1 : (strchr(name, ':') ? strchr(name, ':') + 1 : name);
	std::string stem(base);
	const size_t dot = stem.find('.');
	if (dot != std::string::npos) stem.resize(dot);
	for (char &c : stem) c = (char)tolower((unsigned char)c);
	// the game data's movies folder first, then the app's own (an IPA can carry them)
	std::string path = compat::DataDir() + "/movies/" + stem + ".mp4";
	struct stat st;
	if (stat(path.c_str(), &st) != 0)
		@autoreleasepool
		{
			NSString *res = NSBundle.mainBundle.resourcePath;
			if (res) path = std::string(res.fileSystemRepresentation) + "/movies/" + stem + ".mp4";
		}
	if (stat(path.c_str(), &st) != 0)
	{
		static std::mutex s_lock;
		static std::set<std::string> s_logged;
		std::lock_guard<std::mutex> g(s_lock);
		if (s_logged.insert(stem).second) fprintf(stderr, "[movie] %s: no movies/%s.mp4\n", name, stem.c_str());
		return nullptr;
	}
	@autoreleasepool
	{
		MPMovie *m = [MPMovie new];
		m->_alock = OS_UNFAIR_LOCK_INIT;
		m->_asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(path.c_str())]
		                                options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
		m->_video = [m->_asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
		m->_audio = [m->_asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
		if (!m->_video)
		{
			fprintf(stderr, "[movie] %s: no video track\n", path.c_str());
			return nullptr;
		}
		m->_fps = m->_video.nominalFrameRate > 0 ? m->_video.nominalFrameRate : 30.0;
		const CGSize size = m->_video.naturalSize;
		m->_width = (uint32_t)lround(size.width);
		m->_height = (uint32_t)lround(size.height);
		m->_frames = (uint32_t)lround(CMTimeGetSeconds(m->_video.timeRange.duration) * m->_fps);
		if (m->_frames < 1) m->_frames = 1;
		if (m->_audio)
		{
			CMFormatDescriptionRef fd = (__bridge CMFormatDescriptionRef)m->_audio.formatDescriptions.firstObject;
			const AudioStreamBasicDescription *asbd = fd ? CMAudioFormatDescriptionGetStreamBasicDescription(fd) : nullptr;
			m->_arate = asbd ? (uint32_t)asbd->mSampleRate : 0;
			m->_achannels = asbd ? (asbd->mChannelsPerFrame > 2 ? 2 : asbd->mChannelsPerFrame) : 0;
			if (!m->_arate || !m->_achannels) m->_audio = nil;
		}
		info->width = m->_width;
		info->height = m->_height;
		info->frames = m->_frames;
		info->rateNum = (uint32_t)lround(m->_fps * 100);
		info->rateDiv = 100;
		info->audioRate = m->_audio ? m->_arate : 0;
		info->audioChannels = m->_audio ? m->_achannels : 0;
		fprintf(stderr, "[movie] %s: %ux%u, %u frames at %.2f fps%s\n", stem.c_str(), m->_width, m->_height, m->_frames, m->_fps,
		        m->_audio ? ", sound" : "");
		return (__bridge_retained void *)m;
	}
}

__attribute__((visibility("default"))) void compat_MovieClose(void *h)
{
	if (!h) return;
	@autoreleasepool
	{
		MPMovie *m = (__bridge_transfer MPMovie *)h;
		os_unfair_lock_lock(&m->_alock);
		[m->_areader cancelReading];
		m->_areader = nil;
		os_unfair_lock_unlock(&m->_alock);
		m = nil;
	}
}

// Frame `frame` (1-based) into the planes (Cr and Cb at half the size); 0 if it can't be had (past the end, an error),
// leaving the planes as they were. Reading on from the last frame is cheap; anything else starts a reader there.
__attribute__((visibility("default"))) int compat_MovieDecode(void *h, uint32_t frame, uint8_t *y, uint32_t yPitch, uint8_t *cr,
                                                                uint32_t crPitch, uint8_t *cb, uint32_t cbPitch, uint32_t width,
                                                                uint32_t height)
{
	MPMovie *m = (__bridge MPMovie *)h;
	if (!m || frame < 1 || frame > m->_frames) return 0;
	@autoreleasepool
	{
		if (!m->_vout || frame < m->_vnext || frame > m->_vnext + 15)
			if (!StartVideo(m, frame)) return 0;
		CMSampleBufferRef sb = nullptr;
		for (;;)
		{
			sb = [m->_vout copyNextSampleBuffer];
			if (!sb) { m->_vnext = 0; m->_vout = nil; return 0; }	// the end (or an error): start again if asked
			if (!CMSampleBufferGetImageBuffer(sb)) { CFRelease(sb); continue; }
			const double t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb));
			const uint32_t got = (uint32_t)lround(t * m->_fps) + 1;
			m->_vnext = got + 1;
			if (got >= frame) break;
			CFRelease(sb);
		}
		CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
		CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
		const size_t pw = CVPixelBufferGetWidthOfPlane(pb, 0), ph = CVPixelBufferGetHeightOfPlane(pb, 0);
		const uint8_t *src = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 0);
		const size_t srcPitch = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
		const uint32_t w = (uint32_t)MIN(pw, (size_t)width), hgt = (uint32_t)MIN(ph, (size_t)height);
		for (uint32_t r = 0; r < hgt; r++) memcpy(y + (size_t)r * yPitch, src + r * srcPitch, w);
		const size_t cw = CVPixelBufferGetWidthOfPlane(pb, 1), ch = CVPixelBufferGetHeightOfPlane(pb, 1);
		const uint8_t *uv = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 1);
		const size_t uvPitch = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
		const uint32_t w2 = (uint32_t)MIN(cw, (size_t)(width + 1) / 2), h2 = (uint32_t)MIN(ch, (size_t)(height + 1) / 2);
		for (uint32_t r = 0; r < h2; r++)
		{
			const uint8_t *s = uv + r * uvPitch;
			uint8_t *dcb = cb + (size_t)r * cbPitch, *dcr = cr + (size_t)r * crPitch;
			for (uint32_t c = 0; c < w2; c++)
			{
				dcb[c] = s[2 * c];		// NV12: Cb then Cr
				dcr[c] = s[2 * c + 1];
			}
		}
		CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
		CFRelease(sb);
		return 1;
	}
}

// Sound from `seconds` on (a start, a jump, a loop)
__attribute__((visibility("default"))) void compat_MovieSeekAudio(void *h, double seconds)
{
	MPMovie *m = (__bridge MPMovie *)h;
	if (!m || !m->_audio) return;
	os_unfair_lock_lock(&m->_alock);
	m->_astart = seconds;
	[m->_areader cancelReading];
	m->_areader = nil;
	m->_aout = nil;
	if (m->_apending) CFRelease(m->_apending);
	m->_apending = nullptr;
	m->_aoffset = 0;
	m->_aended = false;
	os_unfair_lock_unlock(&m->_alock);
}

// Up to `bytes` of interleaved 16-bit sound; fewer at the end (0 once it's over)
__attribute__((visibility("default"))) uint32_t compat_MovieReadAudio(void *h, void *out, uint32_t bytes)
{
	MPMovie *m = (__bridge MPMovie *)h;
	if (!m || !m->_audio) return 0;
	uint32_t done = 0;
	os_unfair_lock_lock(&m->_alock);
	@autoreleasepool
	{
		if (!m->_aout && !m->_aended && !StartAudio(m, m->_astart)) m->_aended = true;
		while (done < bytes && !m->_aended)
		{
			if (!m->_apending)
			{
				m->_apending = [m->_aout copyNextSampleBuffer];
				m->_aoffset = 0;
				if (!m->_apending) { m->_aended = true; break; }
			}
			CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(m->_apending);
			const size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0;
			const size_t n = MIN(len - MIN(m->_aoffset, len), (size_t)(bytes - done));
			if (n) CMBlockBufferCopyDataBytes(bb, m->_aoffset, n, (uint8_t *)out + done);
			done += (uint32_t)n;
			m->_aoffset += n;
			if (m->_aoffset >= len)
			{
				CFRelease(m->_apending);
				m->_apending = nullptr;
			}
		}
	}
	os_unfair_lock_unlock(&m->_alock);
	return done;
}

} // extern "C"
