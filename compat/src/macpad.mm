// Gamepads through GameController.framework, for the XInput emulation (xinput.cpp).
// Xbox, PlayStation, Switch Pro and MFi controllers all present an extendedGamepad profile.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <CoreHaptics/CoreHaptics.h>	// 2026-11-05: rumble (macpad_rumble)
#include <atomic>
#include <math.h>
#include <stdio.h>
#include <string.h>

#include "macpad.h"
#include "online.h"		// online_in_session (2026-11-13: Talk on a controller)
#include "voice_audio.h"
#if MACPORT_IOS
#include "padfocus.h"	// a UIKit screen (the launcher, the trainer) holding the pad
#include "touchpad.h"	// the touch controls are pad 0 while no controller is connected
#else
#include "macwin.h"		// 2026-10-28: the Mac's trainer (cheatmenu_mac.mm) holding the pad
#endif

static int16_t Axis(float v)
{
	if (v > 1) v = 1; if (v < -1) v = -1;
	return (int16_t)lroundf(v * (v < 0 ? 32768.0f : 32767.0f));
}
static uint8_t Trigger(float v)
{
	if (v < 0) v = 0; if (v > 1) v = 1;
	return (uint8_t)lroundf(v * 255.0f);
}

static GCController *ControllerAt(int index)
{
	NSArray<GCController *> *all = GCController.controllers;
	int n = 0;
	for (GCController *c in all)
	{
		if (!c.extendedGamepad) continue;
		if (n++ == index) return c;
	}
	return nil;
}

static bool AnyGamepad()
{
	for (GCController *c in GCController.controllers)
		if (c.extendedGamepad) return true;
	return false;
}
// 2026-11-13 (game batch 153): a real controller is connected (not the touch controls, which are pad 0 too): the game's
// one-time crouch hint (macport_stance.cpp). Kept at each connection and disconnection, read from the game's threads.
static std::atomic<bool> s_anyGamepad{false};

extern "C" int compat_ControllerConnected(void) { return s_anyGamepad.load() ? 1 : 0; }

// ---------------------------------------------------------------- Talk on a controller (2026-11-13, game batch 154)
// The Chinese players' list: "There is no separate push-to-talk button for the controller. Players currently can't easily
// turn the microphone on and off with an independent button." A button the game doesn't use talks as the touch screen's
// Talk does: held (Push to Talk) or pressed on and pressed off (Toggle), the launcher's Talk Mode. The touchpad (a click)
// on a PlayStation pad, Share on an Xbox Series pad, else the pad's Home button. Only in a GTA Online session with voice
// chat's microphone on; meanwhile the system leaves that button to the game (no screenshot from Share, no system use of
// Home), and a line in the feed names it once. Pressed with the microphone off, a line says where to switch it on.
extern "C" void compat_TrainerQueueCommand(const char *command);	// cheatmenu.mm: "online notice <text>", a line in the feed
static GCControllerButtonInput *TalkButton(GCExtendedGamepad *g, int *which)	// which: 0 the touchpad, 1 Share, 2 Home
{
	if ([g isKindOfClass:GCDualSenseGamepad.class]) { *which = 0; return ((GCDualSenseGamepad *)g).touchpadButton; }
	if ([g isKindOfClass:GCDualShockGamepad.class]) { *which = 0; return ((GCDualShockGamepad *)g).touchpadButton; }
	if ([g isKindOfClass:GCXboxGamepad.class] && ((GCXboxGamepad *)g).buttonShare) { *which = 1; return ((GCXboxGamepad *)g).buttonShare; }
	*which = 2;
	return g.buttonHome;
}
static bool s_talkHeld[4];	// the pad's Talk is down (pushing to talk, or the press that toggled)
static void PadTalkGone(int index)	// the pad went away: a push to talk it held ends
{
	if (index < 0 || index >= 4 || !s_talkHeld[index]) return;
	s_talkHeld[index] = false;
	if (compat_VoiceTalkMode() != VOICE_TALK_TOGGLE) voice_push_to_talk(false);
}
static void PadTalk(int index, GCExtendedGamepad *g)
{
	if (index < 0 || index >= 4) return;
	static bool s_gameHas[4], s_offSaid, s_hintSaid;
	static GCControllerButtonInput *__weak s_gestureButton[4];
	static double s_checkedAt;
	static bool s_mic, s_session;
	const double now = CFAbsoluteTimeGetCurrent();
	if (now - s_checkedAt > 0.5 || now < s_checkedAt)	// twice a second: the launcher's switch and the session
	{
		s_checkedAt = now;
		s_mic = compat_VoiceMicOn() != 0;
		s_session = online_in_session();
	}
	int which = 0;
	GCControllerButtonInput *button = TalkButton(g, &which);
	const bool active = s_session && s_mic && button;
	// the system's own use of the button off while it talks, back on after
	if (button && (s_gestureButton[index] != button || s_gameHas[index] != active))
	{
		s_gestureButton[index] = button;
		s_gameHas[index] = active;
		const GCSystemGestureState want = active ? GCSystemGestureStateDisabled : GCSystemGestureStateEnabled;
		dispatch_async(dispatch_get_main_queue(), ^{ button.preferredSystemGestureState = want; });
	}
	const bool toggle = compat_VoiceTalkMode() == VOICE_TALK_TOGGLE;
	if (active && !s_hintSaid)
	{
		s_hintSaid = true;
		static const char *const kHold[3] = { "online notice Voice chat on the controller: hold the touchpad to talk",
		                                      "online notice Voice chat on the controller: hold Share to talk",
		                                      "online notice Voice chat on the controller: hold Home to talk" };
		static const char *const kTap[3] = { "online notice Voice chat on the controller: press the touchpad to start talking, again to stop",
		                                     "online notice Voice chat on the controller: press Share to start talking, again to stop",
		                                     "online notice Voice chat on the controller: press Home to start talking, again to stop" };
		compat_TrainerQueueCommand((toggle ? kTap : kHold)[which]);
	}
	const bool pressed = button && button.pressed;
	if (pressed && s_session && !s_mic && !s_offSaid && !s_talkHeld[index])
	{
		s_offSaid = true;
		compat_TrainerQueueCommand("online notice Voice chat's microphone is off: switch it on in the launcher, Settings › GTA Online");
	}
	const bool held = active && pressed;
	if (held == s_talkHeld[index]) return;
	s_talkHeld[index] = held;
	if (toggle)
	{
		if (held) compat_VoiceTalkToggle();
	}
	else
		voice_push_to_talk(held);
}

extern "C" {

void macpad_init(void)
{
	static bool done = false;
	if (done) return;
	done = true;
#if !MACPORT_IOS
	if (@available(macOS 11.3, *)) GCController.shouldMonitorBackgroundEvents = NO;
#endif
	[GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];
	// log connections (posted on the main queue) so a pad the game doesn't see shows up in the run log
	for (NSNotificationName name in @[ GCControllerDidConnectNotification, GCControllerDidDisconnectNotification ])
		[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
			GCController *c = note.object;
			fprintf(stderr, "[macpad] %s: \"%s\" (%s), extendedGamepad %d, %lu controllers now\n",
			        [note.name isEqualToString:GCControllerDidConnectNotification] ? "connected" : "disconnected",
			        c.vendorName.UTF8String ?: "?", c.productCategory.UTF8String ?: "?", c.extendedGamepad != nil,
			        (unsigned long)GCController.controllers.count);
			s_anyGamepad = AnyGamepad();
#if MACPORT_IOS
			touchpad_set_controller_present(AnyGamepad());
#endif
			compat_post_device_change();	// rage looks for new pads only then
		}];
	s_anyGamepad = AnyGamepad();
#if MACPORT_IOS
	touchpad_set_controller_present(AnyGamepad());
#endif
	fprintf(stderr, "[macpad] init: %lu controllers\n", (unsigned long)GCController.controllers.count);
}

bool macpad_get(int index, macpad_state *out)
{
	macpad_init();
	memset(out, 0, sizeof(*out));
	@autoreleasepool
	{
		GCController *c = ControllerAt(index);
		static int s_seen[4] = { -1, -1, -1, -1 };
		if (index < 4 && s_seen[index] != (c != nil))
		{
			s_seen[index] = c != nil;
			fprintf(stderr, "[macpad] pad %d %s (%lu controllers)\n", index, c ? "present" : "absent",
			        (unsigned long)GCController.controllers.count);
		}
		if (!c) PadTalkGone(index);	// 2026-11-13: its Talk let go
#if MACPORT_IOS
		if (!c && index == 0) return touchpad_get(out);
#endif
		if (!c) return false;
		if (c.playerIndex == GCControllerPlayerIndexUnset) c.playerIndex = (GCControllerPlayerIndex)index;
		GCExtendedGamepad *g = c.extendedGamepad;
		uint16_t b = 0;
		if (g.dpad.up.pressed) b |= MACPAD_DPAD_UP;
		if (g.dpad.down.pressed) b |= MACPAD_DPAD_DOWN;
		if (g.dpad.left.pressed) b |= MACPAD_DPAD_LEFT;
		if (g.dpad.right.pressed) b |= MACPAD_DPAD_RIGHT;
		if (g.buttonMenu.pressed) b |= MACPAD_START;
		if (g.buttonOptions.pressed) b |= MACPAD_BACK;
		if (g.leftThumbstickButton.pressed) b |= MACPAD_LEFT_THUMB;
		if (g.rightThumbstickButton.pressed) b |= MACPAD_RIGHT_THUMB;
		if (g.leftShoulder.pressed) b |= MACPAD_LEFT_SHOULDER;
		if (g.rightShoulder.pressed) b |= MACPAD_RIGHT_SHOULDER;
		if (g.buttonA.pressed) b |= MACPAD_A;
		if (g.buttonB.pressed) b |= MACPAD_B;
		if (g.buttonX.pressed) b |= MACPAD_X;
		if (g.buttonY.pressed) b |= MACPAD_Y;
		out->buttons = b;
		PadTalk(index, g);	// 2026-11-13 (game batch 154): Talk on a controller
		out->lt = Trigger(g.leftTrigger.value);
		out->rt = Trigger(g.rightTrigger.value);
		out->lx = Axis(g.leftThumbstick.xAxis.value);
		out->ly = Axis(g.leftThumbstick.yAxis.value);		// both conventions: up is positive
		out->rx = Axis(g.rightThumbstick.xAxis.value);
		out->ry = Axis(g.rightThumbstick.yAxis.value);
		out->connected = true;
#if MACPORT_IOS
		// 2026-10-24: while the launcher or the trainer has the pad (padfocus.mm) the game sees it idle, so a press
		// there doesn't also reach the pause menu behind it
		if (padfocus_holds_pad())
		{
			*out = {};
			out->connected = true;
			return true;
		}
		// in the pause menu, View (Share on a PlayStation pad) opens the trainer: the menu has no use for it, and in
		// play it stays the camera button
		static bool s_viewHeld[4];
		const bool view = (b & MACPAD_BACK) != 0;
		if (touchpad_in_pause_menu())
		{
			out->buttons &= ~MACPAD_BACK;
			if (view && index >= 0 && index < 4 && !s_viewHeld[index]) touchpad_open_trainer();
		}
		if (index >= 0 && index < 4) s_viewHeld[index] = view;
#else
		// 2026-10-28, the Mac's trainer: as on iOS, the pad reads idle while the trainer has it, and View opens it in the
		// pause menu (in play it stays the camera button)
		if (macwin_trainer_holds_pad())
		{
			*out = {};
			out->connected = true;
			return true;
		}
		static bool s_viewHeld[4];
		const bool view = (b & MACPAD_BACK) != 0;
		if (macwin_trainer_pause_menu())
		{
			out->buttons &= ~MACPAD_BACK;
			if (view && index >= 0 && index < 4 && !s_viewHeld[index]) macwin_trainer_toggle();
		}
		if (index >= 0 && index < 4) s_viewHeld[index] = view;
#endif
		return true;
	}
}

} // extern "C"

// ---------------------------------------------------------------- rumble (2026-11-05)
// The user's list: "Players with controllers are reporting that their controllers don't vibrate during gameplay. Can this
// issue be fixed + haptic feedback in general without a controller". The game's rumble (pad_xenon.cpp: XInputSetState
// with its heavy and light motors, sent when they change; the game's Settings > Controls > Vibration sends zeros) plays
// on the controller through GameController's haptics: an engine on each handle where the pad has two (Xbox, DualSense:
// the left the heavy motor, the right the light one), else one for both. With no controller (iOS: pad 0 is the touch
// screen) the iPhone's own Taptic Engine plays it, scaled by the launcher's Vibration Without a Controller (an iPad has
// none). Each motor is a looping continuous haptic whose intensity and sharpness follow the game's values; it stops when
// they're zero and its engine after a few quiet seconds. All of it on one serial queue: the game thread only stores the
// values and asks for an update.
// 2026-11-08 (the user's list: "phones and tablets have vibration feedback, controllers connected via Bluetooth don't have any
// feedback at all"): what the iPhone's engine takes isn't what a controller's takes. A CHHapticAdvancedPatternPlayer on a
// controller's engine fails with a server connection error (Apple's forums, a PS4 pad: the plain player works, the advanced one
// doesn't), and that failure used to count as "broken" for the rest of the run. A controller's channel now does what SDL's
// GameController rumble does: a plain CHHapticPatternPlayer playing one event of GCHapticDurationInfinite, intensity only, the
// engine as the controller's haptics made it (no playsHapticsOnly / isMutedForAudio). The device's own engine keeps its advanced
// looping player, which works. A failure is tried again a little later, not given up on.
@interface MPRumbleChannel : NSObject
@property (nonatomic, strong) CHHapticEngine *engine;
@property (nonatomic, strong) id<CHHapticPatternPlayer> player;	// the device's own: an advanced one, looping
@property (nonatomic) BOOL controller;							// a controller's handle (else the device's Taptic Engine)
@property (nonatomic) BOOL running, playing, complained;
@property (nonatomic) float intensity, sharpness;	// as last sent
@property (nonatomic) double quietSince, retryAt;
@end
@implementation MPRumbleChannel
@end

static dispatch_queue_t RumbleQueue()
{
	static dispatch_queue_t q = dispatch_queue_create("macport.rumble", DISPATCH_QUEUE_SERIAL);
	return q;
}
static std::atomic<uint32_t> s_rumbleWant[4];	// low << 16 | high, per pad
static std::atomic<bool> s_rumbleQueued{false};

// An engine for a controller's handle (or the whole controller), or the device's own; nil where there's none
static CHHapticEngine *RumbleEngine(GCController *c, NSString *locality) API_AVAILABLE(ios(14.0), macos(11.0))
{
	CHHapticEngine *e = nil;
	if (c) e = [c.haptics createEngineWithLocality:locality];
	else
	{
		if (!CHHapticEngine.capabilitiesForHardware.supportsHaptics) return nil;
		NSError *err = nil;
		e = [[CHHapticEngine alloc] initAndReturnError:&err];
	}
	if (!e) return nil;
	if (!c)	// 2026-11-08: the device's only: a controller's engine is left as GameController made it (see MPRumbleChannel)
	{
		e.playsHapticsOnly = YES;
		e.isMutedForAudio = YES;
	}
	return e;
}
static void RumbleUpdate() API_AVAILABLE(ios(14.0), macos(11.0));
// 2026-11-08: a channel that failed is looked at again in a moment, even if the game sends nothing new meanwhile
static std::atomic<bool> s_rumbleRetryQueued{false};
static void RumbleTryAgain(double seconds) API_AVAILABLE(ios(14.0), macos(11.0))
{
	if (s_rumbleRetryQueued.exchange(true)) return;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), RumbleQueue(), ^{
		s_rumbleRetryQueued = false;
		@autoreleasepool { RumbleUpdate(); }
	});
}
// Something went wrong with a channel: says so once, and it's tried again in a few seconds
static void RumbleFailed(MPRumbleChannel *ch, const char *what, NSError *err, double now) API_AVAILABLE(ios(14.0), macos(11.0))
{
	if (!ch.complained)
	{
		ch.complained = YES;
		fprintf(stderr, "[macpad] rumble: %s (%s)\n", what, err.localizedDescription.UTF8String ?: "?");
	}
	ch.retryAt = now + 3;
	RumbleTryAgain(3.1);
}
// the channel's buzz going, at these values (0 stops it)
static void RumbleSet(MPRumbleChannel *ch, float intensity, float sharpness, double now) API_AVAILABLE(ios(14.0), macos(11.0))
{
	if (!ch.engine) return;
	if (intensity < 0.02f)
	{
		if (ch.playing)
		{
			[ch.player stopAtTime:CHHapticTimeImmediate error:nil];
			ch.playing = NO;
			ch.quietSince = now;
		}
		else if (ch.running && now - ch.quietSince > 5)	// a few seconds without rumble: the engine sleeps
		{
			[ch.engine stopWithCompletionHandler:nil];
			ch.running = NO;
			ch.player = nil;
		}
		return;
	}
	if (now < ch.retryAt) return;
	NSError *err = nil;
	if (!ch.running)
	{
		if (![ch.engine startAndReturnError:&err])
		{
			RumbleFailed(ch, "the haptic engine didn't start", err, now);
			return;
		}
		ch.running = YES;
	}
	if (!ch.playing)
	{
		if (!ch.player || !ch.controller)	// a controller's plain player can start again; the device's is made anew each time
		{
			// one long buzz at full strength; its strength (and on the device its sharpness) come from the dynamic parameters below
			CHHapticEvent *buzz = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[
				[[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:1.0f],
				[[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:ch.controller ? 1.0f : 0.5f]]
				relativeTime:0 duration:ch.controller ? GCHapticDurationInfinite : 30];
			CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:@[buzz] parameters:@[] error:&err];
			if (ch.controller)
				ch.player = pattern ? [ch.engine createPlayerWithPattern:pattern error:&err] : nil;
			else
			{
				id<CHHapticAdvancedPatternPlayer> advanced = pattern ? [ch.engine createAdvancedPlayerWithPattern:pattern error:&err] : nil;
				advanced.loopEnabled = YES;
				ch.player = advanced;
			}
			if (!ch.player)
			{
				RumbleFailed(ch, "no haptic player", err, now);
				return;
			}
		}
		ch.intensity = ch.sharpness = -1;
		[ch.player sendParameters:@[[[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:intensity relativeTime:0]]
		                   atTime:CHHapticTimeImmediate error:nil];
		if (![ch.player startAtTime:CHHapticTimeImmediate error:&err])
		{
			// the engine stopped behind our back (the app went to the background), or the player's gone stale: anew next time
			ch.running = NO;
			ch.player = nil;
			RumbleFailed(ch, "the haptic player didn't start", err, now);
			return;
		}
		ch.playing = YES;
		ch.complained = NO;
		if (ch.controller)
		{
			static std::atomic<bool> s_saidSo{false};
			if (!s_saidSo.exchange(true)) fprintf(stderr, "[macpad] rumble: playing on the controller\n");
		}
	}
	if (fabsf(intensity - ch.intensity) > 0.02f || (!ch.controller && fabsf(sharpness - ch.sharpness) > 0.05f))
	{
		NSMutableArray<CHHapticDynamicParameter *> *params = [NSMutableArray arrayWithObject:
			[[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl value:intensity relativeTime:0]];
		if (!ch.controller)	// a controller's motors have no sharpness to set
			[params addObject:[[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticSharpnessControl value:sharpness - 0.5f relativeTime:0]];
		[ch.player sendParameters:params atTime:CHHapticTimeImmediate error:nil];
		ch.intensity = intensity;
		ch.sharpness = sharpness;
	}
}
// One channel's engine for that locality, already started once so a locality that can't work shows up here; nil if not
static MPRumbleChannel *RumbleMakeChannel(GCController *c, NSString *locality) API_AVAILABLE(ios(14.0), macos(11.0))
{
	CHHapticEngine *e = RumbleEngine(c, locality);
	if (!e) return nil;
	NSError *err = nil;
	if (![e startAndReturnError:&err])
	{
		fprintf(stderr, "[macpad] rumble: no engine at %s (%s)\n", locality.UTF8String ?: "the device", err.localizedDescription.UTF8String ?: "?");
		return nil;
	}
	MPRumbleChannel *ch = [MPRumbleChannel new];
	ch.engine = e;
	ch.controller = c != nil;
	ch.running = YES;
	__weak MPRumbleChannel *weak = ch;
	void (^lost)(void) = ^{ dispatch_async(RumbleQueue(), ^{ weak.running = NO; weak.playing = NO; weak.player = nil; }); };
	e.stoppedHandler = ^(CHHapticEngineStoppedReason) { lost(); };
	e.resetHandler = lost;
	return ch;
}
// The channels of a controller (or of the device: nil), made the first time it rumbles (create)
static NSArray<MPRumbleChannel *> *RumbleChannels(GCController *c, bool create) API_AVAILABLE(ios(14.0), macos(11.0))
{
	static NSMapTable<id, NSArray<MPRumbleChannel *> *> *s_pads = [NSMapTable weakToStrongObjectsMapTable];
	static NSMapTable<id, NSNumber *> *s_tried = [NSMapTable weakToStrongObjectsMapTable];	// 2026-11-08: when it last had none
	static NSArray<MPRumbleChannel *> *s_device;
	static double s_deviceTried;
	NSArray<MPRumbleChannel *> *have = c ? [s_pads objectForKey:c] : s_device;
	if (have || !create) return have;
	// 2026-11-08: a controller just connected can have no haptics yet, so "none" isn't for ever: a look every few seconds
	const double now = CFAbsoluteTimeGetCurrent(), tried = c ? [[s_tried objectForKey:c] doubleValue] : s_deviceTried;
	if (tried > 0 && now - tried < 5) return nil;
	if (c) [s_tried setObject:@(now) forKey:c];
	else s_deviceTried = now;
	NSMutableArray<MPRumbleChannel *> *out = [NSMutableArray array];
	NSSet<GCHapticsLocality> *where = c.haptics.supportedLocalities;
	if (c && [where containsObject:GCHapticsLocalityLeftHandle] && [where containsObject:GCHapticsLocalityRightHandle])
	{
		MPRumbleChannel *left = RumbleMakeChannel(c, GCHapticsLocalityLeftHandle), *right = left ? RumbleMakeChannel(c, GCHapticsLocalityRightHandle) : nil;
		if (right) [out addObjectsFromArray:@[ left, right ]];
	}
	if (!out.count)
		if (MPRumbleChannel *one = RumbleMakeChannel(c, c ? GCHapticsLocalityDefault : @"")) [out addObject:one];
	static NSMutableSet *s_said = [NSMutableSet set];
	if (out.count || (c && c.vendorName && ![s_said containsObject:c.vendorName]))
	{
		if (c.vendorName) [s_said addObject:c.vendorName];
		fprintf(stderr, "[macpad] rumble: %s, %lu motor%s (GameController haptics %s)\n", c ? (c.vendorName.UTF8String ?: "controller") : "the device's own haptics",
		        (unsigned long)out.count, out.count == 1 ? "" : "s", c.haptics ? "present" : "absent");
	}
	if (!out.count) return nil;
	if (c) [s_pads setObject:out forKey:c];
	else s_device = out;
	return out;
}
// The launcher's Vibration Without a Controller (iOS): Off 0, Light 0.5, Medium 0.75 (when unset), Strong 1
static float DeviceRumbleScale()
{
#if MACPORT_IOS
	id v = [NSUserDefaults.standardUserDefaults objectForKey:@"phoneVibration"];
	return v ? [[NSString stringWithFormat:@"%@", v] floatValue] : 0.75f;
#else
	return 0;	// a Mac has no haptics for this
#endif
}
static void RumbleUpdate() API_AVAILABLE(ios(14.0), macos(11.0))
{
	s_rumbleQueued = false;
	const double now = CFAbsoluteTimeGetCurrent();
	for (int index = 0; index < 4; index++)
	{
		const uint32_t want = s_rumbleWant[index].load();
		const float low = (want >> 16) / 65535.0f, high = (want & 0xFFFF) / 65535.0f;
		GCController *c = ControllerAt(index);
		float scale = 1;
		if (!c)
		{
			if (index != 0 || AnyGamepad()) continue;	// the device stands in for pad 0 only, the touch screen's
			scale = DeviceRumbleScale();
		}
		NSArray<MPRumbleChannel *> *channels = RumbleChannels(c, want && scale > 0);
		if (!channels) continue;
		if (channels.count == 2)	// the heavy motor on the left, the light one on the right, as an Xbox pad has them
		{
			RumbleSet(channels[0], low * scale, 0.2f, now);
			RumbleSet(channels[1], high * scale, 0.75f, now);
		}
		else	// one for both: as strong as the stronger, sharper the more of it is the light motor
			RumbleSet(channels[0], fmaxf(low, high) * scale, low + high > 0 ? 0.15f + 0.7f * high / (low + high) : 0.5f, now);
	}
}

extern "C" void macpad_rumble(int index, uint16_t low, uint16_t high)
{
	if (index < 0 || index >= 4) return;
	if (@available(iOS 14.0, macOS 11.0, *))
	{
		s_rumbleWant[index] = (uint32_t)low << 16 | high;
		if (s_rumbleQueued.exchange(true)) return;	// an update is on its way: it takes the latest values
		dispatch_async(RumbleQueue(), ^{ @autoreleasepool { RumbleUpdate(); } });
		// the quiet engines sleep a few seconds after the last zero: one more look then
		if (!low && !high)
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), RumbleQueue(), ^{ @autoreleasepool { RumbleUpdate(); } });
	}
}
