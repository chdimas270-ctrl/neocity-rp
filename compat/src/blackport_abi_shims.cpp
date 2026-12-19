// blackport_abi_shims.cpp
// ABI compatibility shims for the 41 extra _blackport_* / _compat_* symbols imported by
// GTA5_final_fix.ipa's GTA5 binary so our natively compiled libgtacompat.dylib is 100% drop-in compatible.

#include <stddef.h>
#include <stdint.h>

extern "C" {

void blackport_character_checkpoint(void) {}
int blackport_character_engine_pending(void) { return 0; }
void blackport_show_character_launch_hint(const char *) {}

int compat_AccountAdmin(void) { return 0; }
int compat_AdmitMultiplayer(void) { return 1; }
void compat_BeginScriptGameplay(void) {}
void compat_CancelFreemodeFriendJoin(void) {}
void compat_ClearFreemodeJoinTarget(void) {}
int compat_GetSessionModelRules(void) { return 0; }
void compat_MinimapOffset(float *x, float *y) {
    if (x) *x = 0.0f;
    if (y) *y = 0.0f;
}
int compat_ModGameplayAddon(void) { return 0; }
const char *compat_OnlineFreemodeLook(void) { return ""; }
int compat_OnlineFriendGrant(const char *) { return 0; }
int compat_OnlineFriendPresence(const char *) { return 0; }
void compat_OnlineFriendReceive(const char *, const char *) {}
uint32_t compat_OnlineFriendsGeneration(void) { return 0; }
int compat_OnlineInheritWeaponRules(void) { return 0; }
void compat_OnlineProcess(void) {}
int compat_OnlineReadFriends(char *, int) { return 0; }
void compat_OnlineRecordChat(const char *, const char *) {}
int compat_OnlineSaveFriend(const char *, const char *) { return 0; }
int compat_OnlineServerSpawn(void) { return 1; }
int compat_OnlineServerTools(void) { return 1; }
int compat_OnlineServerWeather(void) { return 0; }
int compat_OnlineTrainerRestricted(void) { return 0; }
void compat_P2pHostRelease(void) {}
const char *compat_PendingFreemodeFriend(void) { return ""; }
void compat_RecheckOnlineFriendPresence(void) {}
int compat_ResolveFreemodeFriendJoin(char *, int) { return 0; }
int compat_ScriptGameplayAllowed(void) { return 1; }
int compat_ScriptsOwnProcess(void) { return 0; }
int compat_ScriptsRestricted(void) { return 0; }
int compat_SessionModelRole(void) { return 0; }
void compat_SetOnlineFreemodeLook(const char *) {}
void compat_SetSessionOthers(int) {}
void compat_SetSessionWeaponCatalog(unsigned int) {}
void compat_StageFreemodeFriendJoin(const char *) {}
int compat_TakeFreemodeHostRequest(void) { return 0; }
void compat_TouchWheelStep(int) {}
void compat_UpdateSessionSpawnAccess(int) {}
void compat_UpdateSessionTrainerAccess(int) {}

} // extern "C"
