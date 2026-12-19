// What the Apple builds get from Objective-C files that aren't built on Android: the features behind them are off here.
// Each stub answers the way the game and compat already treat "not available". ANDROID.md lists which to replace, in order.
#include "../macwin.h"
#include "../modhost.h"
#include "../voice_audio.h"

#include <stdlib.h>
#include <unistd.h>

extern "C" {
// Story mode only. These two zeros keep every networked part off (2026-11-25 check: p2p.cpp's sessions, STUN and DHT need one of
// them, and so do rlros.cpp's and rlcloud.cpp's local stand-ins of batch 159), so the Android build goes online nowhere
__attribute__((visibility("default"))) int compat_OnlineMode(void) { return 0; }
__attribute__((visibility("default"))) int compat_OnlineFreemode(void) { return 0; }	// batch 159's local GTA Online (online.mm)
__attribute__((visibility("default"))) const char *compat_OnlineFreemodeJoinTarget(void) { return ""; }
__attribute__((visibility("default"))) bool compat_OnlineProfile(unsigned long long *, char *, unsigned) { return false; }
__attribute__((visibility("default"))) void compat_OnlineDeviceSecret(unsigned char out[16]) { arc4random_buf(out, 16); }
__attribute__((visibility("default"))) void compat_PortraitScreenSize(int *w, int *h) { int t = *w; *w = *h; *h = t; }
__attribute__((visibility("default"))) int compat_VoiceMicOn(void) { return 0; }
}

void modhost_key(int, bool) {}

void online_command(const char *) {}
bool voice_playback_start(VoiceRing *, double) { return false; }
void voice_playback_stop(VoiceRing *) {}
bool voice_capture_start(VoiceRing *, double) { return false; }
void voice_capture_stop(VoiceRing *) {}

// Features whose Objective-C isn't built here. Every caller reads a zero, false or NULL as "nothing there"; each returns in x0, so one
// body serves any integer, pointer or bool result and any arguments (none of these return a float).
#define ANDROID_OFF(name) __attribute__((visibility("default"))) long name() { return 0; }
extern "C" {
ANDROID_OFF(compat_BootLogo)
ANDROID_OFF(compat_BootLogoProgress)
ANDROID_OFF(compat_HeistLoad)
ANDROID_OFF(compat_JobParse)
ANDROID_OFF(compat_JobSetStatus)
ANDROID_OFF(compat_MediaClose)
ANDROID_OFF(compat_MediaOpen)
ANDROID_OFF(compat_MediaRead)
ANDROID_OFF(compat_MediaSeek)
ANDROID_OFF(compat_MemoryCaps)
ANDROID_OFF(compat_ModAddon)
ANDROID_OFF(compat_ModNative)
ANDROID_OFF(compat_MovieClose)
ANDROID_OFF(compat_MovieDecode)
ANDROID_OFF(compat_MovieOpen)
ANDROID_OFF(compat_MovieReadAudio)
ANDROID_OFF(compat_MovieSeekAudio)
ANDROID_OFF(compat_OnlineCreatorAtStart)
ANDROID_OFF(compat_OnlineCreatorDone)
ANDROID_OFF(compat_OnlineCreatorOpen)
ANDROID_OFF(compat_OnlineCreatorTake)
ANDROID_OFF(compat_OnlineCreatorView)
ANDROID_OFF(compat_OnlineHostProof)
ANDROID_OFF(compat_OnlineAskJoinPassword)	// batch 157
ANDROID_OFF(compat_OnlineJoinProof)
ANDROID_OFF(compat_OnlineJoinTarget)
ANDROID_OFF(compat_OnlineLoadCash)
ANDROID_OFF(compat_OnlineLoadCharacter)
ANDROID_OFF(compat_OnlineNameColour)
ANDROID_OFF(compat_OnlinePublicAddress)
ANDROID_OFF(compat_OnlineSaveCash)
ANDROID_OFF(compat_OnlineSaveCharacter)
ANDROID_OFF(compat_OnlineSaveOutfit)
ANDROID_OFF(compat_OnlineSaveWeapons)
ANDROID_OFF(compat_OnlineSetApparel)
ANDROID_OFF(compat_OnlineSetCounts)
ANDROID_OFF(compat_OnlineSetSessionInfo)
ANDROID_OFF(compat_OnlineSetTextures)
ANDROID_OFF(compat_OnlineSetWorkStatus)
ANDROID_OFF(compat_OnlineTakeChat)
ANDROID_OFF(compat_OnlineTakeCommand)
ANDROID_OFF(compat_OnlineWorkAddRound)
ANDROID_OFF(compat_OnlineWorkRounds)
ANDROID_OFF(compat_PortraitFullscreen)
ANDROID_OFF(compat_PortraitMode)
ANDROID_OFF(compat_SetHudAbility)
ANDROID_OFF(compat_SetHudMinimap)
ANDROID_OFF(compat_SetHudPanel)
ANDROID_OFF(compat_SetTrainerClothes)
ANDROID_OFF(compat_SetTrainerInteriors)
ANDROID_OFF(compat_SetTrainerPeds)
ANDROID_OFF(compat_SetTrainerGuards)	// batch 157
ANDROID_OFF(compat_TrainerOpenPage)	// batch 157
ANDROID_OFF(compat_TouchSetRadioStation)	// batch 157
ANDROID_OFF(compat_SetTrainerVehicleMods)
ANDROID_OFF(compat_SetTrainerVehicles)
ANDROID_OFF(compat_SetTrainerWeapon)
ANDROID_OFF(compat_StatsInWorld)
ANDROID_OFF(compat_TakeCheat)
ANDROID_OFF(compat_TakeTrainerCommand)
ANDROID_OFF(compat_TrainerToggles)
ANDROID_OFF(compat_ControllerConnected)			// 2026-11-13 (game batch 153): macpad.mm
ANDROID_OFF(compat_TrainerSavePlace)			// ... cheatmenu.mm
ANDROID_OFF(compat_OnlineWeaponRulesInEffect)	// ... online.mm
}

// These have answers of their own.
extern "C" {
// 2026-11-13 (game batch 153): the session's weapons (online.mm): every kind, none from a server
__attribute__((visibility("default"))) unsigned compat_OnlineWeaponRules(int *fromServer) { if (fromServer) *fromServer = 0; return 0x7ffu; }
__attribute__((visibility("default"))) unsigned compat_AppMemoryLimitMB(void) { return (unsigned)((unsigned long long)sysconf(_SC_PHYS_PAGES) * sysconf(_SC_PAGESIZE) / 1048576ull); }
__attribute__((visibility("default"))) int compat_MemoryTier(void) { return (int)(compat_AppMemoryLimitMB() / 1000u); }
__attribute__((visibility("default"))) int compat_DisplayMaxFps(void) { return 60; }
__attribute__((visibility("default"))) int compat_ThermalState(void) { return 0; }		// 2026-11-18 (game.cpp MacportAutoFrameLimit): nominal
__attribute__((visibility("default"))) int compat_LowPowerMode(void) { return 0; }
__attribute__((visibility("default"))) int compat_GpuHasMeshShaders(void) { return 1; }		// geometry shaders run natively on Vulkan
__attribute__((visibility("default"))) const char *compat_L10nGame(const char *text) { return text; }
__attribute__((visibility("default"))) const char *compat_MapPlacements(void) { return ""; }
__attribute__((visibility("default"))) const char *compat_OnlineLoadWeapons(void) { return ""; }
__attribute__((visibility("default"))) int compat_ReturnToLauncher(void) { return 1; }		// 1: quit (no launcher to return to yet)
__attribute__((visibility("default"))) int compat_VoiceMicGeneration(void) { return 0; }
__attribute__((visibility("default"))) int compat_VoiceMicMode(void) { return 0; }
__attribute__((visibility("default"))) int compat_VoicePushToTalk(void) { return 0; }
__attribute__((visibility("default"))) int compat_VoiceRange(void) { return 0; }
__attribute__((visibility("default"))) int compat_VoiceTalkMode(void) { return 0; }
__attribute__((visibility("default"))) void compat_VoiceTalkToggle(void) {}
__attribute__((visibility("default"))) void compat_VoiceTalkers(const char *) {}	// 2026-11-13 (game batch 154): no list on Android yet
// 2026-11-25, the first Android build since 10 Nov: what the game has asked the Apple builds for since then
// batch 165 (cheatmenu.mm): no system keyboard here yet, so the game's text box keeps taking typed keys, as before
__attribute__((visibility("default"))) void compat_GameTextAsk(const char *, const char *, int, int) {}
__attribute__((visibility("default"))) int compat_GameTextResult(char *, int) { return -2; }	// -2: nothing asked
__attribute__((visibility("default"))) void compat_GameTextClose(void) {}
// batch 170 (online.mm): the GTA Online profile's name; there's no GTA Online here
__attribute__((visibility("default"))) int compat_OnlineSetName(const char *) { return 0; }	// 0: not a name
__attribute__((visibility("default"))) unsigned compat_OnlineNameGeneration(void) { return 0; }
// batch 178: GTA Online's on-screen texts to the Mac's log (macport_online.cpp defines it for the Mac only)
__attribute__((visibility("default"))) void MacportFmText(const char *, const char *) {}
}
// the native Metal renderer's in-run A/B arm (mtl_core.mm, Apple only), asked by the shadow and reflection phases: -1, no A/B
namespace mtl { __attribute__((visibility("default"))) int AbArm() { return -1; } }
