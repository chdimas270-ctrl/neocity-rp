// GTA Online sandbox (2026-10-29): online.mm's functions for the launcher (launcher.mm), the trainer (cheatmenu.mm)
// and the creator panels (creator_model.h)
#pragma once
#include <macport/macport_online.h>
#include <string>
#include <vector>

// muted: their voice, by this player (2026-11-02); serverId (2026-11-07, game batch 143): their id on the community server
// their game uses, as its operator lists, kicks and bans by (12 hex digits; "" none, or a game before 7 Nov)
struct OnlinePlayer { int index; std::string name; bool local, host, muted = false; std::string serverId; };

// 2026-11-07: players' names as the game keeps them (rlGamerInfo: 16 bytes of UTF-8), cut on a whole character
#define kOnlineNameBytes 16
size_t online_utf8_fit(const char *s, size_t maxBytes);	// the longest start of s of whole characters within maxBytes
std::string online_utf8_clean(const std::string &s);		// s without broken sequences (an older game's cut name)
#ifdef __OBJC__
@class NSString;
NSString *online_fit_name(NSString *text);	// the creators' name field: no longer than others see it
#endif
struct OnlineNearby
{
	std::string service, host, invite, mods;
	int players;
	std::string where;		// 2026-10-31: "" on this network (Bonjour), else the community server that lists it
	bool otherBuild = false;	// a listed session's host runs another release (the game turns such players away)
	bool locked = false;		// 2026-11-01: it has a password
};
// 2026-11-01: a listed session with a password says so in its note (servers pass the note on as it is)
#define kOnlineLockedNote "Password needed"

std::string online_session_info();
bool online_session_parse(std::string *state, bool *host, std::vector<OnlinePlayer> *players);
std::string online_current_invite();
std::string online_invite_message();
std::string online_extract_invite(const char *text);	// batch 103: a code or an invite (p2p_read_target), else batch 99's
std::string online_session_code(bool renew);	// batch 103: the code players elsewhere join this player's sessions with
std::string online_server();					// 2026-10-31: the player's community server ("" none; Online/profile.json)
void online_set_server(const std::string &spec);
std::string online_server_password();			// 2026-11-12: its join password as typed ("" none)
void online_set_server_password(const std::string &password);
bool online_listed();							// its hosted sessions in that server's list
void online_set_listed(bool on);
// 2026-11-02 (game batch 121): the trainer's Outfits (Online/outfits.json; the game saves them: compat_OnlineSaveOutfit)
struct OnlineOutfit { std::string name, look, saved; bool female; };
std::vector<OnlineOutfit> online_outfits();		// oldest first
void online_remove_outfit(size_t index);
bool online_character_female();					// the Online character's model (an outfit fits one of the two)
// ... and the colour of the player's name over them in a session (profile.json; compat_OnlineNameColour)
#define ONLINE_NAME_COLOURS 8
void online_set_name_colour(int colour);
const char *online_name_colour_name(int colour);	// "White", "Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Pink"
// batch 153 (2026-11-13; the user: "set weapon permissions (allow only some of the weapons) ... in the server/session (for
// the host)"): the kinds of weapons this player's sessions allow when it hosts (bits, profile.json; the game sends them to
// the session's players: compat_OnlineWeaponRules, macport_jobs.cpp RULES), and the ones on now as the game reports them
// (whose: ONLINE_RULES_*). In a community server's own session its operator's come first (p2p_server_weapons).
enum { ONLINE_WEAPON_MELEE, ONLINE_WEAPON_PISTOL, ONLINE_WEAPON_SMG, ONLINE_WEAPON_SHOTGUN, ONLINE_WEAPON_RIFLE, ONLINE_WEAPON_MG,
       ONLINE_WEAPON_SNIPER, ONLINE_WEAPON_HEAVY, ONLINE_WEAPON_THROWN, ONLINE_WEAPON_OTHER, ONLINE_WEAPON_VEHICLE, ONLINE_WEAPON_KINDS };
#define ONLINE_WEAPONS_ALL ((1u << ONLINE_WEAPON_KINDS) - 1)
enum { ONLINE_RULES_NONE, ONLINE_RULES_MINE, ONLINE_RULES_HOST, ONLINE_RULES_SERVER };
unsigned online_weapons_allowed();				// this player's (for its sessions)
void online_set_weapons_allowed(unsigned allowed);
unsigned online_weapons_in_effect(int *source);	// the ones on (all: none), whose in *source
std::string online_profile_name();				// game batch 170: the name the game signs in with and others see
extern "C" int compat_OnlineSetName(const char *name);	// ... renamed: 0 not a name (3 bytes at least), 1 the same, 2 changed
std::string online_password();					// 2026-11-01: the hosted sessions' password ("" none; profile.json)
void online_set_password(const std::string &password);
void online_set_join_password(const std::string &password);	// the one to join with (this launch)
bool online_joined_with_password();	// batch 157: the last join request carried a password (the prompt after a refusal says so)
bool online_in_session();						// 2026-11-01: in a session with others (the Chat button)
std::string online_work_status();				// 2026-11-01: the shift under way ("<job>|on|<rounds>|<earned>", "")
extern "C" int compat_OnlineWorkRounds(const char *job);	// ... a job's rounds done (its rank: 5 a rank)
extern "C" void compat_OnlineSendChat(const char *text);	// 2026-11-01: a chat message typed on the touch screen
std::vector<OnlineNearby> online_nearby();
void online_browse(bool on);
void online_set_mods_signature(const char *signature);
std::string online_mods_signature();
void online_creator_at_start(bool on);
extern "C" void compat_SetOnlineMode(int mode, const char *joinTarget);
